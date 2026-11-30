#import "GABackToolbarHostView.h"

static NSMenu *GAUpdatedBackHistory(NSMenu *menu) {
    [menu.delegate menuNeedsUpdate:menu];
    return menu;
}

@interface GABackSegmentedControl : NSSegmentedControl
@end

@implementation GABackSegmentedControl
- (NSMenu *)menuForEvent:(NSEvent *)event {
    (void)event;
    // Return even an empty menu, so a secondary click stays in this component.
    return GAUpdatedBackHistory(self.menu);
}
@end

@interface GABackToolbarHostView ()
@property (nonatomic, copy) NSArray<NSLayoutConstraint *> *controlFrameConstraints;
@end

@implementation GABackToolbarHostView

- (instancetype)initWithImage:(NSImage *)image history:(NSMenu *)history
                       target:(id)target action:(SEL)action {
    self = [super initWithFrame:NSZeroRect];
    if (self) {
        _history = history;
        _control = [GABackSegmentedControl segmentedControlWithImages:@[image]
            trackingMode:NSSegmentSwitchTrackingMomentary target:target action:action];
        _control.accessibilityLabel = image.accessibilityDescription;
        [_control setToolTip:image.accessibilityDescription forSegment:0];
        [_control setMenu:history forSegment:0];
        [_control setShowsMenuIndicator:NO forSegment:0];
        _control.menu = history;
        self.menu = history;
        if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion == 12)
            [_control setWidth:31 forSegment:0];
        [_control sizeToFit];
        self.frame = _control.frame;
        _control.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_control];
        // Layout anchors describe the alignment rect. Keep the entire frame,
        // including native decoration outside that rect, inside the host.
        _controlFrameConstraints = @[
            [_control.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_control.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_control.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_control.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        ];
        [NSLayoutConstraint activateConstraints:_controlFrameConstraints];
    }
    return self;
}

- (void)updateConstraints {
    // Automatic segment metrics can change when AppKit installs the toolbar.
    NSEdgeInsets insets = self.control.alignmentRectInsets;
    self.controlFrameConstraints[0].constant = insets.left;
    self.controlFrameConstraints[1].constant = -insets.right;
    self.controlFrameConstraints[2].constant = insets.top;
    self.controlFrameConstraints[3].constant = -insets.bottom;
    [super updateConstraints];
}

- (BOOL)mouseDownCanMoveWindow { return NO; }

- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    (void)event;
    return YES;
}

- (NSView *)hitTest:(NSPoint)point {
    NSPoint local = [self convertPoint:point fromView:self.superview];
    if (!self.window || self.hiddenOrHasHiddenAncestor ||
        !NSPointInRect(local, NSIntersectionRect(self.bounds, self.visibleRect))) return nil;
    if (!self.control.enabled || ![self.control isEnabledForSegment:0]) return self;
    return [super hitTest:point] ?: self;
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    (void)event;
    return GAUpdatedBackHistory(self.history);
}

- (void)rightMouseDown:(NSEvent *)event {
    NSMenu *menu = [self menuForEvent:event];
    if (menu.numberOfItems) [NSMenu popUpContextMenu:menu withEvent:event forView:self];
}

- (void)mouseDown:(NSEvent *)event {
    if (event.modifierFlags & NSEventModifierFlagControl) [self rightMouseDown:event];
    // NSWindow keeps delivering this sequence here, even if the segment becomes
    // enabled or the pointer leaves. Never forward it to the native control.
}

- (void)mouseDragged:(NSEvent *)event { (void)event; }
- (void)mouseUp:(NSEvent *)event { (void)event; }

- (void)invalidate {
    self.control.enabled = NO;
    self.control.target = nil;
    self.control.action = NULL;
    [self.control setMenu:nil forSegment:0];
    self.control.menu = nil;
    self.menu = nil;
    self.history.delegate = nil;
    [self.history removeAllItems];
}

@end
