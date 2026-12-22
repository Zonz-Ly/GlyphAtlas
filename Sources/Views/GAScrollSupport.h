#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Resolve AppKit key bindings, normalizing equivalent preview scroll commands.
FOUNDATION_EXPORT SEL _Nullable GAPreviewCommandForEvent(NSEvent *event);

/// Convert an unmodified vertical wheel to horizontal movement, leaving gestures to the caller.
FOUNDATION_EXPORT BOOL GAScrollHorizontallyForWheel(NSScrollView *scrollView, NSEvent *event, BOOL rightToLeft);

NS_INLINE void GAScrollToProposedBounds(NSScrollView *scrollView, NSRect proposed) {
    NSClipView *clip = scrollView.contentView;
    [clip scrollToPoint:[clip constrainBoundsRect:proposed].origin];
    [scrollView reflectScrolledClipView:clip];
}

/// Keep the toolbar clear when its separator is hidden.
FOUNDATION_EXPORT void GASetToolbarSeparatorStyle(NSWindow * _Nullable window, NSTitlebarSeparatorStyle style);

/// Range of allowed clip view origins, including content insets.
FOUNDATION_EXPORT NSRect GAScrollPositionLimits(NSScrollView *scrollView);
FOUNDATION_EXPORT void GAScrollToVerticalEdge(NSScrollView *scrollView, BOOL bottom);

/// Applies a geometry change while preserving both scrollbar positions.
/// A missing scroll view or an axis without a scroll range is treated as centered.
FOUNDATION_EXPORT void GAPreserveScrollPosition(NSScrollView * _Nullable scrollView,
                                                 void (^changes)(void));

NS_ASSUME_NONNULL_END
