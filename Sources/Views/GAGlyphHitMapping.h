#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Native TextKit GIDs for one source span, distinct from sidebar candidates.
@interface GAGlyphLayoutRun : NSObject
@property(nonatomic) NSRange range;
@property(nonatomic, copy) NSArray<NSNumber *> *glyphIDs;
@property(nonatomic) NSRange leadingRange;
@property(nonatomic, copy, nullable) NSArray<NSNumber *> *leadingGlyphIDs;
@property(nonatomic) BOOL missing;
@end

/// Mutates fresh display-space runs into source-space runs. Preserves native
/// glyph order, atomic sources and exact .notdef component boundaries.
FOUNDATION_EXPORT NSArray<GAGlyphLayoutRun *> *GAMapDisplayRunsToSource(
    NSArray<GAGlyphLayoutRun *> *hits, NSArray<NSNumber *> *sourceIndices,
    NSArray<NSValue *> *atomicRanges, NSString *sourceText);

NS_ASSUME_NONNULL_END
