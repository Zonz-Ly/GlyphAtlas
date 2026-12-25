#import "GAGlyphInventory.h"

static void GAEnumerateEncodedGlyphs(CTFontRef font, void (^visit)(CGGlyph, uint32_t)) {
    CFCharacterSetRef characters = CTFontCopyCharacterSet(font);
    if (!characters) return;

    // CF's bitmap starts with the BMP. Further planes carry a one-byte plane number.
    // Use the bits to skip empty spans, retaining the native membership test and
    // mapping one scalar at a time (a following variation selector can affect a batch).
    CFDataRef bitmap = CFCharacterSetCreateBitmapRepresentation(NULL, characters);
    const uint8_t *bytes = CFDataGetBytePtr(bitmap);
    enum { planeCount = 17, planeBytes = 0x10000 / 8 };
    const uint8_t *planes[planeCount] = {bytes};
    for (CFIndex offset = planeBytes; offset + planeBytes < CFDataGetLength(bitmap); offset += 1 + planeBytes)
        if (bytes[offset] < planeCount) planes[bytes[offset]] = bytes + offset + 1;

    for (uint32_t plane = 0; plane < planeCount; plane++) {
        const uint8_t *bits = planes[plane];
        if (!bits || !CFCharacterSetHasMemberInPlane(characters, plane)) continue;
        for (uint32_t i = 0; i < planeBytes; i++) {
            for (unsigned byte = bits[i]; byte; byte &= byte - 1) {
                uint32_t scalar = (plane << 16) + i * 8 + __builtin_ctz(byte);
                if ((scalar >= 0xD800 && scalar <= 0xDFFF) ||
                    !CFCharacterSetIsLongCharacterMember(characters, scalar)) continue;
                UniChar units[2];
                CFIndex length = CFStringGetSurrogatePairForLongCharacter(scalar, units) ? 2 : 1;
                CGGlyph glyphs[2];
                if (!CTFontGetGlyphsForCharacters(font, units, glyphs, length)) continue;
                CGGlyph glyph = glyphs[0];
                if (glyph) visit(glyph, scalar);
            }
        }
    }
    CFRelease(bitmap);
    CFRelease(characters);
}

@implementation GAGlyphInventory {
    // Zero means unencoded. A single scalar is stored as scalar + 1, including U+0000.
    // UINT32_MAX refers to a list of two or more aliases.
    NSData *_encoded;
    NSDictionary<NSNumber *, NSArray<NSNumber *> *> *_aliases;
}

- (instancetype)initWithFont:(CTFontRef)font {
    if (!(self = [super init])) return nil;
    _count = (NSUInteger)CTFontGetGlyphCount(font);
    NSMutableData *storage = [NSMutableData dataWithLength:_count * sizeof(uint32_t)];
    uint32_t *encoded = storage.mutableBytes;
    _encoded = storage;
    NSMutableDictionary<NSNumber *, NSMutableArray<NSNumber *> *> *aliases = [NSMutableDictionary dictionary];
    GAEnumerateEncodedGlyphs(font, ^(CGGlyph glyph, uint32_t scalar) {
        uint32_t *slot = glyph < self->_count ? &encoded[glyph] : NULL;
        if (slot && !*slot) {
            *slot = scalar + 1;
            return;
        }
        // Preserve native mappings even for a GID outside the reported grid.
        NSMutableArray *values = aliases[@(glyph)];
        if (!values) {
            values = [NSMutableArray array];
            if (slot) {
                [values addObject:@(*slot - 1)];
                *slot = UINT32_MAX;
            }
            aliases[@(glyph)] = values;
        }
        [values addObject:@(scalar)];
    });
    NSMutableDictionary *frozen = [NSMutableDictionary dictionaryWithCapacity:aliases.count];
    for (NSNumber *glyph in aliases) frozen[glyph] = [aliases[glyph] copy];
    _aliases = frozen.copy;
    return self;
}

- (NSArray<NSNumber *> *)scalarsForGlyph:(NSNumber *)glyphID {
    NSUInteger index = glyphID.unsignedIntegerValue;
    uint32_t value = index < _count ? ((const uint32_t *)_encoded.bytes)[index] : UINT32_MAX;
    if (value == UINT32_MAX) return _aliases[glyphID] ?: @[];
    return value ? @[@(value - 1)] : @[];
}
@end
