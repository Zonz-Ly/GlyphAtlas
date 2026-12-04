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
@property(nonatomic) BOOL pressEnabled;
@property(nonatomic, copy, nullable) BOOL (^canPress)(NSPoint point);
@property(nonatomic, copy, nullable) void (^onClick)(NSPoint point, BOOL doubleClick);
@property(nonatomic, copy, nullable) void (^onPress)(NSPoint point);
@property(nonatomic, copy, nullable) void (^onDismiss)(void);
- (void)mouseDown:(NSEvent *)event;
@end

NS_ASSUME_NONNULL_END
