#import "GAGlyphModels.h"
#import "GAGlyphSelection.h"

NS_ASSUME_NONNULL_BEGIN

/// One verified candidate from a text query. Source ranges and target group
/// indices refer to that input; applying the result needs no substring offset.
@interface GAScanCandidate : NSObject <GAGlyphIdentityFields>
@property (nonatomic, copy) NSArray<NSNumber *> *glyphIDs;
@property (nonatomic, copy) NSArray<NSNumber *> *markComponents;
@property (nonatomic, copy) NSArray<NSNumber *> *markLigatures;
@property (nonatomic, copy) NSArray<NSArray<NSNumber *> *> *ligatureStructures;
@property (nonatomic, copy) NSArray<NSValue *> *positions;
@property (nonatomic, copy) NSArray<NSString *> *sources;
@property (nonatomic, getter=isBase) BOOL base;
@property (nonatomic, getter=isLigature) BOOL ligature;
/// Produced by a query containing explicit glyph selections.
@property(nonatomic) BOOL fromGlyphSeed;
/// UTF-16 range of the cluster relative to the scanned content.
@property (nonatomic) NSRange sourceRange;
/// Index of the target nominal source group in the full input.
@property (nonatomic) NSUInteger targetGroupIndex;
@end

@interface GARawScanResult : NSObject
@property (nonatomic, copy) NSArray<GAScanCandidate *> *candidates;
/// YES if substitution discovery reached its safety limit.
@property (nonatomic) BOOL incomplete;
/// Disjoint nominal component ranges after cmap/Unicode preparation. A source
/// that cannot be edited independently remains one atomic range.
@property(nonatomic, copy) NSArray<NSValue *> *sourceRanges;
@end

/// Builds source groups matching the complete scan's nominal component ranges.
FOUNDATION_EXPORT NSArray<GACharacterGroup *> *GAGroupsForScanResult(NSString *text,
                                                                    GARawScanResult *result);

@interface GAFontDocument : NSObject
- (instancetype)initWithDescriptor:(CTFontDescriptorRef)descriptor
                               URL:(nullable NSURL *)url;
- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, readonly, nullable) NSURL *fontURL;
@property (nonatomic, readonly) NSString *fullName;
@property (nonatomic, readonly) GAFontBox *fontBox;
/// At least one CoreText-supported language has right-to-left character order.
@property(nonatomic, readonly) BOOL hasRightToLeftLanguages;
/// Named GSUB language tags, deduplicated across scripts.
@property(nonatomic, copy, readonly) NSArray<NSString *> *typesettingLanguageTags;
/// Same resource, new coordinates; shares parsed tables and immutable inventory.
- (GAFontDocument *)documentWithDescriptor:(CTFontDescriptorRef)descriptor;
/// Rebind existing discoveries without enumerating substitutions again.
- (nullable GARawScanResult *)rebindResult:(GARawScanResult *)result content:(NSString *)content
                               cancelled:(BOOL (^_Nullable)(void))cancelled;
- (GAGlyphVariant *)rebindVariant:(GAGlyphVariant *)variant content:(NSString *)content;
- (nullable GAGlyphVariant *)rebindVariant:(GAGlyphVariant *)variant content:(NSString *)content
                               cancelled:(BOOL (^ _Nullable)(void))cancelled;

/// All GIDs in the font, including glyphs without Unicode mappings.
- (NSArray<GAAllGlyphEntry *> *)allGlyphEntries;
/// Inventory metadata and feature-output membership, without candidate discovery.
- (nullable GAGlyphVariant *)informationForGlyphID:(NSNumber *)glyphID
                                      cancelled:(BOOL (^_Nullable)(void))cancelled;
/// Actual cmap aliases, sorted and deduplicated; does not add source-text hints.
- (NSArray<NSNumber *> *)unicodeScalarsForGlyphIDs:(NSArray<NSNumber *> *)glyphIDs;
/// First encoded replacement's first alias, in the normal candidate order.
- (nullable NSNumber *)unicodeScalarForReplacementOfGlyph:(NSNumber *)glyph;
- (NSArray<NSString *> *)glyphFeatureTags;
/// An empty tag returns the glyphs outside the union of the listed feature outputs.
- (nullable NSIndexSet *)glyphOutputsForFeatureTag:(NSString *)tag
                                          cancelled:(BOOL (^_Nullable)(void))cancelled;

/// Scans the complete input text with its explicit glyph selections.
/// The underlying query cache is keyed by both text and those selections.
- (nullable GARawScanResult *)rawScanContent:(NSString *)content
                                  selections:(NSArray<GAGlyphSelectionRun *> *)selections
                                   cancelled:(BOOL (^_Nullable)(void))cancelled;

/// Applies a full-text result to groups made by GAGroupsForScanResult in place.
/// Candidates use targetGroupIndex; source ranges already refer to the full text.
- (BOOL)applyRawResult:(GARawScanResult *)result
                groups:(NSArray<GACharacterGroup *> *)groups
             cancelled:(BOOL (^_Nullable)(void))cancelled;

- (nullable NSArray<GAGlyphVariant *> *)variantsForGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
                                                  cancelled:(BOOL (^_Nullable)(void))cancelled;
- (nullable NSArray<GAGlyphVariant *> *)variantsForGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
                                           markComponents:(NSArray<NSNumber *> *)components
                                            markLigatures:(NSArray<NSNumber *> *)ligatures
                                       ligatureStructures:(NSArray<NSArray<NSNumber *> *> *)structures
                                                  content:(NSString *)content
                                                cancelled:(BOOL (^_Nullable)(void))cancelled;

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

/// Sum of raw horizontal advances in font units, excluding size-dependent trak.
/// Shares the page-width calculation without measuring ink or vertical metrics.
+ (CGFloat)advanceWidthForVariant:(GAGlyphVariant *)variant;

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
