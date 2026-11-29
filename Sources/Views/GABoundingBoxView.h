#import <AppKit/AppKit.h>
#import "Font/GAFontEngine.h"
#import "GAPreviewColors.h"

NS_ASSUME_NONNULL_BEGIN

/// Draws the metric page with continuous narrow-page shadow compensation and a background-colored zero-width axis.
FOUNDATION_EXPORT void GADrawPage(NSRect page, NSAppearance *appearance,
                                 GAPreviewColors *colors);

/// Inset a rect by the same fraction of its width and height. Shared by the
/// single-glyph view and the multi-character page.
FOUNDATION_EXPORT NSRect GAInsetRectByFraction(NSRect rect, CGFloat fraction);

/// The one bounding-box zoom range both views share. The maximum inset is
/// `0.5 * (1 - 1 / GAGlyphZoomStep^22)`; 0 fills the viewport.
FOUNDATION_EXPORT const CGFloat GABoundingBoxMaxInsetFraction;
/// Default page inset. Two zoom-outs from a full page.
FOUNDATION_EXPORT const CGFloat GABoundingBoxDefaultSideInsetFraction;
/// Multiplicative step: `10^(1/20)` rounded to 1.122; ±10-step limits span about 10×.
FOUNDATION_EXPORT const CGFloat GAGlyphZoomStep;
/// Ten zoom steps: `GAGlyphZoomStep^10`. Used for ten- and twenty-step limits.
FOUNDATION_EXPORT const CGFloat GAGlyphZoomStep10;

/// Clamps a page inset to the range the bounding box supports.
CGFloat GAClampSideInsetFraction(CGFloat fraction);
/// Scales the page fraction (1 - 2 * inset) within the supported zoom range.
CGFloat GABoundingBoxPageFractionForScale(CGFloat startPage, CGFloat factor);

/// Range of allowed clip view origins, including content insets.
FOUNDATION_EXPORT NSRect GAScrollPositionLimits(NSScrollView *scrollView);
FOUNDATION_EXPORT void GAScrollToVerticalEdge(NSScrollView *scrollView, BOOL bottom);

/// Applies a geometry change while preserving both scrollbar positions.
/// A missing scroll view or an axis without a scroll range is treated as centered.
FOUNDATION_EXPORT void GAPreserveScrollPosition(NSScrollView * _Nullable scrollView,
                                                 void (^changes)(void));

@interface GABoundingBoxView : NSView
@property(nonatomic, strong) GAPreviewColors *previewColors;
@property (nonatomic, strong, nullable) GAGlyphVariant *variant;
@property (nonatomic) BOOL constrainsPageAtToolbar;
@property (nonatomic) CGFloat bottomContentInset;
@property (nonatomic, copy, nullable) void (^onBottomContentInsetChanged)(CGFloat inset);
@property (nonatomic, copy, nullable) BOOL (^onScrollWheel)(NSEvent *event);
/// Fraction of the view width/height used as page inset. Default: two
/// zoom-outs from a full page.
@property (nonatomic) CGFloat sideInsetFraction;
/// Whether the definition page and its shadow are drawn. Default YES.
@property (nonatomic) BOOL showsMetrics;
/// Called after the inset changes so sibling views can share one zoom state.
@property (nonatomic, copy, nullable) void (^onSideInsetFractionChanged)(CGFloat fraction);
@end

NS_ASSUME_NONNULL_END
