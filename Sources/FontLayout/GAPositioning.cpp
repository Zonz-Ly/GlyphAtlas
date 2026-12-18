#include "GAOpenType.h"
#include "GAAAT.h"
#include "GAVariation.h"
#include <array>
#include <cmath>

// OpenType positioning.

namespace ga::layout {
namespace {
double positioningDelta(View device, const GDEF &gdef, const Metrics &metrics) {
    if (!device) return 0;
    return metrics.deviceDelta ? metrics.deviceDelta(device)
                               : deviceDelta(device, gdef.variations, metrics.normalized);
}
size_t valueSize(unsigned format) {
    if (format & 0xff00)
        throw InvalidTable("reserved positioning value bits");
    return size_t(__builtin_popcount(format)) * 2;
}
Point valueRecord(Item &item, View parent, size_t at, unsigned format, const GDEF &gdef,
                 const Metrics &metrics, bool vertical) {
    double value[4] = {};
    parent.require(at, valueSize(format));
    for (unsigned bit = 0; bit < 8; bit++)
        if (format & (1u << bit)) {
            if (bit < 4)
                value[bit] += parent.s16(at);
            else if (metrics.variationCoordinatesValid)
                value[bit - 4] +=
                    positioningDelta(parent.offset16(at), gdef, metrics);
            at += 2;
        }
    item.xOffset += value[0];
    item.yOffset += value[1];
    if (vertical)
        item.yAdvance -= value[3];
    else
        item.xAdvance += value[2];
    return {value[0], value[1]};
}
std::optional<Point> anchor(View table, const GDEF &gdef, const Metrics &metrics) {
    if (!table)
        return {};
    unsigned format = table.u16(0);
    if (format < 1 || format > 3)
        throw InvalidTable("unknown anchor format");
    Point p{double(table.s16(2)), double(table.s16(4))};
    if (format == 2)
        table.require(6, 2); // Contour indices are only needed for grid fitting.
    if (format == 3 && metrics.variationCoordinatesValid) {
        p.x += positioningDelta(table.offset16(6), gdef, metrics);
        p.y += positioningDelta(table.offset16(8), gdef, metrics);
    }
    return p;
}
struct Attachment {
    size_t parent;
    Point delta;
    bool cursive;
    Point placementAfter;
};
struct PositionResult {
    bool matched = false;
    size_t next = 0;
};
class Positioning {
    const std::vector<Lookup> &lookups_;
    const GDEF &gdef_;
    const Metrics &metrics_;
    const Settings &settings_;
    Buffer &buffer_;
    Budget budget_;
    std::map<size_t, Attachment> attachments_;
    std::vector<Point> pens_;
    std::set<std::pair<unsigned, size_t>> active_;
    double &minorOffset(size_t index) {
        return settings_.vertical ? buffer_[index].xOffset : buffer_[index].yOffset;
    }
    void attachCursive(size_t child, size_t parent, Point delta) {
        // Reverse the child's old cursive chain before choosing its new root.
        // Clear edges while walking so even a malformed cycle terminates.
        std::vector<std::pair<size_t, Attachment>> chain;
        size_t current = child;
        for (;;) {
            budget_.poll();
            auto old = attachments_.find(current);
            if (old == attachments_.end() || !old->second.cursive) break;
            Attachment attachment = old->second;
            attachments_.erase(old);
            if (attachment.parent == parent) break;
            chain.emplace_back(current, attachment);
            current = attachment.parent;
        }
        for (auto i = chain.rbegin(); i != chain.rend(); ++i) {
            budget_.poll();
            const auto &old = i->second;
            minorOffset(old.parent) = -minorOffset(i->first);
            attachments_[old.parent] = {i->first, {-old.delta.x, -old.delta.y}, true, {}};
        }
        // Anchor alignment replaces earlier placement on the cross-stream axis.
        // Later ValueRecords continue to accumulate in this offset as before.
        minorOffset(child) = 0;
        attachments_[child] = {parent, delta, true, {}};
        auto back = attachments_.find(parent);
        if (back != attachments_.end() && back->second.parent == child) {
            attachments_.erase(back);
            minorOffset(parent) = 0;
        }
    }
    void adjustValue(size_t index, View parent, size_t at, unsigned format) {
        Point delta = valueRecord(buffer_[index], parent, at, format, gdef_, metrics_, settings_.vertical);
        auto attachment = attachments_.find(index);
        if (attachment != attachments_.end() && !attachment->second.cursive) {
            attachment->second.placementAfter.x += delta.x;
            attachment->second.placementAfter.y += delta.y;
        }
    }
    std::optional<size_t> next(size_t at, const Lookup &lookup) {
        for (size_t i = at + 1; i < buffer_.size(); i++) {
            budget_.poll();
            if (accepts(gdef_, lookup, buffer_[i]))
                return i;
        }
        return {};
    }
    PositionResult pair(const Subtable &sub, const Lookup &lookup, size_t at) {
        auto second = next(at, lookup);
        if (!second)
            return {};
        View d = sub.data;
        int ci = sub.coverage.index(buffer_[at].glyph);
        if (ci < 0)
            return {};
        unsigned f1 = d.u16(4), f2 = d.u16(6);
        size_t size1 = valueSize(f1), size2 = valueSize(f2);
        unsigned format = d.u16(0);
        if (format == 1) {
            if (unsigned(ci) >= d.u16(8))
                return {};
            View set = d.offset16(10 + ci * 2);
            unsigned count = set.u16(0);
            size_t stride = 2 + size1 + size2;
            set.array(2, count, stride);
            size_t lo = 0, hi = count;
            Glyph wanted = buffer_[*second].glyph;
            while (lo < hi) {
                size_t mid = (lo + hi) / 2, p = 2 + mid * stride;
                Glyph g = set.u16(p);
                if (g < wanted)
                    lo = mid + 1;
                else
                    hi = mid;
            }
            if (lo >= count || set.u16(2 + lo * stride) != wanted)
                return {};
            size_t p = 4 + lo * stride;
            adjustValue(at, set, p, f1);
            adjustValue(*second, set, p + size1, f2);
        } else if (format == 2) {
            auto classes = sub.positioningTables->classes();
            unsigned c1 = classes.first.get(buffer_[at].glyph),
                     c2 = classes.second.get(buffer_[*second].glyph), n1 = d.u16(12),
                     n2 = d.u16(14);
            if (c1 >= n1 || c2 >= n2)
                return {};
            size_t p = 16 + (size_t(c1) * n2 + c2) * (size1 + size2);
            adjustValue(at, d, p, f1);
            adjustValue(*second, d, p + size1, f2);
        } else
            throw InvalidTable("unknown pair positioning format");
        return {true, f2 ? *second + 1 : at + 1};
    }
    PositionResult cursive(const Subtable &sub, const Lookup &lookup, size_t at) {
        auto second = next(at, lookup);
        if (!second)
            return {};
        View d = sub.data;
        if (d.u16(0) != 1)
            throw InvalidTable("unknown cursive format");
        int a = sub.coverage.index(buffer_[at].glyph),
            b = sub.coverage.index(buffer_[*second].glyph);
        if (a < 0 || b < 0 || unsigned(a) >= d.u16(4) || unsigned(b) >= d.u16(4))
            return {};
        auto exit = anchor(d.offset16(8 + a * 4), gdef_, metrics_),
             entry = anchor(d.offset16(6 + b * 4), gdef_, metrics_);
        if (!exit || !entry)
            return {};
        auto &first = buffer_[at];
        auto &last = buffer_[*second];
        if (settings_.vertical) {
            double firstY = exit->y + first.yOffset, secondY = entry->y + last.yOffset;
            if (!settings_.rtl) {
                first.yAdvance = firstY;
                last.yAdvance -= secondY;
                last.yOffset -= secondY;
            } else {
                first.yAdvance -= firstY;
                first.yOffset -= firstY;
                last.yAdvance = secondY;
            }
        } else if (!settings_.rtl) {
            first.xAdvance = exit->x + first.xOffset;
            double delta = entry->x + last.xOffset;
            last.xAdvance -= delta;
            last.xOffset -= delta;
        } else {
            double delta = exit->x + first.xOffset;
            first.xAdvance -= delta;
            first.xOffset -= delta;
            last.xAdvance = entry->x + last.xOffset;
        }
        if (lookup.flags & 1)
            attachCursive(at, *second, {entry->x - exit->x, entry->y - exit->y});
        else
            attachCursive(*second, at, {exit->x - entry->x, exit->y - entry->y});
        return {true, at + 1};
    }
    PositionResult mark(const Subtable &sub, const Lookup &lookup, size_t at) {
        View d = sub.data;
        if (d.u16(0) != 1)
            throw InvalidTable("unknown mark positioning format");
        int ci = sub.coverage.index(buffer_[at].glyph);
        if (ci < 0)
            return {};
        const Coverage &targets = sub.positioningTables->coverage();
        unsigned classes = d.u16(6);
        View marks = d.offset16(8);
        if (unsigned(ci) >= marks.u16(0))
            return {};
        unsigned markClass = marks.u16(2 + ci * 4);
        if (markClass >= classes)
            return {};
        auto markAnchor = anchor(marks.offset16(4 + ci * 4), gdef_, metrics_);
        if (!markAnchor)
            return {};
        std::optional<size_t> parent;
        for (size_t p = at; p > 0;) {
            budget_.poll();
            p--;
            unsigned glyphClass = gdef_.glyphClasses.get(buffer_[p].glyph);
            if (sub.type == 6) {
                if (glyphClass != 3)
                    break;
                // Parent search keeps mark filtering, but never crosses a
                // non-mark boundary because of IgnoreBase/IgnoreLigatures.
                if (!gdef_.included(buffer_[p].glyph, lookup.flags & ~0x000eu, lookup.markSet))
                    continue;
            } else if (glyphClass == 3)
                continue;
            if (targets.contains(buffer_[p].glyph))
                parent = p;
            break;
        }
        if (!parent)
            return {};
        if (sub.type == 6) {
            const auto &mark = buffer_[at], &base = buffer_[*parent];
            if (mark.component >= 0 && base.component >= 0 &&
                (mark.component != base.component ||
                 (mark.ligatureIdentity && base.ligatureIdentity &&
                  mark.ligatureIdentity != base.ligatureIdentity))) return {};
        }
        int targetIndex = targets.index(buffer_[*parent].glyph);
        View array = d.offset16(10);
        std::optional<Point> base;
        if (unsigned(targetIndex) >= array.u16(0))
            return {};
        if (sub.type == 5) {
            View ligature = array.offset16(2 + targetIndex * 2);
            unsigned components = ligature.u16(0);
            if (!components)
                return {};
            unsigned component =
                buffer_[at].component >= 0 ? unsigned(buffer_[at].component) : components - 1;
            component = std::min(component, components - 1);
            base = anchor(ligature.offset16(2 + (size_t(component) * classes + markClass) * 2),
                          gdef_, metrics_);
        } else
            base = anchor(array.offset16(2 + (size_t(targetIndex) * classes + markClass) * 2),
                          gdef_, metrics_);
        if (!base)
            return {};
        attachments_[at] = {*parent, {base->x - markAnchor->x, base->y - markAnchor->y}, false, {}};
        return {true, at + 1};
    }
    PositionResult subtable(const Subtable &sub, const Lookup &lookup, size_t at) {
        View d = sub.data;
        if (sub.type == 1) {
            int ci = sub.coverage.index(buffer_[at].glyph);
            if (ci < 0)
                return {};
            unsigned format = d.u16(0), valueFormat = d.u16(4);
            size_t p = 6;
            if (format == 2) {
                if (unsigned(ci) >= d.u16(6))
                    return {};
                p = 8 + size_t(ci) * valueSize(valueFormat);
            } else if (format != 1)
                throw InvalidTable("unknown single positioning format");
            adjustValue(at, d, p, valueFormat);
            return {true, at + 1};
        }
        if (sub.type == 2)
            return pair(sub, lookup, at);
        if (sub.type == 3)
            return cursive(sub, lookup, at);
        if (sub.type >= 4 && sub.type <= 6)
            return mark(sub, lookup, at);
        auto candidates = sub.starts.find(buffer_[at].glyph);
        if (candidates == sub.starts.end())
            return {};
        for (unsigned pi : candidates->second) {
            budget_.step();
            const auto &pattern = sub.patterns[pi];
            auto positions = match(pattern, buffer_, at, gdef_, lookup, nullptr, &budget_);
            if (!positions)
                continue;
            size_t end = positions->back() + 1;
            for (auto record : pattern.actions) {
                budget_.poll();
                if (record.sequence < positions->size()) {
                    auto nested = apply(record.lookup, (*positions)[record.sequence]);
                    if (nested.matched)
                        end = std::max(end, nested.next);
                }
            }
            return {true, end};
        }
        return {};
    }
    PositionResult apply(unsigned index, size_t at) {
        budget_.step();
        if (index >= lookups_.size() || at >= buffer_.size() || active_.size() >= 64 ||
            !active_.insert({index, at}).second)
            return {};
        const auto &lookup = lookups_[index];
        PositionResult result;
        if (accepts(gdef_, lookup, buffer_[at]))
            for (const auto &sub : lookup.subtables) {
                budget_.poll();
                result = subtable(sub, lookup, at);
                if (result.matched)
                    break;
            }
        active_.erase({index, at});
        return result;
    }
    Point pen(size_t index) {
        if (!settings_.rtl)
            return pens_[index];
        Point p;
        // Each RTL suffix originally sums forwards. Retain that order rather
        // than changing floating-point results with a backwards suffix sum.
        for (size_t i = index + 1; i < buffer_.size(); i++) {
            budget_.poll();
            p.x += buffer_[i].xAdvance;
            p.y += buffer_[i].yAdvance;
        }
        return p;
    }
    void resolve(size_t index, std::set<size_t> &path, std::set<size_t> &done) {
        // Save frames explicitly so valid long chains do not grow the call stack.
        std::vector<std::pair<size_t, Attachment>> pending;
        for (;;) {
            budget_.poll();
            if (done.count(index))
                break;
            auto found = attachments_.find(index);
            if (found == attachments_.end())
                break;
            if (!path.insert(index).second) {
                attachments_.erase(index);
                break;
            }
            pending.emplace_back(index, found->second);
            index = found->second.parent;
        }
        // Retain parent-first arithmetic, including frames saved before a cycle.
        for (auto cursor = pending.rbegin(); cursor != pending.rend(); ++cursor) {
            budget_.poll();
            size_t index = cursor->first;
            const auto &attachment = cursor->second;
            auto &item = buffer_[index];
            const auto &parent = buffer_[attachment.parent];
            if (attachment.cursive) {
                if (settings_.vertical)
                    item.xOffset += parent.xOffset + attachment.delta.x;
                else
                    item.yOffset += parent.yOffset + attachment.delta.y;
            } else {
                auto p = pen(index), base = pen(attachment.parent);
                item.xOffset = base.x + parent.xOffset + attachment.delta.x - p.x;
                item.yOffset = base.y + parent.yOffset + attachment.delta.y - p.y;
                // A new attachment discards earlier placement. Only adjustments
                // recorded after this attachment survive the deferred resolution.
                if (attachment.placementAfter.x) item.xOffset += attachment.placementAfter.x;
                if (attachment.placementAfter.y) item.yOffset += attachment.placementAfter.y;
            }
            path.erase(index);
            done.insert(index);
        }
    }

  public:
    Positioning(const std::vector<Lookup> &lookups, const GDEF &gdef, const Settings &settings,
                const Metrics &metrics, Buffer &buffer, const Cancellation *cancellation)
        : lookups_(lookups), gdef_(gdef), metrics_(metrics), settings_(settings), buffer_(buffer),
          budget_(buffer.size(), cancellation) {}
    void run(const std::vector<LookupStep> &plan, const Kerning *fallback, bool gpos) {
        setNominalPositions(buffer_, metrics_, settings_.vertical, budget_.cancellation);
        if (!gpos)
            zeroMarkAdvances(buffer_, gdef_, settings_.script, false, budget_.cancellation);
        if (fallback) {
            Buffer before = buffer_;
            try { fallback->position(buffer_, settings_, gdef_, metrics_, budget_.cancellation); }
            catch (const InvalidTable &) { buffer_ = std::move(before); }
        }
        for (auto step : plan)
            for (size_t i = 0; i < buffer_.size();) {
                auto result = apply(step.lookup, i);
                i = result.matched ? result.next : i + 1;
            }
        if (gpos)
            zeroMarkAdvances(buffer_, gdef_, settings_.script, true, budget_.cancellation);
        std::set<size_t> done, path;
        std::vector<size_t> keys;
        size_t penCount = 0;
        for (const auto &entry : attachments_) {
            budget_.poll();
            keys.push_back(entry.first);
            if (!entry.second.cursive)
                penCount = std::max(penCount, std::max(entry.first, entry.second.parent) + 1);
        }
        // Advances are final; resolve changes offsets only. Stop at the last
        // required pen so a lone early mark does not scan the remaining text.
        if (!settings_.rtl && penCount) {
            pens_.reserve(penCount);
            Point p;
            for (size_t i = 0; i < penCount; i++) {
                budget_.poll();
                pens_.push_back(p);
                p.x += buffer_[i].xAdvance;
                p.y += buffer_[i].yAdvance;
            }
        }
        for (size_t index : keys)
            resolve(index, path, done);
    }
};
} // namespace
bool OpenType::position(Buffer &buffer, const GDEF &gdef, const Settings &settings,
                        const Metrics &metrics, size_t branch, const Kerning *fallback,
                        const Cancellation *cancellation) const {
    checkCancellation(cancellation);
    if (!positioning_)
        throw InvalidTable("substitution program used for positioning");
    bool ownsKerning;
    auto steps = buildPlan(settings, branch, &ownsKerning);
    Positioning(lookups_, gdef, settings, metrics, buffer, cancellation)
        .run(steps, ownsKerning ? nullptr : fallback, bool(data_));
    checkCancellation(cancellation);
    return ownsKerning;
}
void zeroMarkAdvances(Buffer &buffer, const GDEF &gdef, Tag script, bool gpos,
                      const Cancellation *cancellation) {
    static constexpr Tag keeping[] = {
        tag('d', 'e', 'v', 'a'), tag('d', 'e', 'v', '2'), tag('d', 'e', 'v', '3'),
        tag('b', 'e', 'n', 'g'), tag('b', 'n', 'g', '2'), tag('g', 'u', 'r', 'u'),
        tag('g', 'u', 'r', '2'), tag('g', 'u', 'j', 'r'), tag('g', 'j', 'r', '2'),
        tag('o', 'r', 'y', 'a'), tag('o', 'r', 'y', '2'), tag('t', 'a', 'm', 'l'),
        tag('t', 'm', 'l', '2'), tag('t', 'e', 'l', 'u'), tag('t', 'e', 'l', '2'),
        tag('k', 'n', 'd', 'a'), tag('k', 'n', 'd', '2'), tag('m', 'l', 'y', 'm'),
        tag('m', 'l', 'm', '2'), tag('s', 'i', 'n', 'h'), tag('k', 'h', 'm', 'r'),
    };
    static constexpr Tag fallback[] = {
        tag('D', 'F', 'L', 'T'), tag('l', 'a', 't', 'n'), tag('g', 'r', 'e', 'k'),
        tag('c', 'y', 'r', 'l'), tag('a', 'r', 'a', 'b'), tag('h', 'a', 'n', 'i'),
        tag('k', 'a', 'n', 'a'), tag('e', 't', 'h', 'i'),
    };
    if (gpos ? std::find(std::begin(keeping), std::end(keeping), script) != std::end(keeping)
             : std::find(std::begin(fallback), std::end(fallback), script) == std::end(fallback))
        return;
    Budget polling(buffer.size(), cancellation);
    for (auto &item : buffer) {
        polling.poll();
        if (gdef.glyphClasses.get(item.glyph) == 3)
            item.xAdvance = item.yAdvance = 0;
    }
}
} // namespace ga::layout

// Legacy kern/kerx positioning.

namespace ga::layout {
namespace {
std::optional<double> pair(View body, Glyph first, Glyph second, bool extended) {
    unsigned count = extended ? body.u32(0) : body.u16(0);
    size_t start = extended ? 16 : 8;
    body.array(start, count, 6);
    uint32_t key = (uint32_t(first) << 16) | second;
    size_t lo = 0, hi = count;
    while (lo < hi) {
        size_t mid = (lo + hi) / 2, p = start + mid * 6;
        uint32_t found = body.u32(p);
        if (found < key)
            lo = mid + 1;
        else
            hi = mid;
    }
    return lo < count && body.u32(start + lo * 6) == key
               ? std::optional<double>(body.s16(start + lo * 6 + 4))
               : std::nullopt;
}
unsigned classicClass(View table, size_t offset, Glyph glyph, unsigned fallback = 0) {
    unsigned first = table.u16(offset), count = table.u16(offset + 2);
    return glyph >= first && glyph - first < count
               ? table.u16(offset + 4 + size_t(glyph - first) * 2)
               : fallback;
}
using KerningDeltas = std::vector<std::array<double, 4>>;
void adjust(Buffer &buffer, KerningDeltas &deltas, size_t first, size_t second, double value, bool vertical, bool cross,
            bool overrideValue) {
    auto &a = buffer[first];
    auto &b = buffer[second];
    double &target =
        cross ? (vertical ? b.xOffset : b.yOffset) : (vertical ? a.yAdvance : a.xAdvance);
    double &previous = deltas[cross ? second : first][cross ? (vertical ? 2 : 3) : (vertical ? 1 : 0)];
    if (cross && value == -32768) {
        target -= previous;
        previous = 0;
        return;
    }
    if (vertical && !cross)
        value = -value;
    if (overrideValue) {
        target += value - previous;
        previous = value;
    } else {
        target += value;
        previous += value;
    }
}
// Scalar of one gvar shared tuple (a peak without an intermediate region) at
// this instance. Unknown coordinates take the static path: no variation.
double sharedTupleScalar(View gvar, unsigned tuple, const Metrics &metrics) {
    if (!metrics.variationCoordinatesValid)
        return 0;
    unsigned axes = gvar.u16(4);
    if (tuple >= gvar.u16(6) || axes != metrics.normalized.size())
        throw InvalidTable("kerning tuple outside gvar");
    View peaks = gvar.at(gvar.u32(8) + size_t(tuple) * axes * 2);
    double scalar = 1;
    for (unsigned axis = 0; axis < axes; axis++) {
        double peak = peaks.f2dot14(axis * 2), value = metrics.normalized[axis];
        if (peak == 0)
            continue;
        if (value == 0 || (value < 0) != (peak < 0) || std::abs(value) > std::abs(peak))
            return 0;
        scalar *= value / peak;
    }
    return scalar;
}
void table(View table, bool extended, View gvar, Buffer &buffer, const Settings &settings, const GDEF &gdef,
           const Metrics &metrics, KerningDeltas &deltas, Budget &budget) {
    if (!table)
        return;
    bool apple = extended || table.u16(0) != 0;
    unsigned count = apple ? table.u32(4) : table.u16(2);
    size_t at = apple ? 8 : 4;
    for (unsigned si = 0; si < count; si++) {
        budget.poll();
        View rest = table.at(at);
        unsigned header = extended ? 12 : apple ? 8 : 6;
        size_t size = extended || apple ? rest.u32(0) : rest.u16(2);
        if (size < header)
            throw InvalidTable("short kerning subtable");
        View sub = rest.slice(0, size), body = sub.at(header);
        at += size;
        uint32_t coverage = extended ? sub.u32(4) : sub.u16(4);
        unsigned format = extended || apple ? coverage & 255 : coverage >> 8;
        bool vertical = extended ? coverage & 0x80000000
                        : apple  ? coverage & 0x8000
                                 : !(coverage & 1),
             cross = extended ? coverage & 0x40000000
                     : apple  ? coverage & 0x4000
                              : coverage & 4;
        if (vertical != settings.vertical)
            continue;
        if (!apple && (coverage & 2))
            continue;
        bool overrideValue = !apple && (coverage & 8);
        if (extended && (coverage & 0x20000000))
            throw InvalidTable("unsupported kerx variation subtable");
        // An Apple kern variation subtable adds its values scaled by the tuple
        // and truncated toward zero, as CoreText does.
        double scale = 1;
        if (apple && !extended && (coverage & 0x2000)) {
            scale = sharedTupleScalar(gvar, sub.u16(6), metrics);
            if (scale == 0)
                continue;
        }
        for (size_t i = 0; i < buffer.size(); i++) {
            budget.poll();
            if (gdef.glyphClasses.get(buffer[i].glyph) == 3)
                continue;
            size_t j = i + 1;
            while (j < buffer.size() && gdef.glyphClasses.get(buffer[j].glyph) == 3) {
                budget.poll();
                j++;
            }
            if (j >= buffer.size())
                break;
            std::optional<double> value;
            if (format == 0)
                value = pair(body, buffer[i].glyph, buffer[j].glyph, extended);
            else if (format == 2) {
                unsigned row = extended ? body.u32(0) : body.u16(0),
                         left = extended ? body.u32(4) : body.u16(2),
                         right = extended ? body.u32(8) : body.u16(4),
                         array = extended ? body.u32(12) : body.u16(6);
                if (!row)
                    throw InvalidTable("zero kerning row width");
                unsigned a = extended
                                 ? unsigned(aatLookup(sub.at(left), buffer[i].glyph).value_or(0))
                                 : classicClass(sub, left, buffer[i].glyph, array);
                unsigned b = extended
                                 ? unsigned(aatLookup(sub.at(right), buffer[j].glyph).value_or(0))
                                 : classicClass(sub, right, buffer[j].glyph);
                value = sub.s16(extended ? array + size_t(a) + b : size_t(a) + b);
            } else if (format == 3 && !extended) {
                unsigned glyphs = body.u16(0), values = body.u8(2), left = body.u8(3),
                         right = body.u8(4);
                size_t leftAt = 6 + values * 2, rightAt = leftAt + glyphs,
                       indexAt = rightAt + glyphs;
                if (buffer[i].glyph >= glyphs || buffer[j].glyph >= glyphs)
                    continue;
                unsigned a = body.u8(leftAt + buffer[i].glyph),
                         b = body.u8(rightAt + buffer[j].glyph);
                if (a >= left || b >= right)
                    throw InvalidTable("kerning class exceeds matrix");
                unsigned index = body.u8(indexAt + size_t(a) * right + b);
                if (index >= values)
                    throw InvalidTable("kerning value outside list");
                value = body.s16(6 + index * 2);
            } else
                throw InvalidTable("unsupported kerning subtable format");
            if (value)
                adjust(buffer, deltas, i, j, std::trunc(*value * scale), vertical, cross, overrideValue);
        }
    }
}
} // namespace
bool Kerning::readsWholeKerx() const {
    try {
        unsigned count = kerx_ ? kerx_.u32(4) : 0;
        size_t at = 8;
        for (unsigned i = 0; i < count; i++) {
            View sub = kerx_.at(at);
            size_t size = sub.u32(0);
            uint32_t coverage = sub.u32(4);
            unsigned format = coverage & 255;
            if (size < 12 || (format != 0 && format != 2) || (coverage & 0x20000000))
                return false;
            at += size;
        }
        return count > 0;
    } catch (const InvalidTable &) {
        return false;
    }
}
bool Kerning::needsSharedTuples() const {
    try {
        if (kerx_ || !kern_ || kern_.u16(0) == 0)
            return false;
        size_t at = 8;
        for (unsigned i = 0, count = kern_.u32(4); i < count; i++) {
            View sub = kern_.at(at);
            size_t size = sub.u32(0);
            if (size < 8)
                return false;
            if (sub.u16(4) & 0x2000)
                return true;
            at += size;
        }
    } catch (const InvalidTable &) {
    }
    return false;
}
void Kerning::position(Buffer &buffer, const Settings &settings, const GDEF &gdef, const Metrics &metrics,
                       const Cancellation *cancellation) const {
    checkCancellation(cancellation);
    if (!kern_ && !kerx_) return;
    auto kern = settings.features.find(tag('k', 'e', 'r', 'n'));
    if (kern != settings.features.end() && !kern->second)
        return;
    KerningDeltas deltas(buffer.size());
    Budget budget(buffer.size(), cancellation);
    if (kerx_)
        table(kerx_, true, gvar_, buffer, settings, gdef, metrics, deltas, budget);
    else
        table(kern_, false, gvar_, buffer, settings, gdef, metrics, deltas, budget);
    checkCancellation(cancellation);
}
} // namespace ga::layout
