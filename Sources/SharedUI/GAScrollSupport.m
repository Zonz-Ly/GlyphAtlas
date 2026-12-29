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
    CGFloat unit = event.hasPreciseScrollingDeltas ? 1 : scrollView.horizontalLineScroll;
    GAScrollByOffset(scrollView, YES, event.scrollingDeltaY * (rightToLeft ? unit : -unit));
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
static NSRect GAProposedScrollCorner(NSRect bounds, NSRect document, BOOL maximum) {
    bounds.origin = maximum ? NSMakePoint(NSMaxX(document), NSMaxY(document))
                            : NSMakePoint(NSMinX(document) - NSWidth(bounds), NSMinY(document) - NSHeight(bounds));
    return bounds;
}

NSRect GAScrollPositionLimits(NSScrollView *scrollView) {
    NSClipView *clip = scrollView.contentView;
    NSRect bounds = clip.bounds, document = scrollView.documentView.frame;
    NSPoint minimum = [clip constrainBoundsRect:GAProposedScrollCorner(bounds, document, NO)].origin;
    NSPoint maximum = [clip constrainBoundsRect:GAProposedScrollCorner(bounds, document, YES)].origin;
    return NSMakeRect(minimum.x, minimum.y, MAX(0, maximum.x - minimum.x),
                       MAX(0, maximum.y - minimum.y));
}

BOOL GAScrolledPastTop(NSScrollView *scrollView) {
    NSClipView *clip = scrollView.contentView;
    NSRect bounds = clip.bounds;
    BOOL flipped = clip.flipped;
    NSRect proposed = GAProposedScrollCorner(bounds, scrollView.documentView.frame, !flipped);
    CGFloat top = NSMinY([clip constrainBoundsRect:proposed]);
    CGFloat y = NSMinY([clip constrainBoundsRect:bounds]);
    return (flipped ? y - top : top - y) > 0.5;
}

void GAScrollToReadingEdge(NSScrollView *scrollView, BOOL verticalWriting, BOOL end) {
    NSClipView *clip = scrollView.contentView;
    BOOL maximum = verticalWriting ? !end : clip.flipped == end;
    NSRect bounds = clip.bounds;
    NSPoint edge = GAProposedScrollCorner(bounds, scrollView.documentView.frame, maximum).origin;
    if (verticalWriting) bounds.origin.x = edge.x;
    else bounds.origin.y = edge.y;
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
    GAScrollToOrigin(scrollView, NSMakePoint(NSMinX(limits) + position.x * NSWidth(limits),
                                             NSMinY(limits) + position.y * NSHeight(limits)));
}

