#import <AppKit/AppKit.h>
#import "Font/GAFontEngine.h"
#import "GAPreviewColors.h"

NS_ASSUME_NONNULL_BEGIN

@interface GAAllGlyphsView : NSView
@property(nonatomic) CGFloat cellScale;
@property(nonatomic, readonly) CGFloat rowStride;
@property (nonatomic, strong, readonly) NSScrollView *scrollView;
- (void)setScrollsUnderToolbar:(BOOL)enabled;
- (void)applyPreviewColors:(GAPreviewColors *)colors;
@property (nonatomic, strong, nullable) GAFontDocument *document;
- (void)setVisibleGlyphIDs:(nullable NSIndexSet *)glyphIDs;
@property (nonatomic, copy, nullable) void (^onGlyphDoubleClick)(GAAllGlyphEntry *entry);
@property(nonatomic, copy, nullable) void (^onPrimaryClick)(NSView *view);
@property(nonatomic, copy, nullable) void (^onGlyphPressed)(GAAllGlyphEntry *entry, NSRect rect, NSView *view);
@property(nonatomic, copy, nullable) void (^onDismissGlyphPopover)(void);
- (void)zoomIn;
- (void)zoomOut;
- (void)resetZoom;
- (BOOL)containsGlyphAtWindowPoint:(NSPoint)point;
- (nullable GAAllGlyphEntry *)entryForGlyphID:(NSNumber *)glyphID rect:(NSRect *)rect
                                     inView:(NSView * _Nullable * _Nonnull)view;
- (nullable GAAllGlyphEntry *)neighborOfEntry:(GAAllGlyphEntry *)entry keyCode:(unsigned short)keyCode
                                        rect:(NSRect *)rect inView:(NSView * _Nullable * _Nonnull)view;
/// Scrolls the grid so the given glyph ID is visible. `quick` uses the short
/// append flash (0.2 s highlight + 0.8 s fade) instead of the locate animation.
- (void)revealGlyphID:(NSNumber *)glyphID quick:(BOOL)quick;
@end

NS_ASSUME_NONNULL_END
