#import "GAGlyphInteraction.h"
#import "GAAppKit.h"
#import <math.h>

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
- (void)touchesMovedWithEvent:(NSEvent *)event {
    [super touchesMovedWithEvent:event];
}
- (void)touchesEndedWithEvent:(NSEvent *)event {
    [super touchesEndedWithEvent:event];
}
- (void)touchesCancelledWithEvent:(NSEvent *)event {
    [super touchesCancelledWithEvent:event];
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

@interface GAGlyphPreviewScrollView () <NSGestureRecognizerDelegate>
@property(nonatomic, strong) NSPanGestureRecognizer *windowDragDirection;
@end

@implementation GAGlyphPreviewScrollView
- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        [self setScrollsHorizontally:NO];
        if (@available(macOS 27.0, *)) {
            // Reserve the perpendicular axis for the document view's native
            // mouse-compatible pan, which hands window dragging to AppKit.
            _windowDragDirection = [[NSPanGestureRecognizer alloc] initWithTarget:nil action:NULL];
            _windowDragDirection.buttonMask = 0;
            _windowDragDirection.allowedTouchTypes = NSTouchTypeMaskDirect;
            _windowDragDirection.maximumNumberOfTouches = 0;
            _windowDragDirection.delegate = self;
            [self addGestureRecognizer:_windowDragDirection];
        }
    }
    return self;
}
- (void)setScrollsHorizontally:(BOOL)scrollsHorizontally {
    _scrollsHorizontally = scrollsHorizontally;
    self.horizontalScrollElasticity = scrollsHorizontally ? NSScrollElasticityAllowed : NSScrollElasticityNone;
    self.verticalScrollElasticity = scrollsHorizontally ? NSScrollElasticityNone : NSScrollElasticityAllowed;
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldReceiveTouch:(NSTouch *)touch {
    (void)gesture;
    if (touch.type != NSTouchTypeDirect) return NO;
    NSView *hit = [self hitTest:[touch locationInView:self.superview]];
    return self.documentView && [hit isDescendantOf:self.documentView];
}
- (BOOL)gestureRecognizerShouldBegin:(NSGestureRecognizer *)gesture {
    NSPoint movement = [(NSPanGestureRecognizer *)gesture translationInView:self];
    return self.scrollsHorizontally ? fabs(movement.y) > fabs(movement.x)
                                   : fabs(movement.x) > fabs(movement.y);
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture
    shouldBeRequiredToFailByGestureRecognizer:(NSGestureRecognizer *)other {
    (void)gesture;
    if (@available(macOS 27.0, *)) return other == self.scrollGestureForRelationships;
    return NO;
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(NSGestureRecognizer *)other {
    (void)gesture;
    // Preserve the existing view-owned pan and its original mouse-down event;
    // the direction recognizer itself never moves the window.
    return [other isKindOfClass:NSPanGestureRecognizer.class] &&
        self.documentView && [other.view isDescendantOf:self.documentView];
}
- (void)scrollWheel:(NSEvent *)event {
    [NSNotificationCenter.defaultCenter postNotificationName:GAGlyphPreviewWillScrollNotification object:self];
    [super scrollWheel:event];
}
@end

@interface GAGlyphPressRecognizer : NSPressGestureRecognizer
@end
@implementation GAGlyphPressRecognizer
- (void)pressureChangeWithEvent:(NSEvent *)event {
    [super pressureChangeWithEvent:event];
    if (event.stage != 2 || self.state != NSGestureRecognizerStatePossible) return;
    if ([self.delegate respondsToSelector:@selector(gestureRecognizerShouldBegin:)] &&
        ![self.delegate gestureRecognizerShouldBegin:self]) return;
    self.state = NSGestureRecognizerStateBegan;
}
@end

typedef NS_ENUM(NSUInteger, GAGlyphInteractionPhase) {
    GAGlyphInteractionReady,
    GAGlyphInteractionPressed,
    GAGlyphInteractionDoubleClick,
};

@interface GAGlyphInteraction () <NSGestureRecognizerDelegate>
@property(nonatomic, weak) NSView *view;
@property(nonatomic, strong) NSClickGestureRecognizer *click;
@property(nonatomic, strong) NSClickGestureRecognizer *doubleTap;
@property(nonatomic, strong) GAGlyphPressRecognizer *press;
@property(nonatomic, weak) NSEvent *preparedMouseDownEvent;
@property(nonatomic) GAGlyphInteractionPhase phase;
@end

@implementation GAGlyphInteraction
- (instancetype)initWithView:(NSView *)view {
    self = [super init];
    if (self) {
        _view = view;
        NSClickGestureRecognizer *click = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(clicked:)];
        _click = click;
        click.delaysPrimaryMouseButtonEvents = NO;
        click.allowedTouchTypes = NSTouchTypeMaskDirect;
        _press = [[GAGlyphPressRecognizer alloc] initWithTarget:self action:@selector(pressed:)];
        _press.delaysPrimaryMouseButtonEvents = NO;
        _press.allowedTouchTypes = NSTouchTypeMaskDirect;
        _press.pressureConfiguration = [[NSPressureConfiguration alloc] initWithPressureBehavior:NSPressureBehaviorPrimaryDeepClick];
        for (NSGestureRecognizer *gesture in @[click, _press]) {
            gesture.delegate = self;
        }
        NSClickGestureRecognizer *doubleTap = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(doubleTapped:)];
        _doubleTap = doubleTap;
        doubleTap.buttonMask = 0;
        doubleTap.allowedTouchTypes = NSTouchTypeMaskDirect;
        doubleTap.numberOfClicksRequired = 2;
        doubleTap.delegate = self;
        if (@available(macOS 27.0, *)) {
            click.cancellableByScrollGesture = YES;
            _press.cancellableByScrollGesture = YES;
            doubleTap.cancellableByScrollGesture = YES;
        }
        [self viewDidMoveToSuperview];
    }
    return self;
}
- (BOOL)pressEnabled { return self.press.enabled; }
- (void)setPressEnabled:(BOOL)enabled { self.press.enabled = enabled; }
- (void)viewDidMoveToSuperview {
    for (NSGestureRecognizer *gesture in @[self.click, self.doubleTap, self.press]) {
        [gesture.view removeGestureRecognizer:gesture];
        [self.view.superview addGestureRecognizer:gesture];
    }
    [self.magnificationGesture.view removeGestureRecognizer:self.magnificationGesture];
    if (self.magnificationGesture)
        [self.view.superview addGestureRecognizer:self.magnificationGesture];
}
- (void)setMagnificationGesture:(NSMagnificationGestureRecognizer *)gesture {
    [_magnificationGesture.view removeGestureRecognizer:_magnificationGesture];
    _magnificationGesture = gesture;
    gesture.delegate = self;
    [self.view.superview addGestureRecognizer:gesture];
}
- (BOOL)hitAtWindowPoint:(NSPoint)point {
    NSView *parent = self.view.superview;
    NSView *hit = [parent hitTest:[parent.superview convertPoint:point fromView:nil]];
    return [hit isDescendantOf:self.view];
}
- (void)prepareMouseDown:(NSEvent *)event {
    if (self.preparedMouseDownEvent == event) return;
    self.preparedMouseDownEvent = event;
    if (self.onDismiss) self.onDismiss();
    self.phase = GAGlyphInteractionReady;
    if (event.clickCount != 2 || !self.onClick || !self.hasGlyphAtPoint) return;
    NSPoint point = [self.view convertPoint:event.locationInWindow fromView:nil];
    if (!self.hasGlyphAtPoint(point)) return;
    // Commit before the callback, which may navigate away from this view.
    self.phase = GAGlyphInteractionDoubleClick;
    self.onClick(point, YES);
}
- (void)mouseDown:(NSEvent *)event {
    [self prepareMouseDown:event];
    // Hand off from the view, after AppKit has gathered the recognizers.
    if (self.phase == GAGlyphInteractionReady)
        [self.view.window performWindowDragWithEvent:event];
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldAttemptToRecognizeWithEvent:(NSEvent *)event {
    // Recognizers see the stream before the view, whose mouseDown may be queued.
    // Prepare once before any recognizer can act on this mouse-down.
    if (gesture == self.magnificationGesture && GAEventIsContextClick(event)) return NO;
    if (![self hitAtWindowPoint:event.locationInWindow]) return NO;
    if (event.type == NSEventTypeLeftMouseDown) {
        [self prepareMouseDown:event];
        return self.phase != GAGlyphInteractionDoubleClick;
    }
    return YES;
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldReceiveTouch:(NSTouch *)touch {
    (void)gesture;
    if (touch.type != NSTouchTypeDirect) return NO;
    if (![self hitAtWindowPoint:[touch locationInView:nil]]) return NO;
    if (touch.phase == NSTouchPhaseBegan) self.phase = GAGlyphInteractionReady;
    return YES;
}
- (BOOL)gestureRecognizerShouldBegin:(NSGestureRecognizer *)gesture {
    if (gesture == self.magnificationGesture) return YES;
    if (self.phase != GAGlyphInteractionReady) return NO;
    return gesture != self.press ||
        (self.hasGlyphAtPoint && self.hasGlyphAtPoint([gesture locationInView:self.view]));
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture
    shouldRequireFailureOfGestureRecognizer:(NSGestureRecognizer *)other {
    // Give AppKit's view-owned click priority over our direct-touch clicks.
    return (gesture == self.click || gesture == self.doubleTap) &&
        [other isKindOfClass:NSClickGestureRecognizer.class] && other.target == self.view;
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(NSGestureRecognizer *)other {
    // Keep direct single/double taps immediate when no native click handles them.
    return (gesture == self.click && other == self.doubleTap) ||
        (gesture == self.doubleTap && other == self.click);
}
- (void)clicked:(NSClickGestureRecognizer *)gesture {
    // The double-tap action owns the second tap's click callback.
    if (self.phase == GAGlyphInteractionReady &&
        self.doubleTap.state != NSGestureRecognizerStateRecognized && self.onClick)
        self.onClick([gesture locationInView:self.view], NO);
}
- (void)doubleTapped:(NSClickGestureRecognizer *)gesture {
    if (self.phase == GAGlyphInteractionReady && self.onClick)
        self.onClick([gesture locationInView:self.view], YES);
}
- (void)pressed:(NSPressGestureRecognizer *)gesture {
    if (gesture.state == NSGestureRecognizerStateCancelled) {
        if (self.phase == GAGlyphInteractionPressed && self.onDismiss) self.onDismiss();
        return;
    }
    if (gesture.state != NSGestureRecognizerStateBegan || self.phase != GAGlyphInteractionReady) return;
    self.phase = GAGlyphInteractionPressed;
    if (self.onPress) self.onPress([gesture locationInView:self.view]);
}
@end
