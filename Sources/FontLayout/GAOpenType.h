#pragma once
#include "GAGlyphBuffer.h"
#include <memory>
#include <optional>
#include <mutex>
#include <unordered_map>

namespace ga::layout {
struct Predicate {
    enum class Kind { Exact, Coverage, Class };
    Kind kind = Kind::Exact;
    unsigned value = 0;
    Coverage coverage;
    ClassDef classes;
    static Predicate exact(Glyph value);
    static Predicate covered(View table);
    static Predicate classified(const ClassDef &classes, unsigned value);
    bool matches(Glyph glyph) const;
};
struct LookupRecord {
    unsigned sequence, lookup;
};
struct Pattern {
    Coverage firstCoverage;
    std::vector<Predicate> backtrack, input, lookahead;
    std::vector<LookupRecord> actions;
    std::vector<Glyph> replacement;
};
// Secondary positioning tables are validated at their original first-use point.
// The shared result (including a table error) is immutable after publication.
class PositioningTables {
    View data_;
    bool pair_;
    mutable std::once_flag ready_;
    mutable std::exception_ptr failure_;
    mutable ClassDef first_, second_;
    mutable Coverage targets_;
    void read() const;

  public:
    PositioningTables(View data, bool pair) : data_(data), pair_(pair) {}
    std::pair<const ClassDef &, const ClassDef &> classes() const;
    const Coverage &coverage() const;
};
struct Subtable {
    unsigned type;
    View data;
    Coverage coverage;
    std::shared_ptr<const PositioningTables> positioningTables;
    std::vector<Pattern> patterns;
    std::unordered_map<Glyph, std::vector<unsigned>> starts;
    std::unordered_map<Glyph, std::vector<Glyph>> alternateInputs;
};
struct Lookup : LookupFlags {
    std::vector<Subtable> subtables;
    std::set<unsigned> references;
    unsigned alternateCount = 1;
    bool reverse = false;
};
struct Feature {
    Tag name;
    std::vector<unsigned> lookups;
    unsigned maximum = 1;
};
struct Language {
    Tag name;
    std::vector<unsigned> features;
    unsigned required;
};
struct Script {
    Tag name;
    std::vector<Language> languages;
};
struct Settings {
    Tag script = tag('D', 'F', 'L', 'T'), language = 0;
    std::map<Tag, unsigned> features;
    bool vertical = false, rtl = false;
};
struct RelatedSubstitution {
    std::vector<Glyph> glyphs;
    Tag feature = 0;
    unsigned value = 1;
};
struct LookupStep {
    unsigned lookup = 0, value = 1;
    Tag feature = 0;
    bool explicitValue = false;
    // A joining form left at its default applies only to items of that form. This is all that
    // `explicitValue` changes once the plan is built.
    bool joiningForm() const {
        return feature == tag('i', 's', 'o', 'l') || feature == tag('i', 'n', 'i', 't') ||
               feature == tag('m', 'e', 'd', 'i') || feature == tag('f', 'i', 'n', 'a');
    }
    bool ownFormOnly() const { return !explicitValue && joiningForm(); }
};
std::string featureLabel(Tag feature, unsigned value);
class Kerning;
// For each glyph asked about so far, the lookups it cannot be a separator for (filled on demand;
// see separatorBlockers in GASubstitution.cpp).
struct SeparatorCache {
    std::mutex lock;
    std::unordered_map<Glyph, std::shared_ptr<const std::vector<unsigned>>> blockers;
};
class OpenType {
    std::shared_ptr<SeparatorCache> separators_ = std::make_shared<SeparatorCache>();
    bool positioning_;
    View data_;
    std::vector<Lookup> lookups_;
    std::vector<Coverage> singlePositioningCoverages_;
    std::vector<std::vector<Feature>> branches_;
    std::vector<Script> scripts_;
    std::vector<LookupStep> buildPlan(const Settings &settings, size_t branch,
                                      bool *ownsKerning = nullptr) const;

  public:
    explicit OpenType(View table = {}, bool positioning = false);
    const std::vector<Feature> &features(size_t branch = 0) const;
    const std::vector<Script> &scripts() const {
        return scripts_;
    }
    size_t branchCount() const {
        return branches_.size();
    }
    size_t variationBranch(const std::vector<double> &normalized) const;
    std::vector<Tag> languages(Tag script) const;
    /// All named language systems, deduplicated across scripts.
    std::vector<Tag> languageTags() const;
    std::vector<LookupStep> plan(const Settings &settings, size_t branch = 0) const;
    bool alternatePlan(std::vector<LookupStep> &steps, Tag feature) const;
    /// Whether a rule of the lookup can start at the glyph; true for a lookup outside the list.
    bool startsRule(unsigned lookup, Glyph glyph) const;
    /// Whether a lookup of alternates makes `to` of `from` at a place in the list where each of
    /// `others` it covers, and it covers one, has nothing: taking that alternate leaves them as they are.
    bool alternatePasses(Glyph from, Glyph to, const std::vector<Glyph> &others) const;
    /// Whether a single or alternate substitution makes `to` of `from`.
    bool makes(Glyph from, Glyph to) const;
    std::vector<RelatedSubstitution> relatedSubstitutions(Glyph seed, const GDEF &gdef,
                                                         const Cancellation *cancellation = nullptr) const;
    void collectFeatureOutputs(Tag feature, size_t branch, const GDEF &gdef,
                               std::vector<bool> &outputs, const Cancellation *cancellation) const;
    void substitute(Buffer &buffer, const GDEF &gdef, const Settings &settings, size_t branch,
                    Trace *trace = nullptr, const Cancellation *cancellation = nullptr) const;
    void substituteLookups(Buffer &buffer, const GDEF &gdef, const std::vector<LookupStep> &steps,
                           Trace *trace = nullptr, const Cancellation *cancellation = nullptr) const;
    bool mayPositionSingleGlyph(Glyph glyph) const {
        return std::any_of(singlePositioningCoverages_.begin(), singlePositioningCoverages_.end(),
                           [glyph](const Coverage &coverage) { return coverage.contains(glyph); });
    }
    /// Returns whether the successfully executed plan owns the kern feature.
    bool position(Buffer &buffer, const GDEF &gdef, const Settings &settings,
                  const Metrics &metrics, size_t branch = 0, const Kerning *fallback = nullptr,
                  const Cancellation *cancellation = nullptr) const;
};
// Legacy pair/class kerning supplements positioning only when GPOS does not
// own the kern feature; kerx is read before kern. Table offsets include the
// subtable header.
class Kerning {
    View kern_, kerx_, gvar_;

  public:
    explicit Kerning(View kern = {}, View kerx = {}) : kern_(kern), kerx_(kerx) {}
    /// An Apple kern table whose variation subtables scale by gvar's shared tuples.
    bool needsSharedTuples() const;
    void setSharedTuples(View gvar) { gvar_ = gvar; }
    /// A kerx table whose every subtable this reader can apply (formats 0 and 2,
    /// no variation tuples).
    bool readsWholeKerx() const;
    void position(Buffer &buffer, const Settings &settings, const GDEF &gdef, const Metrics &metrics,
                  const Cancellation *cancellation = nullptr) const;
};

// CoreText leaves a GDEF mark no advance of its own: after GPOS in every script
// but the Indic ones and Khmer, and without GPOS only in the scripts its own
// fallback covers. A GPOS change to the mark's own advance is discarded with it.
void zeroMarkAdvances(Buffer &buffer, const GDEF &gdef, Tag script, bool gpos,
                      const Cancellation *cancellation = nullptr);

class SubstitutionBuffer;

// Shared context matching for substitution and positioning lookup formats.
std::optional<std::vector<size_t>> match(const Pattern &pattern, const Buffer &buffer, size_t start,
                                         const GDEF &gdef, LookupFlags flags,
                                         Span *scope = nullptr, Budget *budget = nullptr);
std::optional<std::vector<size_t>> match(const Pattern &pattern, const SubstitutionBuffer &buffer,
                                         size_t start, const GDEF &gdef, LookupFlags flags,
                                         Span *scope = nullptr, Budget *budget = nullptr);
std::vector<Glyph> substitutionOutputs(const Subtable &subtable, Glyph glyph);
// Type 2/3 sequence payload; validates the complete array before returning it.
View substitutionSequence(const Subtable &subtable, unsigned coverageIndex);
Glyph reverseSubstitutionOutput(const Subtable &subtable, unsigned coverageIndex);
} // namespace ga::layout
