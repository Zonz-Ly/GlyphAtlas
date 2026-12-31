#import <AppKit/AppKit.h>

static const CGFloat GAMinimumPreviewDimension = 300;

// A direct tap can reach the view as a mouse pair at touch-up. AppKit
// converts the touch timestamp to integral nanoseconds in the mouse event.
NS_INLINE BOOL GAMouseDownFromTouch(NSEvent *event, NSTimeInterval touchEnd) {
    return touchEnd && fabs(event.timestamp - touchEnd) * NSEC_PER_SEC <= 1;
}

/// Fill the parent using native alignment rects on all four sides.
NS_INLINE void GAAddFillingSubview(NSView *parent, NSView *view) {
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [parent addSubview:view];
    [NSLayoutConstraint activateConstraints:@[
        [view.leadingAnchor constraintEqualToAnchor:parent.leadingAnchor],
        [view.trailingAnchor constraintEqualToAnchor:parent.trailingAnchor],
        [view.topAnchor constraintEqualToAnchor:parent.topAnchor],
        [view.bottomAnchor constraintEqualToAnchor:parent.bottomAnchor],
    ]];
}

// AppKit can expose the cell as the focused element and skip its control.
NS_INLINE void GASetControlAccessibilityLabel(NSControl *control, NSString *label) {
    control.accessibilityLabel = label;
    [control.cell setAccessibilityLabel:label];
}

NS_INLINE void GAPerformHoldFeedback(void) {
    [NSHapticFeedbackManager.defaultPerformer performFeedbackPattern:NSHapticFeedbackPatternGeneric
        performanceTime:NSHapticFeedbackPerformanceTimeNow];
}

/// One native segment with a press-and-hold menu.
NS_INLINE NSSegmentedControl *GAToolbarMenuButton(NSImage *image, NSMenu *menu, id target, SEL action,
                                                BOOL sidebarHidden) {
    NSSegmentedControl *button = [NSSegmentedControl segmentedControlWithImages:@[image]
        trackingMode:NSSegmentSwitchTrackingMomentary target:target action:action];
    if (!@available(macOS 26.0, *)) {
        button.segmentStyle = NSSegmentStyleSeparated;
        if (sidebarHidden) [button setWidth:20 forSegment:0];
    }
    button.accessibilityLabel = image.accessibilityDescription;
    [button setMenu:menu forSegment:0];
    return button;
}

NS_INLINE NSAlert *GAFontOpenAlert(NSURL *url) {
    NSAlert *alert = [NSAlert new];
    alert.messageText = NSLocalizedString(@"Cannot Open Font", @"Open a single font");
    alert.informativeText = url.lastPathComponent;
    return alert;
}

/// AppKit hitTest: takes a point in the superview, or in window coordinates at the root.
NS_INLINE NSView *GAHitTestAtWindowPoint(NSView *view, NSPoint point) {
    NSView *parent = view.superview;
    return [view hitTest:parent ? [parent convertPoint:point fromView:nil] : point];
}

/// Views that handle primary activation and its navigation cleanup themselves.
@protocol GAPrimaryClickOwner <NSObject>
@end

NS_INLINE BOOL GAViewOwnsPrimaryClick(NSView *view) {
    return [view conformsToProtocol:@protocol(GAPrimaryClickOwner)];
}

#if __MAC_OS_X_VERSION_MAX_ALLOWED < 260000
static const NSControlSize NSControlSizeExtraLarge API_AVAILABLE(macos(26.0)) = 4;

@interface NSGestureRecognizer (GAMacOS26SDKDeclarations)
@property (readonly) NSEventModifierFlags modifierFlags API_AVAILABLE(macos(26.0));
@end

/// Public Tahoe API, declared here for builds using an earlier SDK.
API_AVAILABLE(macos(26.0))
@interface NSSplitViewItemAccessoryViewController : NSViewController
@property (nonatomic) BOOL automaticallyAppliesContentInsets;
@end

@interface NSSplitViewItem (GAMacOS26SDKDeclarations)
@property (nonatomic) BOOL automaticallyAdjustsSafeAreaInsets API_AVAILABLE(macos(26.0));
- (void)addTopAlignedAccessoryViewController:(NSSplitViewItemAccessoryViewController *)controller
    API_AVAILABLE(macos(26.0));
@end
#endif

#if __MAC_OS_X_VERSION_MAX_ALLOWED < 260100
API_AVAILABLE(macos(26.1))
@interface NSScrollEdgeEffectStyle : NSObject
@property (class, strong, readonly) NSScrollEdgeEffectStyle *softStyle;
@end

@interface NSSplitViewItemAccessoryViewController (GAMacOS26_1SDKDeclarations)
@property (strong) NSScrollEdgeEffectStyle *preferredScrollEdgeEffectStyle API_AVAILABLE(macos(26.1));
@end
#endif

#if __MAC_OS_X_VERSION_MAX_ALLOWED < 270000
@interface NSView (GAMacOS27SDKDeclarations)
- (NSDraggingSession *)beginDraggingSessionWithItems:(NSArray<NSDraggingItem *> *)items
                                            gesture:(NSGestureRecognizer *)gesture
                                             source:(id<NSDraggingSource>)source API_AVAILABLE(macos(27.0));
@end

@interface NSGestureRecognizer (GAMacOS27SDKDeclarations)
@property (getter=isCancellableByScrollGesture) BOOL cancellableByScrollGesture API_AVAILABLE(macos(27.0));
@end

@interface NSPanGestureRecognizer (GAMacOS27SDKDeclarations)
@property NSInteger maximumNumberOfTouches API_AVAILABLE(macos(27.0));
@end

@interface NSScrollView (GAMacOS27SDKDeclarations)
@property (readonly) NSGestureRecognizer *scrollGestureForRelationships API_AVAILABLE(macos(27.0));
@end

typedef NS_ENUM(NSInteger, NSMenuItemImageVisibility) {
    NSMenuItemImageVisibilityAutomatic = 0,
    NSMenuItemImageVisibilityVisible = 1,
    NSMenuItemImageVisibilityHidden = 2,
} API_AVAILABLE(macos(27.0));

@interface NSMenuItem (GAMacOS27SDKDeclarations)
@property NSMenuItemImageVisibility preferredImageVisibility API_AVAILABLE(macos(27.0));
@end
#endif

/// Virtual key codes name a physical key, whatever the keyboard layout.
enum {
    GAReturnKeyCode = 36,
    GATabKeyCode = 48,
    GASpaceKeyCode = 49,
    GADeleteKeyCode = 51,
    GAEscapeKeyCode = 53,
    GAEnterKeyCode = 76,
    GAForwardDeleteKeyCode = 117,
    GALeftArrowKeyCode = 123,
    GARightArrowKeyCode = 124,
    GADownArrowKeyCode = 125,
    GAUpArrowKeyCode = 126,
};

NS_INLINE BOOL GAIsHorizontalArrow(NSEvent *event) {
    return event.keyCode == GALeftArrowKeyCode || event.keyCode == GARightArrowKeyCode;
}
NS_INLINE BOOL GAIsVerticalArrow(NSEvent *event) {
    return event.keyCode == GADownArrowKeyCode || event.keyCode == GAUpArrowKeyCode;
}
/// Right and Down move forward through a list or a document.
NS_INLINE BOOL GAIsForwardArrow(NSEvent *event) {
    return event.keyCode == GARightArrowKeyCode || event.keyCode == GADownArrowKeyCode;
}

/// YES when the shortcut modifiers in `modifiers` are exactly `expected`.
/// Caps Lock, the function key, the numeric keypad, Help, and device-dependent
/// bits do not count.
NS_INLINE BOOL GAModifiersAre(NSEventModifierFlags modifiers,
                             NSEventModifierFlags expected) {
    NSEventModifierFlags mask =
        NSEventModifierFlagCommand | NSEventModifierFlagShift |
        NSEventModifierFlagOption | NSEventModifierFlagControl;
    return (modifiers & mask) == expected;
}

NS_INLINE NSControlStateValue GACheckmark(BOOL selected) {
    return selected ? NSControlStateValueOn : NSControlStateValueOff;
}

/// Mouse-down events that open a contextual menu.
NS_INLINE BOOL GAEventIsContextClick(NSEvent *event) {
    return event.type == NSEventTypeRightMouseDown ||
        (event.type == NSEventTypeLeftMouseDown && (event.modifierFlags & NSEventModifierFlagControl));
}

typedef NS_ENUM(NSInteger, GAViewMode) {
    GAViewModeAllGlyphs = 0,
    GAViewModeMultiCharacter = 1,
    GAViewModeSingleGlyph = 2
};

/// TextKit-only controls are unavailable in the two glyph views.
NS_INLINE BOOL GAViewModeSupportsTextLayout(GAViewMode mode) {
    return mode == GAViewModeMultiCharacter;
}
NS_INLINE BOOL GAViewModeSupportsMetrics(GAViewMode mode) {
    return mode != GAViewModeAllGlyphs;
}

NS_INLINE CGFloat GATopOffsetInView(NSView *view, NSRect rect) {
    NSRect bounds = view.bounds;
    return view.flipped ? NSMinY(rect) - NSMinY(bounds) : NSMaxY(bounds) - NSMaxY(rect);
}

NS_INLINE NSString *GAViewModeTitle(GAViewMode mode) {
    if (mode == GAViewModeAllGlyphs) return NSLocalizedString(@"Glyph Grid", @"Glyph Grid view");
    if (mode == GAViewModeMultiCharacter) return NSLocalizedString(@"Characters", @"Characters view");
    return NSLocalizedString(@"Single Glyph", @"Single Glyph view");
}

NS_INLINE void GAAlwaysShowMenuItemImage(NSMenuItem *item) {
    if (@available(macOS 27.0, *)) item.preferredImageVisibility = NSMenuItemImageVisibilityVisible;
}

NS_INLINE void GASetViewModeMenuItemImage(NSMenuItem *item, GAViewMode mode) {
    NSString *symbol = mode == GAViewModeAllGlyphs ? @"square.grid.3x3"
        : mode == GAViewModeMultiCharacter ? @"rectangle.grid.1x2" : @"square";
    item.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:GAViewModeTitle(mode)];
    GAAlwaysShowMenuItemImage(item);
}

/// Tahoe layout adjustments must not change the UI on earlier or later systems.
NS_INLINE BOOL GAUsesMacOS26Layout(void) {
    return NSProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26;
}

/// Tahoe extends the detail pane under the sidebar. Only its background belongs there.
NS_INLINE NSLayoutXAxisAnchor *GAPreviewLeadingAnchor(NSView *pane) {
    return GAUsesMacOS26Layout() ? pane.safeAreaLayoutGuide.leadingAnchor : pane.leadingAnchor;
}
