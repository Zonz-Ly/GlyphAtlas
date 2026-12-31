#import "GAGlyphInteraction.h"
#import "GAAppKit.h"
#import "GAPreviewColors.h"
#import "GAScrollSupport.h"

NSNotificationName const GAGlyphPreviewWillScrollNotification = @"GAGlyphPreviewWillScrollNotification";

@implementation GAMagnificationGestureRecognizer {
    BOOL _directTouch;
    CGFloat _previousTouchScale;
}
- (void)touchesBeganWithEvent:(NSEvent *)event {
    if (@available(macOS 27.0, *)) {
        for (NSTouch *touch in [event touchesMatchingPhase:NSTouchPhaseBegan inView:nil]) {
            if (touch.type == NSTouchTypeDirect) _directTouch = YES;
        }
    }
    [super touchesBeganWithEvent:event];
}
- (void)magnifyWithEvent:(NSEvent *)event {
    _directTouch = NO;
    [super magnifyWithEvent:event];
}
- (void)reset {
    [super reset];
    _directTouch = NO;
}
- (CGFloat)consumeScaleWithTrackpadSensitivity:(CGFloat)sensitivity {
    if (_directTouch) {
        // Native touch updates overwrite magnification from the distance at
        // recognition. Clearing it does not rebase that distance.
        if (self.state == NSGestureRecognizerStateBegan) _previousTouchScale = 1.0;
        CGFloat total = 1.0 + self.magnification;
        // Coincident touches have no positive scale to divide by on resuming.
        if (total <= 0) return 1.0;
        CGFloat previous = _previousTouchScale;
        _previousTouchScale = total;
        return total / previous;
    }
    CGFloat scale = 1.0 + sensitivity * self.magnification;
    self.magnification = 0;
    return scale;
}
@end

NSPanGestureRecognizer *GASingleTouchPan(id<NSGestureRecognizerDelegate> target, SEL action) {
    NSPanGestureRecognizer *pan = [[NSPanGestureRecognizer alloc] initWithTarget:target action:action];
    pan.buttonMask = 0;
    pan.allowedTouchTypes = NSTouchTypeMaskDirect;
    if (@available(macOS 27.0, *))
        pan.maximumNumberOfTouches = 0; // Require exactly the default minimum of one.
    pan.delegate = target;
    return pan;
}

// A tap, hold or window drag must start on the document, not its scrollers.
static BOOL GAHitPreviewDocument(NSScrollView *scroll, NSPoint windowPoint) {
    NSView *document = scroll.documentView;
    return document && [GAHitTestAtWindowPoint(scroll, windowPoint) isDescendantOf:document];
}

@interface GATranslucentScroller : NSScroller
@property (nonatomic) BOOL darkTrack;
@property (nonatomic) BOOL fadedEdges;
@end

@implementation GATranslucentScroller
+ (BOOL)isCompatibleWithOverlayScrollers {
    return self == GATranslucentScroller.class;
}

// AppKit sets its own alpha while drawing each part. Fade the completed part.
static void GADrawScrollerPart(CGFloat opacity, void (^draw)(void)) {
    CGContextRef context = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(context);
    CGContextSetAlpha(context, opacity);
    CGContextBeginTransparencyLayer(context, NULL);
    draw();
    CGContextEndTransparencyLayer(context);
    CGContextRestoreGState(context);
}

- (void)drawKnobSlotInRect:(NSRect)rect highlight:(BOOL)highlight {
    // Keep AppKit's edge shading, including the existing fade on custom light backgrounds.
    if (self.fadedEdges)
        GADrawScrollerPart(0.075, ^{ [super drawKnobSlotInRect:rect highlight:highlight]; });
    else
        [super drawKnobSlotInRect:rect highlight:highlight];

    // The native ramp reaches the flat part after 1 pt in Dark Aqua and 2.5 pt in Aqua.
    CGFloat edge = [self.effectiveAppearance.name isEqual:NSAppearanceNameDarkAqua] ? 1 : 2.5;
    BOOL vertical = NSHeight(self.bounds) > NSWidth(self.bounds);
    NSRect center = NSInsetRect(self.bounds, vertical ? edge : 0, vertical ? 0 : edge);
    [[NSColor colorWithWhite:self.darkTrack ? 1 : 0 alpha:self.darkTrack ? 0.058 : 0.02] setFill];
    NSRectFill(NSIntersectionRect(rect, center));
}

- (void)drawKnob {
    // AppKit draws a stronger knob for subclasses. Keep its usual contrast.
    BOOL dark = [self.effectiveAppearance.name isEqual:NSAppearanceNameDarkAqua];
    GADrawScrollerPart(dark ? 0.60 : 0.45, ^{ [super drawKnob]; });
}
@end

@interface GAGlyphPreviewScrollView () <NSGestureRecognizerDelegate>
@property (nonatomic) NSPoint windowDragStart;
@property (nonatomic) NSPoint windowDragTouchStart;
@property (nonatomic, nullable) NSColor *customBackground;
@end

@implementation GAGlyphPreviewScrollView
- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    // AppKit asks the gesture host as well as the hit view on first touch.
    return YES;
}
- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        [self setScrollsHorizontally:NO];
        if (@available(macOS 27.0, *)) {
            // A scroll document gets press-to-mouse compatibility, not the
            // immediate native window-drag pan used by the single-glyph view.
            [self addGestureRecognizer:GASingleTouchPan(self, @selector(dragWindow:))];
        }
    }
    return self;
}
- (void)setScrollsHorizontally:(BOOL)scrollsHorizontally {
    _scrollsHorizontally = scrollsHorizontally;
    // Install the new scroller first. With neither present, a collection
    // view can resize its rows to the full width before AppKit reserves space.
    if (scrollsHorizontally) {
        self.hasHorizontalScroller = YES;
        self.hasVerticalScroller = NO;
    } else {
        self.hasVerticalScroller = YES;
        self.hasHorizontalScroller = NO;
    }
    self.horizontalScrollElasticity = scrollsHorizontally ? NSScrollElasticityAllowed : NSScrollElasticityNone;
    self.verticalScrollElasticity = scrollsHorizontally ? NSScrollElasticityNone : NSScrollElasticityAllowed;
    [self updateLegacyScroller];
}
- (void)setScrollerStyle:(NSScrollerStyle)style {
    NSScrollerStyle previous = self.scrollerStyle;
    [super setScrollerStyle:style];
    // Switching styles resizes the clip without resizing the preview container.
    if (previous == style) return;
    [self updateLegacyScroller];
    self.superview.needsLayout = YES;
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self updateLegacyScroller];
}
- (void)applyPreviewColors:(GAPreviewColors *)colors {
    NSColor *background = [colors colorForRole:GAPreviewColorBackground];
    if (@available(macOS 26.0, *)) {
        // The native scroll edge needs a background to fade text under the toolbar.
        self.backgroundColor = background;
    } else {
        self.drawsBackground = NO;
        self.customBackground = [colors followsSystemForRole:GAPreviewColorBackground] ? nil : background;
        [self updateLegacyScroller];
    }
}
- (void)updateLegacyScroller {
    if (@available(macOS 26.0, *)) return;
    NSScroller *bar = self.scrollsHorizontally ? self.horizontalScroller : self.verticalScroller;
    if (!bar) return;
    NSAppearanceName name = self.effectiveAppearance.name;
    BOOL light = [name isEqual:NSAppearanceNameAqua];
    BOOL translucent = self.scrollerStyle == NSScrollerStyleLegacy &&
        (light || [name isEqual:NSAppearanceNameDarkAqua]);
    if ([bar isKindOfClass:GATranslucentScroller.class] != translucent) {
        Class type = translucent ? GATranslucentScroller.class : NSScroller.class;
        bar = [[type alloc] initWithFrame:bar.frame];
        if (self.scrollsHorizontally) self.horizontalScroller = bar;
        else self.verticalScroller = bar;
        [self reflectScrolledClipView:self.contentView];
    }
    NSColor *gray = translucent && light
        ? [self.customBackground colorUsingColorSpace:NSColorSpace.genericGamma22GrayColorSpace] : nil;
    BOOL dark = gray && gray.whiteComponent < 0.5;
    if (translucent) {
        GATranslucentScroller *track = (GATranslucentScroller *)bar;
        track.darkTrack = !light;
        track.fadedEdges = gray && !dark;
        track.needsDisplay = YES;
    }
    NSAppearance *appearance = dark ? [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua] : nil;
    if (bar.appearance != appearance) bar.appearance = appearance;
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldReceiveTouch:(NSTouch *)touch {
    if (touch.type != NSTouchTypeDirect) return NO;
    NSPoint point = [touch locationInView:nil];
    if (!GAHitPreviewDocument(self, point)) return NO;
    self.windowDragStart = self.window.frame.origin;
    self.windowDragTouchStart = [self.window convertPointToScreen:point];
    return YES;
}
- (BOOL)gestureRecognizerShouldBegin:(NSGestureRecognizer *)gesture {
    if (!self.window.movable || (self.window.styleMask & NSWindowStyleMaskFullScreen)) return NO;
    // Native direct-touch translation is still zero during this callback.
    NSPoint point = [self.window convertPointToScreen:[gesture locationInView:nil]];
    NSPoint movement = NSMakePoint(point.x - self.windowDragTouchStart.x, point.y - self.windowDragTouchStart.y);
    return self.scrollsHorizontally ? fabs(movement.y) > fabs(movement.x)
                                   : fabs(movement.x) > fabs(movement.y);
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture
    shouldBeRequiredToFailByGestureRecognizer:(NSGestureRecognizer *)other {
    if (@available(macOS 27.0, *)) return other == self.scrollGestureForRelationships;
    return NO;
}
- (void)dragWindow:(NSPanGestureRecognizer *)gesture {
    // Ended can retain the last point in the window's previous position.
    if (!GAGestureIsUpdating(gesture)) return;
    // Window coordinates move with the window. Compare screen positions so
    // the next update does not feed the previous window movement back in.
    NSWindow *window = self.window;
    NSPoint point = [window convertPointToScreen:[gesture locationInView:nil]];
    NSPoint origin = NSMakePoint(self.windowDragStart.x + point.x - self.windowDragTouchStart.x,
                                 self.windowDragStart.y + point.y - self.windowDragTouchStart.y);
    [window setFrameOrigin:origin];
    // Discard only travel blocked at the top so reversing moves the window immediately.
    NSRect frame = window.frame;
    CGFloat blocked = origin.y - NSMinY(frame);
    if (blocked > 0 && NSMaxY(frame) >= NSMaxY(window.screen.visibleFrame))
        _windowDragStart.y -= blocked;
}
- (void)scrollWheel:(NSEvent *)event {
    [NSNotificationCenter.defaultCenter postNotificationName:GAGlyphPreviewWillScrollNotification object:self];
    if (self.scrollsHorizontally && GAScrollHorizontallyForWheel(self, event, YES)) return;
    [super scrollWheel:event];
}
@end

void GAConfigurePreviewGestures(id<NSGestureRecognizerDelegate> delegate, NSClickGestureRecognizer *click,
                                NSClickGestureRecognizer *doubleTap, GAWindowDragPressRecognizer *press) {
    click.delegate = doubleTap.delegate = press.delegate = delegate;
    // Both recognizers otherwise delay the primary button according to their button mask.
    click.delaysPrimaryMouseButtonEvents = press.delaysPrimaryMouseButtonEvents = NO;
    doubleTap.buttonMask = 0;
    doubleTap.numberOfClicksRequired = 2;
    if (@available(macOS 27.0, *)) {
        click.cancellableByScrollGesture = doubleTap.cancellableByScrollGesture = YES;
        if (press.allowedTouchTypes & NSTouchTypeMaskDirect) press.cancellableByScrollGesture = YES;
    }
}

@interface GAWindowDragPressRecognizer ()
@property (nonatomic) NSEvent *mouseDownEvent;
@property (nonatomic) BOOL forceClick;
@end

@implementation GAWindowDragPressRecognizer
- (BOOL)isOrdinaryMousePress { return self.mouseDownEvent && !self.forceClick; }
- (void)mouseDown:(NSEvent *)event {
    self.mouseDownEvent = event;
    [super mouseDown:event];
}
- (void)pressureChangeWithEvent:(NSEvent *)event {
    // Deep click has its own actuation. AppKit can begin the press in super.
    if (event.stage == 2) self.forceClick = YES;
    [super pressureChangeWithEvent:event];
}
- (void)mouseDragged:(NSEvent *)event {
    // AppKit can reset the failed recognizer before the view gets mouseDragged:.
    NSGestureRecognizerState before = self.state;
    [super mouseDragged:event];
    if (before == NSGestureRecognizerStatePossible && self.state == NSGestureRecognizerStateFailed)
        [self.view.window performWindowDragWithEvent:self.mouseDownEvent];
}
- (void)reset {
    self.mouseDownEvent = nil;
    self.forceClick = NO;
    [super reset];
}
@end

// Only the glyph canvases need priority over press-to-mouse emulation.
@interface GAGlyphPressRecognizer : GAWindowDragPressRecognizer
@property (nonatomic, weak) NSView *glyphView;
@end

@implementation GAGlyphPressRecognizer
- (BOOL)isViewOwnedPress:(NSGestureRecognizer *)other {
    return [other isKindOfClass:NSPressGestureRecognizer.class] &&
        other.view == self.glyphView && other.target == self.glyphView;
}
- (BOOL)shouldRequireFailureOfGestureRecognizer:(NSGestureRecognizer *)other {
    // The default press rule waits for shorter presses. AppKit's medium
    // mouse-emulation press must instead yield to glyph inspection.
    if ([self isViewOwnedPress:other]) return NO;
    return [super shouldRequireFailureOfGestureRecognizer:other];
}
- (BOOL)shouldBeRequiredToFailByGestureRecognizer:(NSGestureRecognizer *)other {
    if ([self isViewOwnedPress:other]) return YES;
    return [super shouldBeRequiredToFailByGestureRecognizer:other];
}
- (void)pressureChangeWithEvent:(NSEvent *)event {
    [super pressureChangeWithEvent:event];
    if (event.stage != 2 || self.state != NSGestureRecognizerStatePossible) return;
    if ([self.delegate respondsToSelector:@selector(gestureRecognizerShouldBegin:)] &&
        ![self.delegate gestureRecognizerShouldBegin:self]) return;
    self.state = NSGestureRecognizerStateBegan;
}
@end

@interface GAGlyphClickRecognizer : NSClickGestureRecognizer
@property (nonatomic) NSTimeInterval touchEnd;
@end

@implementation GAGlyphClickRecognizer
- (void)touchesEndedWithEvent:(NSEvent *)event {
    self.touchEnd = event.timestamp;
    [super touchesEndedWithEvent:event];
}
@end

typedef NS_ENUM(NSUInteger, GAGlyphInteractionPhase) {
    GAGlyphInteractionReady,
    GAGlyphInteractionPressed,
    GAGlyphInteractionDoubleClick,
};

@interface GAGlyphInteraction () <NSGestureRecognizerDelegate>
@property (nonatomic, weak) NSView *view;
@property (nonatomic) GAGlyphClickRecognizer *click;
@property (nonatomic) NSClickGestureRecognizer *doubleTap;
@property (nonatomic) GAGlyphPressRecognizer *press;
@property (nonatomic, weak) NSEvent *preparedMouseDownEvent;
@property (nonatomic) BOOL pressHandlesMouseDown;
@property (nonatomic) GAGlyphInteractionPhase phase;
@property (nonatomic, copy) GAGlyphAction pressedGlyph;
@property (nonatomic, copy) GAGlyphAction clickedGlyph;
@end

@implementation GAGlyphInteraction
- (instancetype)initWithView:(NSView *)view {
    self = [super init];
    if (self) {
        _view = view;
        _click = [[GAGlyphClickRecognizer alloc] initWithTarget:self action:@selector(clicked:)];
        _doubleTap = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(clicked:)];
        _press = [[GAGlyphPressRecognizer alloc] initWithTarget:self action:@selector(pressed:)];
        _press.glyphView = view;
        _press.pressureConfiguration = [[NSPressureConfiguration alloc] initWithPressureBehavior:NSPressureBehaviorPrimaryDeepClick];
        _click.allowedTouchTypes = _doubleTap.allowedTouchTypes = _press.allowedTouchTypes = NSTouchTypeMaskDirect;
        GAConfigurePreviewGestures(self, _click, _doubleTap, _press);
        [self viewDidMoveToSuperview];
    }
    return self;
}
- (void)setPressEnabled:(BOOL)enabled { self.press.enabled = enabled; }
- (BOOL)hasClickedGlyph { return self.clickedGlyph != nil; }
- (void)viewDidMoveToSuperview {
    NSScrollView *scroll = self.view.enclosingScrollView;
    for (NSGestureRecognizer *gesture in @[self.click, self.doubleTap, self.press]) {
        [gesture.view removeGestureRecognizer:gesture];
        [scroll addGestureRecognizer:gesture];
    }
    [self.magnificationGesture.view removeGestureRecognizer:self.magnificationGesture];
    if (self.magnificationGesture)
        [scroll addGestureRecognizer:self.magnificationGesture];
}
- (void)setMagnificationGesture:(NSMagnificationGestureRecognizer *)gesture {
    [_magnificationGesture.view removeGestureRecognizer:_magnificationGesture];
    _magnificationGesture = gesture;
    gesture.delegate = self;
    if (gesture) [self.view.enclosingScrollView addGestureRecognizer:gesture];
}
- (void)prepareMouseDown:(NSEvent *)event {
    if (self.preparedMouseDownEvent == event) return;
    self.preparedMouseDownEvent = event;
    self.pressHandlesMouseDown = NO;
    BOOL twice = event.clickCount == 2 && self.hasClickedGlyph;
    if (!twice) self.clickedGlyph = nil;
    if (!twice && !GAMouseDownFromTouch(event, self.click.touchEnd)) {
        NSPoint point = [self.view convertPoint:event.locationInWindow fromView:nil];
        self.pressedGlyph = self.actionAtPoint ? self.actionAtPoint(point) : nil;
    }
    self.click.touchEnd = 0;
    if (self.onDismiss) self.onDismiss();
    self.phase = GAGlyphInteractionReady;
    if (twice) [self performClick:YES];
}
- (void)mouseDown:(NSEvent *)event {
    [self prepareMouseDown:event];
    // AppKit can deliver a titlebar-area down after the press has already
    // handed off the drag and reset. Keep the decision with the original down.
    if (self.phase == GAGlyphInteractionReady && !self.pressHandlesMouseDown)
        [self.view.window performWindowDragWithEvent:event];
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldAttemptToRecognizeWithEvent:(NSEvent *)event {
    // A context menu can consume mouse-up and leave magnification waiting for it.
    // Otherwise, pinch belongs to the entire scroll view, including its scrollers.
    if (GAEventIsContextClick(event)) return NO;
    if (gesture == self.magnificationGesture) return YES;
    if (!GAHitPreviewDocument(self.view.enclosingScrollView, event.locationInWindow)) return NO;
    // Recognizers see the stream before the view, whose mouseDown may be queued.
    // Prepare once before any recognizer can act on this mouse-down.
    if (event.type == NSEventTypeLeftMouseDown) {
        [self prepareMouseDown:event];
        if (self.phase == GAGlyphInteractionDoubleClick) return NO;
        if (gesture == self.press) {
            self.pressHandlesMouseDown = self.pressedGlyph != nil;
            return self.pressHandlesMouseDown;
        }
    }
    return YES;
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldReceiveTouch:(NSTouch *)touch {
    if (touch.type != NSTouchTypeDirect) return NO;
    if (gesture == self.magnificationGesture) return YES;
    if (!GAHitPreviewDocument(self.view.enclosingScrollView, [touch locationInView:nil])) return NO;
    if (gesture == self.click && touch.phase == NSTouchPhaseBegan) {
        self.phase = GAGlyphInteractionReady;
        self.pressedGlyph = self.actionAtPoint ? self.actionAtPoint([touch locationInView:self.view]) : nil;
    }
    return YES;
}
- (BOOL)gestureRecognizerShouldBegin:(NSGestureRecognizer *)gesture {
    if (gesture == self.magnificationGesture) return YES;
    if (self.phase != GAGlyphInteractionReady) return NO;
    return gesture != self.press || self.pressedGlyph != nil;
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture
    shouldRequireFailureOfGestureRecognizer:(NSGestureRecognizer *)other {
    // Give AppKit's view-owned click priority over our direct-touch clicks.
    return (gesture == self.click || gesture == self.doubleTap) &&
        [other isKindOfClass:NSClickGestureRecognizer.class] && other.target == self.view;
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(NSGestureRecognizer *)other {
    return GAIsPreviewClickPair(gesture, other, self.click, self.doubleTap);
}
- (void)performClick:(BOOL)twice {
    GAGlyphAction action = twice ? self.clickedGlyph : self.pressedGlyph;
    self.clickedGlyph = twice ? nil : action;
    if (twice) self.phase = GAGlyphInteractionDoubleClick;
    if (self.onPrimaryClick) self.onPrimaryClick();
    if (action) action(twice ? GAGlyphGestureDoubleClick : GAGlyphGestureClick);
}
- (void)clicked:(NSClickGestureRecognizer *)gesture {
    if (self.phase == GAGlyphInteractionReady && GAShouldHandlePreviewClick(gesture, self.doubleTap))
        [self performClick:gesture == self.doubleTap];
}
- (void)pressed:(GAGlyphPressRecognizer *)gesture {
    if (gesture.state == NSGestureRecognizerStateCancelled) {
        if (self.phase == GAGlyphInteractionPressed && self.onDismiss) self.onDismiss();
        return;
    }
    if (gesture.state != NSGestureRecognizerStateBegan || self.phase != GAGlyphInteractionReady) return;
    self.phase = GAGlyphInteractionPressed;
    self.clickedGlyph = nil;
    BOOL feedback = gesture.isOrdinaryMousePress;
    if (self.pressedGlyph && self.pressedGlyph(GAGlyphGestureInspect) && feedback) GAPerformHoldFeedback();
}
@end
