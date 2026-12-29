#pragma once
#include <algorithm>
#include <cstdint>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string>
#include <vector>

namespace ga::layout {
using Glyph = uint16_t;
using Tag = uint32_t;
constexpr Tag tag(char a, char b, char c, char d) {
    return (uint32_t(uint8_t(a)) << 24) | (uint32_t(uint8_t(b)) << 16) |
           (uint32_t(uint8_t(c)) << 8) | uint8_t(d);
}
inline Tag tag(const std::string &text) {
    return text.size() == 4 ? tag(text[0], text[1], text[2], text[3]) : 0;
}
inline std::string tagName(Tag value) {
    return {char(value >> 24), char(value >> 16), char(value >> 8), char(value)};
}

class InvalidTable final : public std::runtime_error {
  public:
    explicit InvalidTable(const std::string &message) : std::runtime_error(message) {}
};

// A relative, immutable table view. Every offset stays inside this view's owner;
// arithmetic is checked before indexing. A zero relative offset is explicitly null.
class View {
    std::shared_ptr<const std::vector<uint8_t>> owner_;
    const uint8_t *bytes_ = nullptr;
    size_t length_ = 0;
    // Kept out of line: building the message would stop every checked read from being inlined.
    [[noreturn, gnu::noinline]] void outside(size_t at, size_t count) const {
        throw InvalidTable("offset " + std::to_string(at) + " + " + std::to_string(count) +
                           " outside table size " + std::to_string(length_));
    }

  public:
    View() = default;
    explicit View(std::vector<uint8_t> bytes)
        : owner_(std::make_shared<const std::vector<uint8_t>>(std::move(bytes))),
          bytes_(owner_->data()), length_(owner_->size()) {}
    size_t size() const {
        return length_;
    }
    // Identifies a subtable among views of the same backing table.
    size_t tableOffset() const { return owner_ ? size_t(bytes_ - owner_->data()) : 0; }
    explicit operator bool() const {
        return length_ != 0;
    }
    bool contains(size_t at, size_t count) const {
        return at <= length_ && count <= length_ - at;
    }
    void require(size_t at, size_t count) const {
        if (!contains(at, count))
            outside(at, count);
    }
    uint8_t u8(size_t at) const {
        require(at, 1);
        return bytes_[at];
    }
    uint16_t u16(size_t at) const {
        require(at, 2);
        const uint8_t *p = bytes_ + at;
        return uint16_t((p[0] << 8) | p[1]);
    }
    int16_t s16(size_t at) const {
        return int16_t(u16(at));
    }
    uint32_t u24(size_t at) const {
        require(at, 3);
        const uint8_t *p = bytes_ + at;
        return (uint32_t(p[0]) << 16) | (uint32_t(p[1]) << 8) | p[2];
    }
    uint32_t u32(size_t at) const {
        require(at, 4);
        const uint8_t *p = bytes_ + at;
        return (uint32_t(p[0]) << 24) | (uint32_t(p[1]) << 16) | (uint32_t(p[2]) << 8) | p[3];
    }
    int32_t s32(size_t at) const {
        return int32_t(u32(at));
    }
    double fixed(size_t at) const {
        return s32(at) / 65536.0;
    }
    double f2dot14(size_t at) const {
        return s16(at) / 16384.0;
    }
    View at(size_t offset) const {
        require(offset, 0);
        View v = *this;
        v.bytes_ += offset;
        v.length_ -= offset;
        return v;
    }
    View slice(size_t offset, size_t count) const {
        require(offset, count);
        View v = at(offset);
        v.length_ = count;
        return v;
    }
    View offset16(size_t field) const {
        auto n = u16(field);
        return n ? at(n) : View{};
    }
    View offset32(size_t field) const {
        auto n = u32(field);
        return n ? at(n) : View{};
    }
    void array(size_t at, size_t count, size_t stride) const {
        if (!stride || at > length_ || count > (length_ - at) / stride)
            throw InvalidTable("array outside font table");
    }
};

// The first of `count` records in ascending order whose key is not below `wanted`.
template <typename Wanted, typename Key> size_t lowerBound(size_t count, Wanted wanted, Key key) {
    size_t lo = 0, hi = count;
    while (lo < hi) {
        const size_t mid = (lo + hi) / 2;
        if (key(mid) < wanted)
            lo = mid + 1;
        else
            hi = mid;
    }
    return lo;
}

// The first record found whose [first, last] range holds `value`, or `count`. Ranges are in ascending order.
template <typename Value, typename First, typename Last>
size_t findRange(size_t count, Value value, First first, Last last) {
    size_t lo = 0, hi = count;
    while (lo < hi) {
        const size_t mid = (lo + hi) / 2;
        if (value < first(mid))
            hi = mid;
        else if (value > last(mid))
            lo = mid + 1;
        else
            return mid;
    }
    return count;
}

class Coverage {
    View data_;

  public:
    Coverage() = default;
    size_t tableOffset() const { return data_.tableOffset(); }
    explicit Coverage(View data) : data_(data) {
        if (!data_)
            return;
        auto format = data_.u16(0), count = data_.u16(2);
        if (format != 1 && format != 2)
            throw InvalidTable("unknown coverage format");
        data_.array(4, count, format == 1 ? 2 : 6);
        unsigned previous, index = 0;
        for (unsigned i = 0; i < count; i++) {
            size_t p = 4 + size_t(i) * (format == 1 ? 2 : 6);
            unsigned first = data_.u16(p), last = format == 1 ? first : data_.u16(p + 2);
            // Shipping fonts repeat a glyph; only a glyph below the previous one is out of order.
            if (first > last || (i && first < previous))
                throw InvalidTable("unordered coverage ranges");
            if (format == 2 && data_.u16(p + 4) != index)
                throw InvalidTable("noncontiguous coverage indices");
            previous = last;
            index += last - first + 1;
        }
    }
    explicit operator bool() const {
        return bool(data_);
    }
    int index(Glyph glyph) const {
        if (!data_)
            return -1;
        const size_t count = data_.u16(2);
        if (data_.u16(0) == 1) {
            auto listed = [&](size_t i) { return data_.u16(4 + i * 2); };
            const size_t found = findRange(count, glyph, listed, listed);
            return found < count ? int(found) : -1;
        }
        const size_t found = findRange(count, glyph, [&](size_t i) { return data_.u16(4 + i * 6); },
                                       [&](size_t i) { return data_.u16(6 + i * 6); });
        return found < count ? data_.u16(8 + found * 6) + glyph - data_.u16(4 + found * 6) : -1;
    }
    bool contains(Glyph glyph) const {
        return index(glyph) >= 0;
    }
    std::optional<Glyph> singleGlyph() const {
        if (!data_ || data_.u16(2) != 1)
            return {};
        Glyph glyph = data_.u16(4);
        if (data_.u16(0) == 2 && data_.u16(6) != glyph)
            return {};
        return glyph;
    }
    std::vector<Glyph> glyphs() const {
        std::vector<Glyph> result;
        if (!data_)
            return result;
        auto format = data_.u16(0), count = data_.u16(2);
        size_t size = count;
        if (format == 2 && count) {
            // Validated coverage indices are contiguous, so the last range gives the total.
            size_t last = 4 + size_t(count - 1) * 6;
            size = size_t(data_.u16(last + 4)) + data_.u16(last + 2) - data_.u16(last) + 1;
        }
        result.reserve(size);
        for (unsigned i = 0; i < count; i++) {
            if (format == 1)
                result.push_back(data_.u16(4 + i * 2));
            else {
                size_t p = 4 + i * 6;
                unsigned first = data_.u16(p), last = data_.u16(p + 2);
                for (unsigned g = first; g <= last; g++)
                    result.push_back(Glyph(g));
            }
        }
        return result;
    }
};
class ClassDef {
    View data_;

  public:
    ClassDef() = default;
    size_t tableOffset() const { return data_.tableOffset(); }
    explicit ClassDef(View data) : data_(data) {
        if (!data_)
            return;
        auto format = data_.u16(0);
        if (format == 1)
            data_.array(6, data_.u16(4), 2);
        else if (format == 2) {
            unsigned count = data_.u16(2);
            data_.array(4, count, 6);
            unsigned previous, previousClass;
            for (unsigned i = 0; i < count; i++) {
                size_t p = 4 + size_t(i) * 6;
                unsigned first = data_.u16(p), last = data_.u16(p + 2), value = data_.u16(p + 4);
                // Shipping fonts start a range on the last glyph of the previous one, in the same class.
                if (first > last ||
                    (i && (first < previous || (first == previous && value != previousClass))))
                    throw InvalidTable("unordered class ranges");
                previous = last;
                previousClass = value;
            }
        } else
            throw InvalidTable("unknown class definition format");
    }
    unsigned get(Glyph glyph) const {
        if (!data_)
            return 0;
        if (data_.u16(0) == 1) {
            unsigned first = data_.u16(2), count = data_.u16(4);
            return glyph >= first && glyph - first < count ? data_.u16(6 + (glyph - first) * 2) : 0;
        }
        const size_t count = data_.u16(2);
        const size_t found = findRange(count, glyph, [&](size_t i) { return data_.u16(4 + i * 6); },
                                       [&](size_t i) { return data_.u16(6 + i * 6); });
        return found < count ? data_.u16(8 + found * 6) : 0;
    }
};
} // namespace ga::layout
