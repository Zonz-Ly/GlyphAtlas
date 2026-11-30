#import "GABackToolbarHostView.h"

@implementation GABackToolbarHostView

- (instancetype)initWithImage:(NSImage *)image history:(NSMenu *)history
                       target:(id)target action:(SEL)action {
    self = [super initWithFrame:NSZeroRect];
    if (self) {
        _history = history;
        _control = [NSSegmentedControl segmentedControlWithImages:@[image]
            trackingMode:NSSegmentSwitchTrackingMomentary target:target action:action];
        if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion < 26)
            _control.segmentStyle = NSSegmentStyleSeparated;
        _control.accessibilityLabel = image.accessibilityDescription;
        [_control setToolTip:image.accessibilityDescription forSegment:0];
        [_control setMenu:history forSegment:0];
        [_control setShowsMenuIndicator:NO forSegment:0];
        _control.menu = history;
        _control.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_control];
        // Both views expose the native alignment rect, so matching their
        // alignment anchors also contains the full control frame.
        [NSLayoutConstraint activateConstraints:@[
            [_control.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_control.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_control.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_control.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        ]];
    }
    return self;
}

- (NSEdgeInsets)alignmentRectInsets {
    return self.control.alignmentRectInsets;
}

- (NSSize)intrinsicContentSize {
    return self.control.intrinsicContentSize;
}

- (NSControlSize)controlSize {
    return self.control.controlSize;
}

- (void)setControlSize:(NSControlSize)controlSize {
    self.control.controlSize = controlSize;
    [self updateSegmentWidth];
    [self invalidateIntrinsicContentSize];
}

- (void)setAlignmentWidth:(CGFloat)alignmentWidth {
    _alignmentWidth = alignmentWidth;
    [self.control setWidth:alignmentWidth forSegment:0];
    [self updateSegmentWidth];
    [self invalidateIntrinsicContentSize];
}

- (void)updateSegmentWidth {
    if (self.alignmentWidth > 0) {
        // Explicit segment widths still include native padding in the control's
        // alignment size. Measure that padding after the toolbar chooses its size.
        CGFloat adjustment = self.alignmentWidth - self.control.intrinsicContentSize.width;
        if (adjustment != 0)
            [self.control setWidth:[self.control widthForSegment:0] + adjustment forSegment:0];
    }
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
    [self.history.delegate menuNeedsUpdate:self.history];
    return self.history;
}

- (void)rightMouseDown:(NSEvent *)event {
    NSMenu *menu = [self menuForEvent:event];
    if (menu.numberOfItems) [NSMenu popUpContextMenu:menu withEvent:event forView:self];
}

- (void)mouseDown:(NSEvent *)event {
    (void)event;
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
    self.history.delegate = nil;
    [self.history removeAllItems];
}

@end
