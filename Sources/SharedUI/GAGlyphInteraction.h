#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSNotificationName const GAGlyphPreviewWillScrollNotification;

/// Whether a continuous gesture carries a movement to apply.
NS_INLINE BOOL GAGestureIsUpdating(NSGestureRecognizer *gesture) {
    return gesture.state == NSGestureRecognizerStateBegan || gesture.state == NSGestureRecognizerStateChanged;
}

/// Native pinch recognition with source-specific scale consumption.
@interface GAMagnificationGestureRecognizer : NSMagnificationGestureRecognizer
/// Direct touch follows the native distance ratio; trackpad sensitivity is unchanged.
- (CGFloat)consumeScaleWithTrackpadSensitivity:(CGFloat)sensitivity;
@end

@interface GAGlyphPreviewScrollView : NSScrollView
/// Content scrolls on this axis; direct-touch window dragging uses the other.
@property(nonatomic) BOOL scrollsHorizontally;
@end

/// Hand the original mouse-down to the window only if motion defeats the hold.
@interface GAWindowDragPressRecognizer : NSPressGestureRecognizer
/// Direct touch and Force Click do not need additional trackpad feedback.
@property(nonatomic, readonly) BOOL isOrdinaryMousePress;
@end

/// Give a glyph hold priority over AppKit's press-to-mouse compatibility gestures.
@interface GAGlyphPressRecognizer : GAWindowDragPressRecognizer
@property(nonatomic, weak) NSView *glyphView;
@end

/// Native click, hold and Force Click handling with window-drag handoff.
@interface GAGlyphInteraction : NSObject
- (instancetype)initWithView:(NSView *)view;
- (void)setPressEnabled:(BOOL)enabled;
/// Host recognizers above the canvas, retaining AppKit's mouse-compatible taps.
@property(nonatomic, nullable) NSMagnificationGestureRecognizer *magnificationGesture;
- (void)viewDidMoveToSuperview;
/// Shared hit test for double-click activation and glyph inspection.
@property(nonatomic, copy, nullable) BOOL (^hasGlyphAtPoint)(NSPoint point);
@property(nonatomic, copy, nullable) void (^onClick)(NSPoint point, BOOL doubleClick);
@property(nonatomic, copy, nullable) void (^onPress)(NSPoint point);
@property(nonatomic, copy, nullable) void (^onDismiss)(void);
- (void)mouseDown:(NSEvent *)event;
@end

NS_ASSUME_NONNULL_END
