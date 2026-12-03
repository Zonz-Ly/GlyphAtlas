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
typedef NS_OPTIONS(NSUInteger, GAGlyphInteractionOptions) {
    GAGlyphInteractionPress = 1 << 0,
    GAGlyphInteractionDirectTouch = 1 << 1,
};

@interface GAGlyphInteraction : NSObject
- (instancetype)initWithView:(NSView *)view options:(GAGlyphInteractionOptions)options;
@property(nonatomic) BOOL pressEnabled;
/// Optional mouse-down hit filter for recognizers hosted by a containing view.
@property(nonatomic, copy, nullable) BOOL (^canBeginAtPoint)(NSPoint point);
@property(nonatomic, copy, nullable) BOOL (^canPress)(NSPoint point);
@property(nonatomic, copy, nullable) void (^onClick)(NSPoint point, BOOL doubleClick);
@property(nonatomic, copy, nullable) void (^onPress)(NSPoint point);
@property(nonatomic, copy, nullable) void (^onDismiss)(void);
- (void)mouseDown:(NSEvent *)event;
@end

NS_ASSUME_NONNULL_END
