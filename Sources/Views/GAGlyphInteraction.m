#import "GAGlyphInteraction.h"
#import "GAAppKit.h"

NSNotificationName const GAGlyphPreviewWillScrollNotification = @"GAGlyphPreviewWillScrollNotification";

BOOL GAViewOwnsGlyphInteraction(NSView *view) {
    return [view conformsToProtocol:@protocol(GAGlyphInteractionOwner)];
}

@implementation GAGlyphPreviewScrollView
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

@interface GAGlyphInteraction () <NSGestureRecognizerDelegate>
@property(nonatomic, weak) NSView *view;
@property(nonatomic, strong) NSClickGestureRecognizer *click;
@property(nonatomic, strong) NSClickGestureRecognizer *doubleTap;
@property(nonatomic, strong) GAGlyphPressRecognizer *press;
@property(nonatomic, strong) NSEvent *mouseDownEvent;
@property(nonatomic, weak) NSEvent *preparedMouseDownEvent;
@property(nonatomic) BOOL pressed;
@property(nonatomic) BOOL dragging;
@property(nonatomic) BOOL doubleClickHandled;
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
        NSPanGestureRecognizer *pan = [[NSPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragged:)];
        pan.allowedTouchTypes = 0;
        pan.delaysPrimaryMouseButtonEvents = NO;
        for (NSGestureRecognizer *gesture in @[click, _press, pan]) {
            gesture.delegate = self;
            [view addGestureRecognizer:gesture];
        }
        NSClickGestureRecognizer *doubleTap = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(doubleTapped:)];
        _doubleTap = doubleTap;
        doubleTap.buttonMask = 0;
        doubleTap.allowedTouchTypes = NSTouchTypeMaskDirect;
        doubleTap.numberOfClicksRequired = 2;
        doubleTap.delegate = self;
        [view addGestureRecognizer:doubleTap];
        if (@available(macOS 27.0, *)) {
            click.cancellableByScrollGesture = YES;
            _press.cancellableByScrollGesture = YES;
            doubleTap.cancellableByScrollGesture = YES;
        }
    }
    return self;
}
- (BOOL)pressEnabled { return self.press.enabled; }
- (void)setPressEnabled:(BOOL)enabled { self.press.enabled = enabled; }
- (void)mouseDown:(NSEvent *)event {
    if (self.preparedMouseDownEvent == event) return;
    self.preparedMouseDownEvent = event;
    if (self.onDismiss) self.onDismiss();
    self.mouseDownEvent = event;
    self.pressed = NO;
    self.dragging = NO;
    self.doubleClickHandled = NO;
    if (event.clickCount != 2 || !self.onClick || !self.hasGlyphAtPoint) return;
    NSPoint point = [self.view convertPoint:event.locationInWindow fromView:nil];
    if (!self.hasGlyphAtPoint(point)) return;
    // Commit before the callback, which may navigate away from this view.
    self.doubleClickHandled = YES;
    self.mouseDownEvent = nil;
    self.onClick(point, YES);
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldAttemptToRecognizeWithEvent:(NSEvent *)event {
    // Recognizers see the stream before the view, whose mouseDown may be queued.
    // Prepare once before any recognizer can act on this mouse-down.
    (void)gesture;
    if (event.type == NSEventTypeLeftMouseDown) {
        [self mouseDown:event];
        return !self.doubleClickHandled;
    }
    return YES;
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldReceiveTouch:(NSTouch *)touch {
    (void)gesture;
    if (touch.type != NSTouchTypeDirect) return NO;
    if (touch.phase == NSTouchPhaseBegan) {
        self.mouseDownEvent = nil;
        self.pressed = NO;
        self.dragging = NO;
        self.doubleClickHandled = NO;
    }
    return YES;
}
- (BOOL)gestureRecognizerShouldBegin:(NSGestureRecognizer *)gesture {
    if (self.doubleClickHandled) return NO;
    if ([gesture isKindOfClass:NSPanGestureRecognizer.class]) return !self.pressed;
    if (gesture != self.press) return !self.pressed && !self.dragging;
    return !self.dragging && self.hasGlyphAtPoint && self.hasGlyphAtPoint([gesture locationInView:self.view]);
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
    if (!self.doubleClickHandled && !self.pressed && !self.dragging &&
        self.doubleTap.state != NSGestureRecognizerStateRecognized && self.onClick)
        self.onClick([gesture locationInView:self.view], NO);
    self.mouseDownEvent = nil;
}
- (void)doubleTapped:(NSClickGestureRecognizer *)gesture {
    if (!self.doubleClickHandled && !self.pressed && !self.dragging && self.onClick)
        self.onClick([gesture locationInView:self.view], YES);
}
- (void)pressed:(NSPressGestureRecognizer *)gesture {
    if (gesture.state == NSGestureRecognizerStateCancelled) {
        if (self.pressed && self.onDismiss) self.onDismiss();
        return;
    }
    if (gesture.state != NSGestureRecognizerStateBegan || self.pressed || self.doubleClickHandled) return;
    self.pressed = YES;
    self.mouseDownEvent = nil;
    if (self.onPress) self.onPress([gesture locationInView:self.view]);
}
- (void)dragged:(NSPanGestureRecognizer *)gesture {
    if (gesture.state != NSGestureRecognizerStateBegan || !self.mouseDownEvent) return;
    self.dragging = YES;
    if (self.onDismiss) self.onDismiss();
    [self.view.window performWindowDragWithEvent:self.mouseDownEvent];
    self.mouseDownEvent = nil;
}
@end
