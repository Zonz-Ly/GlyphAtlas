#pragma once
#include "GAGlyphBuffer.h"
#include <optional>
#include <set>
#include <tuple>

namespace ga::layout {
// Apple lookup tables are also shared by kerx and legacy class mappings.
std::optional<uint64_t> aatLookup(const View &table, Glyph glyph);
struct AATSelector {
    unsigned type = 0, setting = 0;
    friend bool operator==(AATSelector a, AATSelector b) {
        return a.type == b.type && a.setting == b.setting;
    }
    friend bool operator<(AATSelector a, AATSelector b) {
        return std::tie(a.type, a.setting) < std::tie(b.type, b.setting);
    }
};
class AATMachine;
class AAT {
    struct Subtable {
        unsigned type;
        uint32_t coverage, flags;
        View data;
        std::shared_ptr<const AATMachine> program;
        size_t index;
        // Runs in both directions, or only in the one its vertical bit names.
        bool runs(bool vertical) const {
            return (coverage & 0x20000000) || bool(coverage & 0x80000000) == vertical;
        }
    };
    struct Feature {
        AATSelector selector;
        uint32_t enable, disable;
        uint32_t apply(uint32_t flags) const { return (flags & disable) | enable; }
    };
    struct Chain {
        uint32_t defaults;
        std::vector<Feature> features;
        std::vector<Subtable> subtables;
        uint32_t apply(AATSelector selector, uint32_t flags) const {
            for (const auto &feature : features)
                if (feature.selector == selector)
                    flags = feature.apply(flags);
            return flags;
        }
    };
    bool extended_;
    std::vector<Chain> chains_;
    std::vector<AATSelector> selectors_;
    std::vector<const Subtable *> schedule(std::optional<AATSelector> selector, bool vertical,
                                           bool verticalOnly,
                                           const std::vector<AATSelector> &overrides) const;
    // The compiled state machine, or a checked byte reader for one that could not be compiled.
    std::shared_ptr<const AATMachine> machine(const Subtable &subtable, bool repeated = false) const;

  public:
    explicit AAT(View table = {}, bool extended = true);
    bool empty() const {
        return chains_.empty();
    }
    const std::vector<AATSelector> &selectors() const {
        return selectors_;
    }
    bool hasVerticalSubstitutions() const;
    void compileMachines(size_t glyphs);
    bool canIndexHorizontalSchedules() const;
    std::vector<size_t> horizontalSchedule(std::optional<AATSelector> selector) const;
    std::set<AATSelector> outputSelectors() const;
    void collectFeatureOutputs(AATSelector selector, std::vector<bool> &outputs,
                               const Cancellation *cancellation) const;
    std::string featureLabel(std::optional<AATSelector> selector) const;
    std::string name() const {
        return extended_ ? "morx" : "mort";
    }
    void substitute(Buffer &buffer, std::optional<AATSelector> selector, bool rtl, bool vertical,
                    Trace *trace, bool verticalSubstitutionsOnly,
                    const std::vector<AATSelector> &overrides = {},
                    const Cancellation *cancellation = nullptr) const;
};
} // namespace ga::layout
