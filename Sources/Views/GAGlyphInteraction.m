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

@interface GAGlyphClickRecognizer : NSClickGestureRecognizer
@property(nonatomic) NSInteger clickCount;
@end
@implementation GAGlyphClickRecognizer
- (void)mouseUp:(NSEvent *)event {
    self.clickCount = event.clickCount;
    [super mouseUp:event];
}
- (void)touchesBeganWithEvent:(NSEvent *)event {
    self.clickCount = 1;
    [super touchesBeganWithEvent:event];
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
@property(nonatomic, strong) GAGlyphClickRecognizer *click;
@property(nonatomic, strong) NSClickGestureRecognizer *doubleTap;
@property(nonatomic, strong) GAGlyphPressRecognizer *press;
@property(nonatomic, strong) NSEvent *mouseDownEvent;
@property(nonatomic, weak) NSEvent *preparedMouseDownEvent;
@property(nonatomic) BOOL pressed;
@property(nonatomic) BOOL dragging;
@end

@implementation GAGlyphInteraction
- (instancetype)initWithView:(NSView *)view {
    return [self initWithView:view pointerOnly:NO];
}
- (instancetype)initWithView:(NSView *)view pointerOnly:(BOOL)pointerOnly {
    self = [super init];
    if (self) {
        _view = view;
        GAGlyphClickRecognizer *click = [[GAGlyphClickRecognizer alloc] initWithTarget:self action:@selector(clicked:)];
        _click = click;
        click.delaysPrimaryMouseButtonEvents = NO;
        NSMutableArray<NSGestureRecognizer *> *gestures = [NSMutableArray arrayWithObject:click];
        if (pointerOnly) {
            click.allowedTouchTypes = 0;
        } else {
            _press = [[GAGlyphPressRecognizer alloc] initWithTarget:self action:@selector(pressed:)];
            _press.delaysPrimaryMouseButtonEvents = NO;
            _press.pressureConfiguration = [[NSPressureConfiguration alloc] initWithPressureBehavior:NSPressureBehaviorPrimaryDeepClick];
            [gestures addObject:_press];
        }
        NSPanGestureRecognizer *pan = [[NSPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragged:)];
        pan.allowedTouchTypes = 0;
        pan.delaysPrimaryMouseButtonEvents = NO;
        [gestures addObject:pan];
        for (NSGestureRecognizer *gesture in gestures) {
            gesture.delegate = self;
            [view addGestureRecognizer:gesture];
        }
        if (!pointerOnly) {
            if (@available(macOS 27.0, *)) {
                click.cancellableByScrollGesture = YES;
                _press.cancellableByScrollGesture = YES;
                NSClickGestureRecognizer *doubleTap = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(doubleTapped:)];
                _doubleTap = doubleTap;
                doubleTap.buttonMask = 0;
                doubleTap.numberOfClicksRequired = 2;
                doubleTap.cancellableByScrollGesture = YES;
                doubleTap.delegate = self;
                [view addGestureRecognizer:doubleTap];
            }
        }
    }
    return self;
}
- (BOOL)pressEnabled { return self.press.enabled; }
- (void)setPressEnabled:(BOOL)enabled { self.press.enabled = enabled; }
- (void)mouseDown:(NSEvent *)event {
    if (self.preparedMouseDownEvent == event) return;
    self.preparedMouseDownEvent = event;
    if (self.onBegin) self.onBegin();
    if (self.onDismiss) self.onDismiss();
    self.mouseDownEvent = event;
    self.pressed = NO;
    self.dragging = NO;
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldAttemptToRecognizeWithEvent:(NSEvent *)event {
    // Recognizers see the stream before the view, whose mouseDown may be queued.
    // Reset hold/drag state here so the previous press cannot block a new pan.
    if ([gesture isKindOfClass:NSPanGestureRecognizer.class] && event.type == NSEventTypeLeftMouseDown)
        [self mouseDown:event];
    return YES;
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldReceiveTouch:(NSTouch *)touch {
    (void)gesture;
    if (touch.type != NSTouchTypeDirect) return NO;
    if (touch.phase == NSTouchPhaseBegan) {
        self.mouseDownEvent = nil;
        self.pressed = NO;
        self.dragging = NO;
    }
    return YES;
}
- (BOOL)gestureRecognizerShouldBegin:(NSGestureRecognizer *)gesture {
    if ([gesture isKindOfClass:NSPanGestureRecognizer.class]) return !self.pressed;
    if (gesture != self.press) return !self.pressed && !self.dragging;
    return !self.dragging && self.canPress && self.canPress([gesture locationInView:self.view]);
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
- (void)clicked:(GAGlyphClickRecognizer *)gesture {
    // The double-tap action owns the second tap's click callback.
    if (!self.pressed && !self.dragging && self.doubleTap.state != NSGestureRecognizerStateRecognized && self.onClick)
        self.onClick([gesture locationInView:self.view], gesture.clickCount == 2);
    self.mouseDownEvent = nil;
}
- (void)doubleTapped:(NSClickGestureRecognizer *)gesture {
    if (!self.pressed && !self.dragging && self.onClick)
        self.onClick([gesture locationInView:self.view], YES);
}
- (void)pressed:(NSPressGestureRecognizer *)gesture {
    if (gesture.state == NSGestureRecognizerStateCancelled) {
        if (self.pressed && self.onDismiss) self.onDismiss();
        return;
    }
    if (gesture.state != NSGestureRecognizerStateBegan || self.pressed) return;
    self.pressed = YES;
    self.mouseDownEvent = nil;
    if (self.onPress) self.onPress([gesture locationInView:self.view]);
}
- (void)dragged:(NSPanGestureRecognizer *)gesture {
    if (gesture.state != NSGestureRecognizerStateBegan || !self.mouseDownEvent) return;
    [self performWindowDragWithEvent:self.mouseDownEvent];
}
- (void)performWindowDragWithEvent:(NSEvent *)event {
    self.dragging = YES;
    if (self.onDismiss) self.onDismiss();
    [self.view.window performWindowDragWithEvent:event];
    self.mouseDownEvent = nil;
}
@end
