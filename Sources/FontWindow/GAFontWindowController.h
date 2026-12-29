#import <AppKit/AppKit.h>
#import "Font/GAFontFeatures.h"
#import "SharedUI/GAAppKit.h"
#import "SharedUI/GAWindowContent.h"

NS_ASSUME_NONNULL_BEGIN

@class GAFontChoice, GAGlyphLayoutRun;

@interface GAFontWindowController : GAPreviewWindowController <GAWindowContent>

#pragma mark - Window setup

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithFontName:(NSString *)fontName colors:(nullable GAPreviewColorRepresentation *)colors;
- (nullable instancetype)initDuplicating:(GAFontWindowController *)source;

#pragma mark - Font loading and transfer

@property (nonatomic, copy, nullable) dispatch_block_t onFontLoaded;

/// Commit an active VF value editor before capturing the fixed coordinates.
- (nullable GAFontChoice *)currentFontChoice;
/// A collection window passes its text (possibly empty) to retain the chosen instance.
- (void)loadChoice:(GAFontChoice *)choice collectionText:(nullable NSString *)text
               hit:(nullable GAGlyphLayoutRun *)hit;

#pragma mark - Views

@property (nonatomic, readonly) GAViewMode viewMode;

- (void)setViewMode:(GAViewMode)viewMode;

#pragma mark - Glyph navigation

@property (nonatomic, readonly) BOOL glyphNavigationEnabled;

- (void)setGlyphNavigationEnabled:(BOOL)enabled;

@property (nonatomic, readonly) BOOL canNavigateBack;

@property (nonatomic, readonly) BOOL canNavigateForward;

- (void)navigateBack:(nullable id)sender;

- (void)navigateForward:(nullable id)sender;

#pragma mark - All-glyph filtering

@property (nonatomic, readonly) BOOL canFilterAllGlyphs;
@property (nonatomic, copy, readonly) NSArray<NSString *> *allGlyphFeatureTags;

@property (nonatomic, copy, readonly, nullable) NSString *allGlyphFeatureTag;

/// Nil shows the full grid. An empty tag shows glyphs without feature outputs.
- (void)filterAllGlyphsByFeature:(nullable NSString *)tag;

#pragma mark - Metrics

@property (nonatomic, readonly) BOOL showsMetrics;

- (void)toggleShowsMetrics;

#pragma mark - Text layout

@property(nonatomic, readonly) NSWritingDirection baseWritingDirection;

- (void)setBaseWritingDirection:(NSWritingDirection)direction;

@property(nonatomic, readonly) BOOL hasRightToLeftLanguages;

@property(nonatomic, copy, readonly) NSArray<NSString *> *typesettingLanguageTags;

@property(nonatomic, copy, readonly) NSString *typesettingLanguageTag;

- (void)setTypesettingLanguageTag:(NSString *)tag;

@property(nonatomic, strong, readonly, nullable) GAFontFeatures *fontFeatures;

- (void)applyFontFeatureChoices;

@end

NS_ASSUME_NONNULL_END
