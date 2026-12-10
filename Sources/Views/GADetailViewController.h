#import <AppKit/AppKit.h>
#import "Font/GAFontEngine.h"
#import "GAAppKit.h"
#import "GAPreviewColors.h"

@class GAGlyphLayoutRun;

NS_ASSUME_NONNULL_BEGIN
@class GABoundingBoxView;

@interface GADetailViewController : NSViewController
@property(nonatomic, strong, readonly) GAPreviewColors *previewColors;
- (void)applyPreviewColorRepresentation:(NSDictionary<NSString *, NSData *> *)representation;
- (void)refreshPreviewColors;
- (void)adjustLineHeight:(NSInteger)steps;
- (NSDictionary *)currentPreviewSettings;
- (void)applyOpeningSettings:(nullable NSDictionary *)settings;
@property (nonatomic) GAViewMode viewMode;
@property (nonatomic, strong, readonly) GABoundingBoxView *boundingBoxView;
@property (nonatomic, strong, nullable) NSScrollView *glyphGalleryView;
@property (nonatomic, readonly) BOOL showsGlyphGallery;
- (void)setShowsGlyphGallery:(BOOL)showsGlyphGallery animated:(BOOL)animated;
/// Drawer position in points, including resisted overscroll; shares the animated inset.
@property (nonatomic, readonly) CGFloat glyphGalleryHeight;
@property (nonatomic) CGFloat glyphGalleryReveal;
@property (nonatomic, copy, nullable) BOOL (^onGalleryScroll)(NSEvent *event);
- (void)setUsesToolbarSafeArea:(BOOL)enabled;
/// Preview scrolling commands interpreted by AppKit; requires preview focus.
- (BOOL)performPreviewScrollCommand:(SEL)command;
@property (nonatomic, copy, nullable) void (^onAllGlyphDoubleClick)(GAAllGlyphEntry *entry);
@property(nonatomic, copy, nullable) BOOL (^onGlyphSelected)
    (NSArray<NSNumber *> *glyphIDs, NSRange range, NSArray<NSNumber *> * _Nullable leadingGlyphIDs,
     NSRange leadingRange, BOOL doubleClick);

@property(nonatomic, copy, nullable) void (^onPrimaryClick)(NSView *view);
@property(nonatomic, copy, nullable) void (^onAllGlyphPressed)(GAAllGlyphEntry *entry, NSRect rect, NSView *view);
@property(nonatomic, copy, nullable) void (^onMultiGlyphPressed)(GAGlyphLayoutRun *hit, NSRect rect, NSView *view);
@property(nonatomic, copy, nullable) void (^onDismissGlyphPopover)(void);
- (void)setVariant:(nullable GAGlyphVariant *)variant;
- (void)setFontDocument:(nullable GAFontDocument *)document;
- (void)setShowsMetrics:(BOOL)showsMetrics;
- (void)zoomIn;
- (void)zoomOut;
- (void)resetZoom;
- (void)zoomBoundingBoxIn;
- (void)zoomBoundingBoxOut;
- (void)revealAllGlyphID:(NSNumber *)glyphID quick:(BOOL)quick;
- (void)setAllGlyphVisibleIDs:(nullable NSIndexSet *)glyphIDs;
- (BOOL)containsAllGlyphAtWindowPoint:(NSPoint)point;
- (void)setMultiText:(NSString *)text groups:(NSArray<GACharacterGroup *> *)groups;
/// Actual single native glyphs for source spans, including while preview is hidden.
- (NSDictionary<NSValue *, NSNumber *> *)singleMultiGlyphsForSourceRanges:(NSSet<NSValue *> *)ranges;
- (nullable GAGlyphLayoutRun *)multiGlyphHitInTextRange:(NSRange)range;
- (BOOL)getMultiGlyphPopoverRect:(NSRect *)rect forHit:(GAGlyphLayoutRun *)hit
                         inView:(NSView * _Nullable * _Nonnull)view;
- (nullable GAAllGlyphEntry *)allGlyphEntryForID:(NSNumber *)glyphID rect:(NSRect *)rect
                                        inView:(NSView * _Nullable * _Nonnull)view;
- (nullable GAGlyphLayoutRun *)neighborOfMultiGlyphHit:(GAGlyphLayoutRun *)hit rect:(NSRect)rect
                                             forward:(BOOL)forward neighborRect:(NSRect *)neighborRect;
- (nullable GAAllGlyphEntry *)neighborOfAllGlyphEntry:(GAAllGlyphEntry *)entry keyCode:(unsigned short)keyCode
                                               rect:(NSRect *)rect inView:(NSView * _Nullable * _Nonnull)view;
- (void)setTextAlignment:(NSTextAlignment)alignment;
- (void)setBaseWritingDirection:(NSWritingDirection)direction;
- (void)setTypesettingLanguage:(NSString *)language;
- (void)setWritingDirectionVertical:(BOOL)vertical;
- (void)setFeatureSettings:(NSArray<NSDictionary *> *)settings;
- (void)setUnderlined:(BOOL)enabled;
- (void)setStruckThrough:(BOOL)enabled;
- (void)setOutlined:(BOOL)enabled;
@end

NS_ASSUME_NONNULL_END
