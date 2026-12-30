#import <AppKit/AppKit.h>
#import "Font/GAFontEngine.h"
#import "Font/GAGlyphInput.h"
#import "SharedUI/GAGlyphTextLayout.h"
#import "SharedUI/GAPreviewColors.h"

@class GAGlyphLayoutRun, GAMultiGlyphSource;

NS_ASSUME_NONNULL_BEGIN

/// Multi-character view with a bounding box. The text is laid out by an
/// NSTextView (TextKit 2): horizontal and vertical writing, line breaking,
/// vertical forms, per-character orientation and the page size all come from
/// the text system. The view only draws the page behind the text and owns the
/// scroll/zoom geometry.
@interface GAMultiGlyphView : NSView
@property(nonatomic) GAPreviewColors *previewColors;
/// Native paragraph line-height multiplier; 1.0 uses the natural line height.
@property(nonatomic) CGFloat lineHeightMultiple;
/// Distance between the first two laid-out baselines, including paragraph spacing.
@property(nonatomic, readonly) CGFloat lineStride;
@property(nonatomic, readonly) NSUInteger fullyVisibleLineCount;
@property(nonatomic) CGFloat textScale;
/// Inactive previews retain state and lay out once before becoming visible.
@property(nonatomic) BOOL layoutActive;
- (void)refreshPreviewColors;
@property (nonatomic, nullable) GAFontDocument *document;
/// Fraction of the viewport used as the page margin. Shares the single-glyph
/// view default: two zoom-outs from a full page.
@property (nonatomic) CGFloat sideInsetFraction;
/// Whether the definition page and its shadow are drawn. Default NO.
@property (nonatomic) BOOL showsMetrics;
- (void)setTextAlignment:(NSTextAlignment)alignment decorations:(GATextDecorations)decorations;
@property(nonatomic) NSWritingDirection baseWritingDirection;
@property(nonatomic, copy) NSString *typesettingLanguage;
@property (nonatomic) BOOL vertical;
@property(nonatomic, copy) NSArray<NSDictionary *> *featureSettings;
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
@property(nonatomic, copy, nullable) void (^onGlyphSelected)(GAGlyphLayoutRun *hit, BOOL doubleClick);

- (void)setAllowsGlyphInspection:(BOOL)enabled;
@property(nonatomic, copy) GADisplayedSourceTracker trackSource;
@property(nonatomic, copy, nullable) void (^onPrimaryClick)(NSView *view);
@property(nonatomic, copy, nullable) void (^onGlyphPressed)(GAGlyphLayoutRun *hit, NSRect rect, NSView *view);
@property(nonatomic, copy, nullable) void (^onDismissGlyphPopover)(void);
- (void)setText:(NSString *)text sources:(NSArray<GAMultiGlyphSource *> *)sources;
/// Revalidate the exact native run and, for inspection, update its anchor.
- (nullable GAGlyphLayoutRun *)glyphHitInTextRange:(NSRange)range matchingIDs:(NSArray<NSNumber *> *)glyphIDs
                                            anchor:(nullable NSRect *)rect;
/// Native typographic neighbor: spatial left/right horizontally, previous/next in vertical text flow.
- (nullable GAGlyphLayoutRun *)neighborOfGlyphHit:(GAGlyphLayoutRun *)hit
                                           rect:(NSRect)rect forward:(BOOL)forward
                                   neighborRect:(NSRect *)neighborRect;
/// Single nonmissing native glyph covering a suffix of the range, even in a hidden preview.
- (nullable GAGlyphLayoutRun *)singleGlyphForSuffixOfRange:(NSRange)range;

@end

NS_ASSUME_NONNULL_END
