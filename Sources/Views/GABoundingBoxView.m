#import "GABoundingBoxView.h"
#import "GAScrollSupport.h"
#import "GAGlyphInteraction.h"
#import <QuartzCore/QuartzCore.h>

@interface GABoundingBoxView () <NSGestureRecognizerDelegate>
@property (nonatomic) CGFloat magnificationStartPage;
@end

// Ten steps either side of 1: r^10 / r^-10 = 10, so r = 10^(1/20), rounded to 1.122.
const CGFloat GAGlyphZoomStep = 1.122;
const CGFloat GAGlyphZoomStep10 =
    (GAGlyphZoomStep * GAGlyphZoomStep) *
    (GAGlyphZoomStep * GAGlyphZoomStep) *
    (GAGlyphZoomStep * GAGlyphZoomStep) *
    (GAGlyphZoomStep * GAGlyphZoomStep) *
    (GAGlyphZoomStep * GAGlyphZoomStep);
/// The default page is two zoom-outs from a full page. The maximum inset is
/// the page after twenty more zoom-outs: `0.5 * (1 - 1 / GAGlyphZoomStep^22)`.
const CGFloat GABoundingBoxMaxInsetFraction =
    0.5 * (1.0 - 1.0 /
        (GAGlyphZoomStep10 * GAGlyphZoomStep10 *
         GAGlyphZoomStep * GAGlyphZoomStep));
/// Two zoom-outs from a bounding box that fills the viewport.
const CGFloat GABoundingBoxDefaultSideInsetFraction =
    0.5 * (1.0 - 1.0 / (GAGlyphZoomStep * GAGlyphZoomStep));
static const CGFloat GABoundingBoxBoundaryMargin = 1.0;
static const CGFloat GABoundingBoxScaleEpsilon = 0.999999;

/// Largest scale at which a page and its ink can share one translation while
/// the page stays in the content inset and the ink stays in the main view.
/// The constraints are linear, so no search is needed.
static CGFloat GAMaxScaleForAxis(CGFloat pageSize,
                                 CGFloat pageMin,
                                 CGFloat pageMax,
                                 CGFloat inkOffset,
                                 CGFloat inkSize,
                                 CGFloat limitMin,
                                 CGFloat limitMax) {
    // A zero advance imposes no scale limit on this axis. The other axis
    // determines the em size; ink can only reduce it to prevent overflow.
    CGFloat maxScale = pageSize > 0 ? (pageMax - pageMin) / pageSize : INFINITY;
    if (inkSize <= 0) return maxScale;
    maxScale = MIN(maxScale, (limitMax - limitMin) / inkSize);
    // The ink's far edge and the page's far edge must both fit after the
    // shared translation. Each condition is linear in the scale.
    CGFloat inkLimit = limitMax - pageMin;
    CGFloat inkCoefficient = inkOffset + inkSize;
    if (inkLimit < 0) {
        return 0;
    }
    if (inkCoefficient > 0) {
        maxScale = MIN(maxScale, inkLimit / inkCoefficient);
    }
    CGFloat pageLimit = pageMax - limitMin;
    CGFloat pageCoefficient = pageSize - inkOffset;
    if (pageLimit < 0) {
        return 0;
    }
    if (pageCoefficient > 0) {
        maxScale = MIN(maxScale, pageLimit / pageCoefficient);
    }
    return MAX(0, maxScale);
}

CGFloat GAClampSideInsetFraction(CGFloat fraction) {
    return MIN(GABoundingBoxMaxInsetFraction, MAX(0.0, fraction));
}

CGFloat GABoundingBoxPageFractionForScale(CGFloat startPage, CGFloat factor) {
    CGFloat minimum = 1.0 - 2.0 * GABoundingBoxMaxInsetFraction;
    return MIN(1.0, MAX(minimum, startPage * factor));
}

NSRect GAInsetRectByFraction(NSRect rect, CGFloat fraction) {
    CGFloat insetX = NSWidth(rect) * fraction;
    CGFloat insetY = NSHeight(rect) * fraction;
    return NSInsetRect(rect, insetX, insetY);
}

void GADrawPage(NSRect page, NSAppearance *appearance, GAPreviewColors *colors) {
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [[NSShadow alloc] init];
    [appearance performAsCurrentDrawingAppearance:^{
        shadow.shadowColor = [[colors colorForRole:GAPreviewColorBoundingBox]
            colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    }];
    shadow.shadowBlurRadius = 22;
    shadow.shadowOffset = NSMakeSize(0, -8);
    // Start at 8pt, then smoothly remove the extra coverage over one blur
    // radius. Both the width and its slope meet the normal page at the end.
    CGFloat width = NSWidth(page);
    CGFloat t = MIN(1, width / shadow.shadowBlurRadius);
    CGFloat shadowWidth = width + (hypot(width, 8) - width) * (1 - t) * (1 - t) * (1 + 2 * t);
    if (shadowWidth > width) {
        // Keep narrow shadows comparable to a normal page edge. The wider
        // caster and its blur stay outside the clip before the shadow offset
        // places the result. Neither replaces the metric page.
        CGContextRef context = NSGraphicsContext.currentContext.CGContext;
        CGFloat shift = NSMidX(page) - CGRectGetMinX(CGContextGetClipBoundingBox(context))
                      + shadowWidth + shadow.shadowBlurRadius;
        NSRect caster = NSMakeRect(NSMidX(page) - shadowWidth * 0.5 - shift,
                                   NSMinY(page), shadowWidth, NSHeight(page));
        // NSShadow uses the view's base points, including on Retina displays.
        shadow.shadowOffset = NSMakeSize(shadow.shadowOffset.width + shift,
                                         shadow.shadowOffset.height);
        [shadow set];
        [NSColor.blackColor setFill];
        [[NSBezierPath bezierPathWithRoundedRect:caster xRadius:2 yRadius:2] fill];
        // Fill the true page without casting a second shadow.
        shadow.shadowColor = nil;
        [shadow set];
    } else {
        [shadow set];
    }
    if (NSWidth(page) == 0) {
        NSBezierPath *line = [NSBezierPath bezierPath];
        [[colors colorForRole:GAPreviewColorBackground] setStroke];
        [line moveToPoint:NSMakePoint(NSMinX(page), NSMinY(page))];
        [line lineToPoint:NSMakePoint(NSMinX(page), NSMaxY(page))];
        [line stroke];
    } else {
        [[colors colorForRole:GAPreviewColorBackground] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:page xRadius:2 yRadius:2] fill];
    }
    [NSGraphicsContext restoreGraphicsState];
}

@implementation GABoundingBoxView {
    /// Page, baseline and ink in font units. They depend only on the variant's
    /// font instance and glyphs, so they are computed when the variant changes,
    /// not on every draw.
    GAGlyphPage _glyphPage;
    NSMagnificationGestureRecognizer *_magnificationGesture;
    GAGlyphInteraction *_interaction;
    BOOL _touchWindowDragPending;
}

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.wantsLayer = YES;
        self.layer.masksToBounds = YES;
        self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawOnSetNeedsDisplay;
        self.accessibilityLabel = NSLocalizedString(@"Bounding Box", @"Bounding Box");

        _previewColors = [GAPreviewColors new];
        _sideInsetFraction = GABoundingBoxDefaultSideInsetFraction;
        _showsMetrics = YES;
        _magnificationGesture =
            [[NSMagnificationGestureRecognizer alloc] initWithTarget:self
                                                               action:@selector(handleMagnification:)];
        if (@available(macOS 27.0, *)) _magnificationGesture.delegate = self;
        else [self addGestureRecognizer:_magnificationGesture];
    }
    return self;
}

- (BOOL)isOpaque {
    return YES;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    return YES;
}

- (void)mouseDown:(NSEvent *)event {
    // AppKit can reset its pan before delivering the emulated mouse-down.
    // Consume the observer's handoff once instead of re-reading that state.
    BOOL touchDrag = _touchWindowDragPending;
    _touchWindowDragPending = NO;
    if (touchDrag) {
        [self.window performWindowDragWithEvent:event];
    } else {
        if (self.onMouseDown) self.onMouseDown(self);
        [_interaction mouseDown:event];
    }
}

- (void)prepareForTouchWindowDrag {
    _touchWindowDragPending = YES;
}

- (void)cancelTouchWindowDrag {
    _touchWindowDragPending = NO;
}

- (void)viewDidMoveToSuperview {
    [super viewDidMoveToSuperview];
    if (self.superview && !_interaction) {
        // Hosting pointer recognizers on the parent preserves native touch dragging.
        _interaction = [[GAGlyphInteraction alloc] initWithView:self.superview options:0];
        __weak typeof(self) weakSelf = self;
        _interaction.canBeginAtPoint = ^BOOL(NSPoint point) {
            GABoundingBoxView *view = weakSelf;
            return [view magnificationHitsCanvasAtWindowPoint:[view.superview convertPoint:point toView:nil]];
        };
        _interaction.onClick = ^(NSPoint point, BOOL doubleClick) {
            (void)point; (void)doubleClick;
            GABoundingBoxView *view = weakSelf;
            if (view.onPrimaryClick) view.onPrimaryClick(view);
        };
    }
    if (@available(macOS 27.0, *)) {
        // A direct-touch recognizer on this view suppresses AppKit's mouse
        // emulation. Keep pinch on the parent so native window dragging survives.
        [_magnificationGesture.view removeGestureRecognizer:_magnificationGesture];
        [self.superview addGestureRecognizer:_magnificationGesture];
    }
}

- (BOOL)magnificationHitsCanvasAtWindowPoint:(NSPoint)point {
    NSView *parent = self.superview;
    NSPoint local = [parent convertPoint:point fromView:nil];
    return [parent hitTest:[parent convertPoint:local toView:parent.superview]] == self;
}

- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldReceiveTouch:(NSTouch *)touch {
    (void)gesture;
    return [self magnificationHitsCanvasAtWindowPoint:[touch locationInView:nil]];
}

- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldAttemptToRecognizeWithEvent:(NSEvent *)event {
    (void)gesture;
    return [self magnificationHitsCanvasAtWindowPoint:event.locationInWindow];
}

- (void)scrollWheel:(NSEvent *)event {
    if (!self.onScrollWheel || !self.onScrollWheel(event)) [super scrollWheel:event];
}

- (void)setBottomContentInset:(CGFloat)bottomContentInset {
    _bottomContentInset = bottomContentInset;
    self.needsDisplay = YES;
    if (self.onBottomContentInsetChanged) self.onBottomContentInsetChanged(bottomContentInset);
}

+ (id)defaultAnimationForKey:(NSAnimatablePropertyKey)key {
    if ([key isEqualToString:@"bottomContentInset"]) return [CABasicAnimation animation];
    return [super defaultAnimationForKey:key];
}

- (void)setVariant:(GAGlyphVariant *)variant {
    _variant = variant;
    // View size, zoom and metrics visibility do not affect the page, and an
    // axis change supplies a rebound variant rather than mutating this one.
    _glyphPage = variant != nil
        ? [GAFontDocument pageForVariant:variant usesVerticalMetrics:YES]
        : (GAGlyphPage){ CGSizeZero, 0, CGRectZero };
    [self setNeedsDisplay:YES];
}

- (void)setSideInsetFraction:(CGFloat)sideInsetFraction {
    CGFloat clamped = GAClampSideInsetFraction(sideInsetFraction);
    if (fabs(clamped - _sideInsetFraction) < 1e-9) {
        return;
    }
    GAPreserveScrollPosition(self.enclosingScrollView, ^{
        self->_sideInsetFraction = clamped;
        [self setNeedsDisplay:YES];
        if (self.onSideInsetFractionChanged) {
            self.onSideInsetFractionChanged(clamped);
        }
    });
}

- (void)setShowsMetrics:(BOOL)showsMetrics {
    _showsMetrics = showsMetrics;
    [self setNeedsDisplay:YES];
}

- (void)setConstrainsPageAtToolbar:(BOOL)constrainsPageAtToolbar {
    if (_constrainsPageAtToolbar == constrainsPageAtToolbar) return;
    _constrainsPageAtToolbar = constrainsPageAtToolbar;
    self.needsDisplay = YES;
}

- (void)handleMagnification:(NSMagnificationGestureRecognizer *)recognizer {
    [self cancelTouchWindowDrag];
    if (recognizer.state == NSGestureRecognizerStateBegan) {
        self.magnificationStartPage = 1.0 - 2.0 * self.sideInsetFraction;
    } else if (recognizer.state == NSGestureRecognizerStateChanged) {
        // 1:1 with the gesture, like system zooming views.
        CGFloat page = GABoundingBoxPageFractionForScale(
            self.magnificationStartPage, 1.0 + recognizer.magnification);
        self.sideInsetFraction = (1.0 - page) * 0.5;
    }
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self setNeedsDisplay:YES];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    [[self.previewColors colorForRole:GAPreviewColorBackground] setFill];
    NSRectFill(self.bounds);

    GAGlyphVariant *variant = self.variant;
    if (variant == nil) {
        return;
    }

    CTFontRef font = variant.fontBox.font;
    CGFloat shapeToUnits = CTFontGetUnitsPerEm(font) / GAFontShapingSize;

    GAGlyphPage glyphPage = _glyphPage;
    CGRect ink = glyphPage.ink;
    BOOL hasInk = !CGRectIsEmpty(ink);
    CGFloat widthUnits = glyphPage.size.width;
    CGFloat heightUnits = glyphPage.size.height;
    CGFloat baselineUnits = glyphPage.baseline;

    NSRect contentRect = GAInsetRectByFraction(self.bounds, self.sideInsetFraction);
    if (NSIsEmptyRect(contentRect)) return;

    NSRect glyphLimit = self.bounds;
    NSView *contentView = self.window.contentView;
    if (contentView != nil) {
        NSRect windowRect = [self convertRect:contentView.bounds
                                      fromView:contentView];
        NSRect intersection = NSIntersectionRect(self.bounds, windowRect);
        if (!NSIsEmptyRect(intersection)) {
            glyphLimit = intersection;
        }
    }
    glyphLimit = NSInsetRect(glyphLimit, GABoundingBoxBoundaryMargin,
                             GABoundingBoxBoundaryMargin);

    NSRect pageLimit = contentRect;
    CGFloat topInset = self.constrainsPageAtToolbar ? self.safeAreaInsets.top : 0;
    CGFloat bottomInset = MAX(0, self.bottomContentInset);
    if (topInset > 0 || bottomInset > 0) {
        NSRect unobscured = self.bounds;
        unobscured.origin.y += bottomInset;
        unobscured.size.height -= topInset + bottomInset;
        pageLimit = NSIntersectionRect(pageLimit, unobscured);
        glyphLimit = NSIntersectionRect(glyphLimit, unobscured);
        if (NSIsEmptyRect(pageLimit)) return;
    }
    CGFloat scale = MIN(GAMaxScaleForAxis(
            widthUnits, NSMinX(pageLimit), NSMaxX(pageLimit),
            CGRectGetMinX(ink),
            CGRectGetWidth(ink),
            NSMinX(glyphLimit), NSMaxX(glyphLimit)),
        GAMaxScaleForAxis(
            heightUnits, NSMinY(pageLimit), NSMaxY(pageLimit),
            baselineUnits + CGRectGetMinY(ink),
            CGRectGetHeight(ink),
            NSMinY(glyphLimit), NSMaxY(glyphLimit)));
    if (!isfinite(scale) || scale <= 0) return;
    if (hasInk) {
        // Numerical slack only; the visible 1pt margin is the glyph limit inset.
        scale *= GABoundingBoxScaleEpsilon;
    }
    CGFloat pageWidth = widthUnits * scale;
    CGFloat pageHeight = heightUnits * scale;
    CGFloat pageX = NSMidX(contentRect) - pageWidth * 0.5;
    CGFloat pageY = NSMidY(contentRect) - pageHeight * 0.5;
    NSRect page = NSMakeRect(pageX, pageY, pageWidth, pageHeight);

    // Keep the true metric page centred as far as both limits permit. Ink is
    // only an overflow constraint; it never changes page size or baseline.
    CGFloat minX = NSMinX(pageLimit) - NSMinX(page);
    CGFloat maxX = NSMaxX(pageLimit) - NSMaxX(page);
    CGFloat minY = NSMinY(pageLimit) - NSMinY(page);
    CGFloat maxY = NSMaxY(pageLimit) - NSMaxY(page);
    if (hasInk) {
        NSRect placedInk = NSMakeRect(pageX + CGRectGetMinX(ink) * scale,
            pageY + (baselineUnits + CGRectGetMinY(ink)) * scale,
            CGRectGetWidth(ink) * scale, CGRectGetHeight(ink) * scale);
        minX = MAX(minX, NSMinX(glyphLimit) - NSMinX(placedInk));
        maxX = MIN(maxX, NSMaxX(glyphLimit) - NSMaxX(placedInk));
        minY = MAX(minY, NSMinY(glyphLimit) - NSMinY(placedInk));
        maxY = MIN(maxY, NSMaxY(glyphLimit) - NSMaxY(placedInk));
    }
    if (minX > maxX || minY > maxY) return;
    page.origin.x += MAX(minX, MIN(0, maxX));
    page.origin.y += MAX(minY, MIN(0, maxY));
    CGFloat glyphScale = scale * shapeToUnits;

    CGContextRef context = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(context);
    if (self.showsMetrics) {
        GADrawPage(page, self.effectiveAppearance, self.previewColors);
    }

    if (variant.glyphIDs.count != 0) {
        // The page keeps its metric size; the baseline comes from the font metrics.
        CGContextTranslateCTM(context, NSMinX(page), NSMinY(page) + baselineUnits * scale);
        CGContextScaleCTM(context, glyphScale, glyphScale);
        CGContextSetTextMatrix(context, CGAffineTransformIdentity);
        CGContextSetFillColorWithColor(context,
            [self.previewColors colorForRole:GAPreviewColorGlyph].CGColor);
        GADrawGlyphVariant(variant, context);
    }
    CGContextRestoreGState(context);
}

@end
