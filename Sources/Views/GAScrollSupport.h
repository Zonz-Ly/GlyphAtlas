#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

NS_INLINE void GAScrollToProposedBounds(NSScrollView *scrollView, NSRect proposed) {
    NSClipView *clip = scrollView.contentView;
    [clip scrollToPoint:[clip constrainBoundsRect:proposed].origin];
    [scrollView reflectScrolledClipView:clip];
}

/// At the top leave the toolbar clear, then let AppKit draw its native background.
FOUNDATION_EXPORT void GASetToolbarContentOverlap(NSWindow * _Nullable window, BOOL overlapsToolbar);

/// Range of allowed clip view origins, including content insets.
FOUNDATION_EXPORT NSRect GAScrollPositionLimits(NSScrollView *scrollView);
FOUNDATION_EXPORT void GAScrollToVerticalEdge(NSScrollView *scrollView, BOOL bottom);

/// Applies a geometry change while preserving both scrollbar positions.
/// A missing scroll view or an axis without a scroll range is treated as centered.
FOUNDATION_EXPORT void GAPreserveScrollPosition(NSScrollView * _Nullable scrollView,
                                                 void (^changes)(void));

NS_ASSUME_NONNULL_END
