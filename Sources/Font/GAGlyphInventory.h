#import <CoreText/CoreText.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The complete grid is the range [0, count), including unencoded glyphs.
/// Coordinate changes share the same immutable reverse character mapping.
@interface GAGlyphInventory : NSObject
@property (nonatomic, readonly) NSUInteger count;
- (instancetype)initWithFont:(CTFontRef)font;
- (NSArray<NSNumber *> *)scalarsForGlyph:(NSNumber *)glyphID;
@end

NS_ASSUME_NONNULL_END
