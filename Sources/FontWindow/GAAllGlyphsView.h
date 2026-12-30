#import <AppKit/AppKit.h>
#import "Font/GAFontEngine.h"
#import "SharedUI/GAPreviewColors.h"

NS_ASSUME_NONNULL_BEGIN

@interface GAAllGlyphsView : NSView
@property(nonatomic) CGFloat cellScale;
@property(nonatomic, readonly) CGFloat rowStride;
@property(nonatomic, readonly) NSUInteger fullyVisibleRowCount;
@property (nonatomic, readonly) NSScrollView *scrollView;
- (void)setScrollsUnderToolbar:(BOOL)enabled;
- (void)applyPreviewColors:(GAPreviewColors *)colors;
@property (nonatomic, nullable) GAFontDocument *document;
- (void)setVisibleGlyphIDs:(nullable NSIndexSet *)glyphIDs;
- (BOOL)deferWhilePressing:(dispatch_block_t)completion;
@property (nonatomic, copy, nullable) void (^onGlyphDoubleClick)(NSNumber *glyphID);
@property(nonatomic, copy, nullable) void (^onPrimaryClick)(NSView *view);
@property(nonatomic, copy, nullable) void (^onGlyphPressed)(NSNumber *glyphID, NSRect rect, NSView *view);
@property(nonatomic, copy, nullable) void (^onDismissGlyphPopover)(void);
- (BOOL)handlesDoubleClickAtWindowPoint:(NSPoint)point;
- (nullable NSNumber *)neighborOfGlyphID:(NSNumber *)glyphID keyCode:(unsigned short)keyCode
                                        rect:(NSRect *)rect inView:(NSView * _Nullable * _Nonnull)view;
/// Scrolls the grid so the given glyph ID is visible. `quick` uses the short
/// append flash (0.2 s highlight + 0.8 s fade) instead of the locate animation.
- (void)revealGlyphID:(NSNumber *)glyphID quick:(BOOL)quick;
@end

NS_ASSUME_NONNULL_END
