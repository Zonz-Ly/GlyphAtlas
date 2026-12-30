#import <AppKit/AppKit.h>
#import "Font/GAFontEngine.h"
#import "Font/GAGlyphInput.h"
#import "SharedUI/GAAppKit.h"
#import "SharedUI/GAGlyphTextLayout.h"
#import "SharedUI/GAPreviewColors.h"
#import "SharedUI/GAPreviewZoom.h"

@class GAGlyphLayoutRun, GAMultiGlyphSource;

NS_ASSUME_NONNULL_BEGIN
@class GABoundingBoxView;

@interface GADetailViewController : NSViewController
@property(nonatomic) GAPreviewColors *previewColors;
- (NSDictionary *)currentPreviewSettings;
- (void)applyOpeningSettings:(nullable NSDictionary *)settings;
@property (nonatomic) NSPoint previewScrollOrigin;
@property (nonatomic) GAViewMode viewMode;
@property (nonatomic, readonly) GABoundingBoxView *boundingBoxView;
@property (nonatomic, nullable) NSScrollView *glyphGalleryView;
@property (nonatomic, readonly) BOOL showsGlyphGallery;
- (void)setShowsGlyphGallery:(BOOL)showsGlyphGallery animated:(BOOL)animated;
/// Drawer position in points, including resisted overscroll; shares the animated inset.
@property (nonatomic, readonly) CGFloat glyphGalleryHeight;
@property (nonatomic) CGFloat glyphGalleryReveal;
@property (nonatomic, copy, nullable) BOOL (^onGalleryScroll)(NSEvent *event);
- (void)setAllowsMultiGlyphInspection:(BOOL)enabled;
- (void)setMultiGlyphSourceTracker:(GADisplayedSourceTracker)tracker;
- (void)setGlyphTableToolbarClearance:(BOOL)enabled;
- (void)setUsesToolbarSafeArea:(BOOL)enabled;
/// Preview scrolling commands interpreted by AppKit; requires preview focus.
- (BOOL)performPreviewScrollForEvent:(NSEvent *)event;
@property (nonatomic, copy, nullable) void (^onAllGlyphDoubleClick)(NSNumber *glyphID);
@property(nonatomic, copy, nullable) void (^onGlyphSelected)(GAGlyphLayoutRun *hit, BOOL doubleClick);

@property(nonatomic, copy, nullable) void (^onPrimaryClick)(NSView *view);
@property(nonatomic, copy, nullable) void (^onAllGlyphPressed)(NSNumber *glyphID, NSRect rect, NSView *view);
@property(nonatomic, copy, nullable) void (^onMultiGlyphPressed)(GAGlyphLayoutRun *hit, NSRect rect, NSView *view);
@property(nonatomic, copy, nullable) void (^onDismissGlyphPopover)(void);
- (void)setVariant:(nullable GAGlyphVariant *)variant;
- (void)setFontDocument:(nullable GAFontDocument *)document;
@property (nonatomic) BOOL showsMetrics;
/// Returns whether the step changes the preview. Menu validation passes NO for apply.
- (BOOL)stepZoom:(GAZoomTarget)target increasing:(BOOL)increasing apply:(BOOL)apply;
- (void)resetZoom;
- (void)revealAllGlyphID:(NSNumber *)glyphID quick:(BOOL)quick;
- (void)setAllGlyphVisibleIDs:(nullable NSIndexSet *)glyphIDs;
- (BOOL)deferWhilePressingGrid:(dispatch_block_t)completion;
- (BOOL)handlesGridDoubleClickAtWindowPoint:(NSPoint)point;
- (void)setMultiText:(NSString *)text sources:(NSArray<GAMultiGlyphSource *> *)sources;
/// Single nonmissing native glyph covering a suffix of the range, even in a hidden preview.
- (nullable GAGlyphLayoutRun *)singleMultiGlyphForSuffixOfRange:(NSRange)range;
- (nullable GAGlyphLayoutRun *)multiGlyphHitInTextRange:(NSRange)range matchingIDs:(NSArray<NSNumber *> *)glyphIDs
                                                 anchor:(nullable NSRect *)rect;
- (nullable GAGlyphLayoutRun *)neighborOfMultiGlyphHit:(GAGlyphLayoutRun *)hit rect:(NSRect)rect
                                             forward:(BOOL)forward neighborRect:(NSRect *)neighborRect;
- (nullable NSNumber *)neighborOfGridGlyphID:(NSNumber *)glyphID keyCode:(unsigned short)keyCode
                                               rect:(NSRect *)rect inView:(NSView * _Nullable * _Nonnull)view;
- (void)setTextAlignment:(NSTextAlignment)alignment decorations:(GATextDecorations)decorations;
- (void)setBaseWritingDirection:(NSWritingDirection)direction;
- (void)setTypesettingLanguage:(NSString *)language;
- (void)setWritingDirectionVertical:(BOOL)vertical;
- (void)setFeatureSettings:(NSArray<NSDictionary *> *)settings;
@end

NS_ASSUME_NONNULL_END
