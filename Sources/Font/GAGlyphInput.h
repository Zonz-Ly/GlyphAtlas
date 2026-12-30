#import "GAGlyphSelection.h"

// Pure glyph-input payloads, selection-run validation and source-edit mapping.

NS_ASSUME_NONNULL_BEGIN

/// Prefer a non-C0/DEL mapping, keeping the first if none qualifies.
FOUNDATION_EXPORT NSNumber * _Nullable GAInputScalarForGlyph(NSArray<NSNumber *> *scalars);
/// Validate persistent or display-only GID runs and trim inherited attributes.
/// The caret disambiguates insertions beside repeated source text.
FOUNDATION_EXPORT NSArray<GAGlyphSelectionRun *> *GAValidatedSelectionRuns(
    NSMutableAttributedString *text, NSRange inputSelection, NSAttributedStringKey key,
    NSArray<NSValue *> * _Nonnull * _Nonnull changedRanges);
/// Expand a replacement to include entire overlapping runs of the given attribute.
FOUNDATION_EXPORT NSRange GAFullSelectionRange(
    NSRange range, NSAttributedString *text, NSAttributedStringKey key);
/// Metadata shared by literal replacements and display-only base selections.
FOUNDATION_EXPORT GAGlyphSelection *GAGlyphSelectionForVariant(GAGlyphVariant *variant, NSString *sourceText);
/// Reuse an unchanged glyph choice only at its exact existing range.
/// Adjacent independent choices keep distinct values.
FOUNDATION_EXPORT GAGlyphSelection *GAReuseUnchangedGlyphSelection(
    GAGlyphSelection *selection, NSAttributedString *text, NSAttributedStringKey key, NSRange range);
/// Encoded glyphs insert a scalar; unencoded sequences retain source and metadata.
/// An empty GID sequence deletes the source. nil means no valid payload.
FOUNDATION_EXPORT NSString * _Nullable GAActivationPayloadForVariant(
    GAGlyphVariant *variant, NSString *sourceText,
    GAGlyphSelection * _Nullable * _Nonnull selection);

// Edits use pre-edit UTF-16 coordinates. Replaced sources never bind elsewhere.
typedef struct {
    NSRange changed;
    NSInteger shift;
} GASourceEdit;
FOUNDATION_EXPORT GASourceEdit GASourceEditBetween(NSString * _Nullable before, NSString * _Nullable after);
FOUNDATION_EXPORT NSRange GARemapSourceRange(NSRange range, GASourceEdit edit);
FOUNDATION_EXPORT NSRange GARemapSourceRangeThroughEdits(NSRange range, NSData * _Nullable edits);

/// A source range in the current input, following exact edits until publication.
@interface GAInputSourceAnchor : NSObject
@property (nonatomic, readonly) NSRange range;
/// For gestures, keep the span of the last published layout until the next one arrives.
@property (nonatomic) NSRange displayedRange;
- (instancetype)initWithRange:(NSRange)range;
- (void)applyEdit:(GASourceEdit)edit exact:(BOOL)exact;
- (void)restoreRangeAfterCancelledComposition:(NSRange)range;
@end

typedef GAInputSourceAnchor * _Nonnull (^GADisplayedSourceTracker)(NSRange range);

NS_ASSUME_NONNULL_END
