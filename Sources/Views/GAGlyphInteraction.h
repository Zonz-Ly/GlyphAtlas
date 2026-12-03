#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// These views finish primary clicks themselves, after gesture recognition.
@protocol GAGlyphInteractionOwner <NSObject>
@end

FOUNDATION_EXPORT BOOL GAViewOwnsGlyphInteraction(NSView * _Nullable view);
FOUNDATION_EXPORT NSNotificationName const GAGlyphPreviewWillScrollNotification;

@interface GAGlyphPreviewScrollView : NSScrollView
@end

/// Native click, hold, Force Click and pointer-window-drag arbitration.
@interface GAGlyphInteraction : NSObject
- (instancetype)initWithView:(NSView *)view;
/// Pointer clicks and window dragging without taking over direct-touch routing.
- (instancetype)initWithView:(NSView *)view pointerOnly:(BOOL)pointerOnly;
@property(nonatomic, copy, nullable) void (^onBegin)(void);
@property(nonatomic) BOOL pressEnabled;
@property(nonatomic, copy, nullable) BOOL (^canPress)(NSPoint point);
@property(nonatomic, copy, nullable) void (^onClick)(NSPoint point, BOOL doubleClick);
@property(nonatomic, copy, nullable) void (^onPress)(NSPoint point);
@property(nonatomic, copy, nullable) void (^onDismiss)(void);
- (void)mouseDown:(NSEvent *)event;
/// Also accepts an existing native touch-to-window-drag handoff.
- (void)performWindowDragWithEvent:(NSEvent *)event;
@end

NS_ASSUME_NONNULL_END
