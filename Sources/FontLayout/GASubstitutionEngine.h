#import <CoreText/CoreText.h>
#import "Font/GAGlyphModels.h"

@class GAGlyphQueryIdentity, GAGlyphSelectionRun;

NS_ASSUME_NONNULL_BEGIN

/// Read the same typographic metrics without constructing the shaping program.
FOUNDATION_EXPORT BOOL GAReadTypoMetrics(CTFontRef font, NSDictionary * _Nullable coordinates,
                                         CGFloat *ascender, CGFloat *descender);

/// A discovered literal glyph sequence. Ranges use UTF-16 in the supplied text.
@interface GASubstitutionMatch : NSObject <GAGlyphIdentityFields>
@property (nonatomic, copy) NSArray<NSNumber *> *glyphIDs;
/// Empty for unknown association; otherwise one component index per GID (-1 for unknown).
@property (nonatomic, copy) NSArray<NSNumber *> *markComponents;
@property (nonatomic, copy) NSArray<NSNumber *> *markLigatures;
@property (nonatomic, copy) NSArray<NSArray<NSNumber *> *> *ligatureStructures;
@property (nonatomic, copy) NSArray<NSString *> *sources;
@property (nonatomic) NSRange sourceRange;
@property (nonatomic) BOOL base;
@end

/// One upstream row and the substitution labels from that row to the target.
@interface GASubstitutionOrigin : NSObject
@property (nonatomic) NSUInteger sourceIndex;
@property (nonatomic, copy) NSArray<NSString *> *sources;
@property (nonatomic, copy) NSArray<NSNumber *> *markComponents;
@property (nonatomic, copy) NSArray<NSNumber *> *markLigatures;
@property (nonatomic, copy) NSArray<NSArray<NSNumber *> *> *ligatureStructures;
@end

/// Parsed tables and coordinate-independent indices for a single font face.
@interface GAFontProgram : NSObject
- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithFont:(CTFontRef)font;
- (NSArray<NSString *> *)languageTags;
@end

/// GSUB and AAT morx/mort discovery using the application's own table programs.
/// CoreText supplies selected-resource bytes and native glyph metrics; Unicode
/// properties and bidi levels come from the system ICU. No shaping scans.
@interface GASubstitutionEngine : NSObject
- (instancetype)initWithFont:(CTFontRef)font
                 coordinates:(nullable NSDictionary<NSNumber *, NSNumber *> *)coordinates
                     program:(GAFontProgram *)program
                  continuing:(nullable GASubstitutionEngine *)source;
/// nil indicates cancellation, distinct from a completed empty result.
/// Incomplete results retain verified candidates but may be retried.
/// Base matches precede substitutions and are ordered by source location.
- (nullable NSArray<GASubstitutionMatch *> *)discoverText:(NSString *)text
                                                selections:(NSArray<GAGlyphSelectionRun *> *)selections
                                                  queryKey:(GAGlyphQueryIdentity *)queryKey
                                                incomplete:(BOOL *)incomplete
                                                 cancelled:(BOOL (^_Nullable)(void))cancelled;
- (nullable NSArray<GASubstitutionMatch *> *)discoverGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
                                            markComponents:(NSArray<NSNumber *> *)components
                                             markLigatures:(NSArray<NSNumber *> *)ligatures
                                        ligatureStructures:(NSArray<NSArray<NSNumber *> *> *)structures
                                                   content:(nullable NSString *)content
                                                 cancelled:(BOOL (^_Nullable)(void))cancelled;
- (NSArray<NSString *> *)glyphFeatureTags;
- (nullable NSIndexSet *)glyphOutputsForFeatureTag:(NSString *)tag
                                          cancelled:(BOOL (^_Nullable)(void))cancelled;
/// Lazy reverse lookup for a missing native layout GID/sequence. Candidate
/// rows all belong to sourceRange, in their existing sidebar order.
/// An optional predicate rejects incompatible provenance without ending the search.
- (nullable GASubstitutionOrigin *)originForGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
                                     matchingOrigin:(BOOL (^_Nullable)(GASubstitutionOrigin *))matchesOrigin
                                         sourceRange:(NSRange)sourceRange
                                                text:(NSString *)text
                                          selections:(NSArray<GAGlyphSelectionRun *> *)selections
                                          candidates:(NSArray<id<GAGlyphIdentityFields>> *)candidates
                                            vertical:(BOOL)vertical
                                     featureSettings:(NSArray<NSDictionary *> *)featureSettings
                                baseWritingDirection:(NSInteger)direction
                                         languageTag:(NSString *)languageTag
                                           cancelled:(BOOL (^)(void))cancelled;
- (nullable NSArray<NSValue *> *)positionsForSequence:(id<GAGlyphIdentityFields>)sequence
                                             content:(NSString *)content
                                             metrics:(GASequenceMetrics *)metrics
                                           cancelled:(BOOL (^_Nullable)(void))cancelled;

- (nullable NSNumber *)verticalGlyph:(uint16_t)glyph;
/// OS/2 sTypo ascender/descender in font units for this coordinate instance,
/// with MVAR hasc/hdsc deltas applied. Descender keeps the font's sign.
/// Returns NO when the font has no usable OS/2 typographic metrics.
- (BOOL)typoMetricsAscender:(CGFloat *)ascender descender:(CGFloat *)descender;
@end
NS_ASSUME_NONNULL_END
