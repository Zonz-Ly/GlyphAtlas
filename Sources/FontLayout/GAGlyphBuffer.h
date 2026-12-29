#pragma once
#include "GABinary.h"
#include <functional>
#include <map>
#include <utility>

namespace ga::layout {
struct Span {
    uint32_t start = 0, end = 0;
    bool empty() const {
        return start >= end;
    }
    // Compare bounds only. Callers retain their own policy for empty spans.
    bool intersects(Span other) const {
        return start < other.end && other.start < end;
    }
    bool contains(Span other) const {
        return start <= other.start && other.end <= end;
    }
    friend bool operator==(Span a, Span b) {
        return a.start == b.start && a.end == b.end;
    }
    friend bool operator<(Span a, Span b) {
        return a.start < b.start || (a.start == b.start && a.end < b.end);
    }
};
inline Span unite(Span a, Span b) {
    return {std::min(a.start, b.start), std::max(a.end, b.end)};
}
struct Point {
    double x = 0, y = 0;
};

struct Item {
    Glyph glyph = 0;
    Span source;
    uint32_t scalar = 0;
    Tag form = 0;
    uint64_t identity = 0;
    bool ignorable = false;
    std::vector<Span> components;
    int component = -1;
    uint64_t ligatureIdentity = 0; // Buffer-local owner token, not a GID; zero is unknown.
    double xAdvance = 0, yAdvance = 0, xOffset = 0, yOffset = 0;
};
using Buffer = std::vector<Item>;
inline bool sameGlyphAndSource(const Item &a, const Item &b) {
    return a.glyph == b.glyph && a.source == b.source;
}
// An item without source of its own belongs to any stretch.
inline bool touches(const Item &item, Span scope) {
    return item.source.empty() || item.source.intersects(scope);
}
// Include unchanged neighbors in the same source cluster. Both buffers
// share the unchanged ends. An empty span requires a full comparison.
template <class Items>
Span expandChangeWindow(const Items &before, const Items &after,
                        size_t &first, size_t &oldEnd, size_t &newEnd) {
    Span scope{UINT32_MAX, 0};
    bool complete = true;
    auto include = [&](const Item &item) {
        scope = unite(scope, item.source);
        complete &= !item.source.empty();
    };
    for (size_t i = first; i < oldEnd; ++i) include(before[i]);
    for (size_t i = first; i < newEnd; ++i) include(after[i]);
    for (;;) {
        Span previous = scope;
        while (first && touches(before[first - 1], scope)) include(before[--first]);
        while (oldEnd < before.size() && touches(before[oldEnd], scope)) {
            include(before[oldEnd++]);
            ++newEnd;
        }
        if (previous == scope) return complete ? scope : Span{};
    }
}
// Components aligned with a glyph sequence are dropped when none is known.
inline bool hasKnownComponent(const std::vector<int> &components) {
    return std::any_of(components.begin(), components.end(), [](int component) { return component >= 0; });
}
using LigatureStructures = std::vector<std::pair<unsigned, uint64_t>>;
LigatureStructures::value_type multipleSubstitutionStructure(
    LigatureStructures::value_type structure, int component, size_t outputCount);
struct Cluster {
    Span source;
    std::vector<Glyph> glyphs;
    // Aligned with glyphs when at least one mark has a known ligature component.
    std::vector<int> markComponents{};
    std::vector<uint64_t> markLigatures{};
    // Aligned [component count, owner] records; no absolute source positions.
    LigatureStructures ligatureStructures{};
};
std::vector<Cluster> clusters(const Buffer &buffer);
/// Mark-first owner labels: 1, 2, ... in order of first marked component,
/// with an empty owner list meaning one implicit owner.
std::map<uint64_t, uint64_t> markOwnerLabels(
    const std::vector<int> &components, const std::vector<uint64_t> &owners);
LigatureStructures canonicalLigatureStructures(
    const std::vector<int> &components, const std::vector<uint64_t> &owners,
    LigatureStructures structures);
struct MarkAssociation {
    Span source;
    Glyph glyph;
    int component;
    uint64_t ligatureIdentity;
};
struct Change {
    Span source;
    std::vector<Glyph> glyphs;
    std::string feature;
    std::vector<Cluster> inputs;
    bool vertical = false;
    bool inherited = false;
    std::vector<int> markComponents{};
    std::vector<uint64_t> markLigatures{};
    LigatureStructures ligatureStructures{};
    // Unchanged surrounding GIDs whose association was established by this operation.
    std::vector<MarkAssociation> surroundingMarks{};
    std::vector<uint64_t> inputKey() const;
};
struct TraceStep {
    Buffer before, after;
    std::string feature;
};
struct Trace {
    std::vector<Change> changes;
    bool inventory = false;
    bool provenance = false;
    bool incomplete = false;
    std::vector<TraceStep> steps;
    /// Inventory: one per plan step that ran. A step no rule matched in left every candidate as
    /// it was; the cost is at most what the step takes of the budget wherever it stands in a plan.
    /// `changes` counts the changes found up to the end of the step.
    /// After a step that matched and was not the last: the distinct glyphs of all candidates, and
    /// at most what a following step costs when none of them starts a rule of its lookup.
    struct Outcome {
        bool matched;
        size_t cost, changes;
        std::vector<Glyph> glyphs;
        size_t idle;
    };
    std::vector<Outcome> outcomes;
    void changed(const Buffer &before, const Buffer &after, const std::string &feature);
};
// Limits on discovery are separate from table errors and cancellation.
struct DiscoveryLimit {};
// Distinct from a malformed or exhausted font program.
struct QueryCancelled {};
struct Cancellation {
    std::function<bool()> requested;
    void check() const {
        if (requested && requested())
            throw QueryCancelled{};
    }
};
// Reverses parallel per-glyph sequences together.
template <typename... Sequences> void reverseEach(Sequences &...sequences) {
    (std::reverse(sequences.begin(), sequences.end()), ...);
}
inline void checkCancellation(const Cancellation *cancellation) {
    if (cancellation)
        cancellation->check();
}
struct Budget {
    static constexpr unsigned pollInterval = 32;
    size_t remaining, maxGlyphs;
    const Cancellation *cancellation;
    unsigned pendingPolls = 0;
    bool discovery;
    explicit Budget(size_t input, const Cancellation *check = nullptr, bool isDiscovery = false)
        : remaining(1000000 + std::min<size_t>(input, 1000000) * 10000),
          maxGlyphs(std::max<size_t>(65536, std::min<size_t>(1000000, input * 64))),
          cancellation(check), discovery(isDiscovery) {}
    void step() {
        if (!remaining) {
            if (discovery) throw DiscoveryLimit{};
            throw InvalidTable("font execution budget exhausted");
        }
        --remaining;
        if (cancellation && remaining % pollInterval == 0)
            cancellation->check();
    }
    // As many steps at once, for a pass known to do nothing else.
    void spend(size_t count) {
        remaining = remaining < count ? 0 : remaining - count + 1;
        step();
    }
    // For inventory loops that do not charge the font execution budget.
    void poll() {
        if (++pendingPolls == pollInterval) {
            pendingPolls = 0;
            checkCancellation(cancellation);
        }
    }
    void growth(size_t size) const {
        if (size > maxGlyphs) {
            if (discovery) throw DiscoveryLimit{};
            throw InvalidTable("font output exceeds glyph budget");
        }
    }
};
struct Metrics {
    std::function<double(Glyph)> horizontalAdvance;
    std::function<double(Glyph)> verticalAdvance;
    std::vector<double> normalized;
    bool variationCoordinatesValid = true;
    /// Optional instance-local evaluator for GPOS device/variation records.
    std::function<double(const View &)> deviceDelta;
};
inline void setNominalPositions(Buffer &buffer, const Metrics &metrics, bool vertical,
                                const Cancellation *cancellation) {
    Budget polling(buffer.size(), cancellation);
    for (auto &item : buffer) {
        polling.poll();
        item.xOffset = item.yOffset = 0;
        item.xAdvance = vertical ? 0 : metrics.horizontalAdvance(item.glyph);
        item.yAdvance = vertical ? -metrics.verticalAdvance(item.glyph) : 0;
    }
}
struct GDEF {
    ClassDef glyphClasses, markAttachmentClasses;
    std::vector<Coverage> markSets;
    View variations;
    explicit GDEF(View table = {});
    bool included(Glyph glyph, unsigned flags, unsigned markSet) const;
};
struct LookupFlags {
    unsigned flags = 0, markSet = 0;
};
inline bool accepts(const GDEF &gdef, const LookupFlags &flags, const Item &item) {
    return gdef.included(item.glyph, flags.flags, flags.markSet);
}
} // namespace ga::layout
