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

/// Default page inset. Two zoom-outs from a full page.
FOUNDATION_EXPORT const CGFloat GABoundingBoxDefaultSideInsetFraction;
/// Multiplicative step: `10^(1/20)` rounded to 1.122; ±10-step limits span about 10×.
FOUNDATION_EXPORT const CGFloat GAGlyphZoomStep;
/// Ten zoom steps: `GAGlyphZoomStep^10`. Used for ten- and twenty-step limits.
FOUNDATION_EXPORT const CGFloat GAGlyphZoomStep10;

/// The glyph grid and line height share the same range.
NS_INLINE CGFloat GAClampTenStepZoom(CGFloat value) {
    return MIN(GAGlyphZoomStep10, MAX(1.0 / GAGlyphZoomStep10, value));
}

/// Twenty steps either side of the built-in size for text and comparison previews.
NS_INLINE CGFloat GAClampTextZoom(CGFloat value, CGFloat base) {
    CGFloat limit = GAGlyphZoomStep10 * GAGlyphZoomStep10;
    return MIN(base * limit, MAX(base / limit, value));
}

/// Clamps a page inset to the range the bounding box supports.
CGFloat GAClampSideInsetFraction(CGFloat fraction);
/// Scales the page fraction (1 - 2 * inset). Both views clamp the result on assignment.
CGFloat GAScaledSideInsetFraction(CGFloat inset, CGFloat factor);

@interface GABoundingBoxView : NSView
@property(nonatomic, strong) GAPreviewColors *previewColors;
@property (nonatomic, strong, nullable) GAGlyphVariant *variant;
@property (nonatomic) BOOL constrainsPageAtToolbar;
@property (nonatomic) CGFloat bottomContentInset;
@property (nonatomic, copy, nullable) void (^onBottomContentInsetChanged)(CGFloat inset);
@property (nonatomic, copy, nullable) BOOL (^onScrollWheel)(NSEvent *event);
/// Primary mouse-down cleanup, excluding a native touch window-drag handoff.
@property (nonatomic, copy, nullable) void (^onPrimaryClick)(NSView *view);
/// The touch observer calls this when AppKit's canvas pan takes over.
- (void)prepareForTouchWindowDrag;
/// An actual drawer or pinch action supersedes the native pan candidate.
- (void)cancelTouchWindowDrag;
/// Fraction of the view width/height used as page inset. Default: two
/// zoom-outs from a full page.
@property (nonatomic) CGFloat sideInsetFraction;
/// Whether the definition page and its shadow are drawn. Default YES.
@property (nonatomic) BOOL showsMetrics;
@end

NS_ASSUME_NONNULL_END
