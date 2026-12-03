#import "GAGlyphSelection.h"

@class GAGlyphVariant;

// Pure glyph-input payloads, selection-run validation and source-edit mapping.

NS_ASSUME_NONNULL_BEGIN

/// Prefer a non-C0/DEL mapping, keeping the first if none qualifies.
FOUNDATION_EXPORT NSNumber * _Nullable GAInputScalarForGlyph(NSArray<NSNumber *> *scalars);
/// Validate persistent GID runs and trim attributes inherited by boundary input.
/// The caret disambiguates insertions beside repeated source text.
FOUNDATION_EXPORT NSArray<GAGlyphSelectionRun *> *GASelectionRunsInAttributedText(
    NSMutableAttributedString *text, NSRange inputSelection,
    NSArray<NSValue *> * _Nonnull * _Nonnull changedRanges);
FOUNDATION_EXPORT NSArray<GAGlyphSelectionRun *> *GADisplaySelectionRunsInAttributedText(
    NSMutableAttributedString *text, NSRange inputSelection,
    NSArray<NSValue *> * _Nonnull * _Nonnull changedRanges);
FOUNDATION_EXPORT NSRange GAFullSelectionRangeCoveringRange(
    NSRange range, NSAttributedString *text);
FOUNDATION_EXPORT NSRange GAFullDisplaySelectionRangeCoveringRange(
    NSRange range, NSAttributedString *text);
/// Metadata shared by literal replacements and display-only base selections.
FOUNDATION_EXPORT GAGlyphSelection *GAGlyphSelectionForVariant(GAGlyphVariant *variant, NSString *sourceText);
/// Reuse an unchanged glyph choice, retaining its historical labels, only at
/// its exact existing range. Adjacent independent choices keep distinct values.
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
/// An imprecise edit lost a tracked range; exact source edits do not enable this recovery.
@property (nonatomic, readonly) BOOL needsRecovery;
- (instancetype)initWithRange:(NSRange)range;
- (void)applyEdit:(GASourceEdit)edit exact:(BOOL)exact;
@end

NS_ASSUME_NONNULL_END
