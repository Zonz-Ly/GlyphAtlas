#import <AppKit/AppKit.h>
#import "GAGlyphHitMapping.h"

@class GAFontBox;

NS_ASSUME_NONNULL_BEGIN

typedef NS_OPTIONS(NSUInteger, GATextDecorations) {
    GATextDecorationUnderline = 1 << 0,
    GATextDecorationStrikethrough = 1 << 1,
    GATextDecorationOutline = 1 << 2,
};

/// Both previews use the same native TextKit 2 runs, including repaired .notdef glyphs.
FOUNDATION_EXPORT void GAConfigureGlyphTextView(NSTextView *view);
FOUNDATION_EXPORT void GASetGlyphTextColor(NSTextView *view, NSColor *color);
FOUNDATION_EXPORT NSMutableDictionary<NSAttributedStringKey, id> *GAPreviewTextStyle(
    NSParagraphStyle *paragraph, GATextDecorations decorations);

/// Read the vertical face at the current size and variation coordinates.
FOUNDATION_EXPORT void GAReadVerticalMetrics(CTFontRef font, CGFloat *ascent, CGFloat * _Nullable descent);
FOUNDATION_EXPORT NSPoint GALineBaselineOrigin(NSTextLayoutFragment *fragment, NSTextLineFragment *line);

/// Find the native line and optionally its glyph anchor. Excludes a trailing empty line.
FOUNDATION_EXPORT NSTextLineFragment * _Nullable GALineAtLocation(NSTextLayoutManager *layout,
    id<NSTextLocation> location, NSPoint * _Nullable anchor);

/// Display indices are already source indices until a replacement shifts or groups them.
NS_INLINE NSUInteger GASourceIndexAtDisplayIndex(NSArray<NSNumber *> *indices, NSUInteger display) {
    return indices.count ? indices[display].unsignedIntegerValue : display;
}

/// Multi-character display construction, including explicit glyph choices.
FOUNDATION_EXPORT CGGlyph GAGlyphForCharacter(unichar character, NSFont *font);
FOUNDATION_EXPORT BOOL GAIsStandaloneVariationSelector(NSString *text, NSUInteger index);
FOUNDATION_EXPORT void GASetFixedGlyphs(NSMutableAttributedString *display, NSMutableArray<NSNumber *> *indices,
    NSRange range, NSArray<NSNumber *> *glyphIDs, NSString *base,
    NSDictionary<NSAttributedStringKey, id> *attributes, BOOL vertical, GAFontBox *fontBox);
FOUNDATION_EXPORT NSArray<GAGlyphLayoutRun *> *GALayoutGlyphRuns(NSTextView *view, NSMutableAttributedString *display,
    NSFont *font, GAFontBox *fontBox, NSMutableArray<NSNumber *> *indices,
    NSArray<NSValue *> *atomic, NSString *text, NSRange sourceRange);
FOUNDATION_EXPORT void GAGetAttachmentExtents(NSTextLineFragment *line, CGFloat *top, CGFloat *bottom);
FOUNDATION_EXPORT NSTextRange * _Nullable GATextRangeForSource(NSTextContentManager *content,
    NSArray<NSNumber *> *indices, NSRange source);
FOUNDATION_EXPORT NSUInteger GADisplayIndexAtPoint(NSTextView *view, NSPoint point, CGFloat firstBaselineOffset);

/// Collection previews need only baselines while measuring. Visible previews also track source positions.
typedef struct { CGFloat first, last; } GALineBaselines;
FOUNDATION_EXPORT GALineBaselines GALayoutFontSample(NSTextView *view, NSString *text,
    NSDictionary<NSAttributedStringKey, id> *attributes,
    NSMutableArray<NSNumber *> * _Nullable sourceIndices);
FOUNDATION_EXPORT NSUInteger GAFontSampleIndexAtPoint(NSTextView *view, NSPoint point,
    NSArray<NSNumber *> *sourceIndices, NSString *text);
FOUNDATION_EXPORT GAGlyphLayoutRun * _Nullable GAFontSampleGlyphAtIndex(NSTextView *view, NSString *text,
    NSArray<NSNumber *> *sourceIndices, NSUInteger sourceIndex);
FOUNDATION_EXPORT BOOL GAFontSampleAnchor(NSTextView *view, NSArray<NSNumber *> *sourceIndices,
    NSUInteger sourceIndex, NSPoint *anchor);

NS_ASSUME_NONNULL_END
