#include "GAOpenType.h"
#include "GASubstitutionBuffer.h"

namespace ga::layout {
std::string featureLabel(Tag feature, unsigned value) {
    auto label = tagName(feature);
    if (value > 1)
        label += " " + std::to_string(value);
    return label;
}

Predicate Predicate::exact(Glyph g) {
    Predicate p;
    p.value = g;
    return p;
}
Predicate Predicate::covered(View table) {
    Predicate p;
    p.kind = Kind::Coverage;
    p.coverage = Coverage(table);
    return p;
}
Predicate Predicate::classified(const ClassDef &classes, unsigned value) {
    Predicate p;
    p.kind = Kind::Class;
    p.classes = classes;
    p.value = value;
    return p;
}
bool Predicate::matches(Glyph glyph) const {
    switch (kind) {
    case Kind::Exact:
        return glyph == value;
    case Kind::Coverage:
        return coverage.contains(glyph);
    case Kind::Class:
        return classes.get(glyph) == value;
    }
    return false;
}
// Charge decoded objects before allocating them. Small offset arrays may alias
// large rule sets, so file length alone does not bound the decoded program.
struct DecodeBudget {
    // Rules and retained script/language/feature/branch objects share this limit.
    size_t rules = 1000000, elements = 2000000, references = 2000000;
    static void take(size_t &remaining, size_t count) {
        if (count > remaining)
            throw InvalidTable("layout decoding exceeds resource budget");
        remaining -= count;
    }
};
static std::vector<LookupRecord> records(View table, size_t at, unsigned count, DecodeBudget &budget) {
    table.array(at, count, 4);
    DecodeBudget::take(budget.elements, count);
    std::vector<LookupRecord> result;
    for (unsigned i = 0; i < count; i++)
        result.push_back({table.u16(at + i * 4), table.u16(at + i * 4 + 2)});
    return result;
}
// Validate at the first predicate that uses this class definition. Unused
// backtrack/lookahead tables must retain their original lazy validation.
class ContextClasses {
    View data_;
    std::optional<ClassDef> classes_;

  public:
    explicit ContextClasses(View data = {}) : data_(data) {}
    const ClassDef &get() {
        if (!classes_)
            classes_.emplace(data_);
        return *classes_;
    }
};
static void predicates(std::vector<Predicate> &result, View table, size_t at, unsigned count,
                       unsigned format, DecodeBudget &budget, ContextClasses *classes = nullptr) {
    table.array(at, count, 2);
    DecodeBudget::take(budget.elements, count);
    for (unsigned i = 0; i < count; i++) {
        if (format == 1)
            result.push_back(Predicate::exact(table.u16(at + i * 2)));
        else if (format == 2)
            result.push_back(Predicate::classified(classes->get(), table.u16(at + i * 2)));
        else
            result.push_back(Predicate::covered(table.offset16(at + i * 2)));
    }
}
static std::vector<Pattern> readContexts(View sub, unsigned type, DecodeBudget &budget) {
    const bool chained = type == 6;
    unsigned format = sub.u16(0);
    std::vector<Pattern> result;
    if (format == 3) {
        DecodeBudget::take(budget.rules, 1);
        Pattern p;
        size_t cursor = 2;
        if (chained) {
            unsigned back = sub.u16(cursor);
            cursor += 2;
            predicates(p.backtrack, sub, cursor, back, 3, budget);
            cursor += back * 2;
        }
        unsigned input = sub.u16(cursor);
        cursor += 2;
        if (!input)
            throw InvalidTable("empty context input");
        unsigned actionCount;
        if (!chained) {
            actionCount = sub.u16(cursor);
            cursor += 2;
        }
        predicates(p.input, sub, cursor, input, 3, budget);
        cursor += input * 2;
        if (chained) {
            unsigned look = sub.u16(cursor);
            cursor += 2;
            predicates(p.lookahead, sub, cursor, look, 3, budget);
            cursor += look * 2;
            actionCount = sub.u16(cursor);
            cursor += 2;
        }
        p.actions = records(sub, cursor, actionCount, budget);
        result.push_back(std::move(p));
        return result;
    }
    if (format != 1 && format != 2)
        throw InvalidTable("unknown contextual lookup format");
    Coverage coverage(sub.offset16(2));
    auto firstGlyphs = format == 1 ? coverage.glyphs() : std::vector<Glyph>{};
    ContextClasses backClasses, inputClasses, lookClasses;
    size_t countAt = 4;
    if (format == 2) {
        if (chained) {
            backClasses = ContextClasses(sub.offset16(4));
            inputClasses = ContextClasses(sub.offset16(6));
            lookClasses = ContextClasses(sub.offset16(8));
            countAt = 10;
        } else {
            inputClasses = ContextClasses(sub.offset16(4));
            countAt = 6;
        }
    }
    unsigned sets = sub.u16(countAt);
    sub.array(countAt + 2, sets, 2);
    if (format == 1)
        sets = std::min(sets, unsigned(firstGlyphs.size()));
    DecodeBudget::take(budget.references, sets);
    for (unsigned si = 0; si < sets; si++) {
        View set = sub.offset16(countAt + 2 + si * 2);
        if (!set)
            continue;
        unsigned count = set.u16(0);
        set.array(2, count, 2);
        DecodeBudget::take(budget.references, count);
        for (unsigned ri = 0; ri < count; ri++) {
            DecodeBudget::take(budget.rules, 1);
            View rule = set.offset16(2 + ri * 2);
            if (!rule)
                throw InvalidTable("null contextual rule");
            Pattern p;
            p.firstCoverage = coverage;
            size_t cursor = 0;
            if (chained) {
                unsigned back = rule.u16(cursor);
                cursor += 2;
                predicates(p.backtrack, rule, cursor, back, format, budget, &backClasses);
                cursor += back * 2;
            }
            unsigned input = rule.u16(cursor);
            cursor += 2;
            if (!input)
                throw InvalidTable("empty context input");
            unsigned actionCount;
            if (!chained) {
                actionCount = rule.u16(cursor);
                cursor += 2;
            }
            DecodeBudget::take(budget.elements, 1);
            p.input.push_back(format == 1 ? Predicate::exact(firstGlyphs[si])
                                          : Predicate::classified(inputClasses.get(), si));
            predicates(p.input, rule, cursor, input - 1, format, budget, &inputClasses);
            cursor += (input - 1) * 2;
            if (chained) {
                unsigned look = rule.u16(cursor);
                cursor += 2;
                predicates(p.lookahead, rule, cursor, look, format, budget, &lookClasses);
                cursor += look * 2;
                actionCount = rule.u16(cursor);
                cursor += 2;
            }
            p.actions = records(rule, cursor, actionCount, budget);
            result.push_back(std::move(p));
        }
    }
    return result;
}
template <typename Sequence>
static std::optional<std::vector<size_t>> matchSequence(const Pattern &pattern, const Sequence &buffer, size_t start,
                                         const GDEF &gdef, LookupFlags flags, Span *scope, Budget *budget) {
    if (start >= buffer.size() || pattern.input.empty() || !accepts(gdef, flags, buffer[start]))
        return {};
    if (pattern.firstCoverage && !pattern.firstCoverage.contains(buffer[start].glyph))
        return {};
    if (!pattern.input.front().matches(buffer[start].glyph))
        return {};
    Span range = buffer[start].source;
    size_t cursor = start;
    for (const auto &predicate : pattern.backtrack) {
        bool found = false;
        while (cursor > 0) {
            if (budget) budget->poll();
            --cursor;
            if (accepts(gdef, flags, buffer[cursor])) {
                found = true;
                break;
            }
        }
        if (!found || !predicate.matches(buffer[cursor].glyph))
            return {};
        range = unite(range, buffer[cursor].source);
    }
    std::vector<size_t> input{start};
    cursor = start;
    auto advance = [&](const Predicate &predicate) {
        do {
            if (budget) budget->poll();
            ++cursor;
        } while (cursor < buffer.size() && !accepts(gdef, flags, buffer[cursor]));
        if (cursor >= buffer.size() || !predicate.matches(buffer[cursor].glyph))
            return false;
        range = unite(range, buffer[cursor].source);
        return true;
    };
    for (size_t i = 1; i < pattern.input.size(); i++) {
        if (!advance(pattern.input[i]))
            return {};
        input.push_back(cursor);
    }
    for (const auto &predicate : pattern.lookahead)
        if (!advance(predicate))
            return {};
    if (scope)
        *scope = range;
    return input;
}
std::optional<std::vector<size_t>> match(const Pattern &pattern, const Buffer &buffer, size_t start,
                                         const GDEF &gdef, LookupFlags flags, Span *scope, Budget *budget) {
    return matchSequence(pattern, buffer, start, gdef, flags, scope, budget);
}
std::optional<std::vector<size_t>> match(const Pattern &pattern, const SubstitutionBuffer &buffer,
                                         size_t start, const GDEF &gdef, LookupFlags flags, Span *scope, Budget *budget) {
    return matchSequence(pattern, buffer, start, gdef, flags, scope, budget);
}

static std::vector<Feature> readFeatures(View list, DecodeBudget &budget) {
    if (!list)
        return {};
    unsigned count = list.u16(0);
    list.array(2, count, 6);
    DecodeBudget::take(budget.rules, count);
    std::vector<Feature> result;
    for (unsigned i = 0; i < count; i++) {
        Feature f;
        f.name = list.u32(2 + i * 6);
        View table = list.offset16(6 + i * 6);
        unsigned n = table.u16(2);
        table.array(4, n, 2);
        DecodeBudget::take(budget.references, n);
        for (unsigned j = 0; j < n; j++)
            f.lookups.push_back(table.u16(4 + j * 2));
        result.push_back(std::move(f));
    }
    return result;
}
static Language readLanguage(Tag name, View table, DecodeBudget &budget) {
    Language lang;
    lang.name = name;
    lang.required = table.u16(2);
    unsigned count = table.u16(4);
    table.array(6, count, 2);
    DecodeBudget::take(budget.rules, 1);
    DecodeBudget::take(budget.references, count);
    for (unsigned i = 0; i < count; i++)
        lang.features.push_back(table.u16(6 + i * 2));
    return lang;
}
static std::vector<Script> readScripts(View list, DecodeBudget &budget) {
    if (!list)
        return {};
    unsigned count = list.u16(0);
    list.array(2, count, 6);
    DecodeBudget::take(budget.rules, count);
    std::vector<Script> result;
    for (unsigned i = 0; i < count; i++) {
        Script script;
        script.name = list.u32(2 + i * 6);
        View table = list.offset16(6 + i * 6);
        if (View def = table.offset16(0))
            script.languages.push_back(readLanguage(0, def, budget));
        unsigned n = table.u16(2);
        table.array(4, n, 6);
        for (unsigned j = 0; j < n; j++)
            script.languages.push_back(
                readLanguage(table.u32(4 + j * 6), table.offset16(8 + j * 6), budget));
        result.push_back(std::move(script));
    }
    return result;
}
static void indexPatterns(Subtable &s, DecodeBudget &budget) {
    std::optional<std::unordered_map<unsigned, std::vector<Glyph>>> classGlyphs;
    for (unsigned i = 0; i < s.patterns.size(); i++) {
        const auto &p = s.patterns[i];
        const auto &first = p.input.front();
        auto add = [&](Glyph g) {
            if (first.matches(g)) {
                DecodeBudget::take(budget.references, 1);
                s.starts[g].push_back(i);
            }
        };
        if (first.kind == Predicate::Kind::Exact)
            add(Glyph(first.value));
        else if (first.kind == Predicate::Kind::Coverage) {
            for (Glyph g : first.coverage.glyphs())
                add(g);
        } else {
            // Class rules in one contextual subtable share coverage and ClassDef.
            if (!classGlyphs) {
                classGlyphs.emplace();
                for (Glyph g : p.firstCoverage.glyphs()) {
                    DecodeBudget::take(budget.references, 1);
                    (*classGlyphs)[first.classes.get(g)].push_back(g);
                }
            }
            auto group = classGlyphs->find(first.value);
            if (group != classGlyphs->end())
                for (Glyph g : group->second) {
                    DecodeBudget::take(budget.references, 1);
                    s.starts[g].push_back(i);
                }
        }
    }
}
void PositioningTables::read() const {
    std::call_once(ready_, [this] {
        try {
            if (pair_) {
                first_ = ClassDef(data_.offset16(8));
                second_ = ClassDef(data_.offset16(10));
            } else
                targets_ = Coverage(data_.offset16(4));
        } catch (const InvalidTable &) {
            failure_ = std::current_exception();
        }
    });
    if (failure_)
        std::rethrow_exception(failure_);
}
std::pair<const ClassDef &, const ClassDef &> PositioningTables::classes() const {
    read();
    return {first_, second_};
}
const Coverage &PositioningTables::coverage() const {
    read();
    return targets_;
}
static Subtable readSubtable(View data, unsigned type, bool positioning, DecodeBudget &budget,
                            unsigned depth = 0) {
    DecodeBudget::take(budget.rules, 1);
    if (depth > 0 && (type == (positioning ? 9 : 7)))
        throw InvalidTable("nested extension lookup");
    if (type == (positioning ? 9 : 7)) {
        if (data.u16(0) != 1)
            throw InvalidTable("unknown extension format");
        return readSubtable(data.offset32(4), data.u16(2), positioning, budget, depth + 1);
    }
    Subtable s;
    s.type = type;
    s.data = data;
    if (positioning) {
        if (type == 7 || type == 8)
            s.patterns = readContexts(data, type == 7 ? 5 : 6, budget);
        else if (type >= 1 && type <= 6)
            s.coverage = Coverage(data.offset16(2));
        else
            throw InvalidTable("unknown positioning lookup");
        if ((type == 2 && data.u16(0) == 2) || (type >= 4 && type <= 6))
            s.positioningTables = std::make_shared<PositioningTables>(data, type == 2);
        indexPatterns(s, budget);
        return s;
    }
    if (type == 5 || type == 6)
        s.patterns = readContexts(data, type, budget);
    else if ((type >= 1 && type <= 4) || type == 8)
        s.coverage = Coverage(data.offset16(2));
    else
        throw InvalidTable("unknown substitution lookup");
    if (type == 4) {
        if (data.u16(0) != 1)
            throw InvalidTable("unknown ligature format");
        auto glyphs = s.coverage.glyphs();
        unsigned count = data.u16(4);
        data.array(6, count, 2);
        if (count > glyphs.size())
            throw InvalidTable("ligature set exceeds coverage");
        DecodeBudget::take(budget.references, count);
        std::map<size_t, std::vector<View>> sets;
        for (unsigned i = 0; i < count; i++) {
            View set = data.offset16(6 + i * 2);
            if (!set)
                continue;
            auto entry = sets.try_emplace(set.tableOffset());
            if (entry.second) {
                unsigned n = set.u16(0);
                set.array(2, n, 2);
                DecodeBudget::take(budget.references, n);
                std::set<size_t> seen;
                for (unsigned j = 0; j < n; j++) {
                    View lig = set.offset16(2 + j * 2);
                    if (seen.insert(lig.tableOffset()).second) {
                        // Preserve validation in record order before reading
                        // the next offset, including for truncated tables.
                        unsigned length = lig.u16(2);
                        if (!length)
                            throw InvalidTable("empty ligature");
                        lig.array(4, length - 1, 2);
                        entry.first->second.push_back(lig);
                    }
                }
            }
            for (View lig : entry.first->second) {
                DecodeBudget::take(budget.rules, 1);
                DecodeBudget::take(budget.elements, 1);
                Pattern p;
                p.input.push_back(Predicate::exact(glyphs[i]));
                predicates(p.input, lig, 4, lig.u16(2) - 1, 1, budget);
                p.replacement = {lig.u16(0)};
                s.patterns.push_back(std::move(p));
            }
        }
    }
    if (type == 8) {
        if (data.u16(0) != 1)
            throw InvalidTable("unknown reverse chaining format");
        Pattern p;
        DecodeBudget::take(budget.rules, 1);
        DecodeBudget::take(budget.elements, 1);
        p.input.push_back(Predicate::covered(data.offset16(2)));
        size_t at = 4;
        unsigned back = data.u16(at);
        at += 2;
        predicates(p.backtrack, data, at, back, 3, budget);
        at += back * 2;
        unsigned look = data.u16(at);
        at += 2;
        predicates(p.lookahead, data, at, look, 3, budget);
        s.patterns.push_back(std::move(p));
    }
    indexPatterns(s, budget);
    return s;
}
OpenType::OpenType(View table, bool positioning) : positioning_(positioning), data_(table) {
    DecodeBudget budget;
    DecodeBudget::take(budget.rules, 1);
    branches_.push_back({});
    if (!table)
        return;
    table.require(0, 10);
    scripts_ = readScripts(table.offset16(4), budget);
    branches_[0] = readFeatures(table.offset16(6), budget);
    View list = table.offset16(8);
    unsigned count = list.u16(0);
    list.array(2, count, 2);
    for (unsigned i = 0; i < count; i++) {
        DecodeBudget::take(budget.rules, 1);
        View data = list.offset16(2 + i * 2);
        Lookup lookup;
        unsigned type = data.u16(0);
        lookup.flags = data.u16(2);
        unsigned n = data.u16(4);
        data.array(6, n, 2);
        if (lookup.flags & 16)
            lookup.markSet = data.u16(6 + n * 2);
        for (unsigned j = 0; j < n; j++) {
            auto sub = readSubtable(data.offset16(6 + j * 2), type, positioning, budget);
            for (const auto &pattern : sub.patterns)
                for (auto action : pattern.actions)
                    if (!lookup.references.count(action.lookup)) {
                        DecodeBudget::take(budget.references, 1);
                        lookup.references.insert(action.lookup);
                    }
            if (!positioning && sub.type == 3) {
                unsigned sets = sub.data.u16(4);
                sub.data.array(6, sets, 2);
                for (unsigned k = 0; k < sets; k++) {
                    View alternate = sub.data.offset16(6 + k * 2);
                    unsigned size = alternate.u16(0);
                    alternate.array(2, size, 2);
                    lookup.alternateCount = std::max(lookup.alternateCount, size);
                }
                // Build the inverse family index once. A query for an unencoded
                // alternate must not scan every alternate set in a CJK font.
                for (Glyph input : sub.coverage.glyphs())
                    for (Glyph output : substitutionOutputs(sub, input)) {
                        if (sub.coverage.contains(output))
                            continue;
                        auto &inputs = sub.alternateInputs[output];
                        if (inputs.empty() || inputs.back() != input) {
                            DecodeBudget::take(budget.references, 1);
                            inputs.push_back(input);
                        }
                    }
            }
            if (positioning && sub.type == 1 && sub.coverage) {
                DecodeBudget::take(budget.references, 1);
                singlePositioningCoverages_.push_back(sub.coverage);
            }
            lookup.reverse |= !positioning && sub.type == 8;
            lookup.subtables.push_back(std::move(sub));
        }
        lookups_.push_back(std::move(lookup));
    }
    if (table.u32(0) == 0x10001) {
        View variations = table.offset32(10);
        if (variations) {
            unsigned n = variations.u32(4);
            variations.array(8, n, 8);
            DecodeBudget::take(budget.rules, n);
            for (unsigned i = 0; i < n; i++) {
                DecodeBudget::take(budget.rules, branches_.front().size());
                for (const auto &feature : branches_.front())
                    DecodeBudget::take(budget.references, feature.lookups.size());
                auto features = branches_.front();
                // Only zero means no substitution; nonzero truncated data is invalid.
                uint32_t offset = variations.u32(12 + i * 8);
                if (offset) {
                    View replacement = variations.at(offset);
                    unsigned replacements = replacement.u16(4);
                    replacement.array(6, replacements, 6);
                    DecodeBudget::take(budget.references, replacements);
                    for (unsigned j = 0; j < replacements; j++) {
                        unsigned fi = replacement.u16(6 + j * 6);
                        if (fi >= features.size())
                            throw InvalidTable("variation feature index outside list");
                        View alt = replacement.offset32(8 + j * 6);
                        unsigned k = alt.u16(2);
                        alt.array(4, k, 2);
                        DecodeBudget::take(budget.references, k);
                        features[fi].lookups.clear();
                        for (unsigned q = 0; q < k; q++)
                            features[fi].lookups.push_back(alt.u16(4 + q * 2));
                    }
                }
                branches_.push_back(std::move(features));
            }
        }
    }
    for (auto &branch : branches_)
        for (auto &feature : branch) {
            auto &references = feature.lookups;
            // Keep the other lookups usable when a feature reference is invalid.
            references.erase(std::remove_if(references.begin(), references.end(), [&](unsigned index) {
                return index >= lookups_.size();
            }), references.end());
            std::vector<unsigned> queue = references;
            std::set<unsigned> seen;
            for (size_t i = 0; i < queue.size(); i++) {
                unsigned li = queue[i];
                if (li >= lookups_.size() || !seen.insert(li).second)
                    continue;
                const auto &l = lookups_[li];
                feature.maximum = std::max(feature.maximum, l.alternateCount);
                queue.insert(queue.end(), l.references.begin(), l.references.end());
            }
        }
}
const std::vector<Feature> &OpenType::features(size_t branch) const {
    return branches_[branch < branches_.size() ? branch : 0];
}
static const Script *selectScript(const std::vector<Script> &scripts, Tag wanted) {
    // Keep an existing exact match. Try the other registered shaping tag for
    // this Unicode script before falling back to an unrelated default script.
    static constexpr Tag pairs[][2] = {
        {tag('d', 'e', 'v', 'a'), tag('d', 'e', 'v', '2')},
        {tag('b', 'e', 'n', 'g'), tag('b', 'n', 'g', '2')},
        {tag('g', 'u', 'r', 'u'), tag('g', 'u', 'r', '2')},
        {tag('g', 'u', 'j', 'r'), tag('g', 'j', 'r', '2')},
        {tag('o', 'r', 'y', 'a'), tag('o', 'r', 'y', '2')},
        {tag('t', 'a', 'm', 'l'), tag('t', 'm', 'l', '2')},
        {tag('t', 'e', 'l', 'u'), tag('t', 'e', 'l', '2')},
        {tag('k', 'n', 'd', 'a'), tag('k', 'n', 'd', '2')},
        {tag('m', 'l', 'y', 'm'), tag('m', 'l', 'm', '2')},
        {tag('m', 'y', 'm', 'r'), tag('m', 'y', 'm', '2')},
    };
    Tag alternate = wanted;
    for (const auto &pair : pairs)
        if (wanted == pair[0] || wanted == pair[1]) {
            alternate = wanted == pair[0] ? pair[1] : pair[0];
            break;
        }
    for (Tag name : {wanted, alternate, tag('D', 'F', 'L', 'T'), tag('l', 'a', 't', 'n')})
        for (const auto &s : scripts)
            if (s.name == name)
                return &s;
    return nullptr;
}
std::vector<Tag> OpenType::languages(Tag script) const {
    std::vector<Tag> result{0};
    if (auto selected = selectScript(scripts_, script))
        for (const auto &l : selected->languages)
            if (l.name)
                result.push_back(l.name);
    return result;
}
std::vector<Tag> OpenType::languageTags() const {
    std::set<Tag> result;
    for (const auto &script : scripts_)
        for (const auto &language : script.languages)
            if (language.name) result.insert(language.name);
    return {result.begin(), result.end()};
}
static bool defaultFeature(Tag value, bool positioning) {
    if (positioning)
        return value == tag('k', 'e', 'r', 'n') || value == tag('m', 'a', 'r', 'k') ||
               value == tag('m', 'k', 'm', 'k') || value == tag('c', 'u', 'r', 's') ||
               value == tag('d', 'i', 's', 't') || value == tag('a', 'b', 'v', 'm') ||
               value == tag('b', 'l', 'w', 'm');
    static const std::set<Tag> names = {
        tag('c', 'c', 'm', 'p'), tag('l', 'o', 'c', 'l'), tag('r', 'l', 'i', 'g'),
        tag('l', 'i', 'g', 'a'), tag('c', 'l', 'i', 'g'), tag('c', 'a', 'l', 't'),
        tag('r', 'c', 'l', 't'), tag('l', 'j', 'm', 'o'), tag('v', 'j', 'm', 'o'),
        tag('t', 'j', 'm', 'o'), tag('i', 's', 'o', 'l'), tag('i', 'n', 'i', 't'),
        tag('m', 'e', 'd', 'i'), tag('f', 'i', 'n', 'a')};
    return names.count(value);
}
std::vector<LookupStep> OpenType::plan(const Settings &settings, size_t branch) const {
    return buildPlan(settings, branch);
}
std::vector<LookupStep> OpenType::buildPlan(const Settings &settings, size_t branch,
                                         bool *ownsKerning) const {
    if (ownsKerning) *ownsKerning = false;
    std::vector<LookupStep> result;
    auto script = selectScript(scripts_, settings.script);
    if (!script)
        return result;
    const Language *language = nullptr;
    for (const auto &candidate : script->languages) {
        if (candidate.name == settings.language) {
            language = &candidate;
            break;
        }
        if (candidate.name == 0 && !language)
            language = &candidate;
    }
    if (!language)
        return result;
    const auto &all = features(branch);
    std::vector<unsigned> indices = language->features;
    if (language->required != 0xffff)
        indices.push_back(language->required);
    std::map<unsigned, LookupStep> enabled;
    for (unsigned fi : indices) {
        if (fi >= all.size())
            throw InvalidTable("language feature index outside list");
        const auto &f = all[fi];
        auto explicitValue = settings.features.find(f.name);
        unsigned value = explicitValue == settings.features.end()
                             ? (defaultFeature(f.name, positioning_) ? 1 : 0)
                             : explicitValue->second;
        if (fi == language->required)
            value = std::max(value, 1u);
        if (!value)
            continue;
        for (unsigned li : f.lookups) {
            if (li >= lookups_.size())
                throw InvalidTable("feature lookup index outside list");
            if (ownsKerning && f.name == tag('k', 'e', 'r', 'n'))
                *ownsKerning = true;
            auto item = enabled.find(li);
            LookupStep step{li, value, f.name, explicitValue != settings.features.end()};
            if (item == enabled.end() || step.explicitValue)
                enabled[li] = step;
        }
    }
    // Composition and localization, then each joining form, establish the input for the remaining
    // features, whatever position their lookups have in the font's lookup list. CoreText gives
    // Latin and Thai text no such first two stages: there ccmp and locl run in lookup order.
    const bool listOrder = settings.script == tag('l', 'a', 't', 'n') || settings.script == tag('t', 'h', 'a', 'i');
    for (Tag stage : {tag('c', 'c', 'm', 'p'), tag('l', 'o', 'c', 'l'), tag('i', 's', 'o', 'l'),
                      tag('f', 'i', 'n', 'a'), tag('f', 'i', 'n', '2'), tag('f', 'i', 'n', '3'),
                      tag('m', 'e', 'd', 'i'), tag('m', 'e', 'd', '2'), tag('i', 'n', 'i', 't')})
        for (auto it = enabled.begin(); it != enabled.end();) {
            if (listOrder && (stage == tag('c', 'c', 'm', 'p') || stage == tag('l', 'o', 'c', 'l')))
                break;
            if (it->second.feature == stage) {
                result.push_back(it->second);
                it = enabled.erase(it);
            } else
                ++it;
        }
    for (const auto &entry : enabled)
        result.push_back(entry.second);
    return result;
}
// Discovery only. An earlier feature can consume the input of the one being explored.
bool OpenType::alternatePlan(std::vector<LookupStep> &steps, Tag feature) const {
    if (feature == tag('i', 'n', 'i', 't') || feature == tag('m', 'e', 'd', 'i')) {
        auto first = std::find_if(steps.begin(), steps.end(), [](auto step) { return step.joiningForm(); });
        auto last = std::find_if(first, steps.end(), [](auto step) { return !step.joiningForm(); });
        if (std::none_of(first, last, [=](auto step) { return step.feature == feature; })) return false;
        auto order = [](auto a, auto b) { return a.lookup < b.lookup; };
        if (std::is_sorted(first, last, order)) return false;
        std::sort(first, last, order);
        return true;
    }
    if (feature != tag('d', 'l', 'i', 'g') && feature != tag('c', 'a', 'l', 't') &&
        feature != tag('f', 'r', 'a', 'c')) return false;
    Tag earlier = feature == tag('f', 'r', 'a', 'c') ? tag('l', 'o', 'c', 'l') : tag('l', 'i', 'g', 'a');
    // Try the feature's own ligatures on the original letters or digits. Do not
    // replay unrelated contextual rules with localization or ligatures disabled.
    auto first = std::find_if(steps.begin(), steps.end(), [=](auto step) { return step.feature == earlier; });
    if (first == steps.end()) return false;
    steps.erase(steps.begin(), first);
    auto end = std::remove_if(steps.begin(), steps.end(), [&](auto step) {
        if (step.feature != feature) return true;
        const auto &subs = lookups_[step.lookup].subtables;
        return subs.empty() || std::any_of(subs.begin(), subs.end(), [](const auto &s) { return s.type != 4; });
    });
    steps.erase(end, steps.end());
    return !steps.empty();
}
size_t OpenType::variationBranch(const std::vector<double> &normalized) const {
    if (!data_ || data_.u32(0) != 0x10001)
        return 0;
    View variations = data_.offset32(10);
    if (!variations)
        return 0;
    unsigned count = variations.u32(4);
    for (unsigned i = 0; i < count; i++) {
        View set = variations.offset32(8 + i * 8);
        bool matches = true;
        if (set) {
            unsigned n = set.u16(0);
            set.array(2, n, 4);
            for (unsigned j = 0; j < n; j++) {
                View condition = set.offset32(2 + j * 4);
                if (!condition)
                    continue;
                if (condition.u16(0) != 1)
                    throw InvalidTable("unknown feature variation condition");
                unsigned axis = condition.u16(2);
                double value = axis < normalized.size() ? normalized[axis] : 0;
                if (value < condition.f2dot14(4) || value > condition.f2dot14(6)) {
                    matches = false;
                    break;
                }
            }
        }
        if (matches)
            return i + 1;
    }
    return 0;
}
View substitutionSequence(const Subtable &s, unsigned coverageIndex) {
    View d = s.data;
    if (d.u16(0) != 1)
        throw InvalidTable("unknown sequence format");
    if (coverageIndex >= d.u16(4))
        throw InvalidTable("sequence exceeds coverage");
    View seq = d.offset16(6 + coverageIndex * 2);
    unsigned n = seq.u16(0);
    seq.array(2, n, 2);
    return seq.slice(2, n * 2);
}
std::vector<Glyph> substitutionOutputs(const Subtable &s, Glyph glyph) {
    int index = s.coverage.index(glyph);
    if (index < 0)
        return {};
    View d = s.data;
    if (s.type == 1) {
        unsigned format = d.u16(0);
        if (format == 1)
            return {Glyph(glyph + d.s16(4))};
        if (format == 2) {
            if (unsigned(index) >= d.u16(4))
                throw InvalidTable("single substitute exceeds coverage");
            return {d.u16(6 + index * 2)};
        }
    }
    if (s.type == 2 || s.type == 3) {
        View seq = substitutionSequence(s, unsigned(index));
        std::vector<Glyph> result;
        for (size_t at = 0; at < seq.size(); at += 2)
            result.push_back(seq.u16(at));
        return result;
    }
    return {};
}
Glyph reverseSubstitutionOutput(const Subtable &sub, unsigned coverageIndex) {
    View data = sub.data;
    size_t at = 6 + data.u16(4) * 2;
    at += 2 + data.u16(at) * 2;
    if (coverageIndex >= data.u16(at))
        throw InvalidTable("reverse substitute exceeds coverage");
    return data.u16(at + 2 + coverageIndex * 2);
}
} // namespace ga::layout
