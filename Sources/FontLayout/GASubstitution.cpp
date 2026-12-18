#include "GAOpenType.h"
#include "GASubstitutionBuffer.h"
#include <tuple>
#include <array>
#include <bitset>

namespace ga::layout {
namespace {
struct Frame {
    std::vector<size_t> input;
};
struct Applied {
    bool matched = false;
    size_t next = 0;
};

struct Rule {
    const Subtable *subtable;
    std::optional<unsigned> pattern;
    Span scope;
};

// Replaying a contextual rule with another nested choice preserves all later
// actions and their updated SequenceIndex mappings, rather than saving a GID
// snapshot halfway through that rule.
struct Decisions {
    std::vector<size_t> selected, counts;
    size_t choose(size_t count) {
        size_t at = counts.size();
        counts.push_back(count);
        size_t choice = at < selected.size() ? selected[at] : 0;
        if (choice >= count) throw InvalidTable("invalid discovery decision");
        return choice;
    }
};

bool startsOn(const Subtable &sub, Glyph glyph) {
    return sub.type <= 3 ? sub.coverage.contains(glyph) : sub.starts.count(glyph) != 0;
}
// Whether a rule of the lookup can start at the glyph, and whether one of those can branch.
bool startsRule(const Lookup &lookup, Glyph glyph, bool *branches = nullptr) {
    bool starts = false;
    for (const auto &sub : lookup.subtables) {
        if (!startsOn(sub, glyph))
            continue;
        starts = true;
        if (branches && sub.type >= 4 && sub.type <= 6) *branches = true;
    }
    return starts;
}
// The discovery traversal still visits positions in order. Share the cheap
// first-glyph rejection across states of the same lookup.
class LookupCoverage {
    const Lookup *lookup_ = nullptr;
    std::array<uint8_t, 65536> flags_{};
    std::vector<Glyph> asked_;
    std::unordered_map<Glyph, std::vector<const Subtable *>> candidates_;
    size_t entries_ = 0;

  public:
    static constexpr uint8_t known = 1, canApply = 2, canBranch = 4;

    // One table serves every lookup of a plan in turn: only the glyphs asked about are cleared.
    void reset(const Lookup &lookup) {
        for (Glyph glyph : asked_) flags_[glyph] = 0;
        asked_.clear();
        lookup_ = &lookup;
        candidates_.clear();
        entries_ = 0;
    }
    // In a large contextual lookup, most subtables cannot start on this glyph.
    // Keep their original priority and bound the per-step index.
    const std::vector<const Subtable *> *candidates(Glyph glyph) {
        if (lookup_->subtables.size() < 8) return nullptr;
        auto known = candidates_.find(glyph);
        if (known != candidates_.end()) return &known->second;
        if (lookup_->subtables.size() > flags_.size() - entries_) return nullptr;
        auto &list = candidates_[glyph];
        for (const auto &sub : lookup_->subtables)
            if (startsOn(sub, glyph))
                list.push_back(&sub);
        entries_ += list.size();
        return &list;
    }
    uint8_t operator[](Glyph glyph) {
        auto &flag = flags_[glyph];
        if (flag) return flag;
        asked_.push_back(glyph);
        bool branches = false;
        const bool applies = startsRule(*lookup_, glyph, &branches);
        flag = known | (applies ? canApply : 0) | (branches ? canBranch : 0);
        return flag;
    }
};

// One invocation owns all mutable state. The parsed OpenType program is shared
// read-only across text queries, coordinate changes and worker threads.
class Substitution {
    const std::vector<Lookup> &lookups_;
    const GDEF &gdef_;
    SubstitutionBuffer &buffer_;
    Trace *trace_;
    Decisions *decisions_;
    Budget &budget_;
    Tag activeFeature_ = 0;
    std::vector<Frame *> frames_;
    std::vector<std::tuple<unsigned, uint64_t, Glyph>> active_;
    uint64_t nextIdentity_;
    // While runStep follows a reach: receives the source range the rule matched at a position read.
    Span *scope_ = nullptr;
    Span *matchScope() const { return frames_.empty() ? scope_ : nullptr; }

    void splice(size_t at, Buffer inserted) {
        constexpr size_t removed = 1;
        if (at > buffer_.size() || removed > buffer_.size() - at)
            throw InvalidTable("substitution range outside buffer");
        budget_.growth(buffer_.size() - removed + inserted.size());
        for (auto *frame : frames_) {
            std::vector<size_t> adjusted;
            bool replaced = false;
            for (size_t pos : frame->input) {
                if (pos < at)
                    adjusted.push_back(pos);
                else if (pos >= at + removed)
                    adjusted.push_back(pos - removed + inserted.size());
                else if (!replaced) {
                    for (size_t j = 0; j < inserted.size(); j++)
                        adjusted.push_back(at + j);
                    replaced = true;
                }
            }
            frame->input = std::move(adjusted);
        }
        buffer_.replace(at, std::move(inserted));
    }
    Applied contextual(const Pattern &pattern, const Lookup &lookup, size_t at,
                       const LookupStep &step) {
        auto input = match(pattern, buffer_, at, gdef_, lookup, matchScope());
        if (!input)
            return {};
        Frame frame{*input};
        frames_.push_back(&frame);
        for (auto action : pattern.actions)
            if (action.sequence < frame.input.size())
                apply(action.lookup, frame.input[action.sequence], step.value);
        size_t next = frame.input.empty() ? at : frame.input.back() + 1;
        frames_.pop_back();
        return {true, next};
    }
    std::optional<std::vector<size_t>> matchLigature(const Pattern &pattern, const Lookup &lookup,
                                                     size_t at, Span *scope = nullptr) {
        auto positions = match(pattern, buffer_, at, gdef_, lookup, scope);
        if (!positions)
            return {};
        const auto &first = buffer_[at];
        std::optional<bool> maySkipBase;
        for (size_t i = 1; i < positions->size(); ++i) {
            const auto &item = buffer_[(*positions)[i]];
            if (first.ligatureIdentity && first.component >= 0) {
                if (item.ligatureIdentity == first.ligatureIdentity && item.component == first.component)
                    continue;
                // Marks on different components may combine only when this
                // lookup can skip their preceding base ligature.
                if (!maySkipBase) {
                    maySkipBase = false;
                    for (size_t p = at; p > 0;) {
                        budget_.poll();
                        const auto &base = buffer_[--p];
                        if (base.ligatureIdentity != first.ligatureIdentity) break;
                        if (base.component < 0) {
                            maySkipBase = !accepts(gdef_, lookup, base);
                            break;
                        }
                    }
                }
                if (!*maySkipBase) return {};
            } else if (item.ligatureIdentity && item.component >= 0 &&
                       item.ligatureIdentity != first.ligatureIdentity)
                return {};
        }
        return positions;
    }
    Applied ligate(const Pattern &pattern, const Lookup &lookup, size_t at) {
        auto positions = matchLigature(pattern, lookup, at, matchScope());
        if (!positions)
            return {};
        unsigned firstClass = gdef_.glyphClasses.get(buffer_[at].glyph);
        bool baseLigature = firstClass == 1, markLigature = firstClass == 3;
        for (size_t i = 1; i < positions->size(); ++i)
            if (gdef_.glyphClasses.get(buffer_[(*positions)[i]].glyph) != 3) {
                baseLigature = markLigature = false;
                break;
            }
        Item ligature = buffer_[at];
        Span merged = buffer_[positions->front()].source;
        for (size_t pos : *positions)
            merged = unite(merged, buffer_[pos].source);
        if (baseLigature || markLigature) {
            // Consuming marks keeps the first base or mark's existing meaning;
            // those marks do not introduce new base components or an owner.
            ligature.glyph = pattern.replacement.front();
            ligature.source = merged;
            return replaceWithLigature(*positions, at, ligature);
        }
        ligature.ligatureIdentity = nextIdentity_++;
        ligature.glyph = pattern.replacement.front();
        ligature.components.clear();
        struct ConsumedLigature {
            unsigned componentStart;
            Span source;
            bool singleBasePiece;
        };
        std::map<uint64_t, ConsumedLigature> oldOwners;
        for (size_t pos : *positions) {
            const auto &component = buffer_[pos];
            if (component.ligatureIdentity) {
                bool piece = component.component < 0 && component.components.size() == 1;
                ConsumedLigature consumed{unsigned(ligature.components.size()), component.source, piece};
                // Only split base pieces share this local one-component
                // meaning. Mark ligatures retain their external association.
                if (piece) oldOwners.insert_or_assign(component.ligatureIdentity, consumed);
                else oldOwners.emplace(component.ligatureIdentity, consumed);
            }
            if (component.components.empty())
                ligature.components.push_back(component.source);
            else
                ligature.components.insert(ligature.components.end(), component.components.begin(),
                                           component.components.end());
        }
        ligature.source = merged;
        // match() returns component positions in increasing buffer order.
        size_t componentIndex = 0;
        unsigned componentStart = 0, componentEnd = 0;
        for (size_t pos = positions->front(); pos <= positions->back(); pos++) {
            if (pos == (*positions)[componentIndex]) {
                componentStart = componentEnd;
                componentEnd += std::max<size_t>(1, buffer_[pos].components.size());
                ++componentIndex;
            } else {
                auto &item = buffer_.edit(pos);
                unsigned relative = item.component >= 0 ? unsigned(item.component)
                                                       : componentEnd - componentStart - 1;
                item.component = int(componentStart + std::min(relative,componentEnd-componentStart-1));
                item.ligatureIdentity = ligature.ligatureIdentity;
                item.source = merged;
            }
        }
        // Update trailing marks owned by consumed input without stealing a
        // foreign owner. Newly associated tails retain their independent source.
        for (size_t pos = positions->back() + 1; pos < buffer_.size() &&
             gdef_.glyphClasses.get(buffer_[pos].glyph) == 3; ++pos) {
            budget_.poll();
            auto owner = oldOwners.find(buffer_[pos].ligatureIdentity);
            if (buffer_[pos].ligatureIdentity && owner == oldOwners.end()) continue;
            auto &item = buffer_.edit(pos);
            if (owner != oldOwners.end() && item.component >= 0) {
                item.component = int(owner->second.componentStart +
                    (owner->second.singleBasePiece ? 0 : unsigned(item.component)));
                // Only an already atomic source follows the consumed ligature.
                // Association alone does not consume an independent tail mark.
                if (item.source == owner->second.source)
                    item.source = merged;
            } else
                item.component = int(ligature.components.size() - 1);
            item.ligatureIdentity = ligature.ligatureIdentity;
        }
        return replaceWithLigature(*positions, at, ligature);
    }
    Applied replaceWithLigature(const std::vector<size_t> &positions, size_t at, const Item &ligature) {
        // Delete from the right so remaining positions keep their meaning.
        for (size_t i = positions.size(); i > 1; i--)
            splice(positions[i - 1], {});
        splice(at, {ligature});
        return {true, at + 1};
    }
    Applied replaceGlyph(size_t at, Glyph glyph) {
        budget_.growth(buffer_.size());
        if (buffer_[at].glyph != glyph)
            buffer_.edit(at).glyph = glyph;
        return {true, at + 1};
    }
    Applied applyPattern(const Subtable &sub, unsigned pi, const Lookup &lookup,
                         size_t at, const LookupStep &step) {
        budget_.step();
        const auto &pattern = sub.patterns[pi];
        if (sub.type == 4)
            return ligate(pattern, lookup, at);
        if (sub.type == 5 || sub.type == 6)
            return contextual(pattern, lookup, at, step);
        if (sub.type == 8) {
            if (!match(pattern, buffer_, at, gdef_, lookup, matchScope()))
                return {};
            int ci = sub.coverage.index(buffer_[at].glyph);
            if (ci < 0)
                throw InvalidTable("reverse substitute exceeds coverage");
            const Glyph glyph = reverseSubstitutionOutput(sub, unsigned(ci));
            if (buffer_[at].glyph != glyph) buffer_.edit(at).glyph = glyph;
            return {true, at + 1};
        }
        return {};
    }
    Applied subtable(const Subtable &sub, const Lookup &lookup, size_t at, const LookupStep &step,
                     std::optional<unsigned> onlyPattern = {}) {
        budget_.step();
        if (at >= buffer_.size())
            return {};
        if (sub.type <= 3) {
            int ci = sub.coverage.index(buffer_[at].glyph);
            if (ci < 0)
                return {};
            if (sub.type == 3) {
                View sequence = substitutionSequence(sub, unsigned(ci));
                if (!step.value || step.value > sequence.size() / 2)
                    return {};
                return replaceGlyph(at, sequence.u16((step.value - 1) * 2));
            }
            auto outputs = substitutionOutputs(sub, buffer_[at].glyph);
            if (sub.type == 1 && outputs.empty())
                throw InvalidTable("invalid single substitution");
            if (outputs.size() == 1)
                return replaceGlyph(at, outputs.front());
            Buffer inserted;
            for (size_t i = 0; i < outputs.size(); i++) {
                Item item = buffer_[at];
                item.glyph = outputs[i];
                auto structure = multipleSubstitutionStructure(
                    {unsigned(item.components.size()), item.ligatureIdentity}, item.component, outputs.size());
                item.components.assign(structure.first, item.source);
                if (item.component < 0) item.ligatureIdentity = structure.second;
                if (i)
                    item.identity = nextIdentity_++;
                inserted.push_back(std::move(item));
            }
            size_t next = at + inserted.size();
            splice(at, std::move(inserted));
            return {true, next};
        }
        auto candidates = sub.starts.find(buffer_[at].glyph);
        if (candidates == sub.starts.end())
            return {};
        // A selected rule came from rules() for this same, unmodified state.
        if (onlyPattern)
            return applyPattern(sub, *onlyPattern, lookup, at, step);
        for (unsigned pi : candidates->second) {
            auto result = applyPattern(sub, pi, lookup, at, step);
            if (result.matched)
                return result;
        }
        return {};
    }
    bool allowed(const Item &item, const LookupStep &step) const {
        return !step.ownFormOnly() || item.form == step.feature;
    }
    Applied apply(unsigned index, size_t at, unsigned value, LookupCoverage *coverage = nullptr) {
        if (index >= lookups_.size() || at >= buffer_.size()) return {};
        if (active_.size() >= 64) {
            if (budget_.discovery) throw DiscoveryLimit{};
            return {};
        }
        const auto &lookup = lookups_[index];
        if (!accepts(gdef_, lookup, buffer_[at]))
            return {};
        auto key = std::make_tuple(index, buffer_[at].identity, buffer_[at].glyph);
        if (std::find(active_.begin(), active_.end(), key) != active_.end())
            return {};
        active_.push_back(key);
        LookupStep step{index, value, activeFeature_, true};
        Applied result;
        if (decisions_) {
            auto choices = rules(step, at);
            if (!choices.empty()) {
                const auto &rule = choices[decisions_->choose(choices.size())];
                SubstitutionBuffer before = trace_ ? buffer_ : SubstitutionBuffer{};
                result = subtable(*rule.subtable, lookup, at, step, rule.pattern);
                if (trace_) {
                    before.recordChanges(buffer_, *trace_, featureLabel(step.feature, step.value));
                }
            }
        } else if (trace_ && trace_->provenance) {
            auto choices = rules(step, at);
            if (!choices.empty()) {
                const auto &rule = choices.front();
                bool nested = rule.subtable->type == 5 || rule.subtable->type == 6;
                SubstitutionBuffer before = nested ? SubstitutionBuffer{} : buffer_;
                result = subtable(*rule.subtable, lookup, at, step, rule.pattern);
                // Nested actions record their own actual input/output.
                if (!nested) before.recordChanges(buffer_, *trace_, featureLabel(step.feature, step.value));
            }
        } else if (auto choices = coverage ? coverage->candidates(buffer_[at].glyph) : nullptr) {
            for (const auto *sub : *choices) {
                result = subtable(*sub, lookup, at, step);
                if (result.matched) break;
            }
        } else {
            for (const auto &sub : lookup.subtables) {
                result = subtable(sub, lookup, at, step);
                if (result.matched) break;
            }
        }
        active_.pop_back();
        return result;
    }

  public:
    Substitution(const std::vector<Lookup> &lookups, const GDEF &gdef, SubstitutionBuffer &buffer, Trace *trace,
                 Budget &budget, Decisions *decisions = nullptr)
        : lookups_(lookups), gdef_(gdef), buffer_(buffer), trace_(trace), decisions_(decisions),
          budget_(budget), nextIdentity_(buffer_.nextIdentity()) {}
    std::vector<Rule> rules(const LookupStep &step, size_t at, LookupCoverage *coverage = nullptr) {
        std::vector<Rule> result;
        const auto &lookup = lookups_[step.lookup];
        if (at >= buffer_.size() || !allowed(buffer_[at], step) ||
            !accepts(gdef_, lookup, buffer_[at])) return result;
        auto collect = [&](const Subtable &sub) {
            if (sub.type <= 3) {
                int ci = sub.coverage.index(buffer_[at].glyph);
                if (ci < 0) return;
                if (sub.type == 3 && (!step.value ||
                    step.value > substitutionSequence(sub, unsigned(ci)).size() / 2)) return;
                result.push_back({&sub, {}, buffer_[at].source});
                return;
            }
            auto candidates = sub.starts.find(buffer_[at].glyph);
            if (candidates == sub.starts.end()) return;
            for (unsigned pi : candidates->second) {
                budget_.step();
                Span scope;
                auto positions = sub.type == 4
                    ? matchLigature(sub.patterns[pi], lookup, at, &scope)
                    : match(sub.patterns[pi], buffer_, at, gdef_, lookup, &scope);
                if (positions)
                    result.push_back({&sub, pi, scope});
            }
        };
        if (auto choices = coverage ? coverage->candidates(buffer_[at].glyph) : nullptr) {
            for (auto sub : *choices) collect(*sub);
        } else
            for (const auto &sub : lookup.subtables) collect(sub);
        return result;
    }
    void applyRule(const LookupStep &step, size_t at, const Rule &rule) {
        activeFeature_ = step.feature;
        active_.push_back({step.lookup, buffer_[at].identity, buffer_[at].glyph});
        SubstitutionBuffer before = buffer_;
        subtable(*rule.subtable, lookups_[step.lookup], at, step, rule.pattern);
        if (trace_) {
            before.recordChanges(buffer_, *trace_, featureLabel(step.feature, step.value));
        }
        active_.pop_back();
    }
    // With a reach, a matched rule joins it when what the rule read touches it: the reach then
    // also holds what that rule consumed, so later positions of the same pass can follow on.
    bool runStep(const LookupStep &step, LookupCoverage *coverage = nullptr, std::vector<Span> *reach = nullptr) {
        activeFeature_ = step.feature;
        bool matched = false;
        const auto &lookup = lookups_[step.lookup];
        SubstitutionBuffer before = trace_ && !trace_->provenance ? buffer_ : SubstitutionBuffer{};
        Span scope;
        scope_ = reach ? &scope : nullptr;
        auto follow = [&](Span consumed, size_t first, size_t end) {
            if (std::none_of(reach->begin(), reach->end(), [&](Span span) { return span.intersects(scope); }))
                return;
            for (size_t i = first; i < end; i++)
                consumed = unite(consumed, buffer_[i].source);
            Span &last = reach->back();
            if (consumed.start <= last.end && last.start <= consumed.end)
                last = unite(last, consumed);
            else
                reach->push_back(consumed);
        };
        if (lookup.reverse) {
            for (size_t i = buffer_.size(); i > 0; i--) {
                if (budget_.cancellation)
                    budget_.poll();
                const auto &item = buffer_[i - 1];
                if ((!coverage || ((*coverage)[item.glyph] & LookupCoverage::canApply)) && allowed(item, step)) {
                    const Span own = scope = item.source;
                    if (apply(step.lookup, i - 1, step.value, coverage).matched) {
                        matched = true;
                        if (reach) follow(own, i - 1, i);
                    }
                }
            }
        } else
            for (size_t i = 0; i < buffer_.size();) {
                budget_.step();
                const auto &item = buffer_[i];
                if ((coverage && !((*coverage)[item.glyph] & LookupCoverage::canApply)) || !allowed(item, step)) {
                    i++;
                    continue;
                }
                const Span own = scope = item.source;
                auto result = apply(step.lookup, i, step.value, coverage);
                matched |= result.matched;
                if (result.matched && reach)
                    follow(own, i, result.next);
                i = result.matched ? result.next : i + 1;
            }
        scope_ = nullptr;
        if (trace_ && !trace_->provenance) {
            before.recordChanges(buffer_, *trace_, featureLabel(step.feature, step.value));
        }
        return matched;
    }
    void run(const std::vector<LookupStep> &plan) {
        for (const auto &step : plan) runStep(step);
    }
};
// Enumerate nested choices within one matched rule. Each replay finishes
// the entire contextual action list before handing its state to the pipeline.
template <typename Visitor>
void visitRuleOutputs(const std::vector<Lookup> &lookups, const GDEF &gdef,
                      const SubstitutionBuffer &input, const LookupStep &step, size_t at,
                      const Rule &rule, Budget &budget, Visitor &&visit) {
    std::vector<std::vector<size_t>> pending(1);
    size_t pendingBytes = sizeof(pending.front());
    constexpr size_t pendingLimit = 16 * 1024 * 1024;
    while (!pending.empty()) {
        budget.step();
        pendingBytes -= sizeof(pending.back()) + pending.back().capacity() * sizeof(size_t);
        Decisions decisions{std::move(pending.back()), {}};
        pending.pop_back();
        SubstitutionBuffer output = input;
        Trace found;
        Substitution preview(lookups, gdef, output, &found, budget, &decisions);
        preview.applyRule(step, at, rule);
        visit(std::move(output), found);
        for (size_t i = decisions.selected.size(); i < decisions.counts.size(); i++)
            for (size_t choice = 1; choice < decisions.counts[i]; choice++) {
                auto path = decisions.selected;
                path.resize(i, 0);
                path.push_back(choice);
                budget.step();
                pendingBytes += sizeof(path) + path.capacity() * sizeof(size_t);
                if (pendingBytes > pendingLimit) throw DiscoveryLimit{};
                pending.push_back(std::move(path));
            }
    }
}

class Origins {
    static constexpr uint32_t bucketWidth = 128;
    using Entries = std::map<Span, std::set<std::string>>;
    std::map<uint32_t, std::shared_ptr<Entries>> buckets_;
    uint32_t maxWidth_ = 0;

  public:
    void add(Span source, const std::string &feature) {
        auto &bucket = buckets_[source.start / bucketWidth];
        if (!bucket) {
            bucket = std::make_shared<Entries>();
        } else {
            auto prior = bucket->find(source);
            if (prior != bucket->end() && prior->second.count(feature)) return;
            if (bucket.use_count() != 1) bucket = std::make_shared<Entries>(*bucket);
        }
        (*bucket)[source].insert(feature);
        if (!source.empty()) maxWidth_ = std::max(maxWidth_, source.end - source.start);
    }
    template <typename Visitor>
    void overlapping(Span source, Visitor visit) const {
        // Each entry starts no earlier than this and still reaches source.start.
        uint32_t first = source.start >= maxWidth_ ? source.start - maxWidth_ : 0;
        for (auto bucket = buckets_.lower_bound(first / bucketWidth); bucket != buckets_.end() &&
             bucket->first * bucketWidth < source.end; ++bucket)
            for (auto it = bucket->second->lower_bound({first, 0}); it != bucket->second->end() &&
                 it->first.start < source.end; ++it)
                if (source.start < it->first.end)
                    for (const auto &feature : it->second)
                        visit(feature);
    }
    void merge(const Origins &other) {
        for (const auto &[index, incoming] : other.buckets_) {
            auto [slot, inserted] = buckets_.try_emplace(index, incoming);
            if (inserted || slot->second == incoming) continue;
            for (const auto &[source, features] : *incoming)
                for (const auto &feature : features)
                    add(source, feature);
        }
        maxWidth_ = std::max(maxWidth_, other.maxWidth_);
    }
};

// A glyph that every lookup of the table has to stop at: no lookup flag skips it, no lookup
// changes it, and where a rule's context can hold it, it is the outermost
// glyph of that context. A rule may look at it, never past it, and it never changes.
// The answer per lookup depends only on the font, so it is worked out once per glyph and kept:
// the indices of the lookups the glyph is NOT a separator for.
std::shared_ptr<const std::vector<unsigned>> separatorBlockers(const std::vector<Lookup> &lookups, const GDEF &gdef,
                                                               SeparatorCache &cache, Glyph glyph) {
    {
        std::lock_guard<std::mutex> hold(cache.lock);
        auto known = cache.blockers.find(glyph);
        if (known != cache.blockers.end()) return known->second;
    }
    auto fits = [glyph](const std::vector<Predicate> &predicates, size_t count) {
        return std::any_of(predicates.begin(), predicates.begin() + count,
                           [glyph](const Predicate &p) { return p.matches(glyph); });
    };
    auto inner = [](const std::vector<Predicate> &context) { return context.empty() ? 0 : context.size() - 1; };
    // A final input of a contextual substitution is only a boundary if the
    // rule acts on a single earlier slot and cannot read beyond this input.
    auto trailingContext = [&](const Subtable &sub, const Pattern &pattern) {
        if (sub.type != 5 || pattern.input.size() < 2 || pattern.actions.size() != 1) return false;
        const auto &action = pattern.actions.front();
        if (action.sequence >= pattern.input.size() - 1 || action.lookup >= lookups.size()) return false;
        const auto &nested = lookups[action.lookup].subtables;
        return std::all_of(nested.begin(), nested.end(), [](const auto &s) { return s.type <= 3; });
    };
    Item item;
    item.glyph = glyph;
    auto result = std::make_shared<std::vector<unsigned>>();
    for (unsigned index = 0; index < lookups.size(); index++) {
        const Lookup &lookup = lookups[index];
        bool blocked = !accepts(gdef, lookup, item);
        for (const auto &sub : lookup.subtables) {
            if (blocked) break;
            if (sub.type == 1 && sub.coverage.contains(glyph)) {
                // A single substitution to the same glyph cannot carry a change across it.
                try {
                    auto outputs = substitutionOutputs(sub, glyph);
                    if (outputs.size() == 1 && outputs.front() == glyph) continue;
                } catch (const InvalidTable &) {
                    // An invalid or unreachable rule cannot prove a safe split.
                }
            }
            blocked = (sub.coverage && sub.coverage.contains(glyph)) || sub.starts.count(glyph) ||
                      sub.alternateInputs.count(glyph);
            for (const auto &pattern : sub.patterns) {
                if (blocked) break;
                blocked = (pattern.firstCoverage && pattern.firstCoverage.contains(glyph)) ||
                          fits(pattern.backtrack, inner(pattern.backtrack)) ||
                          fits(pattern.lookahead, inner(pattern.lookahead)) ||
                          fits(pattern.input, inner(pattern.input)) ||
                          (!pattern.input.empty() && pattern.input.back().matches(glyph) &&
                           !trailingContext(sub, pattern));
            }
        }
        if (blocked) result->push_back(index);
    }
    std::lock_guard<std::mutex> hold(cache.lock);
    return cache.blockers.try_emplace(glyph, std::move(result)).first->second;
}
// One plan's view: a glyph separates when none of the lookups the plan can run (nested ones
// included) is among its blockers.
struct Separators {
    const std::vector<Lookup> &lookups;
    const GDEF &gdef;
    SeparatorCache &cache;
    std::vector<bool> reachable;
    std::unordered_map<Glyph, bool> known;
    bool operator()(Glyph glyph) {
        auto [entry, added] = known.try_emplace(glyph, false);
        if (added) {
            auto blockers = separatorBlockers(lookups, gdef, cache, glyph);
            entry->second = std::none_of(blockers->begin(), blockers->end(),
                                         [&](unsigned index) { return reachable[index]; });
        }
        return entry->second;
    }
};
// Stretches of the text between separators whose source characters lie wholly apart from
// everything on either side, each with the separators that bound it. Empty when the text cannot
// be divided.
std::vector<std::pair<size_t, size_t>> independentStretches(Separators &separates, const Buffer &items) {
    const size_t count = items.size();
    constexpr uint32_t none = UINT32_MAX;
    std::vector<uint32_t> endBefore(count), startBefore(count), endAfter(count), startAfter(count);
    uint32_t end = 0, start = none;
    for (size_t i = 0; i < count; i++) {
        if (items[i].source.empty()) return {};
        endBefore[i] = end;
        startBefore[i] = start;
        end = std::max(end, items[i].source.end);
        start = std::min(start, items[i].source.start);
    }
    end = 0, start = none;
    for (size_t i = count; i-- > 0;) {
        endAfter[i] = end;
        startAfter[i] = start;
        end = std::max(end, items[i].source.end);
        start = std::min(start, items[i].source.start);
    }
    std::vector<std::pair<size_t, size_t>> result;
    size_t from = 0;
    bool divided = false;
    for (size_t i = 0; i < count; i++) {
        const Span source = items[i].source;
        bool apart = (endBefore[i] <= source.start && startAfter[i] >= source.end) ||
                     (startBefore[i] >= source.end && endAfter[i] <= source.start);
        if (!apart || !separates(items[i].glyph)) continue;
        if (i > from) result.push_back({from ? from - 1 : 0, i + 1});
        from = i + 1;
        divided = true;
    }
    if (!divided) return {};
    if (count > from) result.push_back({from - 1, count});
    return result;
}

struct CandidateState {
    SubstitutionBuffer items;
    std::optional<Span> focus;
    Origins origins;
    // The distinct glyphs of `items`, once a step has asked for them.
    std::shared_ptr<const std::vector<Glyph>> glyphs;
};
size_t stateHash(const CandidateState &state) {
    size_t hash = state.items.hash();
    if (state.focus)
        hash = (hash * 16777619 + state.focus->start) * 16777619 + state.focus->end;
    return hash;
}

// Inventory states are peers. Every matched candidate continues at the next
// lookup with its full context and source ownership intact. A focus limits
// subsequent forks to related changes; independent candidate combinations
// are not enumerated as whole-paragraph permutations.
void discover(const std::vector<Lookup> &lookups, const GDEF &gdef, Buffer &buffer,
              const std::vector<LookupStep> &steps, Trace &trace, const Cancellation *cancellation,
              SeparatorCache &cache) {
    if (steps.empty()) return;
    Separators separators{lookups, gdef, cache, std::vector<bool>(lookups.size()), {}};
    constexpr size_t splitThreshold = 32;
    const bool canSplit = buffer.size() >= splitThreshold;
    if (canSplit) {
        std::vector<unsigned> pending;
        for (const auto &step : steps) pending.push_back(step.lookup);
        while (!pending.empty()) {
            unsigned index = pending.back();
            pending.pop_back();
            if (index >= lookups.size() || separators.reachable[index]) continue;
            separators.reachable[index] = true;
            for (unsigned nested : lookups[index].references) pending.push_back(nested);
        }
    }
    Budget budget(buffer.size(), cancellation, true);
    SubstitutionBuffer appliedBuffer(buffer);
    std::vector<CandidateState> states{{appliedBuffer, {}, {}, {}}};
    LookupCoverage coverage;
    std::bitset<65536> present;
    auto collect = [&](Glyph glyph, std::vector<Glyph> &glyphs) {
        if (present[glyph]) return;
        present[glyph] = true;
        glyphs.push_back(glyph);
    };
    auto distinct = [&](const SubstitutionBuffer &items) {
        auto glyphs = std::make_shared<std::vector<Glyph>>();
        for (size_t i = 0; i < items.size(); i++) collect(items[i].glyph, *glyphs);
        for (Glyph glyph : *glyphs) present[glyph] = false;
        return glyphs;
    };
    std::map<std::tuple<Span, std::vector<Glyph>, std::vector<int>, std::vector<uint64_t>,
                        LigatureStructures, std::vector<uint64_t>>,
             std::set<std::string>> recorded;
    auto record = [&](const Trace &found, const Origins &origins, const std::vector<Span> *within = nullptr) {
        for (const auto &change : found.changes) {
            if (cancellation) budget.poll();
            if (within && std::none_of(within->begin(), within->end(),
                                       [&](Span span) { return span.intersects(change.source); })) continue;
            auto &labels = recorded[{change.source, change.glyphs, change.markComponents,
                                      change.markLigatures, canonicalLigatureStructures(change.markComponents, change.markLigatures, change.ligatureStructures), change.inputKey()}];
            if (labels.insert(change.feature).second)
                trace.changes.push_back(change);
            origins.overlapping(change.source, [&](const std::string &feature) {
                if (!labels.insert(feature).second) return;
                Change inherited = change;
                inherited.feature = feature;
                inherited.inherited = true;
                trace.changes.push_back(std::move(inherited));
            });
        }
    };
    auto remember = [](CandidateState &state, const Trace &found) {
        for (const auto &change : found.changes)
            state.origins.add(change.source, change.feature);
    };
    for (const auto &step : steps) {
        checkCancellation(cancellation);
        const bool lastStep = &step == &steps.back();
        std::vector<CandidateState> next;
        std::unordered_multimap<size_t, size_t> seen;
        std::unordered_set<const void *> storage;
        size_t bytes = 0;
        constexpr size_t frontierLimit = 128 * 1024 * 1024;
        // The last step passes no candidate on; `unappended` counts what any other step would charge.
        const size_t budgetBefore = budget.remaining;
        size_t unappended = 0;
        bool matched = false;
        auto append = [&](CandidateState state) {
            budget.step();
            const size_t hash = stateHash(state);
            auto entries = seen.equal_range(hash);
            for (auto entry = entries.first; entry != entries.second; ++entry) {
                auto &prior = next[entry->second];
                if (!(state.focus == prior.focus) || !state.items.equivalent(prior.items)) continue;
                prior.origins.merge(state.origins);
                return;
            }
            bytes += sizeof(CandidateState) + 64 + state.items.storageBytes(storage);
            if (bytes > frontierLimit) throw DiscoveryLimit{};
            seen.emplace(hash, next.size());
            next.push_back(std::move(state));
        };
        const auto &lookup = lookups[step.lookup];
        coverage.reset(lookup);
        const bool branches = std::any_of(lookup.subtables.begin(), lookup.subtables.end(),
            [](const Subtable &sub) { return sub.type >= 4 && sub.type <= 6; });
        // Branches of one stretch carry only that stretch: nothing a rule matches or looks at
        // lies beyond a separator, so the rest of the text cannot change what they find.
        auto branch = [&](SubstitutionBuffer input, const CandidateState &state) {
            Substitution matcher(lookups, gdef, input, nullptr, budget);
            for (size_t at = 0; branches && at < input.size(); ++at) {
                if (cancellation)
                    budget.poll();
                if (!(coverage[input[at].glyph] & LookupCoverage::canBranch)) continue;
                for (const auto &rule : matcher.rules(step, at, &coverage)) {
                    unsigned type = rule.subtable->type;
                    if (type != 4 && type != 5 && type != 6) continue;
                    // A branch can affect a later rule through its backtrack or
                    // lookahead even when that rule changes a different glyph.
                    if (state.focus && !state.focus->intersects(rule.scope)) continue;
                    visitRuleOutputs(lookups, gdef, input, step, at, rule, budget,
                        [&](SubstitutionBuffer items, const Trace &found) {
                            record(found, state.origins);
                            matched = true;
                            if (lastStep) {
                                unappended++;
                                return;
                            }
                            Trace difference;
                            input.recordChanges(items, difference, tagName(step.feature));
                            std::optional<Span> changed;
                            for (const auto &change : difference.changes)
                                changed = changed ? unite(*changed, change.source) : change.source;
                            if (!changed) return;
                            CandidateState candidate{std::move(items),
                                state.focus ? unite(*state.focus, *changed) : *changed, state.origins, {}};
                            remember(candidate, found);
                            append(std::move(candidate));
                        });
                }
            }
        };
        for (auto &state : states) {
            // No glyph of this candidate starts a rule of the lookup: the pass would change
            // nothing and report nothing, only charge the budget once per glyph.
            if (!state.glyphs) state.glyphs = distinct(state.items);
            if (std::none_of(state.glyphs->begin(), state.glyphs->end(),
                             [&](Glyph glyph) { return coverage[glyph] & LookupCoverage::canApply; })) {
                if (!lookup.reverse) budget.spend(state.items.size());
                if (lastStep)
                    unappended++;
                else
                    append(std::move(state));
                continue;
            }
            bool divided = false;
            if (canSplit && branches && !state.focus && state.items.size() >= splitThreshold) {
                Buffer whole = state.items.materialize();
                const uint64_t identity = state.items.nextIdentity();
                for (auto [first, last] : independentStretches(separators, whole)) {
                    divided = true;
                    bool canBranch = false;
                    for (size_t i = first; i < last && !canBranch; i++)
                        canBranch = coverage[whole[i].glyph] & LookupCoverage::canBranch;
                    if (canBranch) {
                        SubstitutionBuffer stretch(Buffer(whole.begin() + first, whole.begin() + last));
                        stretch.identityFloor(identity);
                        branch(std::move(stretch), state);
                    }
                }
            }
            if (!divided)
                branch(state.items, state);
            auto applied = state.items;
            Trace found;
            // A branch skipped the rest of an earlier lookup, so away from its own choice the
            // whole-text pass may meet glyphs no real run holds. It reports only what follows
            // from the branch: rules that read its range, and rules that read what those changed.
            std::vector<Span> reach;
            if (state.focus) reach.push_back(*state.focus);
            const bool matchedHere = Substitution(lookups, gdef, applied, &found, budget)
                                         .runStep(step, &coverage, state.focus ? &reach : nullptr);
            matched |= matchedHere;
            record(found, state.origins, state.focus ? &reach : nullptr);
            if (!state.focus) appliedBuffer = applied;
            if (!lastStep) {
                CandidateState candidate{std::move(applied), state.focus, state.origins,
                                         matchedHere ? nullptr : state.glyphs};
                remember(candidate, found);
                append(std::move(candidate));
            } else
                unappended++;
        }
        Trace::Outcome outcome{matched, budgetBefore - budget.remaining + unappended, trace.changes.size(), {}, 0};
        if (matched) {
            for (auto &state : next)
                if (!state.glyphs) state.glyphs = distinct(state.items);
            for (const auto &state : next) {
                for (Glyph glyph : *state.glyphs) collect(glyph, outcome.glyphs);
                outcome.idle += state.items.size() + 1;
            }
            for (Glyph glyph : outcome.glyphs) present[glyph] = false;
        }
        trace.outcomes.push_back(std::move(outcome));
        states = std::move(next);
    }
    buffer = appliedBuffer.materialize();
}
} // namespace
void OpenType::substitute(Buffer &buffer, const GDEF &gdef, const Settings &settings, size_t branch,
                          Trace *trace, const Cancellation *cancellation) const {
    if (positioning_)
        throw InvalidTable("positioning program used for substitution");
    substituteLookups(buffer, gdef, plan(settings, branch), trace, cancellation);
}
bool OpenType::startsRule(unsigned lookup, Glyph glyph) const {
    return lookup >= lookups_.size() || layout::startsRule(lookups_[lookup], glyph);
}
bool OpenType::makes(Glyph from, Glyph to) const {
    for (const Lookup &lookup : lookups_)
        for (const auto &sub : lookup.subtables)
            if ((sub.type == 1 || sub.type == 3) && sub.coverage.contains(from)) {
                const auto outputs = substitutionOutputs(sub, from);
                if (std::find(outputs.begin(), outputs.end(), to) != outputs.end())
                    return true;
                break; // The first subtable that covers the glyph is the one applied.
            }
    return false;
}
bool OpenType::alternatePasses(Glyph from, Glyph to, const std::vector<Glyph> &others) const {
    auto listed = [](const Lookup &lookup, Glyph glyph) -> View { // The glyph's alternates, as applied.
        for (const auto &sub : lookup.subtables)
            if (int index = sub.type == 3 ? sub.coverage.index(glyph) : -1; index >= 0)
                return substitutionSequence(sub, unsigned(index));
        return {};
    };
    for (const Lookup &lookup : lookups_) {
        const View list = listed(lookup, from);
        size_t place = 0;
        for (size_t k = 0; k < list.size() / 2 && !place; k++)
            if (list.u16(k * 2) == to)
                place = k + 1;
        if (!place)
            continue;
        bool passed = false, changed = false;
        for (Glyph other : others)
            if (const size_t reach = listed(lookup, other).size() / 2)
                (reach < place ? passed : changed) = true;
        if (passed && !changed)
            return true;
    }
    return false;
}
void OpenType::substituteLookups(Buffer &buffer, const GDEF &gdef,
                                 const std::vector<LookupStep> &steps, Trace *trace, const Cancellation *cancellation) const {
    if (positioning_)
        throw InvalidTable("positioning program used for substitution");
    checkCancellation(cancellation);
    for (auto step : steps)
        if (step.lookup >= lookups_.size())
            throw InvalidTable("lookup index outside list");
    if (trace && trace->inventory) {
        try {
            discover(lookups_, gdef, buffer, steps, *trace, cancellation, *separators_);
        } catch (const DiscoveryLimit &) {
            trace->incomplete = true;
        }
    } else {
        SubstitutionBuffer shared(buffer);
        Budget budget(buffer.size(), cancellation);
        Substitution(lookups_, gdef, shared, trace, budget).run(steps);
        buffer = shared.materialize();
    }
}
} // namespace ga::layout
