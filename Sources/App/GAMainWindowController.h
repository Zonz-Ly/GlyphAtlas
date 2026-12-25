#import <AppKit/AppKit.h>
#import "Views/GAAppKit.h"
#import "Views/GAPreviewColors.h"
#import "Font/GAFontFeatures.h"
#import "Views/GAInput.h"

NS_ASSUME_NONNULL_BEGIN

@class GAFontChoice, GAGlyphLayoutRun;

@interface GAMainWindowController : NSWindowController <GASavedTextTarget, GAPreviewColorTarget>

#pragma mark - Font and loading

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithFontName:(NSString *)fontName;
- (nullable instancetype)initDuplicating:(GAMainWindowController *)source;

@property (nonatomic, readonly, nullable) NSURL *fontURL;

/// Original file for copy and reveal operations.
@property (nonatomic, readonly, nullable) NSURL *fontFileURL;

/// An in-session reference to the opened file, resolved through any symlink.
@property (nonatomic, readonly, nullable) NSURL *fontFileReference;

/// Commit an active VF value editor before capturing the fixed coordinates.
- (nullable GAFontChoice *)fontChoiceForComparison;
+ (NSDictionary *)defaultPreviewColorRepresentation;
/// A comparison passes its text (possibly empty) to retain the chosen instance.
- (void)loadChoice:(GAFontChoice *)choice comparisonText:(nullable NSString *)text
               hit:(nullable GAGlyphLayoutRun *)hit;

#pragma mark - Views and sidebar

@property (nonatomic, readonly) GAViewMode viewMode;

- (void)setViewMode:(GAViewMode)viewMode;

@property (nonatomic, readonly, getter=isSidebarHidden) BOOL sidebarHidden;

- (void)toggleSidebar;

#pragma mark - Glyph navigation

@property (nonatomic, readonly) BOOL glyphNavigationEnabled;

- (void)setGlyphNavigationEnabled:(BOOL)enabled;

@property (nonatomic, readonly) BOOL canNavigateBack;

@property (nonatomic, readonly) BOOL canNavigateForward;

- (void)navigateBack:(nullable id)sender;

- (void)navigateForward:(nullable id)sender;

#pragma mark - All-glyph filtering

@property (nonatomic, copy, readonly) NSArray<NSString *> *allGlyphFeatureTags;

@property (nonatomic, copy, readonly, nullable) NSString *allGlyphFeatureTag;

/// Nil shows the full grid. An empty tag shows glyphs without feature outputs.
- (void)filterAllGlyphsByFeature:(nullable NSString *)tag;

#pragma mark - Zoom and metrics

@property (nonatomic, readonly) BOOL showsMetrics;

- (void)toggleShowsMetrics;

- (BOOL)canZoom:(GAZoomTarget)target by:(CGFloat)factor;
- (void)zoomIn;

- (void)zoomOut;

- (void)resetZoom;

- (void)zoomMetricsIn;

- (void)zoomMetricsOut;

#pragma mark - Text layout

@property (nonatomic, readonly) NSTextAlignment textAlignment;

- (void)setTextAlignment:(NSTextAlignment)alignment;

@property (nonatomic, readonly) BOOL verticalWriting;

- (void)setVerticalWriting:(BOOL)vertical;

@property(nonatomic, readonly) BOOL underlined;

- (void)setUnderlined:(BOOL)enabled;

@property(nonatomic, readonly) BOOL struckThrough;

- (void)setStruckThrough:(BOOL)enabled;

@property(nonatomic, readonly) BOOL outlined;

- (void)setOutlined:(BOOL)enabled;

@property(nonatomic, readonly) NSWritingDirection baseWritingDirection;

- (void)setBaseWritingDirection:(NSWritingDirection)direction;

@property(nonatomic, readonly) BOOL hasRightToLeftLanguages;

@property(nonatomic, copy, readonly) NSArray<NSString *> *typesettingLanguageTags;

@property(nonatomic, copy, readonly) NSString *typesettingLanguageTag;

- (void)setTypesettingLanguageTag:(NSString *)tag;

@property(nonatomic, strong, readonly, nullable) GAFontFeatures *fontFeatures;

- (void)applyFontFeatureChoices;

- (void)adjustLineHeight:(NSInteger)steps;

#pragma mark - Opening settings

- (void)saveOpeningSettings;

+ (void)restoreOpeningSettings;

#pragma mark - Callbacks

@property (nonatomic, copy, nullable) void (^onFontLoaded)(NSURL *url);

@property (nonatomic, copy, nullable) void (^onFontDropRequest)(NSArray<NSURL *> *urls);

@end

NS_ASSUME_NONNULL_END
