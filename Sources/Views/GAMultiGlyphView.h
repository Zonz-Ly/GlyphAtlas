#import <AppKit/AppKit.h>
#import "Font/GAFontEngine.h"
#import "GAPreviewColors.h"

@class GAGlyphLayoutRun;

NS_ASSUME_NONNULL_BEGIN

/// Multi-character view with a bounding box. The text is laid out by an
/// NSTextView (TextKit 2): horizontal and vertical writing, line breaking,
/// vertical forms, per-character orientation and the page size all come from
/// the text system. The view only draws the page behind the text and owns the
/// scroll/zoom geometry.
@interface GAMultiGlyphView : NSView
@property(nonatomic, strong) GAPreviewColors *previewColors;
/// Native paragraph line-height multiplier; 1.0 uses the natural line height.
@property(nonatomic) CGFloat lineHeightMultiple;
/// Distance between the first two laid-out baselines, including paragraph spacing.
@property(nonatomic, readonly) CGFloat lineStride;
@property(nonatomic) CGFloat textScale;
/// Inactive previews retain state and lay out once before becoming visible.
@property(nonatomic) BOOL layoutActive;
- (void)refreshPreviewColors;
@property (nonatomic, strong, nullable) GAFontDocument *document;
/// Fraction of the viewport used as the page margin. Shares the single-glyph
/// view default: two zoom-outs from a full page.
@property (nonatomic) CGFloat sideInsetFraction;
/// Whether the definition page and its shadow are drawn. Default YES.
@property (nonatomic) BOOL showsMetrics;
/// Called after the inset changes so sibling views can share one zoom state.
@property (nonatomic, copy, nullable) void (^onSideInsetFractionChanged)(CGFloat fraction);
@property (nonatomic) NSTextAlignment textAlignment;
@property(nonatomic) NSWritingDirection baseWritingDirection;
@property(nonatomic, copy) NSString *typesettingLanguage;
@property (nonatomic) BOOL vertical;
@property(nonatomic, copy) NSArray<NSDictionary *> *featureSettings;
@property(nonatomic) BOOL underlined;
@property(nonatomic) BOOL struckThrough;
@property(nonatomic) BOOL outlined;
- (void)resetLayoutScale;
/// Viewport including the area beneath the toolbar; drives wrapping and margins.
@property (nonatomic, readonly) NSSize viewportSize;
/// Height of the toolbar over the scroll view.
@property (nonatomic, readonly) CGFloat toolbarTopInset;
/// Update both geometry inputs before deciding whether the text needs reflow.
- (void)setViewportSize:(NSSize)viewportSize toolbarTopInset:(CGFloat)toolbarTopInset;
@property (nonatomic, readonly) NSRect pageRect;
/// Size needed to show the whole page plus its margins.
@property (nonatomic, readonly) NSSize documentSize;
/// Called when the text layout changes the required document size.
@property (nonatomic, copy, nullable) void (^onContentSizeChanged)(void);
/// Return YES when navigation consumes the selection; this is not a hit-test result.
@property(nonatomic, copy, nullable) BOOL (^onGlyphSelected)
    (NSArray<NSNumber *> *glyphIDs, NSRange range, NSArray<NSNumber *> * _Nullable leadingGlyphIDs,
     NSRange leadingRange, BOOL doubleClick);

@property(nonatomic) BOOL allowsGlyphInspection;
@property(nonatomic, copy, nullable) void (^onPrimaryClick)(NSView *view);
@property(nonatomic, copy, nullable) void (^onGlyphPressed)(GAGlyphLayoutRun *hit, NSRect rect, NSView *view);
@property(nonatomic, copy, nullable) void (^onDismissGlyphPopover)(void);
- (void)setText:(NSString *)text groups:(NSArray<GACharacterGroup *> *)groups;
- (void)zoomTextIn;
- (void)zoomTextOut;
/// Returns the unique current native hit intersecting this source span.
- (nullable GAGlyphLayoutRun *)glyphHitInTextRange:(NSRange)range;
- (BOOL)getPopoverRect:(NSRect *)rect forGlyphHit:(GAGlyphLayoutRun *)hit;
/// Native typographic neighbor: spatial left/right horizontally, previous/next in vertical text flow.
- (nullable GAGlyphLayoutRun *)neighborOfGlyphHit:(GAGlyphLayoutRun *)hit
                                           rect:(NSRect)rect forward:(BOOL)forward
                                   neighborRect:(NSRect *)neighborRect;
/// Actual single nonmissing glyphs owning the requested source spans. Hidden
/// previews request only their native fragments, retaining full text context.
- (NSDictionary<NSValue *, NSNumber *> *)singleGlyphsForSourceRanges:(NSSet<NSValue *> *)ranges;

@end

NS_ASSUME_NONNULL_END
