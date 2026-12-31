#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, GAPreviewScrollUnit) {
    GAScrollNone,
    GAScrollRow,
    GAScrollColumn,
    GAScrollPage,
    GAScrollEdge,
};

/// Forward follows reading order, down for rows and left for vertical columns.
typedef struct { GAPreviewScrollUnit unit; BOOL forward; } GAPreviewScrollCommand;

/// Resolve equivalent AppKit key bindings to the same preview command.
FOUNDATION_EXPORT GAPreviewScrollCommand GAPreviewCommandForEvent(NSEvent *event);

/// Translate plain vertical wheels only. Leave gestures and momentum to AppKit.
FOUNDATION_EXPORT BOOL GAScrollHorizontallyForWheel(NSScrollView *scrollView, NSEvent *event, BOOL rightToLeft);

/// Space taken from the clip by a legacy scroller, separate from toolbar insets.
FOUNDATION_EXPORT NSEdgeInsets GAPreviewScrollerInsets(NSScrollView *scrollView);

/// The native scroll edge needs a background to fade content under the toolbar.
/// Earlier systems show the preview container through the gap above the scroller.
NS_INLINE void GASetPreviewScrollBackground(NSScrollView *scrollView, NSColor *color) {
    if (@available(macOS 26.0, *)) scrollView.backgroundColor = color;
    else scrollView.drawsBackground = NO;
}

/// Clear any old toolbar inset when disabling automatic adjustment, then retile.
FOUNDATION_EXPORT void GASetAutomaticScrollInsets(NSScrollView *scrollView, BOOL enabled);

NS_INLINE void GAScrollToProposedBounds(NSScrollView *scrollView, NSRect proposed) {
    NSClipView *clip = scrollView.contentView;
    [clip scrollToPoint:[clip constrainBoundsRect:proposed].origin];
    [scrollView reflectScrolledClipView:clip];
}

NS_INLINE void GAScrollToOrigin(NSScrollView *scrollView, NSPoint origin) {
    NSRect bounds = scrollView.contentView.bounds;
    bounds.origin = origin;
    GAScrollToProposedBounds(scrollView, bounds);
}

/// Offset in the clip view's own coordinates.
NS_INLINE void GAScrollByOffset(NSScrollView *scrollView, BOOL horizontal, CGFloat offset) {
    NSRect bounds = scrollView.contentView.bounds;
    if (horizontal) bounds.origin.x += offset;
    else bounds.origin.y += offset;
    GAScrollToProposedBounds(scrollView, bounds);
}

/// Positive distances move down the rows or left across vertical columns.
NS_INLINE void GAScrollByReadingDistance(NSScrollView *scrollView, BOOL horizontal, CGFloat distance) {
    if (horizontal || !scrollView.contentView.flipped) distance = -distance;
    GAScrollByOffset(scrollView, horizontal, distance);
}

/// Keep the toolbar clear when its separator is hidden.
FOUNDATION_EXPORT void GASetToolbarOverlap(NSWindow * _Nullable window, BOOL overlaps);

/// Range of allowed clip view origins, including content insets.
FOUNDATION_EXPORT NSRect GAScrollPositionLimits(NSScrollView *scrollView);

/// Compare against the constrained top edge, ignoring elastic overscroll.
FOUNDATION_EXPORT BOOL GAScrolledPastTop(NSScrollView *scrollView);

/// The first row is at the top. The first column of vertical text is on the right.
FOUNDATION_EXPORT void GAScrollToReadingEdge(NSScrollView *scrollView, BOOL verticalWriting, BOOL end);

NS_INLINE void GAScrollToVerticalEdge(NSScrollView *scrollView, BOOL bottom) {
    GAScrollToReadingEdge(scrollView, NO, bottom);
}

/// Applies a geometry change while preserving both scrollbar positions.
/// A missing scroll view or an axis without a scroll range is treated as centered.
FOUNDATION_EXPORT void GAPreserveScrollPosition(NSScrollView * _Nullable scrollView,
                                                 void (^changes)(void));

NS_ASSUME_NONNULL_END
