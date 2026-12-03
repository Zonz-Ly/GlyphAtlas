#import "GAFontEngine.h"
#import "GAUnicode.h"
#import "FontLayout/GASubstitutionEngine.h"
#import "FontLayout/GAGlyphLabels.h"
#import <AppKit/AppKit.h>

const CGFloat GAFontShapingSize = 200.0;

#pragma mark - GAAllGlyphEntry

@implementation GAAllGlyphEntry
@end

@implementation GAGlyphIdentity
- (instancetype)initWithGlyphIDs:(NSArray<NSNumber *> *)glyphIDs markComponents:(NSArray<NSNumber *> *)components
                  markLigatures:(NSArray<NSNumber *> *)ligatures
             ligatureStructures:(NSArray<NSArray<NSNumber *> *> *)structures {
    if ((self = [super init])) {
        _glyphIDs = [glyphIDs copy];
        _markComponents = [components copy];
        _markLigatures = [ligatures copy];
        _ligatureStructures = [structures copy];
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone {
    return self;
}
- (NSUInteger)hash {
    NSUInteger hash = ((GAGlyphSequenceHash(self.glyphIDs) * 31) ^
                       GAGlyphSequenceHash(self.markComponents)) * 31 ^
                       GAGlyphSequenceHash(self.markLigatures);
    for (NSArray<NSNumber *> *structure in self.ligatureStructures)
        hash = (hash * 31) ^ GAGlyphSequenceHash(structure);
    return hash;
}
- (BOOL)isEqual:(id)object {
    return self == object || ([object isKindOfClass:GAGlyphIdentity.class] &&
        [self.glyphIDs isEqual:((GAGlyphIdentity *)object).glyphIDs] &&
        [self.markComponents isEqual:((GAGlyphIdentity *)object).markComponents] &&
        [self.markLigatures isEqual:((GAGlyphIdentity *)object).markLigatures] &&
        [self.ligatureStructures isEqual:((GAGlyphIdentity *)object).ligatureStructures]);
}
@end

@implementation GAGlyphResolution
@end

#pragma mark - GAGlyphVariant

static NSString *GAFeatureSourceTag(NSString *source) {
    NSRange separator = [source rangeOfString:@" "];
    return separator.location == NSNotFound ? source : [source substringToIndex:separator.location];
}

@implementation GAGlyphVariant
- (GAGlyphIdentity *)glyphIdentity {
    return [[GAGlyphIdentity alloc] initWithGlyphIDs:self.glyphIDs
                                   markComponents:self.markComponents
                                    markLigatures:self.markLigatures
                               ligatureStructures:self.ligatureStructures];
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _glyphIDs = @[];
        _markComponents = @[];
        _markLigatures = @[];
        _ligatureStructures = @[];
        _positions = @[];
        _featureSources = @[];
        _unicodeScalars = @[];
        _glyphName = @"";
    }
    return self;
}

- (void)addFeatureSources:(NSArray<NSString *> *)sources {
    NSMutableArray<NSString *> *merged = nil;
    for (NSString *source in sources) {
        if (source.length == 0) continue;
        NSString *tag = GAFeatureSourceTag(source);
        BOOL duplicate = NO;
        for (NSString *existing in merged ?: _featureSources) {
            if ([GAFeatureSourceTag(existing) isEqualToString:tag]) {
                duplicate = YES;
                break;
            }
        }
        if (duplicate) continue;
        if (!merged) merged = [_featureSources mutableCopy];
        [merged addObject:source];
    }
    if (merged) _featureSources = [merged copy];
}

- (id)copyWithZone:(NSZone *)zone {
    GAGlyphVariant *copy = [[GAGlyphVariant allocWithZone:zone] init];
    copy.fontBox = self.fontBox;
    copy.glyphIDs = self.glyphIDs;
    copy.markComponents = self.markComponents;
    copy.markLigatures = self.markLigatures;
    copy.ligatureStructures = self.ligatureStructures;
    copy.positions = self.positions;
    copy->_featureSources = _featureSources;
    copy.base = self.base;
    copy.unicodeScalars = self.unicodeScalars;
    copy.glyphName = self.glyphName;
    copy.ligature = self.ligature;
    copy.temporary = self.temporary;
    copy.fromGlyphSeed = self.fromGlyphSeed;
    copy.sourceTextRange = self.sourceTextRange;
    return copy;
}

@end

static CGPoint GAGlyphPositionAtIndex(NSArray<NSValue *> *positions, NSUInteger index) {
    return index < positions.count ? positions[index].pointValue : CGPointZero;
}

void GADrawGlyphVariant(GAGlyphVariant *variant, CGContextRef context) {
    NSArray<NSNumber *> *glyphIDs = variant.glyphIDs;
    NSArray<NSValue *> *origins = variant.positions;
    NSUInteger count = glyphIDs.count;
    CGGlyph singleGlyph;
    CGPoint singlePosition;
    CGGlyph *glyphs = count == 1 ? &singleGlyph : calloc(count, sizeof(CGGlyph));
    CGPoint *positions = count == 1 ? &singlePosition : calloc(count, sizeof(CGPoint));
    for (NSUInteger index = 0; index < count; index++) {
        glyphs[index] = glyphIDs[index].unsignedShortValue;
        positions[index] = GAGlyphPositionAtIndex(origins, index);
    }
    CTFontDrawGlyphs(variant.fontBox.font, glyphs, positions, count, context);
    if (count != 1) {
        free(glyphs);
        free(positions);
    }
}

#pragma mark - GACharacterGroup

@implementation GACharacterGroup
@end

#pragma mark - GAFontBox

/// Page metrics used only by `pageForVariant:` in this file. Keeping the
/// initializer and typo values private avoids exposing page internals through
/// the public GAFontBox API.
@interface GAFontBox ()
/// OS/2 sTypo metrics in font units for this coordinate instance, adjusted by
/// MVAR hasc/hdsc. The descender keeps the font's sign; page code uses its
/// magnitude because some fonts store it as a positive depth.
@property (nonatomic, readonly) BOOL hasTypoMetrics;
@property (nonatomic, readonly) CGFloat typoAscender;
@property (nonatomic, readonly) CGFloat typoDescender;
- (instancetype)initWithFont:(CTFontRef)font
                typoAscender:(CGFloat)typoAscender
               typoDescender:(CGFloat)typoDescender
              hasTypoMetrics:(BOOL)hasTypoMetrics;
@end

@implementation GAFontBox {
    CTFontRef _font;
}

- (instancetype)initWithFont:(CTFontRef)font
                typoAscender:(CGFloat)typoAscender
               typoDescender:(CGFloat)typoDescender
              hasTypoMetrics:(BOOL)hasTypoMetrics {
    self = [super init];
    if (self) {
        _font = (CTFontRef)CFRetain(font);
        _typoAscender = typoAscender;
        _typoDescender = typoDescender;
        _hasTypoMetrics = hasTypoMetrics;
    }
    return self;
}

- (CTFontRef)font {
    return _font;
}

- (void)dealloc {
    if (_font) {
        CFRelease(_font);
    }
}

@end

#pragma mark - GAFontDocument

@implementation GAScanCandidate
- (instancetype)init {
    self = [super init];
    if (self) {
        _markComponents = @[];
        _markLigatures = @[];
        _ligatureStructures = @[];
    }
    return self;
}
@end

@implementation GARawScanResult
@end

static NSArray<NSNumber *> *GAScalarsForString(NSString *string) {
    NSMutableArray<NSNumber *> *scalars = [NSMutableArray array];
    for (NSUInteger index = 0; index < string.length;) {
        uint32_t scalar;
        NSRange range = GAUnicodeScalarRangeAtIndex(string, index, &scalar);
        [scalars addObject:@(scalar)];
        index = NSMaxRange(range);
    }
    return scalars;
}

NSArray<GACharacterGroup *> *GAGroupsForScanResult(NSString *text, GARawScanResult *result) {
    NSMutableArray *groups = [NSMutableArray arrayWithCapacity:result.sourceRanges.count];
    for (NSValue *value in result.sourceRanges) {
        GACharacterGroup *group = [[GACharacterGroup alloc] init];
        group.textRange = value.rangeValue;
        group.text = [text substringWithRange:group.textRange];
        group.variants = @[];
        [groups addObject:group];
    }
    return groups;
}

/// The shared immutable substitution program owns table bytes, not this document.
@interface GAFontDocument ()
- (instancetype)initWithDescriptor:(CTFontDescriptorRef)descriptor URL:(NSURL *)url
                    sourceDocument:(GAFontDocument *)source NS_DESIGNATED_INITIALIZER;
@end

@implementation GAFontDocument {
    CTFontRef _font;
    GAFontBox *_fontBox;
    GASubstitutionEngine *_substitutionEngine;
    GAGlyphLabels *_glyphLabels;
    NSDictionary<NSNumber *, NSArray<NSNumber *> *> *_unicodeMap;
    NSArray<GAAllGlyphEntry *> *_allGlyphEntries;
}

- (instancetype)initWithDescriptor:(CTFontDescriptorRef)descriptor URL:(NSURL *)url {
    return [self initWithDescriptor:descriptor URL:url sourceDocument:nil];
}
- (instancetype)initWithDescriptor:(CTFontDescriptorRef)descriptor
                               URL:(NSURL *)url
                    sourceDocument:(GAFontDocument *)source {
    self = [super init];
    if (!self)
        return nil;
    CTFontDescriptorRef configured = CTFontDescriptorCreateCopyWithAttributes(
        descriptor,
        (__bridge CFDictionaryRef) @{(__bridge NSString *)kCTFontCascadeListAttribute : @[]});
    _font = CTFontCreateWithFontDescriptor(configured, GAFontShapingSize, NULL);
    if (configured)
        CFRelease(configured);
    if (_font == NULL)
        return nil;
    _fontURL = [url copy];
    _glyphLabels = source ? source->_glyphLabels : [GAGlyphLabels labelsForFont:_font];
    NSArray<NSString *> *languages = CFBridgingRelease(CTFontCopySupportedLanguages(_font));
    for (NSString *language in languages) {
        if ([NSLocale characterDirectionForLanguage:language] == NSLocaleLanguageDirectionRightToLeft) {
            _hasRightToLeftLanguages = YES;
            break;
        }
    }
    _fullName = CFBridgingRelease(CTFontCopyDisplayName(_font));
    if (!_fullName.length)
        _fullName = CFBridgingRelease(CTFontCopyPostScriptName(_font));
    if (!_fullName.length)
        _fullName = NSLocalizedString(@"Untitled Font", @"Font name fallback");
    NSDictionary *coordinates =
        CFBridgingRelease(CTFontDescriptorCopyAttribute(descriptor, kCTFontVariationAttribute));
    _substitutionEngine =
        [[GASubstitutionEngine alloc] initWithFont:_font
                                       coordinates:coordinates
                                           sharing:source ? source->_substitutionEngine : nil];
    _typesettingLanguageTags = [_substitutionEngine languageTags];
    CGFloat typoAscender = 0;
    CGFloat typoDescender = 0;
    BOOL hasTypoMetrics = [_substitutionEngine typoMetricsAscender:&typoAscender
                                                         descender:&typoDescender];
    _fontBox = [[GAFontBox alloc] initWithFont:_font
                                  typoAscender:typoAscender
                                 typoDescender:typoDescender
                                hasTypoMetrics:hasTypoMetrics];
    if (source) {
        @synchronized(source) {
            _unicodeMap = source->_unicodeMap;
            _allGlyphEntries = source->_allGlyphEntries;
        }
    }
    return self;
}
- (void)dealloc {
    if (_font)
        CFRelease(_font);
}
- (GAFontDocument *)documentWithDescriptor:(CTFontDescriptorRef)descriptor {
    return [[GAFontDocument alloc] initWithDescriptor:descriptor URL:_fontURL sourceDocument:self];
}
- (GARawScanResult *)rebindResult:(GARawScanResult *)result content:(NSString *)content
                       cancelled:(BOOL (^)(void))cancelled {
    NSMutableArray *candidates = [NSMutableArray arrayWithCapacity:result.candidates.count];
    for (GAScanCandidate *old in result.candidates) {
        if (cancelled && cancelled())
            return nil;
        GAScanCandidate *c = [[GAScanCandidate alloc] init];
        c.glyphIDs = old.glyphIDs;
        c.markComponents = old.markComponents;
        c.markLigatures = old.markLigatures;
        c.ligatureStructures = old.ligatureStructures;
        NSString *source = NSMaxRange(old.sourceRange) <= content.length
                               ? [content substringWithRange:old.sourceRange]
                               : content;
        c.positions = [_substitutionEngine positionsForGlyphIDs:c.glyphIDs
            markComponents:c.markComponents markLigatures:c.markLigatures content:source cancelled:cancelled];
        if (!c.positions) return nil;
        c.sources = old.sources;
        c.base = old.base;
        c.ligature = old.ligature;
        c.fromGlyphSeed = old.fromGlyphSeed;
        c.sourceRange = old.sourceRange;
        c.targetGroupIndex = old.targetGroupIndex;
        [candidates addObject:c];
    }
    GARawScanResult *rebound = [[GARawScanResult alloc] init];
    rebound.incomplete = result.incomplete;
    rebound.candidates = candidates;
    rebound.sourceRanges = result.sourceRanges;
    return cancelled && cancelled() ? nil : rebound;
}
- (GAGlyphVariant *)rebindVariant:(GAGlyphVariant *)old content:(NSString *)content {
    return [self rebindVariant:old content:content cancelled:nil];
}
- (GAGlyphVariant *)rebindVariant:(GAGlyphVariant *)old content:(NSString *)content
                      cancelled:(BOOL (^)(void))cancelled {
    GAGlyphVariant *v = [old copy];
    v.fontBox = _fontBox;
    v.positions = [_substitutionEngine positionsForGlyphIDs:v.glyphIDs
        markComponents:v.markComponents markLigatures:v.markLigatures content:content cancelled:cancelled];
    if (!v.positions) return nil;
    return v;
}

- (NSDictionary<NSNumber *, NSArray<NSNumber *> *> *)unicodeMap {
    @synchronized(self) {
        if (_unicodeMap != nil) {
            return _unicodeMap;
        }

        NSMutableDictionary<NSNumber *, NSMutableArray<NSNumber *> *> *map =
            [NSMutableDictionary dictionary];
        CFCharacterSetRef characterSet = CTFontCopyCharacterSet(_font);
        if (characterSet != NULL) {
            for (uint32_t scalar = 0; scalar <= 0x10FFFF; scalar++) {
                // Native character sets report empty planes without scanning
                // every scalar; nominal glyph mapping remains CoreText-owned.
                if ((scalar & 0xFFFF) == 0 &&
                    !CFCharacterSetHasMemberInPlane(characterSet, scalar >> 16)) {
                    scalar += 0xFFFF;
                    continue;
                }
                if (scalar >= 0xD800 && scalar <= 0xDFFF) {
                    continue;
                }
                if (!CFCharacterSetIsLongCharacterMember(characterSet, scalar)) {
                    continue;
                }

                UniChar units[2];
                CFIndex length = CFStringGetSurrogatePairForLongCharacter(scalar, units) ? 2 : 1;

                CGGlyph glyphs[2] = {0, 0};
                if (!CTFontGetGlyphsForCharacters(_font, units, glyphs, length)) {
                    continue;
                }
                if (glyphs[0] == 0) {
                    continue;
                }
                NSNumber *key = @(glyphs[0]);
                NSMutableArray<NSNumber *> *scalars = map[key];
                if (scalars == nil) {
                    scalars = [NSMutableArray array];
                    map[key] = scalars;
                }
                [scalars addObject:@(scalar)];
            }
            CFRelease(characterSet);
        }

        NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *frozen =
            [NSMutableDictionary dictionaryWithCapacity:map.count];
        [map enumerateKeysAndObjectsUsingBlock:^(NSNumber *key,
                                                 NSMutableArray<NSNumber *> *value,
                                                 BOOL *stop) {
            (void)stop;
            frozen[key] = [value copy];
        }];
        _unicodeMap = [frozen copy];
        return _unicodeMap;
    }
}

static NSString *GADisplayLabelForGlyph(GAGlyphLabels *labels, NSNumber *number) {
    return [labels labelForGlyph:number.unsignedIntegerValue]
        ?: [NSString stringWithFormat:@"GID %@", number];
}

- (NSArray<NSNumber *> *)unicodeScalarsForGlyphIDs:(NSArray<NSNumber *> *)glyphIDs {
    if (!glyphIDs.count) return @[];
    NSDictionary<NSNumber *, NSArray<NSNumber *> *> *map = self.unicodeMap;
    // unicodeMap already stores unique aliases in ascending scalar order.
    if (glyphIDs.count == 1) return map[glyphIDs.firstObject] ?: @[];
    NSMutableSet<NSNumber *> *scalars = [NSMutableSet set];
    for (NSNumber *glyph in glyphIDs)
        [scalars addObjectsFromArray:map[glyph] ?: @[]];
    return [scalars.allObjects sortedArrayUsingSelector:@selector(compare:)];
}

- (NSNumber *)unicodeScalarForReplacementOfGlyph:(NSNumber *)glyph {
    NSArray<GASubstitutionMatch *> *matches = [_substitutionEngine discoverGlyphIDs:@[glyph]
        markComponents:@[] markLigatures:@[] ligatureStructures:@[] cancelled:nil];
    for (GASubstitutionMatch *match in matches) {
        NSNumber *scalar = [self unicodeScalarsForGlyphIDs:match.glyphIDs].firstObject;
        if (scalar) return scalar;
    }
    return nil;
}

- (void)decorateVariant:(GAGlyphVariant *)variant {
    variant.unicodeScalars = [self unicodeScalarsForGlyphIDs:variant.glyphIDs];
    if (variant.glyphIDs.count == 0) {
        variant.glyphName = @"";
        return;
    }
    if (variant.glyphIDs.count == 1) {
        variant.glyphName = GADisplayLabelForGlyph(_glyphLabels, variant.glyphIDs.firstObject);
        return;
    }
    NSMutableArray<NSString *> *glyphNames = [NSMutableArray array];
    for (NSNumber *glyph in variant.glyphIDs)
        [glyphNames addObject:GADisplayLabelForGlyph(_glyphLabels, glyph)];
    variant.glyphName = [glyphNames componentsJoinedByString:@"/"];
}

- (GAGlyphVariant *)informationForGlyphID:(NSNumber *)glyphID cancelled:(BOOL (^)(void))cancelled {
    if (cancelled && cancelled()) return nil;
    GAGlyphVariant *variant = [GAGlyphVariant new];
    variant.fontBox = self.fontBox;
    variant.glyphIDs = @[glyphID];
    [self decorateVariant:variant];
    for (NSString *tag in self.glyphFeatureTags) {
        if (cancelled && cancelled()) return nil;
        NSIndexSet *outputs = [self glyphOutputsForFeatureTag:tag cancelled:cancelled];
        if ([outputs containsIndex:glyphID.unsignedIntegerValue]) [variant addFeatureSources:@[tag]];
    }
    return cancelled && cancelled() ? nil : variant;
}

#pragma mark - Font substitution discovery

- (GAGlyphResolution *)resolveGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
                    matchingIdentity:(GAGlyphIdentity *)identity
                            textRange:(NSRange)range
                                 text:(NSString *)text
                           selections:(NSArray<GAGlyphSelectionRun *> *)selections
                               groups:(NSArray<GACharacterGroup *> *)groups
                             vertical:(BOOL)vertical
                 featureSettings:(NSArray<NSDictionary *> *)featureSettings
            baseWritingDirection:(NSInteger)direction
                     languageTag:(NSString *)languageTag
                            cancelled:(BOOL (^)(void))cancelled {
    NSMutableArray<GAGlyphVariant *> *parents = [NSMutableArray array];
    NSMutableArray *sequences = [NSMutableArray array];
    NSMutableArray *components = [NSMutableArray array];
    NSMutableArray *ligatures = [NSMutableArray array];
    NSMutableArray *structures = [NSMutableArray array];
    for (GACharacterGroup *group in groups) {
        if (!NSEqualRanges(group.textRange, range)) continue;
        for (GAGlyphVariant *variant in group.variants) {
            [parents addObject:variant];
            [sequences addObject:variant.glyphIDs];
            [components addObject:variant.markComponents];
            [ligatures addObject:variant.markLigatures];
            [structures addObject:variant.ligatureStructures];
        }
    }
    BOOL (^matchesOrigin)(GASubstitutionOrigin *) = nil;
    if (identity) matchesOrigin = ^BOOL(GASubstitutionOrigin *origin) {
        GAGlyphIdentity *resolved = [[GAGlyphIdentity alloc] initWithGlyphIDs:glyphIDs
            markComponents:origin.markComponents markLigatures:origin.markLigatures
            ligatureStructures:origin.ligatureStructures];
        return [resolved isEqual:identity];
    };
    GASubstitutionOrigin *source = [_substitutionEngine originForGlyphIDs:glyphIDs matchingOrigin:matchesOrigin
        sourceRange:range text:text selections:selections candidates:sequences
        candidateComponents:components
        candidateLigatures:ligatures candidateStructures:structures
        vertical:vertical featureSettings:featureSettings
        baseWritingDirection:direction
        languageTag:languageTag
        cancelled:cancelled];
    if (!source || cancelled()) return nil;
    GAGlyphVariant *parent = parents[source.sourceIndex];
    GAGlyphVariant *variant = [[GAGlyphVariant alloc] init];
    variant.fontBox = _fontBox;
    variant.glyphIDs = glyphIDs;
    variant.markComponents = source.markComponents;
    variant.markLigatures = source.markLigatures;
    variant.ligatureStructures = source.ligatureStructures;
    variant.positions = [_substitutionEngine positionsForGlyphIDs:glyphIDs
        markComponents:variant.markComponents markLigatures:variant.markLigatures
        content:[text substringWithRange:range] cancelled:cancelled];
    if (!variant.positions) return nil;
    [variant addFeatureSources:source.sources];
    variant.sourceTextRange = range;
    variant.ligature = parent.isLigature;
    variant.fromGlyphSeed = parent.fromGlyphSeed;
    variant.temporary = YES;
    [self decorateVariant:variant];
    GAGlyphResolution *result = [[GAGlyphResolution alloc] init];
    result.parent = parent;
    result.variant = variant;
    return result;
}

- (GARawScanResult *)rawScanContent:(NSString *)content
                         selections:(NSArray<GAGlyphSelectionRun *> *)selections
                          cancelled:(BOOL (^)(void))cancelled {
    BOOL incomplete = NO;
    NSArray<GASubstitutionMatch *> *matches = [_substitutionEngine discoverText:content
                                                                     selections:selections
                                                                     incomplete:&incomplete
                                                                      cancelled:cancelled];
    if (!matches)
        return nil;
    NSMutableArray<NSValue *> *ranges = [NSMutableArray array];
    for (GASubstitutionMatch *match in matches)
        if (match.base) [ranges addObject:[NSValue valueWithRange:match.sourceRange]];
    NSComparator order = ^NSComparisonResult(NSValue *a, NSValue *b) {
        return a.rangeValue.location < b.rangeValue.location ? NSOrderedAscending
             : a.rangeValue.location > b.rangeValue.location ? NSOrderedDescending : NSOrderedSame;
    };
    NSArray<NSValue *> *roots = [ranges copy];
    __block NSUInteger root = 0;
    [content enumerateSubstringsInRange:NSMakeRange(0, content.length)
                                options:NSStringEnumerationByComposedCharacterSequences |
                                        NSStringEnumerationSubstringNotRequired
                             usingBlock:^(NSString *substring, NSRange range,
                                          NSRange enclosingRange, BOOL *stop) {
        (void)substring;
        (void)enclosingRange;
        (void)stop;
        while (root < roots.count && NSMaxRange(roots[root].rangeValue) <= range.location)
            root++;
        if (root == roots.count || roots[root].rangeValue.location >= NSMaxRange(range))
            [ranges addObject:[NSValue valueWithRange:range]];
    }];
    [ranges sortUsingComparator:order];
    GARawScanResult *result = [[GARawScanResult alloc] init];
    result.incomplete = incomplete;
    result.sourceRanges = ranges;
    if (cancelled && cancelled())
        return nil;
    NSArray<NSValue *> *sourceRanges = result.sourceRanges;
    NSMutableArray *candidates = [NSMutableArray array];
    for (GASubstitutionMatch *match in matches) {
        if (cancelled && cancelled())
            return nil;
        if (!match.sourceRange.length || NSMaxRange(match.sourceRange) > content.length)
            continue;
        NSUInteger lo = 0, hi = sourceRanges.count;
        while (lo < hi) {
            NSUInteger mid = (lo + hi) / 2;
            if (NSMaxRange(sourceRanges[mid].rangeValue) <= match.sourceRange.location)
                lo = mid + 1;
            else
                hi = mid;
        }
        NSUInteger first = lo;
        hi = sourceRanges.count;
        while (lo < hi) {
            NSUInteger mid = (lo + hi) / 2;
            if (sourceRanges[mid].rangeValue.location < NSMaxRange(match.sourceRange))
                lo = mid + 1;
            else
                hi = mid;
        }
        NSUInteger last = lo ? lo - 1 : NSNotFound;
        if (first >= sourceRanges.count)
            continue;
        GAScanCandidate *c = [[GAScanCandidate alloc] init];
        c.glyphIDs = match.glyphIDs;
        c.markComponents = match.markComponents;
        c.markLigatures = match.markLigatures;
        c.ligatureStructures = match.ligatureStructures;
        c.positions = [_substitutionEngine
            positionsForGlyphIDs:c.glyphIDs
                  markComponents:c.markComponents markLigatures:c.markLigatures
                         content:[content substringWithRange:match.sourceRange] cancelled:cancelled];
        if (!c.positions) return nil;
        c.sources = match.sources;
        c.sourceRange = match.sourceRange;
        c.fromGlyphSeed = selections.count > 0;
        c.targetGroupIndex = last;
        c.ligature = first != last;
        c.base = match.base && first == last;
        [candidates addObject:c];
    }
    result.candidates = candidates;
    return cancelled && cancelled() ? nil : result;
}

NSUInteger GAGlyphSequenceHash(NSArray<NSNumber *> *glyphs) {
    NSUInteger hash = glyphs.count;
    for (NSNumber *glyph in glyphs)
        hash = (hash * 31) ^ glyph.hash;
    return hash;
}

static NSNumber *GAVariantBucket(NSArray<NSNumber *> *glyphs, BOOL ligature, NSRange range) {
    NSUInteger hash = GAGlyphSequenceHash(glyphs);
    hash = (hash * 31) ^ ligature;
    if (ligature) {
        hash = (hash * 31) ^ range.location;
        hash = (hash * 31) ^ range.length;
    }
    return @(hash);
}

static void GAPublishVariantBuilders(NSMapTable *builders) {
    for (GACharacterGroup *group in builders.keyEnumerator)
        group.variants = [builders objectForKey:group];
}

- (BOOL)applyRawResult:(GARawScanResult *)result
                groups:(NSArray<GACharacterGroup *> *)groups
             cancelled:(BOOL (^)(void))cancelled {
    NSMapTable<GACharacterGroup *, NSMutableArray<GAGlyphVariant *> *> *builders;
    NSMapTable<GACharacterGroup *, NSMutableDictionary *> *indices;
    for (GAScanCandidate *candidate in result.candidates) {
        if (cancelled && cancelled()) {
            GAPublishVariantBuilders(builders);
            return NO;
        }
        NSUInteger target = candidate.targetGroupIndex;
        if (target >= groups.count) {
            continue;
        }
        GACharacterGroup *group = groups[target];
        // Small groups are cheaper to scan directly. Index only groups that
        // would otherwise keep copying and comparing a growing candidate list.
        BOOL indexed = group.variants.count >= 32;
        NSMutableArray<GAGlyphVariant *> *variants = indexed
            ? [builders objectForKey:group] : nil;
        NSMutableDictionary<NSNumber *, NSMutableArray<GAGlyphVariant *> *> *buckets =
            [indices objectForKey:group];
        if (!variants) {
            variants = [group.variants mutableCopy];
            if (indexed) {
                if (!builders) {
                    builders = [NSMapTable strongToStrongObjectsMapTable];
                    indices = [NSMapTable strongToStrongObjectsMapTable];
                }
                buckets = [NSMutableDictionary dictionary];
                for (GAGlyphVariant *variant in variants) {
                    NSNumber *key = GAVariantBucket(variant.glyphIDs, variant.isLigature,
                                                   variant.sourceTextRange);
                    if (!buckets[key]) buckets[key] = [NSMutableArray array];
                    [buckets[key] addObject:variant];
                }
                [builders setObject:variants forKey:group];
                [indices setObject:buckets forKey:group];
            }
        }
        NSNumber *key = indexed ? GAVariantBucket(candidate.glyphIDs, candidate.isLigature,
                                                 candidate.sourceRange) : nil;
        GAGlyphVariant *existing;
        // A bucket narrows the search; full identity still decides equality.
        for (GAGlyphVariant *variant in indexed ? buckets[key] : variants) {
            if (![variant.glyphIDs isEqualToArray:candidate.glyphIDs] ||
                ![variant.markComponents isEqualToArray:candidate.markComponents] ||
                ![variant.markLigatures isEqualToArray:candidate.markLigatures] ||
                ![variant.ligatureStructures isEqualToArray:candidate.ligatureStructures] ||
                variant.isLigature != candidate.isLigature)
                continue;
            if (candidate.isLigature && !NSEqualRanges(variant.sourceTextRange, candidate.sourceRange))
                continue;
            existing = variant;
            break;
        }
        if (existing != nil) {
            if (candidate.fromGlyphSeed) {
                existing.fromGlyphSeed = YES;
                existing.sourceTextRange = candidate.sourceRange;
            }
            [existing addFeatureSources:candidate.sources];
            continue;
        }
        GAGlyphVariant *variant = [[GAGlyphVariant alloc] init];
        variant.fontBox = _fontBox;
        variant.glyphIDs = candidate.glyphIDs;
        variant.markComponents = candidate.markComponents;
        variant.markLigatures = candidate.markLigatures;
        variant.ligatureStructures = candidate.ligatureStructures;
        variant.positions = candidate.positions;
        [variant addFeatureSources:candidate.sources];
        variant.base = candidate.isBase;
        variant.fromGlyphSeed = candidate.fromGlyphSeed;
        variant.sourceTextRange = candidate.sourceRange;
        if (candidate.ligature) {
            variant.ligature = YES;
        }
        [self decorateVariant:variant];
        if (candidate.isBase && variant.unicodeScalars.count == 0) {
            variant.unicodeScalars = GAScalarsForString(group.text);
        }
        [variants addObject:variant];
        if (indexed) {
            if (!buckets[key]) buckets[key] = [NSMutableArray array];
            [buckets[key] addObject:variant];
        } else {
            group.variants = variants;
        }
    }
    GAPublishVariantBuilders(builders);
    return !cancelled || !cancelled();
}

- (NSArray<NSString *> *)glyphFeatureTags {
    return [_substitutionEngine glyphFeatureTags];
}

- (NSIndexSet *)glyphOutputsForFeatureTag:(NSString *)tag cancelled:(BOOL (^)(void))cancelled {
    return [_substitutionEngine glyphOutputsForFeatureTag:tag cancelled:cancelled];
}

- (NSArray<GAAllGlyphEntry *> *)allGlyphEntries {
    @synchronized(self) {
        if (_allGlyphEntries != nil) {
            return _allGlyphEntries;
        }
        NSDictionary<NSNumber *, NSArray<NSNumber *> *> *map = [self unicodeMap];
        CFIndex glyphCount = CTFontGetGlyphCount(_font);
        NSMutableArray<GAAllGlyphEntry *> *entries =
            [NSMutableArray arrayWithCapacity:(NSUInteger)MAX(0, glyphCount)];
        for (CFIndex glyph = 0; glyph < glyphCount; glyph++) {
            GAAllGlyphEntry *entry = [[GAAllGlyphEntry alloc] init];
            entry.glyphID = @(glyph);
            entry.unicodeScalars = map[@(glyph)] ?: @[];
            [entries addObject:entry];
        }
        _allGlyphEntries = [entries copy];
        return _allGlyphEntries;
    }
}

- (NSNumber *)verticalSubstituteForGlyph:(CGGlyph)glyph {
    return [_substitutionEngine verticalGlyph:glyph];
}
- (NSArray<GAGlyphVariant *> *)variantsForGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
                                        cancelled:(BOOL (^)(void))cancelled {
    return [self variantsForGlyphIDs:glyphIDs markComponents:@[] markLigatures:@[]
        ligatureStructures:@[] content:@"" cancelled:cancelled];
}
- (NSArray<GAGlyphVariant *> *)variantsForGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
                                 markComponents:(NSArray<NSNumber *> *)components
                                  markLigatures:(NSArray<NSNumber *> *)ligatures
                             ligatureStructures:(NSArray<NSArray<NSNumber *> *> *)structures
                                        content:(NSString *)content
                                      cancelled:(BOOL (^)(void))cancelled {
    if (!glyphIDs.count)
        return @[];
    NSArray<GASubstitutionMatch *> *matches = [_substitutionEngine discoverGlyphIDs:glyphIDs
                                                                  markComponents:components
                                                                   markLigatures:ligatures ligatureStructures:structures
                                                                             cancelled:cancelled];
    if (!matches)
        return nil;
    NSMutableArray *variants = [NSMutableArray array];
    for (GASubstitutionMatch *match in matches) {
        if (cancelled && cancelled())
            return nil;
        GAGlyphVariant *v = [[GAGlyphVariant alloc] init];
        v.fontBox = _fontBox;
        v.glyphIDs = match.glyphIDs;
        v.markComponents = match.markComponents;
        v.markLigatures = match.markLigatures;
        v.ligatureStructures = match.ligatureStructures;
        v.positions = [_substitutionEngine positionsForGlyphIDs:v.glyphIDs
            markComponents:v.markComponents markLigatures:v.markLigatures content:content cancelled:cancelled];
        if (!v.positions) return nil;
        [v addFeatureSources:match.sources];
        v.base = match.base;
        [self decorateVariant:v];
        [variants addObject:v];
    }
    return [variants copy];
}

#pragma mark - Drawing

/// Raw ink bounds in shaping points. Zero-ink glyphs produce CGRectZero.
static CGRect GAInkBounds(CTFontRef font, const CGGlyph *glyphs, NSUInteger count,
                          NSArray<NSValue *> *positions) {
    CGRect *rects = calloc(count, sizeof(CGRect));
    CTFontGetBoundingRectsForGlyphs(font, kCTFontOrientationHorizontal, glyphs,
                                    rects, (CFIndex)count);

    CGRect unionRect = CGRectNull;
    for (NSUInteger index = 0; index < count; index++) {
        CGRect rect = rects[index];
        if (CGRectIsNull(rect) || CGRectIsEmpty(rect)) {
            continue;
        }
        CGPoint position = GAGlyphPositionAtIndex(positions, index);
        rect.origin.x += position.x;
        rect.origin.y += position.y;
        unionRect = CGRectIsNull(unionRect) ? rect : CGRectUnion(unionRect, rect);
    }
    free(rects);

    if (CGRectIsNull(unionRect) || CGRectIsEmpty(unionRect)) {
        return CGRectZero;
    }
    return unionRect;
}

/// Sum of the horizontal advances in font units. CGFont advances are raw font
/// units and do not include the trak table's size-dependent tracking.
static CGFloat GAAdvanceWidthInFontUnits(CTFontRef font, const CGGlyph *glyphs, NSUInteger count) {
    if (font == NULL) {
        return 0;
    }
    int *advances = calloc(count, sizeof(int));
    CGFontRef cgFont = CTFontCopyGraphicsFont(font, NULL);
    if (cgFont != NULL) {
        CGFontGetGlyphAdvances(cgFont, glyphs, count, advances);
        CFRelease(cgFont);
    }
    CGFloat width = 0;
    for (NSUInteger index = 0; index < count; index++) {
        width += advances[index];
    }
    free(advances);
    return width;
}

static CGGlyph *GACopyVariantGlyphs(GAGlyphVariant *variant) {
    NSArray<NSNumber *> *glyphIDs = variant.glyphIDs;
    CGGlyph *glyphs = calloc(glyphIDs.count, sizeof(CGGlyph));
    for (NSUInteger index = 0; index < glyphIDs.count; index++)
        glyphs[index] = glyphIDs[index].unsignedShortValue;
    return glyphs;
}

static BOOL GAHasVerticalMetrics(CTFontRef font) {
    NSData *vmtx = CFBridgingRelease(CTFontCopyTable(font, kCTFontTableVmtx, 0));
    NSData *vhea = CFBridgingRelease(CTFontCopyTable(font, kCTFontTableVhea, 0));
    return vmtx.length >= 4 && vhea.length >= 36;
}

/// Sum of the vertical advances in shaping points. Requires vmtx/vhea.
static CGFloat GAVerticalAdvance(CTFontRef font, const CGGlyph *glyphs, NSUInteger count) {
    CGSize *advances = calloc(count, sizeof(CGSize));
    CTFontGetAdvancesForGlyphs(font, kCTFontOrientationVertical, glyphs, advances, (CFIndex)count);
    CGFloat height = 0;
    for (NSUInteger index = 0; index < count; index++) {
        // CoreText puts the vertical advance in CGSize.width.
        height += MAX(advances[index].width, advances[index].height);
    }
    free(advances);
    return height;
}

+ (CGFloat)advanceWidthForVariant:(GAGlyphVariant *)variant {
    if (!variant.glyphIDs.count) return 0;
    CGGlyph *glyphs = GACopyVariantGlyphs(variant);
    CGFloat width = GAAdvanceWidthInFontUnits(variant.fontBox.font, glyphs, variant.glyphIDs.count);
    free(glyphs);
    return width;
}

+ (GAGlyphPage)pageForVariant:(GAGlyphVariant *)variant
           usesVerticalMetrics:(BOOL)usesVerticalMetrics {
    NSArray<NSNumber *> *glyphIDs = variant.glyphIDs;
    NSUInteger count = glyphIDs.count;
    if (count == 0) {
        return (GAGlyphPage){0};
    }
    CGGlyph *glyphs = GACopyVariantGlyphs(variant);
    CTFontRef font = variant.fontBox.font;
    CGFloat unitsPerEm = CTFontGetUnitsPerEm(font);
    CGFloat shapeToUnits = unitsPerEm / GAFontShapingSize;

    // The raw bounds are in shaping points; the page is in font units.
    CGRect ink = GAInkBounds(font, glyphs, count, variant.positions);
    ink = CGRectMake(CGRectGetMinX(ink) * shapeToUnits,
                     CGRectGetMinY(ink) * shapeToUnits,
                     CGRectGetWidth(ink) * shapeToUnits,
                     CGRectGetHeight(ink) * shapeToUnits);
    BOOL hasVertical = usesVerticalMetrics && GAHasVerticalMetrics(font);
    CGFloat originUnits = 0;
    if (hasVertical) {
        // CoreText exposes the per-glyph vertical origin (VORG for CFF, a
        // font-wide origin for TrueType). It is stable across variation axes
        // when the font defines no origin variation.
        CGSize translation = CGSizeZero;
        CTFontGetVerticalTranslationsForGlyphs(font, glyphs, &translation, 1);
        originUnits = -translation.height * shapeToUnits;
    }
    CGFloat width = GAAdvanceWidthInFontUnits(font, glyphs, count);
    CGFloat height;
    BOOL hasTypoMetrics = variant.fontBox.hasTypoMetrics;
    CGFloat typoDescender = fabs(variant.fontBox.typoDescender);
    CGFloat baseline;
    if (hasVertical) {
        height = GAVerticalAdvance(font, glyphs, count) * shapeToUnits;
        baseline = height - originUnits;
    } else if (hasTypoMetrics) {
        // The horizontal page ignores vmtx and prefers OS/2 typo metrics.
        // Some fonts store the descender as a positive depth.
        height = variant.fontBox.typoAscender + typoDescender;
        baseline = typoDescender;
    } else {
        CGFloat descent = CTFontGetDescent(font);
        height = (CTFontGetAscent(font) + descent) * shapeToUnits;
        baseline = descent * shapeToUnits;
    }
    free(glyphs);

    return (GAGlyphPage){CGSizeMake(width, height), baseline, ink};
}

@end
