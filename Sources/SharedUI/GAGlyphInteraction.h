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

/// The target decides which direction and hit area belong to this one-finger pan.
FOUNDATION_EXPORT NSPanGestureRecognizer *GASingleTouchPan(id<NSGestureRecognizerDelegate> target, SEL action);

@interface GAGlyphPreviewScrollView : NSScrollView
/// Content scrolls on this axis; direct-touch window dragging uses the other.
@property(nonatomic) BOOL scrollsHorizontally;
@end

/// Hand the original mouse-down to the window only if motion defeats the hold.
@interface GAWindowDragPressRecognizer : NSPressGestureRecognizer
/// Direct touch and Force Click do not need additional trackpad feedback.
@property(nonatomic, readonly) BOOL isOrdinaryMousePress;
@end

/// The host chooses which gestures accept direct touch and where to install them.
FOUNDATION_EXPORT void GAConfigurePreviewGestures(id<NSGestureRecognizerDelegate> delegate,
    NSClickGestureRecognizer *click, NSClickGestureRecognizer * _Nullable doubleTap, GAWindowDragPressRecognizer *press);

/// Allow the first tap immediately, alongside the same preview's double tap.
NS_INLINE BOOL GAIsPreviewClickPair(NSGestureRecognizer *gesture, NSGestureRecognizer *other,
                                    NSClickGestureRecognizer *click, NSClickGestureRecognizer * _Nullable doubleTap) {
    return (gesture == click && other == doubleTap) || (gesture == doubleTap && other == click);
}

/// On the second tap only the double-tap action owns the click.
NS_INLINE BOOL GAShouldHandlePreviewClick(NSClickGestureRecognizer *click, NSClickGestureRecognizer * _Nullable doubleTap) {
    return click == doubleTap || doubleTap.state != NSGestureRecognizerStateRecognized;
}

typedef NS_ENUM(NSUInteger, GAGlyphGesture) {
    GAGlyphGestureClick, GAGlyphGestureDoubleClick, GAGlyphGestureInspect,
};
/// Resolve the original glyph at the time of use. Return NO if it disappeared.
typedef BOOL (^GAGlyphAction)(GAGlyphGesture gesture);

/// Native click, hold and Force Click handling with window-drag handoff.
@interface GAGlyphInteraction : NSObject
- (instancetype)initWithView:(NSView *)view;
- (void)setPressEnabled:(BOOL)enabled;
/// Host recognizers above the canvas, retaining AppKit's mouse-compatible taps.
@property(nonatomic, nullable) NSMagnificationGestureRecognizer *magnificationGesture;
- (void)viewDidMoveToSuperview;
/// Capture once on contact, before the document can reflow under the pointer.
@property(nonatomic, copy, nullable) GAGlyphAction _Nullable (^actionAtPoint)(NSPoint point);
@property(nonatomic, copy, nullable) void (^onPrimaryClick)(void);
@property(nonatomic, copy, nullable) void (^onDismiss)(void);
/// The second click can still activate a glyph whose old cell is now empty.
@property(nonatomic, readonly) BOOL hasClickedGlyph;
/// Defer replacing a grid while its native press can still open an inspector.
- (BOOL)deferWhilePressing:(dispatch_block_t)completion;
- (void)mouseDown:(NSEvent *)event;
@end

NS_ASSUME_NONNULL_END
