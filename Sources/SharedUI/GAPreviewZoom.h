#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, GAZoomTarget) {
    GAZoomPreview,
    GAZoomBoundingBox,
    GAZoomLeading,
};

/// Ten steps either side of 1 span about 10×. The step is 10^(1/20) rounded to 1.122.
static const CGFloat GAGlyphZoomStep = 1.122;
static const CGFloat GAGlyphZoomStep2 = GAGlyphZoomStep * GAGlyphZoomStep;
static const CGFloat GAGlyphZoomStep10 =
    GAGlyphZoomStep2 * GAGlyphZoomStep2 * GAGlyphZoomStep2 * GAGlyphZoomStep2 * GAGlyphZoomStep2;
static const CGFloat GAGlyphZoomStep20 = GAGlyphZoomStep10 * GAGlyphZoomStep10;

NS_INLINE CGFloat GASteppedZoom(CGFloat value, BOOL increasing) {
    return increasing ? value * GAGlyphZoomStep : value / GAGlyphZoomStep;
}

/// The glyph grid takes full steps and line height takes half steps over the same range.
NS_INLINE CGFloat GAClampTenStepZoom(CGFloat value) {
    return MIN(GAGlyphZoomStep10, MAX(1.0 / GAGlyphZoomStep10, value));
}

/// Twenty steps from the built-in text scale or collection row depth.
NS_INLINE CGFloat GAClampTextZoom(CGFloat value, CGFloat base) {
    return MIN(base * GAGlyphZoomStep20, MAX(base / GAGlyphZoomStep20, value));
}
