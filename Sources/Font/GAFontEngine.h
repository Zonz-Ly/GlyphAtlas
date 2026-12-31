#import "GAGlyphModels.h"
#import "GAGlyphInventory.h"
#import "GAGlyphSelection.h"

NS_ASSUME_NONNULL_BEGIN

@class GAFontResource;

@interface GAFontDocument : NSObject
/// Only axis changes in this window continue the preceding document's query.
- (nullable instancetype)initWithResource:(GAFontResource *)resource
                                      URL:(nullable NSURL *)url
                              coordinates:(nullable NSDictionary<NSNumber *, NSNumber *> *)coordinates
                               continuing:(nullable GAFontDocument *)source;
- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, readonly, nullable) NSURL *fontURL;
@property (nonatomic, readonly) NSString *fullName;
@property (nonatomic, readonly) GAFontBox *fontBox;
/// At least one CoreText-supported language has right-to-left character order.
@property (nonatomic, readonly) BOOL hasRightToLeftLanguages;
/// Named GSUB language tags, deduplicated across scripts.
@property (nonatomic, copy, readonly) NSArray<NSString *> *typesettingLanguageTags;
/// Rebind existing discoveries without enumerating substitutions again.
- (nullable GAGlyphVariant *)rebindVariant:(GAGlyphVariant *)variant content:(NSString *)content
                               cancelled:(BOOL (^ _Nullable)(void))cancelled;

/// All GIDs in the font, including glyphs without Unicode mappings.
@property (nonatomic, readonly) GAGlyphInventory *glyphInventory;
/// Inventory metadata and feature-output membership, without candidate discovery.
- (nullable GAGlyphVariant *)informationForGlyphID:(NSNumber *)glyphID
                                      cancelled:(BOOL (^)(void))cancelled;
/// Actual cmap aliases, sorted and deduplicated; does not add source-text hints.
- (NSArray<NSNumber *> *)unicodeScalarsForGlyphIDs:(NSArray<NSNumber *> *)glyphIDs;
/// First encoded replacement's first alias, in the normal candidate order.
- (nullable NSNumber *)unicodeScalarForReplacementOfGlyph:(NSNumber *)glyph;
- (NSArray<NSString *> *)glyphFeatureTags;
/// An empty tag returns the glyphs outside the union of the listed feature outputs.
- (nullable NSIndexSet *)glyphOutputsForFeatureTag:(NSString *)tag
                                          cancelled:(BOOL (^)(void))cancelled;

/// A cancelled scan returns nil. A limited scan returns the verified groups
/// and marks them incomplete so the next request can retry discovery.
- (nullable NSArray<GACharacterGroup *> *)scanGroupsForText:(NSString *)text
                                                 selections:(NSArray<GAGlyphSelectionRun *> *)selections
                                                   queryKey:(GAGlyphQueryIdentity *)queryKey
                                                 incomplete:(BOOL *)incomplete
                                                  cancelled:(BOOL (^)(void))cancelled;

- (nullable NSArray<GAGlyphVariant *> *)variantsForSelection:(GAGlyphSelection *)selection
                                                   cancelled:(BOOL (^)(void))cancelled;

/// Resolves a missing native glyph against existing rows at the same source
/// range. Returns a decorated temporary row and its existing parent.
/// A supplied identity constrains the search to that complete provenance.
- (nullable GAGlyphResolution *)resolveGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
                              matchingIdentity:(nullable GAGlyphIdentity *)identity
                                     textRange:(NSRange)range
                                          text:(NSString *)text
                                    selections:(NSArray<GAGlyphSelectionRun *> *)selections
                                        groups:(NSArray<GACharacterGroup *> *)groups
                                      vertical:(BOOL)vertical
                          featureSettings:(NSArray<NSDictionary *> *)featureSettings
                     baseWritingDirection:(NSInteger)direction
                              languageTag:(NSString *)languageTag
                                     cancelled:(BOOL (^)(void))cancelled;

/// Single-GID vertical-substitution output from GSUB `vert`/`vrt2` or AAT,
/// if the font's programs produce one.
- (nullable NSNumber *)verticalSubstituteForGlyph:(CGGlyph)glyph;

/// Horizontal advance in font units. Positioned sequences use their final pen.
/// Shares the page-width calculation without measuring ink or vertical metrics.
+ (CGFloat)advanceWidthForVariant:(GAGlyphVariant *)variant;

/// Horizontal page for a single unpositioned grid glyph.
+ (GAGlyphPage)pageForGlyph:(CGGlyph)glyph fontBox:(GAFontBox *)fontBox;

/// Page, baseline and ink for a variant, in font units. With
/// `usesVerticalMetrics` YES and vmtx/vhea present, the height is the current
/// vertical advance and the baseline is `height - vertical origin`, where the
/// origin comes from CoreText's per-glyph vertical translation (VORG for CFF,
/// a font-wide origin otherwise; single-glyph view). With NO, or without
/// vmtx/vhea, the height is OS/2 sTypoAscender plus the magnitude of
/// sTypoDescender and the baseline is that magnitude (all-glyphs grid).
/// Fonts without usable OS/2 typographic metrics keep CoreText ascent +
/// descent. Zero advances remain zero; ink never replaces page dimensions.
+ (GAGlyphPage)pageForVariant:(GAGlyphVariant *)variant
           usesVerticalMetrics:(BOOL)usesVerticalMetrics;

@end

NS_ASSUME_NONNULL_END
