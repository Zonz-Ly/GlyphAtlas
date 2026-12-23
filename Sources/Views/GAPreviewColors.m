#import "GAPreviewColors.h"

static BOOL GAAppearanceIsDark(NSAppearance *appearance) {
    NSString *match = [appearance bestMatchFromAppearancesWithNames:
        @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
    return [match isEqualToString:NSAppearanceNameDarkAqua];
}

static NSColor *GAAdaptiveGrayColor(NSString *name, CGFloat light, CGFloat dark) {
    return [NSColor colorWithName:name dynamicProvider:^NSColor *(NSAppearance *appearance) {
        CGFloat component = GAAppearanceIsDark(appearance) ? dark : light;
        return [NSColor colorWithSRGBRed:component green:component blue:component alpha:1.0];
    }];
}

static NSColor *GADefaultPreviewColor(GAPreviewColorRole role) {
    static NSColor *glyph, *background, *shadow;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Share the immutable providers, not an appearance's resolved colors.
        glyph = GAAdaptiveGrayColor(@"GAGlyphForeground", 0x22 / 255.0, 0xEE / 255.0);
        background = GAAdaptiveGrayColor(@"GABoundingBoxBackground", 253.0 / 255.0, 60.0 / 255.0);
        shadow = [NSColor colorWithName:@"GABoundingBoxShadow"
            dynamicProvider:^NSColor *(NSAppearance *appearance) {
                return [NSColor.blackColor colorWithAlphaComponent:GAAppearanceIsDark(appearance) ? 0.58 : 0.18];
            }];
    });
    if (role == GAPreviewColorGlyph) return glyph;
    return role == GAPreviewColorBoundingBox ? shadow : background;
}

static NSColor *GAGlyphTint(NSColor *glyph, CGFloat light, CGFloat dark) {
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *appearance) {
        return [glyph colorWithAlphaComponent:GAAppearanceIsDark(appearance) ? dark : light];
    }];
}

@implementation GAPreviewColors {
    NSMutableDictionary<NSNumber *, NSColor *> *_overrides;
    NSColor *_title, *_source, *_separator;
}
- (instancetype)init {
    self = [super init];
    if (self) _overrides = [NSMutableDictionary dictionary];
    return self;
}
- (instancetype)initWithRepresentation:(NSDictionary<NSString *, NSData *> *)representation {
    self = [self init];
    if (self) {
        for (NSInteger role = GAPreviewColorGlyph; role <= GAPreviewColorBoundingBox; role++) {
            NSData *data = representation[@(role).stringValue];
            NSColor *color = data ? [NSKeyedUnarchiver unarchivedObjectOfClass:NSColor.class
                fromData:data error:NULL] : nil;
            if (color) _overrides[@(role)] = color;
        }
    }
    return self;
}
- (NSDictionary<NSString *, NSData *> *)representation {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    [_overrides enumerateKeysAndObjectsUsingBlock:^(NSNumber *role, NSColor *color, BOOL *stop) {
        (void)stop;
        NSData *data = [NSKeyedArchiver archivedDataWithRootObject:color
            requiringSecureCoding:YES error:NULL];
        if (data) result[role.stringValue] = data;
    }];
    return result;
}
- (NSControlStateValue)systemState {
    if (_overrides.count == 0) return NSControlStateValueOn;
    return _overrides.count == 3 ? NSControlStateValueOff : NSControlStateValueMixed;
}
- (NSControlStateValue)comparisonSystemState {
    BOOL glyph = [self followsSystemForRole:GAPreviewColorGlyph];
    if (glyph != [self followsSystemForRole:GAPreviewColorBackground]) return NSControlStateValueMixed;
    return glyph ? NSControlStateValueOn : NSControlStateValueOff;
}
- (BOOL)matchesColors:(GAPreviewColors *)colors {
    return [_overrides isEqualToDictionary:colors->_overrides];
}
- (BOOL)followsSystemForRole:(GAPreviewColorRole)role {
    return _overrides[@(role)] == nil;
}
- (NSColor *)colorForRole:(GAPreviewColorRole)role {
    return _overrides[@(role)] ?: GADefaultPreviewColor(role);
}
// Match the system colors on the default palette. Each fraction is the
// distance from the background to the target divided by that to the glyph.
- (NSColor *)comparisonTitleColor {
    if (!_title) _title = GAGlyphTint([self colorForRole:GAPreviewColorGlyph], 126.0 / 219, 107.0 / 178);
    return _title;
}
- (NSColor *)comparisonSourceColor {
    if (!_source) _source = GAGlyphTint([self colorForRole:GAPreviewColorGlyph], 65.0 / 219, 48.0 / 178);
    return _source;
}
- (NSColor *)comparisonSeparatorColor {
    if (!_separator) _separator = GAGlyphTint([self colorForRole:GAPreviewColorGlyph], 26.0 / 219, 24.0 / 178);
    return _separator;
}
- (void)clearGlyphTints {
    _title = _source = _separator = nil;
}
- (void)setColor:(NSColor *)color forRole:(GAPreviewColorRole)role {
    _overrides[@(role)] = role == GAPreviewColorBoundingBox ? color : [color colorWithAlphaComponent:1.0];
    if (role == GAPreviewColorGlyph) [self clearGlyphTints];
}
- (void)applyComparisonColors:(GAPreviewColors *)colors {
    // Missing overrides restore system colors. Keep the receiving window's box color.
    _overrides[@(GAPreviewColorGlyph)] = colors->_overrides[@(GAPreviewColorGlyph)];
    _overrides[@(GAPreviewColorBackground)] = colors->_overrides[@(GAPreviewColorBackground)];
    [self clearGlyphTints];
}
- (void)followSystem {
    [_overrides removeAllObjects];
    [self clearGlyphTints];
}
@end
