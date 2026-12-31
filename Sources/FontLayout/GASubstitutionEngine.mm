#import "GASubstitutionEngine.h"
#import "Font/GAGlyphSelection.h"
#import "Font/GAICU.h"
#import "Font/GASourceRanges.h"
#import "GAAAT.h"
#import "GACmap.h"
#import "GAOpenType.h"
#import "GATextPreparation.h"
#import "GAVariation.h"
#include <cmath>
#include <map>
#include <deque>
#include <unordered_map>
#include <mutex>

using namespace ga::layout;
@implementation GASubstitutionMatch
@end
@implementation GASubstitutionOrigin
@end

// Keep catalogue glyphs in their native form across cache hits.
@interface GARelatedOutput : NSObject {
  @public
    std::vector<Glyph> glyphs;
    NSString *source;
    BOOL vertical;
}
@end
@implementation GARelatedOutput
@end

namespace {

#pragma mark - Font tables and substitution domains

// A nil block never requests cancellation.
Cancellation cancellationForBlock(BOOL (^cancelled)(void)) {
    return {[cancelled] { return cancelled && cancelled(); }};
}
View tableBytes(CTFontRef font, Tag name) {
    NSData *data = CFBridgingRelease(CTFontCopyTable(font, name, 0));
    // After shaping, Core Text may stop exposing GDEF on a new instance of the same face.
    if (!data.length && name == kCTFontTableGDEF) {
        if (CGFontRef face = CTFontCopyGraphicsFont(font, nullptr)) {
            data = CFBridgingRelease(CGFontCopyTableForTag(face, name));
            CGFontRelease(face);
        }
    }
    if (!data.length)
        return {};
    const auto *bytes = static_cast<const uint8_t *>(data.bytes);
    return View(std::vector<uint8_t>(bytes, bytes + data.length));
}
struct Domain {
    bool apple;
    size_t branch;
    std::optional<AATSelector> selector;
    size_t sharedSchedule = 0;
    bool lastUseOfSchedule = false;
    // The Apple programs that can hold a glyph's vertical forms: the defaults and that feature's own settings.
    bool mayHoldVerticalForms() const { return apple && (!selector || selector->type == 4); }
};
std::optional<std::vector<double>> normalizedAxes(View fvar, View avar, NSDictionary *coordinates) {
    std::map<Tag, double> values;
    for (NSNumber *axis in coordinates)
        values[axis.unsignedIntValue] = [coordinates[axis] doubleValue];
    try {
        return normalizeCoordinates(fvar, avar, values);
    } catch (const InvalidTable &) {
        // Static layout remains usable when the variation coordinates are unknown.
    }
    return std::nullopt;
}

struct TypoMetrics {
    View os2, variationStore, head;
    struct VariationIndex {
        bool present = false;
        unsigned outer = 0, inner = 0;
    } ascenderVariation, descenderVariation;
    explicit TypoMetrics(CTFontRef font) {
        os2 = tableBytes(font, tag('O', 'S', '/', '2'));
        head = tableBytes(font, tag('h', 'e', 'a', 'd'));
        try {
            readVariationMetrics(tableBytes(font, tag('M', 'V', 'A', 'R')));
        } catch (const InvalidTable &) {
            // Keep the static OS/2 metrics.
        }
    }
    void readVariationMetrics(View mvar) {
        if (!mvar)
            return;
        if (mvar.u16(0) != 1)
            throw InvalidTable("unknown MVAR version");
        unsigned size = mvar.u16(6), count = mvar.u16(8);
        if (size < 8)
            throw InvalidTable("short MVAR value record");
        mvar.array(12, count, size);
        VariationIndex ascender, descender;
        for (unsigned i = 0; i < count; i++) {
            size_t at = 12 + size_t(i) * size;
            Tag name = mvar.u32(at);
            if (name == tag('h', 'a', 's', 'c')) {
                ascender.present = true;
                ascender.outer = mvar.u16(at + 4);
                ascender.inner = mvar.u16(at + 6);
            } else if (name == tag('h', 'd', 's', 'c')) {
                descender.present = true;
                descender.outer = mvar.u16(at + 4);
                descender.inner = mvar.u16(at + 6);
            }
        }
        // The store is shared by both records; keep it only when one applies.
        if (!ascender.present && !descender.present)
            return;
        View store = mvar.offset16(10);
        if (!store)
            return;
        variationStore = store;
        ascenderVariation = ascender;
        descenderVariation = descender;
    }
    BOOL read(const std::optional<std::vector<double>> &axes, CGFloat *ascender, CGFloat *descender) const {
        // OS/2 typographic values are design units and need the head table's em
        // scale. Bitmap-only fonts (no head) can store pixel metrics there; use
        // CoreText's ascent/descent fallback instead.
        if (head.size() < 54 || head.u16(18) == 0 || os2.size() < 72)
            return NO;
        double top = os2.s16(68);
        double bottom = os2.s16(70);
        try {
            if (variationStore && axes) {
                const auto &normalized = *axes;
                if (ascenderVariation.present)
                    top += variationDelta(variationStore, ascenderVariation.outer,
                                          ascenderVariation.inner, normalized);
                if (descenderVariation.present)
                    bottom += variationDelta(variationStore, descenderVariation.outer,
                                             descenderVariation.inner, normalized);
            }
        } catch (const InvalidTable &) {
            // Malformed variation data leaves the static OS/2 values in place.
            top = os2.s16(68);
            bottom = os2.s16(70);
        }
        if (!std::isfinite(top) || !std::isfinite(bottom))
            return NO;
        top = std::round(top);
        bottom = std::round(bottom);
        if (top + std::fabs(bottom) <= 0)
            return NO;
        *ascender = top;
        *descender = bottom;
        return YES;
    }
};

struct Resource {
    TypoMetrics typo;
    Cmap cmap;
    GDEF gdef;
    OpenType gsub, gpos{{}, true};
    AAT aat;
    Kerning kerning;
    View fvar, avar;
    bool verticalAAT, preferKerx;
    double unitsPerEm;
    std::vector<Domain> domains;
    std::vector<std::pair<Tag, unsigned>> featureSpecs;
    std::map<std::string, AATSelector, std::less<>> outputSelectors;
    Resource(CTFontRef font)
        : typo(font), unitsPerEm(CTFontGetUnitsPerEm(font)) {
        auto read = [&](Tag name, auto &&assign) {
            View data = tableBytes(font, name);
            try {
                assign(data);
            } catch (const InvalidTable &) {
                // Keep the default program when a table is invalid.
            }
            return bool(data);
        };
        read(tag('c', 'm', 'a', 'p'), [&](View data) { cmap = Cmap(data); });
        read(tag('G', 'D', 'E', 'F'), [&](View data) { gdef = GDEF(data); });
        bool hasGSUB = read(tag('G', 'S', 'U', 'B'), [&](View data) { gsub = OpenType(data); });
        bool hasMorx = read(tag('m', 'o', 'r', 'x'), [&](View data) { aat = AAT(data); });
        if (aat.empty())
            read(tag('m', 'o', 'r', 't'), [&](View data) { aat = AAT(data, false); });
        kerning = Kerning(tableBytes(font, tag('k', 'e', 'r', 'n')),
                          tableBytes(font, tag('k', 'e', 'r', 'x')));
        if (kerning.needsSharedTuples())
            kerning.setSharedTuples(tableBytes(font, tag('g', 'v', 'a', 'r')));
        // Keep GPOS available until the preferred Apple program has actually run.
        preferKerx = kerning.readsWholeKerx() && (hasMorx || !hasGSUB);
        read(tag('G', 'P', 'O', 'S'), [&](View data) { gpos = OpenType(data, true); });
        fvar = tableBytes(font, tag('f', 'v', 'a', 'r'));
        avar = tableBytes(font, tag('a', 'v', 'a', 'r'));
        if (!aat.empty()) {
            aat.compileMachines(CTFontGetGlyphCount(font));
            domains.push_back({true, 0, {}});
            for (auto selector : aat.selectors())
                domains.push_back({true, 0, selector});
            if (aat.canIndexHorizontalSchedules()) {
                std::map<std::vector<size_t>, std::vector<size_t>> schedules;
                for (size_t i = 0; i < domains.size(); ++i)
                    schedules[aat.horizontalSchedule(domains[i].selector)].push_back(i);
                for (const auto &entry : schedules) {
                    const auto &indices = entry.second;
                    if (indices.size() < 2)
                        continue;
                    for (size_t index : indices)
                        domains[index].sharedSchedule = indices.front() + 1;
                    domains[indices.back()].lastUseOfSchedule = true;
                }
            }
        }
        if (aat.empty() || !gsub.features().empty())
            for (size_t i = 0; i < gsub.branchCount(); i++)
                domains.push_back({false, i, {}});
        featureSpecs = collectFeatures();
        for (auto selector : aat.outputSelectors())
            outputSelectors.emplace(aat.featureLabel(selector), selector);
        verticalAAT = aat.hasVerticalSubstitutions();
    }
    Tag verticalFeature(size_t branch) const {
        // Select by feature presence, never by whether this glyph is covered.
        for (const auto &feature : gsub.features(branch))
            if (feature.name == tag('v', 'r', 't', '2'))
                return feature.name;
        return tag('v', 'e', 'r', 't');
    }
    std::vector<std::pair<Tag, unsigned>> collectFeatures() const {
        std::vector<std::pair<Tag, unsigned>> result;
        for (size_t branch = 0; branch < gsub.branchCount(); branch++)
            for (const auto &f : gsub.features(branch)) {
                auto found = std::find_if(result.begin(), result.end(), [&](const auto &other) {
                    return other.first == f.name;
                });
                if (found == result.end())
                    result.emplace_back(f.name, f.maximum);
                else
                    found->second = std::max(found->second, f.maximum);
            }
        return result;
    }
};

#pragma mark - Glyph sequences and match identity

template <typename T> NSArray<NSNumber *> *numberArray(const std::vector<T> &values) {
    if (values.empty()) return @[];
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:values.size()];
    for (T value : values)
        [result addObject:@(value)];
    return result;
}
std::vector<Glyph> glyphVector(NSArray<NSNumber *> *glyphs, const Cancellation *cancellation = nullptr) {
    std::vector<Glyph> result;
    result.reserve(glyphs.count);
    Budget polling(glyphs.count, cancellation);
    for (NSNumber *glyph in glyphs) {
        polling.poll();
        result.push_back(glyph.unsignedShortValue);
    }
    return result;
}
std::vector<Glyph> replacingGlyph(const std::vector<Glyph> &glyphs, size_t index,
                                 const std::vector<Glyph> &replacement, bool rtl) {
    if (glyphs.size() == 1 && (!rtl || replacement.size() <= 1)) return replacement;
    if (replacement.size() == 1) {
        auto sequence = glyphs;
        sequence[index] = replacement.front();
        return sequence;
    }
    std::vector<Glyph> sequence;
    sequence.reserve(glyphs.size() - 1 + replacement.size());
    sequence.insert(sequence.end(), glyphs.begin(), glyphs.begin() + index);
    // Catalogue substitutions are in lookup order. Rows use visual order.
    if (rtl)
        sequence.insert(sequence.end(), replacement.rbegin(), replacement.rend());
    else
        sequence.insert(sequence.end(), replacement.begin(), replacement.end());
    sequence.insert(sequence.end(), glyphs.begin() + index + 1, glyphs.end());
    return sequence;
}
using Structures = LigatureStructures;
struct MatchKey {
    Span source;
    std::vector<Glyph> glyphs;
    std::vector<int> components;
    std::vector<uint64_t> ligatures;
    Structures structures;
    bool operator==(const MatchKey &other) const {
        return source == other.source && glyphs == other.glyphs &&
               components == other.components && ligatures == other.ligatures &&
               structures == other.structures;
    }
};

struct MatchKeyHash {
    size_t operator()(const MatchKey &key) const {
        size_t hash = size_t(key.source.start) * 1000003 + key.source.end;
        for (Glyph glyph : key.glyphs)
            hash = hash * 1000003 + glyph;
        for (int component : key.components)
            hash = hash * 1000003 + size_t(component);
        for (uint64_t owner : key.ligatures)
            hash = hash * 1000003 + owner;
        for (auto structure : key.structures)
            hash = (hash * 1000003 + structure.first) * 1000003 + structure.second;
        return hash;
    }
};

using MatchIndex = std::unordered_map<MatchKey, GASubstitutionMatch *, MatchKeyHash>;

std::vector<uint64_t> normalizeLigatures(const std::vector<int> &components,
                                       const std::vector<uint64_t> &owners) {
    if (owners.empty()) return {};
    auto labels = markOwnerLabels(components, owners);
    // The existing component-only representation describes one owner.
    if (labels.size() <= 1) return {};
    std::vector<uint64_t> result(components.size());
    for (size_t i = 0; i < components.size(); ++i)
        if (components[i] >= 0) {
            uint64_t owner = owners.at(i);
            if (owner) result[i] = labels.at(owner);
        }
    return result;
}
Structures structureVector(NSArray<NSArray<NSNumber *> *> *values) {
    Structures result;
    result.reserve(values.count);
    for (NSArray<NSNumber *> *value in values)
        result.emplace_back(value[0].unsignedIntValue, value[1].unsignedLongLongValue);
    return result;
}
NSArray<NSArray<NSNumber *> *> *structureArray(const Structures &values) {
    if (values.empty()) return @[];
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:values.size()];
    for (auto value : values) [result addObject:@[@(value.first), @(value.second)]];
    return result;
}
template <typename T> std::vector<T> numberVector(NSArray<NSNumber *> *values) {
    std::vector<T> result;
    result.reserve(values.count);
    for (NSNumber *value in values) result.push_back(T(value.longLongValue));
    return result;
}
// Substitute one source span of a per-glyph array.
template <typename Values, typename Replacement>
void replaceSpan(Values &values, const Span &span, const Replacement &replacement) {
    values.erase(values.begin() + span.start, values.begin() + span.end);
    values.insert(values.begin() + span.start, replacement.begin(), replacement.end());
}
// Keep each metadata array aligned with the output glyphs.
template <typename T> void repeatRecord(std::vector<T> &records, size_t index, size_t count) {
    if (count == 1) return;
    if (count == 0) {
        records.erase(records.begin() + index);
    } else {
        auto value = records.at(index);
        records.insert(records.begin() + index, count - 1, value);
    }
}
Structures replacingStructures(Structures result, const std::vector<int> &components,
                               size_t index, size_t count) {
    if (result.empty() || count == 1) return result;
    result.at(index) = multipleSubstitutionStructure(result.at(index),
        components.empty() ? -1 : components.at(index), count);
    repeatRecord(result, index, count);
    return result;
}
std::vector<uint64_t> replacingLigatures(const std::vector<int> &components, const std::vector<uint64_t> &owners,
                                         size_t index, size_t count) {
    if (components.empty()) return {};
    std::vector<uint64_t> result(components.size());
    for (size_t i = 0; i < components.size(); ++i)
        if (components[i] >= 0)
            result[i] = owners.empty() ? 1 : owners.at(i);
    repeatRecord(result, index, count);
    return result;
}
std::vector<int> replacingComponents(std::vector<int> result, size_t index, size_t count) {
    if (result.empty()) return {};
    repeatRecord(result, index, count);
    if (!hasKnownComponent(result)) result.clear();
    return result;
}

bool merge(MatchIndex &seen, NSMutableArray<GASubstitutionMatch *> *matches, Span span,
           const std::vector<Glyph> &glyphs, NSString *source, BOOL base,
           const std::vector<int> &components = {}, const std::vector<uint64_t> &owners = {},
           const Structures &structures = {}) {
    if (span.empty())
        return false;
    auto [entry, inserted] = seen.try_emplace(
        MatchKey{span, glyphs, components, normalizeLigatures(components, owners),
                 canonicalLigatureStructures(components, owners, structures)}, nil);
    if (inserted) {
        GASubstitutionMatch *candidate = [[GASubstitutionMatch alloc] init];
        candidate.glyphIDs = numberArray(glyphs);
        candidate.markComponents = numberArray(components);
        candidate.markLigatures = numberArray(entry->first.ligatures);
        candidate.ligatureStructures = structureArray(entry->first.structures);
        candidate.sourceRange = NSMakeRange(span.start, span.end - span.start);
        candidate.sources = @[];
        entry->second = candidate;
        [matches addObject:candidate];
    }
    GASubstitutionMatch *match = entry->second;
    match.base |= base;
    if (source.length && ![match.sources containsObject:source]) {
        match.sources = [match.sources arrayByAddingObject:source];
        return true;
    }
    return inserted;
}

void mergeRelated(MatchIndex &seen, NSMutableArray<GASubstitutionMatch *> *matches, Span span,
                  const std::vector<Glyph> &glyphs, const std::vector<int> &components,
                  const std::vector<uint64_t> &owners, const Structures &structures,
                  size_t index, GARelatedOutput *output, bool rtl) {
    size_t count = output->glyphs.size();
    merge(seen, matches, span, replacingGlyph(glyphs, index, output->glyphs, rtl), output->source, NO,
          replacingComponents(components, index, count),
          replacingLigatures(components, owners, index, count),
          replacingStructures(structures, components, index, count));
}

#pragma mark - Paragraph cache

using ParagraphKey = std::vector<uint32_t>;
struct ParagraphMatch {
    Span source;
    std::vector<Glyph> glyphs;
    NSString *label;
    std::vector<int> components;
    std::vector<uint64_t> ligatures;
    Structures structures;
};
struct ParagraphOutput {
    std::map<size_t, std::vector<ParagraphMatch>> domains;
    size_t cost = 0;
};
using ParagraphCache = std::map<ParagraphKey, std::shared_ptr<const ParagraphOutput>>;
constexpr size_t paragraphCacheBudget = 4 * 1024 * 1024;

struct QueryParagraph {
    Span source;
    size_t firstRun, endRun;
    ParagraphKey key;
    std::shared_ptr<const ParagraphOutput> reused;
    std::shared_ptr<ParagraphOutput> output;

    void remember(size_t domain, Span span, const std::vector<Glyph> &glyphs, NSString *label,
                  const std::vector<int> &components,
                  const std::vector<uint64_t> &ligatures, const Structures &structures,
                  size_t &remaining) {
        if (!output) return;
        // Count backing storage as well as the record, with room for vector growth.
        const size_t cost = 2 * sizeof(ParagraphMatch) + 2 * glyphs.size() * sizeof(Glyph) +
                            2 * label.length + 2 * components.size() * sizeof(int) +
                            2 * ligatures.size() * sizeof(uint64_t) +
                            2 * structures.size() * sizeof(Structures::value_type) + 64;
        if (cost > remaining || span.start < source.start || span.end > source.end) {
            output.reset();
            return;
        }
        remaining -= cost;
        output->cost += cost;
        output->domains[domain].push_back(
            {{span.start - source.start, span.end - source.start}, glyphs, label, components, ligatures, structures});
    }
};

std::vector<QueryParagraph> queryParagraphs(NSString *text, const std::vector<TextRun> &runs,
                                            const Cancellation *cancellation) {
    if (runs.size() < 2) return {};
    constexpr size_t maxCachedParagraphs = 4096;
    std::vector<QueryParagraph> paragraphs;
    size_t firstRun = 0;
    for (NSUInteger at = 0; firstRun < runs.size();) {
        checkCancellation(cancellation);
        NSUInteger end, contentsEnd;
        [text getLineStart:nullptr end:&end contentsEnd:&contentsEnd forRange:NSMakeRange(at, 0)];
        size_t endRun = firstRun;
        while (endRun < runs.size() && runs[endRun].source.start < end) {
            // A literal seed can cover a newline. Keep the full-query path
            // when an existing search run cannot be contained in one line.
            if (runs[endRun].source.start < at || runs[endRun].source.end > contentsEnd)
                return {};
            ++endRun;
        }
        if (endRun != firstRun) {
            if (paragraphs.size() == maxCachedParagraphs) return {};
            paragraphs.push_back({{uint32_t(at), uint32_t(contentsEnd)}, firstRun, endRun, {}, {}, {}});
        }
        firstRun = endRun;
        at = end;
        if (at >= text.length && firstRun < runs.size()) return {};
    }
    if (paragraphs.size() < 2) return {};
    return paragraphs;
}

void prepareParagraphCache(std::vector<QueryParagraph> &paragraphs, const std::vector<TextRun> &runs,
                           const std::vector<bool> &selectedRuns,
                           const ParagraphCache *previous, size_t &remaining,
                           const Cancellation *cancellation) {
    for (auto &paragraph : paragraphs) {
        checkCancellation(cancellation);
        constexpr size_t overhead = 128;
        size_t words = 1;
        for (size_t i = paragraph.firstRun; i < paragraph.endRun; ++i)
            words += 6 + 10 * runs[i].glyphs.size();
        size_t cost = overhead + words * sizeof(uint32_t);
        if (cost > remaining) continue;
        const uint32_t base = paragraph.source.start;
        auto &key = paragraph.key;
        key.reserve(words);
        key.push_back(paragraph.source.end - base);
        std::map<uint64_t, uint64_t> ownerLabels;
        for (size_t i = paragraph.firstRun; i < paragraph.endRun; ++i) {
            const auto &run = runs[i];
            key.insert(key.end(), {run.source.start - base, run.source.end - base,
                                   run.script, run.level, uint32_t(selectedRuns[i]),
                                   uint32_t(run.glyphs.size())});
            // Prepared identities are unique within the run. Only their
            // correspondence to slots matters, so absolute IDs are omitted.
            for (const auto &item : run.glyphs) {
                uint64_t owner = item.ligatureIdentity
                    ? ownerLabels.try_emplace(item.ligatureIdentity, ownerLabels.size() + 1).first->second : 0;
                key.insert(key.end(), {item.glyph, item.source.start - base, item.source.end - base,
                                       item.scalar, item.form, uint32_t(item.ignorable), uint32_t(item.component),
                                       uint32_t(owner), uint32_t(owner >> 32), uint32_t(item.components.size())});
            }
        }
        if (previous) {
            auto hit = previous->find(key);
            if (hit != previous->end() && hit->second->cost <= remaining) {
                paragraph.reused = hit->second;
                remaining -= paragraph.reused->cost;
                continue;
            }
        }
        paragraph.output = std::make_shared<ParagraphOutput>();
        paragraph.output->cost = cost;
        remaining -= cost;
    }
}

#pragma mark - Glyph buffers and substitution origins

Buffer literalBuffer(const std::vector<Glyph> &glyphs, NSArray<NSNumber *> *components = @[],
                     NSArray<NSNumber *> *owners = @[], const Cancellation *cancellation = nullptr,
                     NSArray<NSArray<NSNumber *> *> *structures = @[]) {
    Buffer buffer;
    Budget polling(glyphs.size(), cancellation);
    for (size_t i = 0; i < glyphs.size(); i++) {
        polling.poll();
        Item item;
        item.glyph = glyphs[i];
        item.source = {uint32_t(i), uint32_t(i + 1)};
        item.identity = i + 1;
        buffer.push_back(item);
    }
    uint64_t identity = buffer.size() + 1;
    restoreLigatureStructures(buffer, components, owners, structures, identity, cancellation);
    return buffer;
}
std::vector<Glyph> identifiers(const Buffer &buffer) {
    std::vector<Glyph> result;
    for (const auto &item : buffer)
        result.push_back(item.glyph);
    return result;
}
std::optional<std::vector<Glyph>> sequenceAt(const Buffer &buffer, Span span, bool rtl) {
    std::vector<Glyph> result;
    Span covered{span.end, span.start};
    for (const auto &item : buffer) {
        if (!item.source.intersects(span))
            continue;
        if (!span.contains(item.source))
            return {};
        covered = unite(covered, item.source);
        if (item.glyph != 0xffff)
            result.push_back(item.glyph);
    }
    if (!(covered == span))
        return {};
    if (rtl)
        std::reverse(result.begin(), result.end());
    return result;
}
struct SequenceMetadata {
    std::vector<int> components;
    std::vector<uint64_t> ligatures;
    Structures structures;
};
// Read aligned provenance together; normalize labels only after restoring
// logical order, retaining raw components/owners for structure normalization.
SequenceMetadata metadataAt(const Buffer &buffer, Span span, bool rtl) {
    SequenceMetadata result;
    for (const auto &item : buffer)
        if (item.glyph != 0xffff && item.source.intersects(span)) {
            result.components.push_back(item.component);
            result.ligatures.push_back(item.ligatureIdentity);
            result.structures.emplace_back(item.components.size(), item.ligatureIdentity);
        }
    if (rtl) reverseEach(result.components, result.ligatures, result.structures);
    result.structures = canonicalLigatureStructures(result.components, result.ligatures, std::move(result.structures));
    if (!hasKnownComponent(result.components)) result.components.clear();
    result.ligatures = normalizeLigatures(result.components, result.ligatures);
    return result;
}
bool verticalSource(const std::string &source) {
    auto feature = source.substr(0, source.find(' '));
    return feature == "vert" || feature == "vrt2" ||
           source.rfind("morx:4:", 0) == 0 || source.rfind("mort:4:", 0) == 0;
}
using SequenceKey = std::tuple<std::vector<Glyph>, std::vector<int>, std::vector<uint64_t>, Structures>;
// Inputs shared by replay and independent source discovery. This context is
// local to one synchronous query; neither strategy owns mutable engine state.
struct OriginQuery {
    const Resource &resource;
    NSString *text;
    NSArray<GAGlyphSelectionRun *> *selections;
    NSRange sourceRange{};
    Span span;
    std::vector<Glyph> target;
    BOOL (^matchesOrigin)(GASubstitutionOrigin *);
    std::vector<SequenceKey> sources;
    bool rtl = false;
    BOOL vertical = NO;
    NSArray<NSDictionary *> *featureSettings;
    NSInteger direction = 0;
    NSString *languageTag;

    explicit OriginQuery(const Resource &resource) : resource(resource) {}
};

struct OriginEdge {
    std::vector<Glyph> glyphs;
    std::string feature;
    bool vertical;
    std::vector<int> components{};
    std::vector<uint64_t> ligatures{};
    Structures structures{};
};
GASubstitutionOrigin *origin(NSUInteger index, const std::vector<std::string> &features,
                             const std::vector<int> &components = {},
                             const std::vector<uint64_t> &ligatures = {},
                             const Structures &structures = {}) {
    GASubstitutionOrigin *result = [[GASubstitutionOrigin alloc] init];
    result.sourceIndex = index;
    result.markComponents = numberArray(components);
    result.markLigatures = numberArray(normalizeLigatures(components, ligatures));
    result.ligatureStructures = structureArray(canonicalLigatureStructures(components, ligatures, structures));
    NSMutableArray *labels = [NSMutableArray array];
    for (const auto &feature : features) {
        NSString *label = @(feature.c_str());
        if (label.length && ![labels containsObject:label])
            [labels addObject:label];
    }
    result.sources = labels;
    return result;
}
bool primaryChange(const Change &change, const std::vector<Cluster> &roots, bool visualRTL = false) {
    // A ligature can be formed from already localized/joined input glyphs.
    if (change.inputs.size() > 1) return true;
    auto first = std::lower_bound(roots.begin(), roots.end(), change.source.start,
        [](const Cluster &input, uint32_t start) { return input.source.end <= start; });
    auto last = first;
    while (last != roots.end() && last->source.start < change.source.end) ++last;
    if (size_t(last - first) != change.inputs.size()) return false;
    if (change.inputs.empty()) return true;
    const auto &input = change.inputs.front();
    if (!(first->source == input.source)) return false;
    // Only displayed RTL roots have the opposite order from lookup inputs.
    return visualRTL ? std::equal(first->glyphs.rbegin(), first->glyphs.rend(), input.glyphs.begin(), input.glyphs.end())
                     : first->glyphs == input.glyphs;
}

#pragma mark - GSUB plan reuse

// The GSUB plans one run of text has been through, as a tree of the steps a rule matched in.
// A step nothing matched in left every candidate as it was, so a plan stays on its node. A node
// holds the glyphs of every candidate that reached it, once a plan went on from there. A plan
// whose every step the tree knows would find again what the earlier plans found, and is not run.
class KnownPlans {
    using Key = std::tuple<unsigned, unsigned, Tag, bool>;
    struct Step {
        size_t cost, next;
        std::vector<Change> kept;
    };
    struct Node {
        std::map<Key, Step> steps;
        std::vector<Glyph> glyphs;
        size_t idle = 0;
    };
    const OpenType &gsub_;
    const GDEF &gdef_;
    const Buffer &glyphs_;
    const size_t budget_;
    const bool once_;
    std::vector<Node> nodes_{1};
    std::set<std::vector<Key>> tried_;

    bool covers(const std::vector<Key> &plan, std::vector<Change> *found) {
        size_t at = 0, cost = 0;
        std::vector<const std::vector<Change> *> kept;
        for (const auto &key : plan) {
            auto &node = nodes_[at];
            auto step = node.steps.find(key);
            if (step == node.steps.end()) {
                // Known without running it when no glyph here starts a rule of the lookup.
                if (node.glyphs.empty() ||
                    std::any_of(node.glyphs.begin(), node.glyphs.end(),
                                [&](Glyph glyph) { return gsub_.startsRule(std::get<0>(key), glyph); }))
                    return false;
                step = node.steps.emplace(key, Step{node.idle, 0, {}}).first;
            }
            cost += step->second.cost;
            kept.push_back(&step->second.kept);
            if (step->second.next) at = step->second.next;
        }
        // Run for itself, the plan would stay within the budget and reach its end too.
        if (cost > budget_) return false;
        if (found)
            for (const auto *changes : kept) found->insert(found->end(), changes->begin(), changes->end());
        return true;
    }
    void learn(const std::vector<Key> &plan, Trace &found, const std::function<bool(const Change &)> &keep) {
        size_t at = 0, first = 0;
        for (size_t i = 0; i < plan.size(); i++) {
            auto &outcome = found.outcomes[i];
            auto [entry, added] = nodes_[at].steps.try_emplace(plan[i], Step{0, 0, {}});
            auto &step = entry->second;
            step.cost = std::max(step.cost, outcome.cost);
            for (size_t change = first; added && keep && change < outcome.changes; change++)
                if (keep(found.changes[change])) step.kept.push_back(found.changes[change]);
            first = outcome.changes;
            if (!outcome.matched) continue;
            size_t next = step.next;
            if (!next) {
                next = step.next = nodes_.size();
                nodes_.emplace_back();
            }
            at = next;
            if (nodes_[at].glyphs.empty()) {
                nodes_[at].glyphs = std::move(outcome.glyphs);
                nodes_[at].idle = outcome.idle;
            }
        }
    }

  public:
    // `once`: a plan is tried a single time, even one that failed or ran out of budget.
    KnownPlans(const OpenType &gsub, const GDEF &gdef, const Buffer &glyphs, bool once = false)
        : gsub_(gsub), gdef_(gdef), glyphs_(glyphs), budget_(Budget(glyphs.size()).remaining), once_(once) {
        auto &root = nodes_[0];
        for (const auto &item : glyphs) root.glyphs.push_back(item.glyph);
        std::sort(root.glyphs.begin(), root.glyphs.end());
        root.glyphs.erase(std::unique(root.glyphs.begin(), root.glyphs.end()), root.glyphs.end());
        root.idle = glyphs.size() + 1;
    }
    // Runs the plan on the text and fills `found`, unless it is known. With `keep`, a known plan
    // still fills `found` with the changes `keep` picked when its steps ran, in the plan's order.
    void substitute(const std::vector<LookupStep> &steps, Trace &found, const Cancellation *cancellation,
                    const std::function<bool(const Change &)> &keep = nullptr) {
        std::vector<Key> plan;
        for (const auto &step : steps)
            plan.emplace_back(step.lookup, step.value, step.feature, step.ownFormOnly());
        if ((once_ && !tried_.insert(plan).second) || covers(plan, keep ? &found.changes : nullptr))
            return;
        Buffer items = glyphs_;
        found.inventory = true;
        gsub_.substituteLookups(items, gdef_, steps, &found, cancellation);
        if (!found.incomplete) learn(plan, found, keep);
    }
};

#pragma mark - Unattached combining marks

// Core Text places marks from these general blocks and leaves script-specific
// marks (Hebrew, Arabic, NKo, Tibetan and others) to the font.
bool placedByCoreText(uint32_t c) {
    return (c >= 0x0300 && c <= 0x036F) || (c >= 0x0483 && c <= 0x0489) || (c >= 0x0951 && c <= 0x0954) ||
           (c >= 0x135D && c <= 0x135F) || (c >= 0x1AB0 && c <= 0x1AFF) || (c >= 0x1CD0 && c <= 0x1CFF) ||
           (c >= 0x1DC0 && c <= 0x1DFF) || (c >= 0x20D0 && c <= 0x20FF) || (c >= 0x2DE0 && c <= 0x2DFF) ||
           (c >= 0x302A && c <= 0x302F) || (c >= 0xA66F && c <= 0xA69F) || (c >= 0xFE20 && c <= 0xFE2F);
}

// Comparing glyph positions and advances with Core Text showed that it places
// marks as a group. Each mark must come from a block above, retain its original
// glyph and have no GPOS attachment. A mark counts as changed if the lookup
// that substituted the base also covered the mark but its alternate list was
// too short for the selected index.
//
// The combining class determines placement relative to the bounds of the base
// and previously placed marks. Most marks centre on half the base advance.
// A right-aligned mark that would extend left of the base shifts the base right.
// Placed marks lose their advance. With GPOS but no GDEF glyph classes, Core Text
// also zeroes the advance of marks identified by character, even after substitution
// and even when they stay in place (`zeroes`).
//
// `items` holds positioned glyphs in visual order. `marks` pairs each mark's
// glyph with its character. `letters` holds the glyphs of the other characters.
void placeUnattachedMarks(Buffer &items, bool rtl, const std::vector<std::pair<Glyph, uint32_t>> &marks,
                          const std::vector<Glyph> &letters, const OpenType &gsub, const GDEF &gdef,
                          bool zeroes, CTFontRef font, double unitsPerEm) {
    const size_t n = items.size();
    // 0 for a base, the combining class for a mark, -1 for a mark of an unknown character.
    std::vector<int> kind(n, 0);
    std::vector<bool> block(n, false), place(n, false), changed(n, false);
    for (size_t i = 0; i < n; i++) {
        auto mark = std::find_if(marks.begin(), marks.end(),
                                 [&](const auto &entry) { return entry.first == items[i].glyph; });
        if (mark != marks.end()) {
            kind[i] = u_getCombiningClass(int32_t(mark->second));
            block[i] = placedByCoreText(mark->second);
        } else if (gdef.glyphClasses.get(items[i].glyph) == 3)
            kind[i] = -1;
        else if (std::find(letters.begin(), letters.end(), items[i].glyph) == letters.end())
            for (const auto &entry : marks) // What a feature made of a mark is that mark, changed.
                if (gsub.makes(entry.first, items[i].glyph)) {
                    kind[i] = u_getCombiningClass(int32_t(entry.second));
                    block[i] = placedByCoreText(entry.second);
                    changed[i] = true;
                    break;
                }
    }
    // Right-to-left text has its marks before the base: take the glyphs in logical order.
    auto at = [&](size_t k) { return rtl ? n - 1 - k : k; };
    bool any = false;
    for (size_t first = 0, last; first < n; first = last) {
        for (last = first + 1; last < n && kind[at(last)]; last++) {}
        if (kind[at(first)])
            continue; // Marks with no base.
        bool untouched = true;
        for (size_t k = first + 1; k < last; k++) {
            const Item &item = items[at(k)];
            untouched &= kind[at(k)] > 0 && block[at(k)] && !changed[at(k)] && std::abs(item.xOffset) <= 1.01 &&
                         std::abs(item.yOffset) <= 1.01;
        }
        const Glyph base = items[at(first)].glyph;
        if (untouched && last > first + 1 && std::find(letters.begin(), letters.end(), base) == letters.end()) {
            std::vector<Glyph> on;
            for (size_t k = first + 1; k < last; k++)
                on.push_back(items[at(k)].glyph);
            for (Glyph letter : letters)
                if (gsub.alternatePasses(letter, base, on)) {
                    untouched = false;
                    break;
                }
        }
        // Where the font names no marks, a mark known by its character gives up its advance though it stays.
        for (size_t k = first + 1; zeroes && !untouched && k < last; k++) {
            Item &item = items[at(k)];
            if (kind[at(k)] > 0 && block[at(k)] &&
                std::abs(item.xOffset) <= 1.01 && std::abs(item.yOffset) <= 1.01)
                item.xAdvance = 0;
        }
        for (size_t k = first + 1; untouched && k < last; k++) {
            const int c = kind[at(k)];
            // A glyph GDEF calls a base stays; so does a class with no known placement.
            place[at(k)] = gdef.glyphClasses.get(items[at(k)].glyph) != 1 &&
                           (c == 1 || c == 202 || c == 216 || c == 220 || c == 230 || c == 232 ||
                            c == 233 || c == 234 || c == 240);
            any = any || place[at(k)];
        }
    }
    if (!any)
        return;
    const double scale = unitsPerEm / CTFontGetSize(font);
    const double xHeight = CTFontGetXHeight(font) * scale, capHeight = CTFontGetCapHeight(font) * scale;
    std::vector<CGGlyph> glyphs(n);
    std::vector<CGRect> box(n);
    std::vector<double> x(n), y(n);
    for (size_t i = 0; i < n; i++)
        glyphs[i] = items[i].glyph;
    CTFontGetBoundingRectsForGlyphs(font, kCTFontOrientationHorizontal, glyphs.data(), box.data(), CFIndex(n));
    ga::layout::Point pen;
    for (size_t i = 0; i < n; i++) {
        box[i] = CGRectApplyAffineTransform(box[i], CGAffineTransformMakeScale(scale, scale));
        if (place[i])
            items[i].xAdvance = 0;
        x[i] = pen.x + items[i].xOffset;
        y[i] = pen.y + items[i].yOffset;
        pen.x += items[i].xAdvance;
        pen.y += items[i].yAdvance;
    }
    size_t base = n, baseAt = 0;
    double advance = 0;        // Of the base, as kerned.
    CGRect whole = CGRectNull; // The base and the marks on it so far.
    for (size_t k = 0; k < n; k++) {
        const size_t i = at(k);
        if (!kind[i]) {
            base = i;
            baseAt = k;
            advance = items[i].xAdvance;
            whole = CGRectIsEmpty(box[i]) ? CGRectNull : CGRectOffset(box[i], x[i], y[i]);
            continue;
        }
        if (place[i]) {
            const int c = kind[i];
            const bool rightEdge = c == 232 || c == 216;
            double toX, toY = y[i];
            if (rightEdge)
                toX = (CGRectIsNull(whole) ? x[base] + CGRectGetMaxX(box[base]) : CGRectGetMaxX(whole)) -
                      CGRectGetMaxX(box[i]);
            else // A double mark sits over the end of the base.
                toX = x[base] + (c == 233 || c == 234 ? advance : advance / 2) - CGRectGetMidX(box[i]);
            // The place is taken from the pen: a mark before this one that kept its advance carries it along.
            if (!rtl)
                toX += x[i] - (x[base] + advance);
            if (const double room = x[base] - (toX + CGRectGetMinX(box[i])); rightEdge && room > 0) {
                items[base].xOffset += room;
                items[base].xAdvance += room;
                x[base] += room;
                toX += room;
                whole = CGRectOffset(whole, room, 0);
                for (size_t j = base + 1; j < n; j++)
                    x[j] += room;
                for (size_t j = baseAt + 1; rtl && j < k; j++) { // The marks already on it go along.
                    x[at(j)] += room;
                    items[at(j)].xOffset += room;
                }
            }
            if (!CGRectIsNull(whole)) {
                const bool above = c == 230 || c == 232 || c == 234 || c == 216;
                // The boxes come scaled from the display size: allow for the rounding.
                const double gap = c == 216 || c == 202 ? 0 : CGRectGetMaxY(whole) > capHeight - 0.01 ? capHeight / 8 : xHeight / 5;
                if (c == 1) // An overlay.
                    toY = capHeight / 2 - CGRectGetMidY(box[i]);
                else if (above)
                    toY = CGRectGetMaxY(whole) + gap - CGRectGetMinY(box[i]);
                else
                    toY = CGRectGetMinY(whole) - gap - CGRectGetMaxY(box[i]);
            }
            items[i].xOffset += toX - x[i];
            items[i].yOffset += toY - y[i];
            x[i] = toX;
            y[i] = toY;
            if (CGRectIsNull(whole))
                continue;
        }
        if (!CGRectIsEmpty(box[i]))
            whole = CGRectUnion(whole, CGRectOffset(box[i], x[i], y[i]));
    }
}

#pragma mark - Feature plans

template <typename Visitor>
void forEachPlan(const Resource &resource, const Domain &domain, Visitor &&visit) {
    visit(std::pair<Tag, unsigned>{0, 0});
    if (!domain.apple)
        for (const auto &[feature, maximum] : resource.featureSpecs)
            for (unsigned value = 1; value <= maximum; value++)
                visit(std::pair<Tag, unsigned>{feature, value});
}
Settings planSettings(const std::pair<Tag, unsigned> &plan, Tag script, Tag language, bool rtl) {
    Settings settings;
    settings.script = script;
    settings.language = language;
    settings.rtl = rtl;
    if (plan.first) settings.features[plan.first] = plan.second;
    return settings;
}
} // namespace

#pragma mark - Font program and engine setup

BOOL GAReadTypoMetrics(CTFontRef font, NSDictionary *coordinates, CGFloat *ascender, CGFloat *descender) {
    TypoMetrics typo(font);
    std::optional<std::vector<double>> axes;
    if (typo.variationStore)
        axes = normalizedAxes(tableBytes(font, kCTFontTableFvar), tableBytes(font, kCTFontTableAvar), coordinates);
    return typo.read(axes, ascender, descender);
}

// The resource program owns only immutable table bytes. Coordinate-specific
// fonts and layout state belong to an engine instance, outside the shared cache.
@interface GAFontProgram () {
  @public
    std::shared_ptr<Resource> resource;
}
@property (nonatomic, readonly) NSCache<id, NSArray<GASubstitutionMatch *> *> *cache;
@property (nonatomic, readonly) NSCache<id<NSCopying>, NSIndexSet *> *glyphOutputCache;
@property (nonatomic, readonly) NSCache<NSNumber *, NSArray<GARelatedOutput *> *> *relatedCache;
@property (nonatomic, readonly) NSCache<NSString *, NSArray<NSNumber *> *> *positioningContexts;
@end
@implementation GAFontProgram
- (instancetype)initWithFont:(CTFontRef)font {
    self = [super init];
    if (self) {
        resource = std::make_shared<Resource>(font);
        _cache = [[NSCache alloc] init];
        _glyphOutputCache = [[NSCache alloc] init];
        // Glyph information visits every feature, so keep a full pass for feature-rich fonts.
        _glyphOutputCache.countLimit = 128;
        _relatedCache = [[NSCache alloc] init];
        _relatedCache.countLimit = 2048;
        _relatedCache.totalCostLimit = 16 * 1024 * 1024;
        _positioningContexts = [[NSCache alloc] init];
        _positioningContexts.countLimit = 1024;
        _positioningContexts.totalCostLimit = 1024 * 1024;
        _cache.countLimit = 2048;
        _cache.totalCostLimit = 32 * 1024 * 1024;
    }
    return self;
}

- (NSArray<NSString *> *)languageTags {
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    for (Tag language : resource->gsub.languageTags()) {
        // A tag whose bytes are not text has no label and cannot be listed.
        NSString *label = @(tagName(language).c_str());
        if (label)
            [result addObject:label];
    }
    return result;
}
@end

@interface GASubstitutionEngine ()
@property (nonatomic, readonly) GAFontProgram *program;
@end
@implementation GASubstitutionEngine {
    CTFontRef _font;
    std::optional<std::vector<double>> _normalizedCoordinates;
    std::shared_ptr<const ParagraphCache> _paragraphCache;
    __weak NSArray<GASubstitutionMatch *> *_recentMatches;
    std::unordered_map<uint32_t, double> _deviceDeltas;
    std::mutex _deviceDeltasMutex;
    std::once_flag _glyphFeatureTagsOnce;
    NSArray<NSString *> *_glyphFeatureTags;
}
- (instancetype)initWithFont:(CTFontRef)font
                 coordinates:(NSDictionary *)coordinates
                     program:(GAFontProgram *)program
                  continuing:(GASubstitutionEngine *)source {
    self = [super init];
    if (self) {
        _font = (CTFontRef)CFRetain(font);
        _program = program;
        if (source.program == program) {
            // Discovery is coordinate-independent, including its completed
            // paragraph results; positioning remains local to this instance.
            @synchronized (source) { _paragraphCache = source->_paragraphCache; }
        }
        const auto &resource = *_program->resource;
        _normalizedCoordinates = normalizedAxes(resource.fvar, resource.avar, coordinates);
    }
    return self;
}
- (void)dealloc {
    if (_font)
        CFRelease(_font);
}

#pragma mark - Text substitution discovery

- (NSArray<GARelatedOutput *> *)relatedOutputs:(Glyph)glyph cancellation:(const Cancellation *)cancellation {
    NSArray<GARelatedOutput *> *cached = [self.program.relatedCache objectForKey:@(glyph)];
    if (cached)
        return cached;
    NSMutableArray<GARelatedOutput *> *outputs = [NSMutableArray array];
    try {
        const auto &r = *self.program->resource;
        for (auto &output : r.gsub.relatedSubstitutions(glyph, r.gdef, cancellation)) {
            GARelatedOutput *entry = [GARelatedOutput new];
            entry->glyphs = std::move(output.glyphs);
            entry->source = @(featureLabel(output.feature, output.value).c_str());
            [outputs addObject:entry];
        }
        if (r.verticalAAT)
            for (const auto &domain : r.domains) {
                if (!domain.mayHoldVerticalForms()) continue;
                Buffer input = literalBuffer({glyph});
                r.aat.substitute(input, domain.selector, false, true, nullptr, true, {}, cancellation);
                auto ids = identifiers(input);
                if (ids == std::vector<Glyph>{glyph}) continue;
                GARelatedOutput *entry = [GARelatedOutput new];
                entry->glyphs = std::move(ids);
                entry->source = @(r.aat.featureLabel(domain.selector).c_str());
                entry->vertical = YES;
                [outputs addObject:entry];
            }
    } catch (const InvalidTable &) {
        // Keep any catalogue entries already collected.
    }
    checkCancellation(cancellation);
    [self.program.relatedCache setObject:outputs forKey:@(glyph) cost:outputs.count * 128];
    return outputs;
}
- (NSArray<GASubstitutionMatch *> *)discoverContent:(NSString *)text
                                         selections:(NSArray<GAGlyphSelectionRun *> *)selections
                                           queryKey:(GAGlyphQueryIdentity *)queryKey
                                       cancellation:(const Cancellation *)cancellation
                                     nextParagraphs:(std::optional<ParagraphCache> &)nextParagraphs
                                         incomplete:(BOOL &)incomplete {
    checkCancellation(cancellation);
    NSArray<GASubstitutionMatch *> *cached = [self.program.cache objectForKey:queryKey];
    if (cached)
        return cached;
    const auto &r = *self.program->resource;
    TextSources sources;
    const auto runs = prepareText(text, r.cmap, selections, -1, &sources);
    std::vector<bool> selectedRuns(runs.size());
    NSUInteger selectionIndex = 0;
    for (size_t i = 0; i < runs.size(); ++i) {
        const Span span = runs[i].source;
        while (selectionIndex < selections.count &&
               NSMaxRange(selections[selectionIndex].range) <= span.start)
            ++selectionIndex;
        selectedRuns[i] = selectionIndex < selections.count &&
                          selections[selectionIndex].range.location < span.end;
    }
    auto paragraphs = queryParagraphs(text, runs, cancellation);
    size_t remaining = paragraphCacheBudget;
    if (!paragraphs.empty()) {
        std::shared_ptr<const ParagraphCache> previous;
        @synchronized (self) { previous = _paragraphCache; }
        prepareParagraphCache(paragraphs, runs, selectedRuns, previous.get(), remaining, cancellation);
    }
    std::vector<std::vector<Cluster>> runRoots;
    runRoots.reserve(runs.size());
    for (const auto &run : runs) {
        checkCancellation(cancellation);
        runRoots.push_back(clusters(run.glyphs));
        if (run.level & 1)
            for (auto &cluster : runRoots.back())
                reverseEach(cluster.glyphs, cluster.markComponents, cluster.markLigatures, cluster.ligatureStructures);
    }
    NSMutableArray *matches = [NSMutableArray array];
    MatchIndex seen;
    std::set<Span> inputSpans;
    auto addRoot = [&](const Cluster &cluster, bool rtl) {
        checkCancellation(cancellation);
        merge(seen, matches, cluster.source, cluster.glyphs, nil, YES, cluster.markComponents,
              cluster.markLigatures, cluster.ligatureStructures);
        inputSpans.insert(cluster.source);
        for (size_t i = 0; i < cluster.glyphs.size(); ++i)
            for (GARelatedOutput *output in [self relatedOutputs:cluster.glyphs[i] cancellation:cancellation]) {
                checkCancellation(cancellation);
                mergeRelated(seen, matches, cluster.source, cluster.glyphs, cluster.markComponents,
                             cluster.markLigatures, cluster.ligatureStructures, i, output, rtl);
            }
    };
    // Both lists are in source order. Expose the original characters while
    // retaining the normalized roots for primaryChange and font execution.
    auto original = sources.originals.begin();
    for (size_t i = 0; i < runs.size(); ++i) {
        for (const auto &cluster : runRoots[i]) {
            if (original == sources.originals.end() || !cluster.source.contains(original->source)) {
                addRoot(cluster, runs[i].level & 1);
                continue;
            }
            auto first = original;
            do {
                addRoot(*original++, runs[i].level & 1);
            } while (original != sources.originals.end() && cluster.source.contains(original->source));
            // Reordered marks can produce overlapping spans. Keep the complete
            // normalized sequence as a candidate for that entire range.
            if (original - first > 1 && cluster.glyphs.size() > 1)
                merge(seen, matches, cluster.source, cluster.glyphs, nil, NO);
        }
    }
    for (const auto &[span, glyph] : sources.compositions) {
        checkCancellation(cancellation);
        merge(seen, matches, span, {glyph}, nil, NO);
    }
    std::vector<std::map<size_t, Trace>> appleResults(runs.size());
    for (size_t domainIndex = 0; domainIndex < r.domains.size(); ++domainIndex) {
        const auto &domain = r.domains[domainIndex];
        size_t paragraphIndex = 0;
        for (size_t runIndex = 0; runIndex < runs.size(); ++runIndex) {
            QueryParagraph *paragraph = nullptr;
            if (!paragraphs.empty()) {
                if (runIndex == paragraphs[paragraphIndex].endRun)
                    ++paragraphIndex;
                paragraph = &paragraphs[paragraphIndex];
                if (paragraph->reused) {
                    if (runIndex == paragraph->firstRun) {
                        checkCancellation(cancellation);
                        auto cachedDomain = paragraph->reused->domains.find(domainIndex);
                        if (cachedDomain != paragraph->reused->domains.end())
                            for (const auto &match : cachedDomain->second) {
                                checkCancellation(cancellation);
                                const uint32_t base = paragraph->source.start;
                                merge(seen, matches, {match.source.start + base, match.source.end + base},
                                      match.glyphs, match.label, NO,
                                      match.components, match.ligatures, match.structures);
                            }
                    }
                    continue;
                }
            }
            const auto &run = runs[runIndex];
            const auto &roots = runRoots[runIndex];
            std::vector<Tag> scripts{run.script};
            if (!domain.apple && selectedRuns[runIndex])
                for (const auto &script : r.gsub.scripts())
                    if (std::find(scripts.begin(), scripts.end(), script.name) == scripts.end())
                        scripts.push_back(script.name);
            std::optional<KnownPlans> known;
            if (!domain.apple) known.emplace(r.gsub, r.gdef, run.glyphs, true);
            std::vector<std::vector<LookupStep>> alternatives;
            auto collect = [&](const Trace &trace) {
                if (trace.incomplete) {
                    incomplete = YES;
                    if (paragraph) paragraph->output.reset();
                }
                const auto appleLabel = domain.apple
                    ? r.aat.featureLabel(domain.selector) : std::string{};
                for (const auto &change : trace.changes) {
                    checkCancellation(cancellation);
                    // Keep direct changes of the original input and
                    // newly formed combinations. Later changes of a
                    // variant are resolved lazily when clicked.
                    if (!primaryChange(change, roots, run.level & 1))
                        continue;
                    auto glyphs = change.glyphs;
                    auto components = change.markComponents;
                    auto ligatures = change.markLigatures;
                    auto structures = change.ligatureStructures;
                    if (run.level & 1) reverseEach(glyphs, components, ligatures, structures);
                    const auto &label = domain.apple ? appleLabel : change.feature;
                    NSString *source = @(label.c_str());
                    if (merge(seen, matches, change.source, glyphs, source, NO,
                              components, ligatures, structures) && paragraph)
                        paragraph->remember(domainIndex, change.source, glyphs, source,
                                            components, ligatures, structures, remaining);
                }
            };
            for (Tag script : scripts) {
                auto languages = domain.apple ? std::vector<Tag>{0} : r.gsub.languages(script);
                for (Tag language : languages)
                    forEachPlan(r, domain, [&](auto plan) {
                        checkCancellation(cancellation);
                        Trace found;
                        const Trace *trace = &found;
                        auto &shared = appleResults[runIndex];
                        auto previous = shared.find(domain.sharedSchedule);
                        if (previous != shared.end()) {
                            trace = &previous->second;
                        } else {
                            found.inventory = true;
                            try {
                                if (domain.apple) {
                                    Buffer items = run.glyphs;
                                    r.aat.substitute(items, domain.selector, run.level & 1, false, &found,
                                                     false, {}, cancellation);
                                } else {
                                    auto steps = r.gsub.plan(planSettings(plan, script, language, run.level & 1),
                                                             domain.branch);
                                    known->substitute(steps, found, cancellation);
                                    if (r.gsub.alternatePlan(steps, plan.first))
                                        alternatives.push_back(std::move(steps));
                                }
                            } catch (const InvalidTable &) {
                                found = {};
                                if (paragraph) paragraph->output.reset();
                            }
                        }
                        collect(*trace);
                        if (domain.lastUseOfSchedule) {
                            if (previous != shared.end())
                                shared.erase(previous);
                        } else if (domain.sharedSchedule && previous == shared.end())
                            shared.emplace(domain.sharedSchedule, std::move(found));
                    });
            }
            // Keep normal results and their order even if a supplementary lookup fails.
            for (const auto &steps : alternatives) {
                checkCancellation(cancellation);
                Trace extra;
                try {
                    known->substitute(steps, extra, cancellation);
                    collect(extra);
                } catch (const InvalidTable &) {
                    if (paragraph) paragraph->output.reset();
                }
            }
        }
    }
    // A first-formed composition is a browsing root in its own right.
    // List its direct catalogue outputs, without closing over their outputs.
    NSUInteger firstLevelCount = matches.count;
    std::set<Span> compositionRoots;
    for (NSUInteger index = 0; index < firstLevelCount; ++index) {
        GASubstitutionMatch *match = matches[index];
        checkCancellation(cancellation);
        Span span{uint32_t(match.sourceRange.location), uint32_t(NSMaxRange(match.sourceRange))};
        if (inputSpans.count(span) || !compositionRoots.insert(span).second)
            continue;
        auto run = std::lower_bound(runs.begin(), runs.end(), span.start,
            [](const TextRun &r, uint32_t start) { return r.source.end <= start; });
        bool rtl = run != runs.end() && (run->level & 1);
        auto original = glyphVector(match.glyphIDs);
        auto components = numberVector<int>(match.markComponents);
        auto ligatures = numberVector<uint64_t>(match.markLigatures);
        auto structures = structureVector(match.ligatureStructures);
        for (size_t i = 0; i < original.size(); i++)
            for (GARelatedOutput *output in [self relatedOutputs:original[i] cancellation:cancellation])
                mergeRelated(seen, matches, span, original, components, ligatures, structures, i, output, rtl);
    }
    // Report these code points as missing without adding them to the shaping input.
    for (Span span : sources.unpairedSelectors) {
        checkCancellation(cancellation);
        auto next = inputSpans.lower_bound({span.start, 0});
        if ((next != inputSpans.end() && next->start < span.end) ||
            (next != inputSpans.begin() && std::prev(next)->end > span.start))
            continue;
        merge(seen, matches, span, {0}, nil, YES);
    }
    checkCancellation(cancellation);
    nextParagraphs.emplace();
    for (auto &paragraph : paragraphs) {
        auto result = paragraph.reused ? paragraph.reused : std::move(paragraph.output);
        if (result)
            nextParagraphs->try_emplace(std::move(paragraph.key), std::move(result));
    }
    auto compare = ^NSComparisonResult(GASubstitutionMatch *a, GASubstitutionMatch *b) {
        if (a.base != b.base)
            return a.base ? NSOrderedAscending : NSOrderedDescending;
        if (!a.base && a.sourceRange.length != b.sourceRange.length)
            return a.sourceRange.length < b.sourceRange.length ? NSOrderedAscending : NSOrderedDescending;
        return GACompareSourceStarts(a.sourceRange, b.sourceRange);
    };
    [matches sortWithOptions:NSSortStable usingComparator:compare];
    if (incomplete) return [matches copy];

    // Discovery has finished merging sources. Walk both stable orders once,
    // sharing only identical rows without extending the cache's lifetime.
    NSArray<GASubstitutionMatch *> *previous = _recentMatches;
    Budget polling(matches.count, cancellation);
    for (NSUInteger i = 0, j = 0; i < matches.count && j < previous.count;) {
        polling.poll();
        GASubstitutionMatch *current = matches[i], *old = previous[j];
        NSComparisonResult order = compare(current, old);
        if (order == NSOrderedSame && NSEqualRanges(current.sourceRange, old.sourceRange) &&
            [current.sources isEqualToArray:old.sources] && GAGlyphIdentityFieldsEqual(current, old))
            matches[i] = old;
        if (order != NSOrderedDescending) ++i;
        if (order != NSOrderedAscending) ++j;
    }
    checkCancellation(cancellation);
    NSArray *ordered = [matches copy];
    [self.program.cache setObject:ordered forKey:queryKey cost:text.length * 2 + matches.count * 128];
    return ordered;
}
- (NSArray<GASubstitutionMatch *> *)discoverText:(NSString *)text
                                      selections:(NSArray<GAGlyphSelectionRun *> *)selections
                                        queryKey:(GAGlyphQueryIdentity *)queryKey
                                      incomplete:(BOOL *)incomplete
                                       cancelled:(BOOL (^)(void))cancelled {
    *incomplete = NO;
    if (cancelled && cancelled())
        return nil;
    if (!text.length)
        return @[];
    Cancellation cancellation = cancellationForBlock(cancelled);
    const Cancellation *check = cancelled ? &cancellation : nullptr;
    try {
        std::optional<ParagraphCache> nextParagraphs;
        BOOL didExhaust = NO;
        NSArray *matches = [self discoverContent:text selections:selections queryKey:queryKey
                                     cancellation:check nextParagraphs:nextParagraphs incomplete:didExhaust];
        checkCancellation(check);
        if (nextParagraphs) {
            @synchronized (self) {
                checkCancellation(check);
                _paragraphCache = nextParagraphs->empty() ? nullptr
                    : std::make_shared<const ParagraphCache>(std::move(*nextParagraphs));
            }
        }
        if (!didExhaust) _recentMatches = matches;
        *incomplete = didExhaust;
        return matches;
    } catch (const QueryCancelled &) {
        return nil;
    } catch (const std::exception &) {
        // Failed discovery yields no candidates.
    }
    return @[];
}

#pragma mark - Glyphs by feature

- (NSArray<NSString *> *)glyphFeatureTags {
    // Feature variations can change which tags have lookups for this instance.
    std::call_once(_glyphFeatureTagsOnce, [self] {
        _glyphFeatureTags = [self buildGlyphFeatureTags];
    });
    return _glyphFeatureTags;
}

- (NSArray<NSString *> *)buildGlyphFeatureTags {
    const auto &r = *self.program->resource;
    NSMutableOrderedSet<NSString *> *tags = [NSMutableOrderedSet orderedSet];
    try {
        const auto branch = [self gsubBranch];
        for (const auto &feature : r.gsub.features(branch)) {
            if (feature.lookups.empty()) continue;
            NSString *label = @(tagName(feature.name).c_str());
            if (label.length == 4)
                [tags addObject:label];
        }
    } catch (const InvalidTable &) {
        // AAT labels are still available if GSUB variation data is invalid.
    }
    for (const auto &entry : r.outputSelectors)
        [tags addObject:@(entry.first.c_str())];
    return tags.array;
}

- (NSIndexSet *)glyphOutputsForFeatureTag:(NSString *)label cancelled:(BOOL (^)(void))cancelled {
    const auto &r = *self.program->resource;
    Cancellation cancellation = cancellationForBlock(cancelled);
    try {
        cancellation.check();
        const bool openType = label.length == 4;
        const auto branch = openType || !label.length ? [self gsubBranch] : 0;
        // The default GSUB branch and AAT need only the tag. Shared VF
        // programs must distinguish alternate lookup sets for the same tag.
        id<NSCopying> key = [label copy];
        if (branch) key = @[key, @(branch)];
        if (NSIndexSet *cached = [self.program.glyphOutputCache objectForKey:key])
            return cached;
        const size_t glyphCount = CTFontGetGlyphCount(_font);
        NSMutableIndexSet *glyphs = [NSMutableIndexSet indexSet];
        if (!label.length) {
            [glyphs addIndexesInRange:NSMakeRange(0, glyphCount)];
            for (NSString *feature in self.glyphFeatureTags) {
                NSIndexSet *outputs = [self glyphOutputsForFeatureTag:feature cancelled:cancelled];
                if (!outputs) return nil;
                [glyphs removeIndexes:outputs];
            }
        } else {
            const char *name = label.UTF8String;
            if (!name)
                return glyphs;
            std::vector<bool> outputs(std::min<size_t>(glyphCount, 65536));
            if (openType) {
                r.gsub.collectFeatureOutputs(tag(name), branch, r.gdef, outputs, &cancellation);
            } else {
                auto entry = r.outputSelectors.find(name);
                if (entry != r.outputSelectors.end())
                    r.aat.collectFeatureOutputs(entry->second, outputs, &cancellation);
            }
            for (size_t i = 0; i < outputs.size();) {
                if (!outputs[i]) { ++i; continue; }
                const auto start = i++;
                while (i < outputs.size() && outputs[i]) ++i;
                [glyphs addIndexesInRange:NSMakeRange(start, i - start)];
            }
        }
        cancellation.check();
        NSIndexSet *result = [glyphs copy];
        [self.program.glyphOutputCache setObject:result forKey:key];
        return result;
    } catch (const QueryCancelled &) {
        return nil;
    } catch (const InvalidTable &) {
        return nil;
    }
}

#pragma mark - Tracing substitution origins

- (GASubstitutionOrigin *)originForGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
                             matchingOrigin:(BOOL (^)(GASubstitutionOrigin *))matchesOrigin
                                sourceRange:(NSRange)sourceRange
                                       text:(NSString *)text
                                 selections:(NSArray<GAGlyphSelectionRun *> *)selections
                                 candidates:(NSArray<id<GAGlyphIdentityFields>> *)candidates
                                   vertical:(BOOL)vertical
                            featureSettings:(NSArray<NSDictionary *> *)featureSettings
                       baseWritingDirection:(NSInteger)direction
                                languageTag:(NSString *)languageTag
                                  cancelled:(BOOL (^)(void))cancelled {
    if (!sourceRange.length || NSMaxRange(sourceRange) > text.length || !candidates.count)
        return nil;
    const auto &r = *self.program->resource;
    OriginQuery query{r};
    query.text = text;
    query.selections = selections;
    query.sourceRange = sourceRange;
    query.span = {uint32_t(sourceRange.location), uint32_t(NSMaxRange(sourceRange))};
    query.vertical = vertical;
    query.featureSettings = featureSettings;
    query.direction = direction;
    query.languageTag = languageTag;
    query.target = glyphVector(glyphIDs);
    query.matchesOrigin = matchesOrigin;
    query.sources.reserve(candidates.count);
    for (id<GAGlyphIdentityFields> candidate in candidates)
        query.sources.emplace_back(glyphVector(candidate.glyphIDs), numberVector<int>(candidate.markComponents),
                                   numberVector<uint64_t>(candidate.markLigatures),
                                   structureVector(candidate.ligatureStructures));
    Cancellation cancellation = cancellationForBlock(cancelled);
    try {
        if (auto result = [self originByReplayingQuery:query cancellation:cancellation])
            return result;
    } catch (const QueryCancelled &) {
        return nil;
    } catch (const InvalidTable &) {
        // An unavailable replay proceeds to independent source discovery.
    }
    return [self originBySearchingQuery:query cancellation:cancellation];
}

- (GASubstitutionOrigin *)originByReplayingQuery:(OriginQuery &)query
                                    cancellation:(const Cancellation &)cancellation {
    const auto &r = query.resource;
    cancellation.check();
    size_t branch = [self gsubBranch];
    // This is our executor's replay, not a trace of TextKit internals.
    // Accept it only when its final sequence and complete source agree.
    for (const auto &run : prepareText(query.text, r.cmap, query.selections, int(query.direction))) {
        cancellation.check();
        if (!run.source.contains(query.span)) continue;
        Settings settings;
        settings.script = run.script;
        settings.language = tag(query.languageTag.UTF8String ?: "");
        settings.rtl = query.rtl = run.level & 1;
        settings.vertical = query.vertical;
        if (query.vertical) settings.features[r.verticalFeature(branch)] = 1;
        for (NSDictionary *feature in query.featureSettings) {
            NSString *name = feature[(__bridge NSString *)kCTFontOpenTypeFeatureTag];
            if (name.length == 4)
                settings.features[tag(name.UTF8String)] =
                    [feature[(__bridge NSString *)kCTFontOpenTypeFeatureValue] unsignedIntValue];
        }
        Buffer items = run.glyphs;
        Trace trace;
        trace.provenance = true;
        if (!r.aat.empty()) {
            std::vector<AATSelector> overrides;
            for (NSDictionary *feature in query.featureSettings) {
                NSNumber *type = feature[(__bridge NSString *)kCTFontFeatureTypeIdentifierKey];
                NSNumber *selector = feature[(__bridge NSString *)kCTFontFeatureSelectorIdentifierKey];
                if (type && selector) overrides.push_back({type.unsignedIntValue, selector.unsignedIntValue});
            }
            r.aat.substitute(items, {}, settings.rtl, query.vertical, &trace, false, overrides, &cancellation);
        } else
            r.gsub.substituteLookups(items, r.gdef, r.gsub.plan(settings, branch), &trace, &cancellation);
        auto final = sequenceAt(items, query.span, settings.rtl);
        if (!final || *final != query.target) continue;
        auto current = query.target;
        std::vector<std::string> labels;
        for (auto step = trace.steps.rbegin(); step != trace.steps.rend(); ++step) {
            cancellation.check();
            auto after = sequenceAt(step->after, query.span, settings.rtl);
            auto before = sequenceAt(step->before, query.span, settings.rtl);
            if (!after || *after != current || !before) break;
            if (*before == current) continue;
            labels.insert(labels.begin(), step->feature);
            std::optional<SequenceMetadata> beforeMetadata;
            for (size_t i = 0; i < query.sources.size(); i++) {
                const auto &[glyphs, components, owners, structures] = query.sources[i];
                if (*before != glyphs) continue;
                if (!beforeMetadata) beforeMetadata = metadataAt(step->before, query.span, settings.rtl);
                if (beforeMetadata->components != components || beforeMetadata->ligatures != owners ||
                    beforeMetadata->structures != structures) continue;
                auto finalMetadata = metadataAt(items, query.span, settings.rtl);
                GASubstitutionOrigin *result = origin(i, labels, finalMetadata.components,
                    finalMetadata.ligatures, finalMetadata.structures);
                if (!query.matchesOrigin || query.matchesOrigin(result)) return result;
            }
            current = std::move(*before);
        }
    }
    return nil;
}

- (GASubstitutionOrigin *)originBySearchingQuery:(const OriginQuery &)query
                                    cancellation:(const Cancellation &)cancellation {
    const auto &r = query.resource;
    // Multi-source breadth-first traversal. Two visits per sequence retain
    // paths with/without a vertical feature separately. Mode preference wins
    // over distance; BFS then resolves shortest path and sidebar order.
    struct State {
        std::vector<Glyph> glyphs;
        size_t source;
        bool vertical;
        std::vector<std::string> labels;
        std::vector<int> components{};
        std::vector<uint64_t> ligatures{};
        Structures structures{};
    };
    std::deque<State> pending;
    std::set<std::pair<SequenceKey, bool>> visited;
    std::map<SequenceKey, std::vector<OriginEdge>> edges;
    GASubstitutionOrigin *otherMode;
    Budget budget(query.text.length, &cancellation);
    size_t queuedGlyphs = 0;
    // Expanding a sequence shapes the whole run once per feature, so the search is bounded by sequences,
    // not by budget steps: every source row, then this many more. Queued sequences are still compared.
    static constexpr size_t furtherSequences = 32;
    size_t expandable = furtherSequences;
    try {
        for (size_t i = 0; i < query.sources.size(); i++) {
            if (!visited.emplace(query.sources[i], false).second) continue;
            const auto &[glyphs, components, owners, structures] = query.sources[i];
            pending.push_back({glyphs, i, false, {}, components, owners, structures});
            queuedGlyphs += glyphs.size();
            expandable++;
        }
        while (!pending.empty()) {
            cancellation.check();
            budget.step();
            State state = std::move(pending.front());
            pending.pop_front();
            queuedGlyphs -= state.glyphs.size();
            if (state.glyphs == query.target) {
                GASubstitutionOrigin *result = origin(state.source, state.labels, state.components,
                                                      state.ligatures, state.structures);
                if (!query.matchesOrigin || query.matchesOrigin(result)) {
                    if (state.vertical == bool(query.vertical)) return result;
                    if (!otherMode) otherMode = result;
                    continue;
                }
            }
            if (otherMode && !query.vertical && state.vertical) continue;
            auto [entry, inserted] = edges.emplace(
                SequenceKey{state.glyphs, state.components, state.ligatures, state.structures},
                std::vector<OriginEdge>{});
            auto &outputs = entry->second;
            if (inserted && expandable) {
                expandable--;
                // Static single-GID catalogue plus actual full-context matches
                // cover contextual and multi-GID/composition sources alike.
                for (size_t i = 0; i < state.glyphs.size(); i++)
                    for (GARelatedOutput *output in [self relatedOutputs:state.glyphs[i] cancellation:&cancellation]) {
                        budget.poll();
                        // The source is nil when the feature tag is not text.
                        std::string label = output->source.UTF8String ?: "";
                        size_t count = output->glyphs.size();
                        outputs.push_back({replacingGlyph(state.glyphs, i, output->glyphs, query.rtl), label,
                                           verticalSource(label) || output->vertical,
                                           replacingComponents(state.components, i, count),
                                           replacingLigatures(state.components, state.ligatures, i, count),
                                           replacingStructures(state.structures, state.components, i, count)});
                    }
                NSMutableArray *seedRuns = [NSMutableArray array];
                for (GAGlyphSelectionRun *selection in query.selections)
                    if (!NSIntersectionRange(selection.range, query.sourceRange).length)
                        [seedRuns addObject:selection];
                GAGlyphSelectionRun *seed = [[GAGlyphSelectionRun alloc] init];
                seed.range = query.sourceRange;
                seed.selection = [[GAGlyphSelection alloc]
                    initWithSourceText:[query.text substringWithRange:query.sourceRange]
                    glyphIDs:numberArray(state.glyphs) markComponents:numberArray(state.components)
                    markLigatures:numberArray(state.ligatures) ligatureStructures:structureArray(state.structures)
                    ligature:NO];
                [seedRuns addObject:seed];
                [seedRuns sortUsingComparator:^NSComparisonResult(GAGlyphSelectionRun *a,
                                                                   GAGlyphSelectionRun *b) {
                    return GACompareSourceStarts(a.range, b.range);
                }];
                for (const auto &run : prepareText(query.text, r.cmap, seedRuns, int(query.direction))) {
                    if (!run.source.contains(query.span)) continue;
                    // A plan that is not run gives back what its steps found for this sequence.
                    const auto relevant = [&](const Change &change) {
                        return change.source == query.span && !change.inherited;
                    };
                    for (const auto &domain : r.domains) {
                        std::optional<KnownPlans> known;
                        if (!domain.apple) known.emplace(r.gsub, r.gdef, run.glyphs);
                        for (Tag language : domain.apple ? std::vector<Tag>{0}
                                                       : r.gsub.languages(run.script))
                            forEachPlan(r, domain, [&](auto plan) {
                                for (bool orientation : domain.apple && r.verticalAAT
                                                            ? std::vector<bool>{false, true}
                                                            : std::vector<bool>{false}) {
                                    cancellation.check();
                                    budget.step();
                                    const bool rtl = run.level & 1;
                                    Trace found;
                                    found.inventory = true;
                                    try {
                                        if (known)
                                            known->substitute(
                                                r.gsub.plan(planSettings(plan, run.script, language, rtl), domain.branch),
                                                found, &cancellation, relevant);
                                        else {
                                            Buffer items = run.glyphs;
                                            r.aat.substitute(items, domain.selector, rtl, orientation, &found,
                                                             false, {}, &cancellation);
                                        }
                                    } catch (const InvalidTable &) {
                                        continue;
                                    }
                                    for (const auto &change : found.changes) {
                                        budget.poll();
                                        if (!relevant(change)) continue;
                                        std::vector<Glyph> input;
                                        for (const auto &cluster : change.inputs)
                                            input.insert(input.end(), cluster.glyphs.begin(), cluster.glyphs.end());
                                        auto output = change.glyphs;
                                        auto components = change.markComponents;
                                        auto owners = change.markLigatures;
                                        auto structures = change.ligatureStructures;
                                        if (rtl)
                                            reverseEach(input, output, components, owners, structures);
                                        if (input == state.glyphs)
                                            outputs.push_back({
                                                std::move(output), change.feature,
                                                verticalSource(change.feature) || change.vertical,
                                                std::move(components), std::move(owners), std::move(structures)
                                            });
                                    }
                                }
                            });
                    }
                }
            }
            for (const auto &output : outputs) {
                budget.step();
                bool containsVertical = state.vertical || output.vertical;
                auto owners = normalizeLigatures(output.components, output.ligatures);
                auto structures = canonicalLigatureStructures(output.components, output.ligatures,
                                                              output.structures);
                if (output.glyphs.empty() ||
                    (output.glyphs == state.glyphs && output.components == state.components &&
                     owners == state.ligatures && structures == state.structures) ||
                    !visited.emplace(SequenceKey{output.glyphs, output.components, owners, structures},
                                     containsVertical).second)
                    continue;
                budget.growth(queuedGlyphs + output.glyphs.size());
                queuedGlyphs += output.glyphs.size();
                State next{output.glyphs, state.source, containsVertical, state.labels,
                           output.components, std::move(owners), std::move(structures)};
                next.labels.push_back(output.feature);
                pending.push_back(std::move(next));
            }
        }
    } catch (const QueryCancelled &) {
        return nil;
    } catch (const InvalidTable &) {
        // Cycles, malformed data and excessive discovery cannot stall a click.
    }
    return otherMode;
}

#pragma mark - Variation metrics and glyph positioning

- (size_t)gsubBranch {
    return _normalizedCoordinates
        ? self.program->resource->gsub.variationBranch(*_normalizedCoordinates) : 0;
}
- (BOOL)typoMetricsAscender:(CGFloat *)ascender descender:(CGFloat *)descender {
    return self.program->resource->typo.read(_normalizedCoordinates, ascender, descender);
}
- (double)cachedDeviceDelta:(const View &)device {
    if (device.u16(4) != 0x8000) return 0;
    uint32_t key = (uint32_t(device.u16(0)) << 16) | device.u16(2);
    {
        std::lock_guard<std::mutex> lock(_deviceDeltasMutex);
        auto found = _deviceDeltas.find(key);
        if (found != _deviceDeltas.end()) return found->second;
    }
    // Decode on demand and keep failures uncached: unused malformed records
    // must not affect other lookups or change the existing GPOS fallback.
    double value = variationDelta(self.program->resource->gdef.variations,
                                  key >> 16, key & 0xffff, *_normalizedCoordinates);
    {
        std::lock_guard<std::mutex> lock(_deviceDeltasMutex);
        if (_deviceDeltas.size() < 2048) _deviceDeltas.emplace(key, value);
    }
    return value;
}

- (Metrics)metrics {
    const auto &r = *self.program->resource;
    CTFontRef font = _font;
    double scale = r.unitsPerEm / CTFontGetSize(font);
    Metrics metrics;
    metrics.horizontalAdvance = [font, scale](Glyph glyph) {
        CGSize advance = {};
        CTFontGetAdvancesForGlyphs(font, kCTFontOrientationHorizontal, &glyph, &advance, 1);
        return advance.width * scale;
    };
    metrics.verticalAdvance = [font, scale](Glyph glyph) {
        CGSize advance = {};
        CTFontGetAdvancesForGlyphs(font, kCTFontOrientationVertical, &glyph, &advance, 1);
        double value = std::max(std::abs(advance.width), std::abs(advance.height));
        return value ? value * scale : (CTFontGetAscent(font) + CTFontGetDescent(font)) * scale;
    };
    metrics.variationCoordinatesValid = _normalizedCoordinates.has_value();
    if (_normalizedCoordinates) {
        metrics.normalized = *_normalizedCoordinates;
        if (r.gdef.variations)
            metrics.deviceDelta = [self](const View &device) { return [self cachedDeviceDelta:device]; };
    }
    return metrics;
}
- (BOOL)position:(Buffer &)buffer settings:(const Settings &)settings
    cancellation:(const Cancellation *)cancellation {
    const auto &r = *self.program->resource;
    Metrics metrics = [self metrics];
    Buffer original = buffer;
    auto nominal = [&] {
        setNominalPositions(buffer, metrics, settings.vertical, cancellation);
        zeroMarkAdvances(buffer, r.gdef, settings.script, false, cancellation);
    };
    auto legacy = [&] {
        nominal();
        try {
            r.kerning.position(buffer, settings, r.gdef, metrics, cancellation);
            return true;
        } catch (const InvalidTable &) {
            buffer = original;
            return false;
        }
    };
    bool usedGPOS = false;
    if (!r.preferKerx || !legacy()) {
        try {
            size_t branch = metrics.variationCoordinatesValid ? r.gpos.variationBranch(metrics.normalized) : 0;
            r.gpos.position(buffer, r.gdef, settings, metrics, branch, r.preferKerx ? nullptr : &r.kerning, cancellation);
            usedGPOS = !r.gpos.scripts().empty();
        } catch (const InvalidTable &) {
            buffer = original;
            if (r.preferKerx || !legacy()) nominal();
        }
    }
    Budget polling(buffer.size(), cancellation);
    for (auto &item : buffer) {
        polling.poll();
        if (item.ignorable)
            item.xAdvance = item.yAdvance = 0;
    }
    return usedGPOS;
}
- (NSArray<NSValue *> *)positionsForSequence:(id<GAGlyphIdentityFields>)sequence
                                     content:(NSString *)content
                                     metrics:(GASequenceMetrics *)metrics
                                   cancelled:(BOOL (^)(void))cancelled {
    *metrics = {};
    Cancellation cancellation = cancellationForBlock(cancelled);
    const Cancellation *check = cancelled ? &cancellation : nullptr;
    try {
        checkCancellation(check);
        const auto &r = *self.program->resource;
        NSArray<NSNumber *> *glyphIDs = sequence.glyphIDs;
        // Pair and attachment lookups need a second glyph. With no single
        // positioning coverage, the only origin is zero regardless of advance.
        // Oversized source still follows prepareText's existing failure path.
        if (glyphIDs.count == 1 && r.unitsPerEm > 0 && content.length <= INT32_MAX &&
            !r.gpos.mayPositionSingleGlyph(glyphIDs.firstObject.unsignedShortValue)) {
            static NSArray<NSValue *> *zeroOrigin;
            static dispatch_once_t once;
            dispatch_once(&once, ^{ zeroOrigin = @[[NSValue valueWithPoint:NSZeroPoint]]; });
            return zeroOrigin;
        }
        Settings settings;
        std::vector<std::pair<Glyph, uint32_t>> marks; // Each combining mark of the text: glyph, character.
        std::vector<Glyph> letters;                    // The glyphs of its other characters.
        bool reordered = false;
        if (content.length) {
            NSArray<NSNumber *> *context = [self.program.positioningContexts objectForKey:content];
            if (context) {
                settings.script = context[0].unsignedIntValue;
                settings.rtl = context[1].boolValue;
                reordered = context[2].boolValue;
                for (NSUInteger i = 3; i + 1 < context.count; i += 2)
                    if (uint32_t scalar = context[i + 1].unsignedIntValue; u_getCombiningClass(int32_t(scalar)))
                        marks.emplace_back(context[i].unsignedShortValue, scalar);
                    else
                        letters.push_back(context[i].unsignedShortValue);
            } else {
                auto runs = prepareText(content, r.cmap);
                checkCancellation(check);
                if (!runs.empty()) {
                    settings.script = runs.front().script;
                    settings.rtl = runs.front().level & 1;
                }
                NSMutableArray<NSNumber *> *entry = [NSMutableArray arrayWithObjects:@(settings.script), @(settings.rtl), @NO, nil];
                auto note = [&](Glyph glyph, uint32_t scalar) {
                    if (!glyph || scalar > 0x10FFFF)
                        return;
                    const bool mark = u_getCombiningClass(int32_t(scalar));
                    if (mark ? std::any_of(marks.begin(), marks.end(), [&](const auto &known) { return known.first == glyph; })
                             : std::find(letters.begin(), letters.end(), glyph) != letters.end())
                        return;
                    if (mark)
                        marks.emplace_back(glyph, scalar);
                    else
                        letters.push_back(glyph);
                    [entry addObject:@(glyph)];
                    [entry addObject:@(scalar)];
                };
                for (const auto &run : runs) {
                    Span base;
                    for (const auto &item : run.glyphs) {
                        if (!u_getCombiningClass(int32_t(item.scalar)))
                            base = item.source;
                        // Composition skipped over this mark to absorb a later one.
                        // Core Text leaves it at the pen rather than centering it again.
                        else if (base.start == 0 && base.end == content.length &&
                                 item.source.start > 0 && item.source.end < base.end)
                            reordered = true;
                        note(item.glyph, item.scalar);
                    }
                }
                entry[2] = @(reordered);
                // As written too: the glyphs can be CoreText's, which does not normalize a mark away.
                for (NSUInteger i = 0; i < content.length && i < 32768; i++) {
                    unichar unit = [content characterAtIndex:i];
                    if (!CFStringIsSurrogateHighCharacter(unit) && !CFStringIsSurrogateLowCharacter(unit) &&
                        u_getCombiningClass(unit))
                        note(r.cmap.nominal(unit), unit);
                }
                // Cmap and Unicode preparation belong to the shared resource;
                // advances, GPOS and variation coordinates remain instance-local.
                if (content.length <= 32768)
                    [self.program.positioningContexts
                        setObject:entry forKey:[content copy] cost:content.length * 2 + 128 + entry.count * 8];
            }
        }
        Buffer items = literalBuffer(glyphVector(glyphIDs, check), sequence.markComponents, sequence.markLigatures, check);
        if (settings.rtl)
            std::reverse(items.begin(), items.end());
        BOOL usedGPOS = [self position:items settings:settings cancellation:check];
        if (settings.rtl)
            std::reverse(items.begin(), items.end());
        if (items.size() > 1 && !marks.empty() && !reordered && r.unitsPerEm > 0)
            placeUnattachedMarks(items, settings.rtl, marks, letters, r.gsub, r.gdef,
                                 usedGPOS && !r.gdef.glyphClasses.tableOffset(), _font, r.unitsPerEm);
        double scale = CTFontGetSize(_font) / r.unitsPerEm;
        ga::layout::Point pen;
        NSMutableArray *positions = [NSMutableArray array];
        Budget polling(items.size(), check);
        for (const auto &item : items) {
            polling.poll();
            [positions
                addObject:[NSValue valueWithPoint:NSMakePoint((pen.x + item.xOffset) * scale,
                                                              (pen.y + item.yOffset) * scale)]];
            pen.x += item.xAdvance;
            pen.y += item.yAdvance;
        }
        if (items.size() > 1) {
            metrics->advance = pen.x;
            auto base = std::find_if(items.begin(), items.end(), [](const Item &item) { return item.xAdvance != 0; });
            if (base != items.end()) metrics->baseIndex = base - items.begin();
        }
        checkCancellation(check);
        return positions;
    } catch (const QueryCancelled &) {
        return nil;
    } catch (const std::exception &) {
        // Failed positioning yields no explicit origins.
    }
    return @[];
}

#pragma mark - Substitution discovery by glyph ID

- (NSArray<GASubstitutionMatch *> *)discoverGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
                                      markComponents:(NSArray<NSNumber *> *)components
                                       markLigatures:(NSArray<NSNumber *> *)ligatures
                                  ligatureStructures:(NSArray<NSArray<NSNumber *> *> *)structures
                                             content:(NSString *)content
                                           cancelled:(BOOL (^)(void))cancelled {
    if (cancelled && cancelled())
        return nil;
    if (!glyphIDs.count)
        return @[];
    Cancellation cancellation = cancellationForBlock(cancelled);
    const Cancellation *check = cancelled ? &cancellation : nullptr;
    try {
        const auto &r = *self.program->resource;
        bool rtl = false;
        if (content.length) {
            auto runs = prepareText(content, r.cmap);
            rtl = !runs.empty() && (runs.front().level & 1);
        }
        NSArray *key = @[rtl ? @"glyphs-rtl" : @"glyphs", [glyphIDs copy], [components copy],
                         [ligatures copy], [structures copy]];
        NSArray<GASubstitutionMatch *> *cached = [self.program.cache objectForKey:key];
        if (cached)
            return cached;
        auto original = glyphVector(glyphIDs);
        Buffer initial = literalBuffer(original, components, ligatures, check, structures);
        Span whole{0, uint32_t(original.size())};
        NSMutableArray *matches = [NSMutableArray array];
        MatchIndex seen;
        bool complete = true;
        auto inputComponents = numberVector<int>(components);
        std::vector<uint64_t> inputOwners;
        Structures inputStructures;
        for (const auto &item : initial) {
            inputOwners.push_back(item.ligatureIdentity);
            inputStructures.emplace_back(item.components.size(), item.ligatureIdentity);
        }
        merge(seen, matches, whole, original, nil, YES, inputComponents, inputOwners, inputStructures);
        if (rtl) {
            reverseEach(initial, original, inputComponents, inputOwners, inputStructures);
            for (uint32_t i = 0; i < initial.size(); ++i) initial[i].source = {i, i + 1};
        }
        const auto roots = clusters(initial);
        for (const auto &domain : r.domains) {
            std::vector<Tag> scripts;
            if (domain.apple)
                scripts = {tag('D', 'F', 'L', 'T')};
            else
                for (const auto &script : r.gsub.scripts())
                    scripts.push_back(script.name);
            std::optional<KnownPlans> known;
            if (!domain.apple) known.emplace(r.gsub, r.gdef, initial);
            for (Tag script : scripts)
                for (Tag language : domain.apple ? std::vector<Tag>{0} : r.gsub.languages(script))
                    forEachPlan(r, domain, [&](auto plan) {
                        Trace trace;
                        trace.inventory = true;
                        try {
                            if (known)
                                known->substitute(r.gsub.plan(planSettings(plan, script, language, rtl), domain.branch),
                                                  trace, check);
                            else {
                                Buffer items = initial;
                                r.aat.substitute(items, domain.selector, rtl, false, &trace, false, {}, check);
                            }
                        } catch (const InvalidTable &) {
                            // A failed plan must not discard other verified
                            // candidates or turn a partial query into a cache hit.
                            complete = false;
                            return;
                        }
                        complete &= !trace.incomplete;
                        for (const auto &change : trace.changes) {
                            checkCancellation(check);
                            if (!primaryChange(change, roots) ||
                                change.source.end > original.size())
                                continue;
                            auto sequence = original;
                            replaceSpan(sequence, change.source, change.glyphs);
                            auto mapped = inputComponents;
                            mapped.resize(original.size(), -1);
                            auto replacement = change.markComponents;
                            replacement.resize(change.glyphs.size(), -1);
                            replaceSpan(mapped, change.source, replacement);
                            auto owners = inputOwners;
                            owners.resize(original.size());
                            auto newOwners = change.markLigatures;
                            newOwners.resize(change.glyphs.size());
                            replaceSpan(owners, change.source, newOwners);
                            auto mappedStructures = inputStructures;
                            auto newStructures = change.ligatureStructures;
                            newStructures.resize(change.glyphs.size());
                            replaceSpan(mappedStructures, change.source, newStructures);
                            for (const auto &mark : change.surroundingMarks) {
                                size_t index = mark.source.start;
                                if (mark.source.end != index + 1 || index >= original.size() ||
                                    original[index] != mark.glyph) continue;
                                if (index >= change.source.end)
                                    index = index - (change.source.end - change.source.start) + change.glyphs.size();
                                else if (index >= change.source.start) continue;
                                mapped[index] = mark.component;
                                owners[index] = mark.ligatureIdentity;
                                if (mappedStructures[index].first) mappedStructures[index].second = mark.ligatureIdentity;
                            }
                            if (!hasKnownComponent(mapped)) mapped.clear();
                            if (rtl) reverseEach(sequence, mapped, owners, mappedStructures);
                            merge(seen, matches, whole, sequence, @(change.feature.c_str()), NO,
                                  mapped, owners, mappedStructures);
                        }
                    });
        }
        if (rtl) reverseEach(original, inputComponents);
        auto ligatureOwners = numberVector<uint64_t>(ligatures);
        auto sourceStructures = structureVector(structures);
        for (size_t i = 0; i < original.size(); i++)
            for (GARelatedOutput *output in [self relatedOutputs:original[i] cancellation:check]) {
                checkCancellation(check);
                mergeRelated(seen, matches, whole, original, inputComponents, ligatureOwners,
                             sourceStructures, i, output, rtl);
            }
        checkCancellation(check);
        if (complete)
            [self.program.cache setObject:matches
                                   forKey:key
                                     cost:glyphIDs.count * 2 + matches.count * 128];
        return matches;
    } catch (const QueryCancelled &) {
        return nil;
    } catch (const std::exception &) {
        // Failed discovery yields no candidates.
    }
    return @[];
}
- (NSNumber *)verticalGlyph:(uint16_t)glyph {
    try {
        const auto &r = *self.program->resource;
        for (const auto &domain : r.domains) {
            if (!domain.mayHoldVerticalForms()) continue;
            Buffer items = literalBuffer({glyph});
            r.aat.substitute(items, domain.selector, false, true, nullptr, true);
            if (items.size() == 1 && items.front().glyph != glyph)
                return @(items.front().glyph);
        }
        size_t branch = [self gsubBranch];
        Tag name = r.verticalFeature(branch);
        for (const auto &feature : r.gsub.features(branch)) {
            if (feature.name != name)
                continue;
            std::vector<LookupStep> steps;
            for (unsigned lookup : feature.lookups)
                steps.push_back({lookup, 1, name, true});
            Buffer items = literalBuffer({glyph});
            r.gsub.substituteLookups(items, r.gdef, steps);
            if (items.size() == 1 && items.front().glyph != glyph)
                return @(items.front().glyph);
        }
    } catch (const std::exception &) {
        // A failed lookup has no vertical substitute.
    }
    return nil;
}
@end
