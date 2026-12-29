#import "GAScrollSupport.h"
#import "GAAppKit.h"

// Read AppKit's key binding without applying text commands to the current responder.
@interface GAPreviewKeyBinding : NSResponder
@property (nonatomic) SEL command;
@end

@implementation GAPreviewKeyBinding
- (void)doCommandBySelector:(SEL)command {
    self.command = command;
}

- (void)insertText:(id)text {
}
@end

GAPreviewScrollCommand GAPreviewCommandForEvent(NSEvent *event) {
    GAPreviewKeyBinding *binding = [GAPreviewKeyBinding new];
    [binding interpretKeyEvents:@[event]];
    SEL cmd = binding.command;
    if (cmd == @selector(scrollToBeginningOfDocument:) || cmd == @selector(moveToBeginningOfDocument:))
        return (GAPreviewScrollCommand){GAScrollEdge, NO};
    if (cmd == @selector(scrollToEndOfDocument:) || cmd == @selector(moveToEndOfDocument:))
        return (GAPreviewScrollCommand){GAScrollEdge, YES};
    if (cmd == @selector(scrollPageUp:) || cmd == @selector(pageUp:)) return (GAPreviewScrollCommand){GAScrollPage, NO};
    if (cmd == @selector(scrollPageDown:) || cmd == @selector(pageDown:)) return (GAPreviewScrollCommand){GAScrollPage, YES};
    if (cmd == @selector(scrollLineUp:) || cmd == @selector(moveUp:)) return (GAPreviewScrollCommand){GAScrollRow, NO};
    if (cmd == @selector(scrollLineDown:) || cmd == @selector(moveDown:)) return (GAPreviewScrollCommand){GAScrollRow, YES};
    if (cmd == @selector(moveRight:)) return (GAPreviewScrollCommand){GAScrollColumn, NO};
    if (cmd == @selector(moveLeft:)) return (GAPreviewScrollCommand){GAScrollColumn, YES};
    return (GAPreviewScrollCommand){GAScrollNone, NO};
}

BOOL GAScrollHorizontallyForWheel(NSScrollView *scrollView, NSEvent *event, BOOL rightToLeft) {
    if (event.phase != NSEventPhaseNone || event.momentumPhase != NSEventPhaseNone ||
        !GAModifiersAre(event.modifierFlags, 0) || fabs(event.scrollingDeltaY) <= fabs(event.scrollingDeltaX))
        return NO;
    NSRect proposed = scrollView.contentView.bounds;
    CGFloat unit = event.hasPreciseScrollingDeltas ? 1 : scrollView.horizontalLineScroll;
    proposed.origin.x += event.scrollingDeltaY * (rightToLeft ? unit : -unit);
    GAScrollToProposedBounds(scrollView, proposed);
    return YES;
}

NSEdgeInsets GAPreviewScrollerInsets(NSScrollView *scrollView) {
    if (scrollView.scrollerStyle != NSScrollerStyleLegacy) return NSEdgeInsetsZero;
    NSRect frame = scrollView.contentView.frame, bounds = scrollView.bounds;
    if (scrollView.hasHorizontalScroller)
        return NSEdgeInsetsMake(0, 0, MAX(0, NSHeight(bounds) - NSHeight(frame)), 0);
    return NSEdgeInsetsMake(0, MAX(0, NSMinX(frame) - NSMinX(bounds)), 0,
                            MAX(0, NSMaxX(bounds) - NSMaxX(frame)));
}

void GASetAutomaticScrollInsets(NSScrollView *scrollView, BOOL enabled) {
    scrollView.automaticallyAdjustsContentInsets = enabled;
    if (!enabled) scrollView.contentInsets = NSEdgeInsetsZero;
    [scrollView tile];
}

void GASetToolbarOverlap(NSWindow *window, BOOL overlaps) {
    NSTitlebarSeparatorStyle style = overlaps ? NSTitlebarSeparatorStyleAutomatic : NSTitlebarSeparatorStyleNone;
    BOOL transparent = !overlaps;
    if (window.titlebarAppearsTransparent != transparent) window.titlebarAppearsTransparent = transparent;
    if (window.titlebarSeparatorStyle != style) window.titlebarSeparatorStyle = style;
}

// Ask the clip view for its actual limits, including any content insets.
// The views use custom content sizing rather than NSScrollView magnification.
NSRect GAScrollPositionLimits(NSScrollView *scrollView) {
    NSClipView *clip = scrollView.contentView;
    NSRect document = scrollView.documentView.frame;
    NSRect proposed = clip.bounds;
    proposed.origin = NSMakePoint(NSMinX(document) - NSWidth(proposed),
                                  NSMinY(document) - NSHeight(proposed));
    NSPoint minimum = [clip constrainBoundsRect:proposed].origin;
    proposed.origin = NSMakePoint(NSMaxX(document), NSMaxY(document));
    NSPoint maximum = [clip constrainBoundsRect:proposed].origin;
    return NSMakeRect(minimum.x, minimum.y, MAX(0, maximum.x - minimum.x),
                       MAX(0, maximum.y - minimum.y));
}

BOOL GAScrolledPastTop(NSScrollView *scrollView) {
    NSClipView *clip = scrollView.contentView;
    NSRect limits = GAScrollPositionLimits(scrollView);
    CGFloat y = NSMinY([clip constrainBoundsRect:clip.bounds]);
    return (clip.isFlipped ? y - NSMinY(limits) : NSMaxY(limits) - y) > 0.5;
}

void GAScrollToReadingEdge(NSScrollView *scrollView, BOOL verticalWriting, BOOL end) {
    NSClipView *clip = scrollView.contentView;
    NSRect limits = GAScrollPositionLimits(scrollView);
    NSRect bounds = clip.bounds;
    if (verticalWriting) bounds.origin.x = end ? NSMinX(limits) : NSMaxX(limits);
    else bounds.origin.y = clip.isFlipped != end ? NSMinY(limits) : NSMaxY(limits);
    GAScrollToProposedBounds(scrollView, bounds);
}

static NSPoint GACaptureScrollPosition(NSScrollView *scrollView) {
    NSRect bounds = scrollView.contentView.bounds;
    if (scrollView.documentView == nil || NSWidth(bounds) <= 0 || NSHeight(bounds) <= 0)
        return NSMakePoint(0.5, 0.5);
    NSRect limits = GAScrollPositionLimits(scrollView);
    return NSMakePoint(NSWidth(limits) > 0.5
                           ? MIN(1, MAX(0, (NSMinX(bounds) - NSMinX(limits)) / NSWidth(limits))) : 0.5,
                       NSHeight(limits) > 0.5
                           ? MIN(1, MAX(0, (NSMinY(bounds) - NSMinY(limits)) / NSHeight(limits))) : 0.5);
}

void GAPreserveScrollPosition(NSScrollView *scrollView, void (^changes)(void)) {
    NSPoint position = GACaptureScrollPosition(scrollView);
    changes();
    if (scrollView.documentView == nil) return;
    [scrollView layoutSubtreeIfNeeded];
    NSClipView *clip = scrollView.contentView;
    if (NSWidth(clip.bounds) <= 0 || NSHeight(clip.bounds) <= 0) return;
    NSRect limits = GAScrollPositionLimits(scrollView);
    NSRect proposed = clip.bounds;
    proposed.origin = NSMakePoint(NSMinX(limits) + position.x * NSWidth(limits),
                                  NSMinY(limits) + position.y * NSHeight(limits));
    GAScrollToProposedBounds(scrollView, proposed);
}

