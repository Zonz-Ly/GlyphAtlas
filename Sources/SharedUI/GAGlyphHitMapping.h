#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Native TextKit GIDs for one source span, distinct from sidebar candidates.
@interface GAGlyphLayoutRun : NSObject
@property (nonatomic) NSRange range;
@property (nonatomic, copy) NSArray<NSNumber *> *glyphIDs;
@property (nonatomic) NSRange leadingRange;
/// Uses the full glyph list unless a merged hit has a distinct leading component.
@property (nonatomic, copy) NSArray<NSNumber *> *leadingGlyphIDs;
@property (nonatomic, readonly) BOOL missing;
@end

/// Mutates fresh display-space runs into source-space runs. Preserves native
/// glyph order, atomic sources and exact .notdef component boundaries.
/// A nil or empty map means that display and source UTF-16 offsets coincide.
FOUNDATION_EXPORT NSArray<GAGlyphLayoutRun *> *GAMapDisplayRunsToSource(
    NSArray<GAGlyphLayoutRun *> *hits, NSArray<NSNumber *> * _Nullable sourceIndices,
    NSArray<NSValue *> *atomicRanges, NSString *sourceText);

/// Source-mapped hits are disjoint and in logical order.
FOUNDATION_EXPORT NSRange GAGlyphHitIndexes(NSArray<GAGlyphLayoutRun *> *hits, NSRange source);
FOUNDATION_EXPORT GAGlyphLayoutRun * _Nullable GAUniqueGlyphHit(
    NSArray<GAGlyphLayoutRun *> *hits, NSRange source);

NS_ASSUME_NONNULL_END
