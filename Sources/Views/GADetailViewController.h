#import <AppKit/AppKit.h>
#import "Font/GAFontEngine.h"
#import "GAAppKit.h"
#import "GAPreviewColors.h"

NS_ASSUME_NONNULL_BEGIN

@interface GADetailViewController : NSViewController
@property(nonatomic, strong, readonly) GAPreviewColors *previewColors;
- (void)applyPreviewColorRepresentation:(NSDictionary<NSString *, NSData *> *)representation;
- (void)refreshPreviewColors;
- (void)adjustLineHeight:(NSInteger)steps;
- (NSDictionary *)currentPreviewSettings;
- (void)applyOpeningSettings:(nullable NSDictionary *)settings;
@property (nonatomic) GAViewMode viewMode;
@property (nonatomic, strong, nullable) NSScrollView *glyphGalleryView;
@property (nonatomic, readonly) BOOL showsGlyphGallery;
- (void)setShowsGlyphGallery:(BOOL)showsGlyphGallery animated:(BOOL)animated preservingElasticity:(BOOL)preservingElasticity;
/// The native vertical viewport owns drawer motion, including elastic overscroll.
@property (nonatomic, readonly) CGFloat glyphGalleryHeight;
@property (nonatomic, readonly) CGFloat glyphGalleryReveal;
/// Transfer native ownership once when accepting a new vertical gesture.
- (void)scrollGlyphGalleryWithEvent:(NSEvent *)event startingGesture:(BOOL)startingGesture;
@property (nonatomic, copy, nullable) BOOL (^onGalleryScroll)(NSEvent *event);
/// Native live-scroll lifetime, including rebound, rather than finger phases.
@property (nonatomic, copy, nullable) void (^onGalleryScrollStateChanged)(BOOL scrolling);
- (void)setUsesToolbarSafeArea:(BOOL)enabled;
/// Preview scrolling commands interpreted by AppKit; requires preview focus.
- (BOOL)performPreviewScrollCommand:(SEL)command;
@property (nonatomic, copy, nullable) void (^onAllGlyphDoubleClick)(GAAllGlyphEntry *entry);
@property(nonatomic, copy, nullable) BOOL (^onGlyphSelected)
    (NSArray<NSNumber *> *glyphIDs, NSRange range, NSArray<NSNumber *> * _Nullable leadingGlyphIDs,
     NSRange leadingRange, BOOL doubleClick);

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
- (void)activateMultiGlyphInTextRange:(NSRange)range;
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
