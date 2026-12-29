#import "SharedUI/GAFontDropWindow.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSToolbarItemIdentifier const GATextInputItem;
FOUNDATION_EXPORT NSToolbarItemIdentifier const GABackItem;

@interface GAFontTitleField : NSTextField
@end

/// Observe completed touches alongside native control clicks, yielding to
/// presses, scrolling and pinching without delaying the controls' actions.
@interface GATouchClickObserver : NSClickGestureRecognizer
@property (nonatomic, copy, nullable) dispatch_block_t onClick;
@end

@interface GAFontWindow : GAFontDropWindow
@property (nonatomic, copy, nullable) void (^onPrimaryClick)(NSView *hitView);
@property (nonatomic, copy, nullable) BOOL (^onGlyphKey)(NSEvent *event);
@property (nonatomic, copy, nullable) BOOL (^glyphDoubleClickHitTest)(NSPoint point);
@property (nonatomic, readonly) BOOL lastMouseDownWasGlyphDoubleClick;
- (nullable NSView *)viewAtWindowPoint:(NSPoint)point;
- (void)updateToolbarGrouping;
@end

NS_ASSUME_NONNULL_END
