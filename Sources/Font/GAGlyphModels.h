#import <Foundation/Foundation.h>
#import <CoreText/CoreText.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// Structural identity shared by query candidates, variants and stored choices.
/// Labels, positions, text ranges and presentation flags are separate concerns.
@protocol GAGlyphIdentityFields <NSObject>
@property(nonatomic, copy, readonly) NSArray<NSNumber *> *glyphIDs;
@property(nonatomic, copy, readonly) NSArray<NSNumber *> *markComponents;
@property(nonatomic, copy, readonly) NSArray<NSNumber *> *markLigatures;
@property(nonatomic, copy, readonly) NSArray<NSArray<NSNumber *> *> *ligatureStructures;
@end

/// Compare existing data without allocating temporary identity objects.
/// A missing operand never matches.
FOUNDATION_EXPORT BOOL GAGlyphIdentityFieldsEqual(id<GAGlyphIdentityFields> _Nullable first,
                                                 id<GAGlyphIdentityFields> _Nullable second);

/// The point size at which variants are shaped.
FOUNDATION_EXPORT const CGFloat GAFontShapingSize;

/// Hash for ordered GID arrays; callers must still compare the complete array.
FOUNDATION_EXPORT NSUInteger GAGlyphSequenceHash(NSArray<NSNumber *> *glyphIDs);

/// A small ARC-friendly owner for a CoreText font.
@interface GAFontBox : NSObject
@property (nonatomic, readonly) CTFontRef font;
@end

/// Minimal glyph inventory used by the all-glyphs grid.
@interface GAAllGlyphEntry : NSObject
@property (nonatomic, copy) NSNumber *glyphID;
@property (nonatomic, copy) NSArray<NSNumber *> *unicodeScalars;
@end

/// Immutable candidate identity; positions and mutable labels are not part of it.
@interface GAGlyphIdentity : NSObject <NSCopying, GAGlyphIdentityFields>
@property(nonatomic, copy, readonly) NSArray<NSNumber *> *glyphIDs;
@property(nonatomic, copy, readonly) NSArray<NSNumber *> *markComponents;
/// Empty retains the single-owner component representation; otherwise aligned
/// canonical owner labels distinguish different ligatures (zero means unknown).
@property(nonatomic, copy, readonly) NSArray<NSNumber *> *markLigatures;
@property(nonatomic, copy, readonly) NSArray<NSArray<NSNumber *> *> *ligatureStructures;
- (instancetype)initWithGlyphIDs:(NSArray<NSNumber *> *)glyphIDs markComponents:(NSArray<NSNumber *> *)components
                  markLigatures:(NSArray<NSNumber *> *)ligatures
             ligatureStructures:(NSArray<NSArray<NSNumber *> *> *)structures;
@end

/// A positioned sequence occupies one horizontal line. Marks need not advance.
typedef struct {
    CGFloat advance;
    NSUInteger baseIndex;
} GASequenceMetrics;

@interface GAGlyphVariant : NSObject <NSCopying, GAGlyphIdentityFields>
@property (nonatomic, strong) GAFontBox *fontBox;
@property (nonatomic, copy) NSArray<NSNumber *> *glyphIDs;
/// Known GSUB mark-to-ligature associations, aligned with glyphIDs; empty if unknown.
@property (nonatomic, copy) NSArray<NSNumber *> *markComponents;
@property (nonatomic, copy) NSArray<NSNumber *> *markLigatures;
@property (nonatomic, copy) NSArray<NSArray<NSNumber *> *> *ligatureStructures;
@property (nonatomic, readonly) GAGlyphIdentity *glyphIdentity;
/// Optional shaping origins for drawing. May be empty; drawing consumers treat
/// missing entries as CGPointZero.
@property (nonatomic, copy) NSArray<NSValue *> *positions;
@property (nonatomic) GASequenceMetrics sequenceMetrics;
@property (nonatomic, copy, readonly) NSArray<NSString *> *featureSources;
- (void)addFeatureSources:(NSArray<NSString *> *)sources;
@property (nonatomic, getter=isBase) BOOL base;
@property (nonatomic, copy) NSArray<NSNumber *> *unicodeScalars;
@property (nonatomic, copy) NSString *glyphName;
@property (nonatomic, getter=isLigature) BOOL ligature;
/// A lazy sidebar-only row, never part of a group's persistent variants.
@property (nonatomic, getter=isTemporary) BOOL temporary;
/// Produced by a query containing explicit glyph selections.
@property(nonatomic) BOOL fromGlyphSeed;
@property (nonatomic) NSRange sourceTextRange;
@end

@interface GAGlyphResolution : NSObject
@property(nonatomic, strong) GAGlyphVariant *parent;
@property(nonatomic, strong) GAGlyphVariant *variant;
@end

/// Draws a nonempty variant using the context's current drawing state.
/// Missing origins are CGPointZero; callers manage transforms, color and state.
FOUNDATION_EXPORT void GADrawGlyphVariant(GAGlyphVariant *variant, CGContextRef context);

/// The page used to place a glyph, in font units. `size` is the horizontal
/// advance × the page height; `baseline` is measured up from the page's bottom
/// edge; `ink` is the glyph's outline bounds. The height and baseline depend on
/// `usesVerticalMetrics`.
typedef struct {
    CGSize size;
    CGFloat baseline;
    CGRect ink;
} GAGlyphPage;

@interface GACharacterGroup : NSObject
@property (nonatomic, copy) NSString *text;
@property (nonatomic) NSRange textRange;
@property (nonatomic, copy) NSArray<GAGlyphVariant *> *variants;
/// YES when this group stands in for a selection run: variants.firstObject is
/// the glyph the user activated, not the glyph produced by shaping the text.
@property (nonatomic) BOOL seeded;
/// YES for a ligature group added to the display list for browsing only. It
/// overlaps existing source groups and must not be rendered as text.
@property (nonatomic) BOOL insertedLigature;
@end

/// The exact source represented by a row, including a combination's full span.
NS_INLINE NSRange GAExactGlyphSourceRange(GAGlyphVariant *variant, GACharacterGroup *group) {
    return variant.isLigature ? variant.sourceTextRange : group.textRange;
}

NS_ASSUME_NONNULL_END
