#import "GAFontEngine.h"
#import "GAUnicode.h"
#import "FontLayout/GASubstitutionEngine.h"
#import "FontLayout/GAGlyphLabels.h"
#import <AppKit/AppKit.h>

static CGPoint GAGlyphPositionAtIndex(NSArray<NSValue *> *positions, NSUInteger index) {
    return index < positions.count ? positions[index].pointValue : CGPointZero;
}

/// The caller supplies a stack slot for one glyph; larger arrays need freeing.
static CGGlyph *GAGlyphsForIDs(NSArray<NSNumber *> *glyphIDs, NSUInteger count, CGGlyph *singleGlyph) {
    CGGlyph *glyphs = count == 1 ? singleGlyph : calloc(count, sizeof(CGGlyph));
    for (NSUInteger index = 0; index < count; index++)
        glyphs[index] = glyphIDs[index].unsignedShortValue;
    return glyphs;
}

void GADrawGlyphVariant(GAGlyphVariant *variant, CGContextRef context) {
    NSArray<NSValue *> *origins = variant.positions;
    NSUInteger count = variant.glyphIDs.count;
    CGGlyph singleGlyph;
    CGPoint singlePosition;
    CGGlyph *glyphs = GAGlyphsForIDs(variant.glyphIDs, count, &singleGlyph);
    CGPoint *positions = count == 1 ? &singlePosition : calloc(count, sizeof(CGPoint));
    for (NSUInteger index = 0; index < count; index++)
        positions[index] = GAGlyphPositionAtIndex(origins, index);
    CTFontDrawGlyphs(variant.fontBox.font, glyphs, positions, count, context);
    if (count != 1) {
        free(glyphs);
        free(positions);
    }
}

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
/// vmtx/vhea presence and the graphics font are fixed per instance; page and
/// advance queries run per glyph, so both are read once here.
@property (nonatomic, readonly) BOOL hasVerticalMetrics;
@property (nonatomic, readonly) CGFontRef graphicsFont;
- (instancetype)initWithFont:(CTFontRef)font
                typoAscender:(CGFloat)typoAscender
               typoDescender:(CGFloat)typoDescender
              hasTypoMetrics:(BOOL)hasTypoMetrics;
@end

@implementation GAFontBox {
    CTFontRef _font;
}

static BOOL GAHasVerticalMetrics(CTFontRef font) {
    NSData *vmtx = CFBridgingRelease(CTFontCopyTable(font, kCTFontTableVmtx, 0));
    NSData *vhea = CFBridgingRelease(CTFontCopyTable(font, kCTFontTableVhea, 0));
    return vmtx.length >= 4 && vhea.length >= 36;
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
        _hasVerticalMetrics = GAHasVerticalMetrics(font);
        _graphicsFont = CTFontCopyGraphicsFont(font, NULL);
    }
    return self;
}

- (CTFontRef)font {
    return _font;
}

- (void)dealloc {
    if (_font) CFRelease(_font);
    CGFontRelease(_graphicsFont);
}

@end

#pragma mark - GAFontDocument

// Published matches are shared across font coordinates. Positions belong to this instance.
@interface GAScanCandidate : NSObject
@property(nonatomic, strong) GASubstitutionMatch *match;
@property(nonatomic, copy) NSArray<NSValue *> *positions;
@property(nonatomic) NSUInteger targetGroupIndex;
@property(nonatomic) BOOL ligature;
@end
@implementation GAScanCandidate
@end

@interface GARawScanResult ()
@property(nonatomic, copy) NSArray<GAScanCandidate *> *candidates;
@property(nonatomic) BOOL fromGlyphSeed;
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
- (NSArray<NSValue *> *)positionsForMatch:(GASubstitutionMatch *)match content:(NSString *)content
                               cancelled:(BOOL (^)(void))cancelled {
    return [_substitutionEngine positionsForGlyphIDs:match.glyphIDs markComponents:match.markComponents
        markLigatures:match.markLigatures content:content cancelled:cancelled];
}

- (GARawScanResult *)rebindResult:(GARawScanResult *)result content:(NSString *)content
                       cancelled:(BOOL (^)(void))cancelled {
    NSMutableArray *candidates = [NSMutableArray arrayWithCapacity:result.candidates.count];
    for (GAScanCandidate *old in result.candidates) {
        if (cancelled && cancelled())
            return nil;
        GAScanCandidate *c = [[GAScanCandidate alloc] init];
        c.match = old.match;
        NSRange range = old.match.sourceRange;
        NSString *source = NSMaxRange(range) <= content.length ? [content substringWithRange:range] : content;
        c.positions = [self positionsForMatch:old.match content:source cancelled:cancelled];
        if (!c.positions) return nil;
        c.ligature = old.ligature;
        c.targetGroupIndex = old.targetGroupIndex;
        [candidates addObject:c];
    }
    GARawScanResult *rebound = [[GARawScanResult alloc] init];
    rebound.incomplete = result.incomplete;
    rebound.fromGlyphSeed = result.fromGlyphSeed;
    rebound.candidates = candidates;
    rebound.sourceRanges = result.sourceRanges;
    return cancelled && cancelled() ? nil : rebound;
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
    for (GACharacterGroup *group in groups)
        if (NSEqualRanges(group.textRange, range)) [parents addObjectsFromArray:group.variants];
    BOOL (^matchesOrigin)(GASubstitutionOrigin *) = nil;
    if (identity) matchesOrigin = ^BOOL(GASubstitutionOrigin *origin) {
        GAGlyphIdentity *resolved = [[GAGlyphIdentity alloc] initWithGlyphIDs:glyphIDs
            markComponents:origin.markComponents markLigatures:origin.markLigatures
            ligatureStructures:origin.ligatureStructures];
        return [resolved isEqual:identity];
    };
    GASubstitutionOrigin *source = [_substitutionEngine originForGlyphIDs:glyphIDs matchingOrigin:matchesOrigin
        sourceRange:range text:text selections:selections candidates:parents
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

static NSRange GATargetGroups(NSArray<NSValue *> *sourceRanges, NSRange range) {
    NSUInteger lo = 0, hi = sourceRanges.count;
    while (lo < hi) {
        NSUInteger mid = (lo + hi) / 2;
        if (NSMaxRange(sourceRanges[mid].rangeValue) <= range.location)
            lo = mid + 1;
        else
            hi = mid;
    }
    // Nominal ranges are disjoint. If the first covers the end, no second search is needed.
    NSUInteger first = lo;
    if (first == sourceRanges.count) return NSMakeRange(first, 0);
    NSRange group = sourceRanges[first].rangeValue;
    if (group.location < NSMaxRange(range) && NSMaxRange(group) >= NSMaxRange(range))
        return NSMakeRange(first, 1);
    hi = sourceRanges.count;
    while (lo < hi) {
        NSUInteger mid = (lo + hi) / 2;
        if (sourceRanges[mid].rangeValue.location < NSMaxRange(range))
            lo = mid + 1;
        else
            hi = mid;
    }
    return NSMakeRange(first, lo - first);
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
    for (GASubstitutionMatch *match in matches) {
        if (!match.base) break;
        [ranges addObject:[NSValue valueWithRange:match.sourceRange]];
    }
    // Base ranges are already sorted. Only scan that prefix as missing ranges are appended.
    NSUInteger rootCount = ranges.count;
    __block NSUInteger root = 0;
    [content enumerateSubstringsInRange:NSMakeRange(0, content.length)
                                options:NSStringEnumerationByComposedCharacterSequences |
                                        NSStringEnumerationSubstringNotRequired
                             usingBlock:^(NSString *substring, NSRange range,
                                          NSRange enclosingRange, BOOL *stop) {
        (void)substring;
        (void)enclosingRange;
        (void)stop;
        while (root < rootCount && NSMaxRange(ranges[root].rangeValue) <= range.location)
            root++;
        if (root == rootCount || ranges[root].rangeValue.location >= NSMaxRange(range))
            [ranges addObject:[NSValue valueWithRange:range]];
    }];
    if (ranges.count != rootCount) {
        [ranges sortUsingComparator:^NSComparisonResult(NSValue *a, NSValue *b) {
            return a.rangeValue.location < b.rangeValue.location ? NSOrderedAscending
                 : a.rangeValue.location > b.rangeValue.location ? NSOrderedDescending : NSOrderedSame;
        }];
    }
    GARawScanResult *result = [[GARawScanResult alloc] init];
    result.incomplete = incomplete;
    result.fromGlyphSeed = selections.count > 0;
    result.sourceRanges = ranges;
    if (cancelled && cancelled())
        return nil;
    NSArray<NSValue *> *sourceRanges = result.sourceRanges;
    NSMutableArray *candidates = [NSMutableArray arrayWithCapacity:matches.count];
    // Adjacent candidates for the same source share its text and group boundaries.
    NSRange previous = {NSNotFound, 0};
    NSString *source;
    NSUInteger target = NSNotFound;
    BOOL ligature = NO;
    for (GASubstitutionMatch *match in matches) {
        if (cancelled && cancelled())
            return nil;
        NSRange range = match.sourceRange;
        if (!range.length || NSMaxRange(range) > content.length)
            continue;
        if (!NSEqualRanges(range, previous)) {
            NSRange targets = GATargetGroups(sourceRanges, range);
            if (targets.location >= sourceRanges.count) continue;
            target = NSMaxRange(targets) ? NSMaxRange(targets) - 1 : NSNotFound;
            ligature = targets.length != 1;
            source = [content substringWithRange:range];
            previous = range;
        }
        GAScanCandidate *c = [[GAScanCandidate alloc] init];
        c.match = match;
        c.positions = [self positionsForMatch:match content:source cancelled:cancelled];
        if (!c.positions) return nil;
        c.targetGroupIndex = target;
        c.ligature = ligature;
        [candidates addObject:c];
    }
    result.candidates = candidates;
    return cancelled && cancelled() ? nil : result;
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

- (GAGlyphVariant *)variantForMatch:(GASubstitutionMatch *)match positions:(NSArray<NSValue *> *)positions
                          ligature:(BOOL)ligature {
    GAGlyphVariant *variant = [[GAGlyphVariant alloc] init];
    variant.fontBox = _fontBox;
    variant.glyphIDs = match.glyphIDs;
    variant.markComponents = match.markComponents;
    variant.markLigatures = match.markLigatures;
    variant.ligatureStructures = match.ligatureStructures;
    variant.positions = positions;
    [variant addFeatureSources:match.sources];
    variant.ligature = ligature;
    variant.base = match.base && !ligature;
    [self decorateVariant:variant];
    return variant;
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
        NSArray<GAGlyphVariant *> *variants = group.variants;
        NSMutableArray<GAGlyphVariant *> *builder;
        NSMutableDictionary<NSNumber *, NSMutableArray<GAGlyphVariant *> *> *buckets;
        if (variants.count >= 32) {
            builder = [builders objectForKey:group];
            buckets = [indices objectForKey:group];
            if (!builder) {
                builder = [variants mutableCopy];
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
                [builders setObject:builder forKey:group];
                [indices setObject:buckets forKey:group];
            }
        }
        GASubstitutionMatch *match = candidate.match;
        NSNumber *key = buckets ? GAVariantBucket(match.glyphIDs, candidate.ligature, match.sourceRange) : nil;
        GAGlyphVariant *existing;
        // A bucket narrows the search; full identity still decides equality.
        for (GAGlyphVariant *variant in buckets ? buckets[key] : variants) {
            if (!GAGlyphIdentityFieldsEqual(variant, match) ||
                variant.isLigature != candidate.ligature)
                continue;
            if (candidate.ligature && !NSEqualRanges(variant.sourceTextRange, match.sourceRange))
                continue;
            existing = variant;
            break;
        }
        if (existing != nil) {
            if (result.fromGlyphSeed) {
                existing.fromGlyphSeed = YES;
                existing.sourceTextRange = match.sourceRange;
            }
            [existing addFeatureSources:match.sources];
            continue;
        }
        GAGlyphVariant *variant = [self variantForMatch:match positions:candidate.positions
                                             ligature:candidate.ligature];
        variant.fromGlyphSeed = result.fromGlyphSeed;
        variant.sourceTextRange = match.sourceRange;
        if (variant.isBase && variant.unicodeScalars.count == 0) {
            variant.unicodeScalars = GAScalarsForString(group.text);
        }
        if (builder) {
            [builder addObject:variant];
            if (!buckets[key]) buckets[key] = [NSMutableArray array];
            [buckets[key] addObject:variant];
        } else {
            group.variants = [variants arrayByAddingObject:variant];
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
        NSArray *positions = [self positionsForMatch:match content:content cancelled:cancelled];
        if (!positions) return nil;
        [variants addObject:[self variantForMatch:match positions:positions ligature:NO]];
    }
    return [variants copy];
}

#pragma mark - Drawing

/// Raw ink bounds in shaping points. Zero-ink glyphs produce CGRectZero.
static CGRect GAInkBounds(CTFontRef font, const CGGlyph *glyphs, NSUInteger count,
                          NSArray<NSValue *> *positions) {
    CGRect singleRect = CGRectZero;
    CGRect *rects = count == 1 ? &singleRect : calloc(count, sizeof(CGRect));
    CTFontGetBoundingRectsForGlyphs(font, kCTFontOrientationHorizontal, glyphs,
                                    rects, (CFIndex)count);

    CGRect unionRect = CGRectNull;
    for (NSUInteger index = 0; index < count; index++) {
        CGRect rect = rects[index];
        if (CGRectIsEmpty(rect)) {
            continue;
        }
        CGPoint position = GAGlyphPositionAtIndex(positions, index);
        rect.origin.x += position.x;
        rect.origin.y += position.y;
        unionRect = CGRectIsNull(unionRect) ? rect : CGRectUnion(unionRect, rect);
    }
    if (count != 1) free(rects);

    if (CGRectIsEmpty(unionRect)) {
        return CGRectZero;
    }
    return unionRect;
}

/// Sum of the horizontal advances in font units. CGFont advances are raw font
/// units and do not include the trak table's size-dependent tracking.
static CGFloat GAAdvanceWidthInFontUnits(GAFontBox *fontBox, const CGGlyph *glyphs, NSUInteger count) {
    CGFontRef cgFont = fontBox.graphicsFont;
    if (cgFont == NULL) {
        return 0;
    }
    int singleAdvance = 0;
    int *advances = count == 1 ? &singleAdvance : calloc(count, sizeof(int));
    CGFontGetGlyphAdvances(cgFont, glyphs, count, advances);
    CGFloat width = 0;
    for (NSUInteger index = 0; index < count; index++) {
        width += advances[index];
    }
    if (count != 1) free(advances);
    return width;
}

/// Sum of the vertical advances in shaping points. Requires vmtx/vhea.
static CGFloat GAVerticalAdvance(CTFontRef font, const CGGlyph *glyphs, NSUInteger count) {
    CGSize singleAdvance = CGSizeZero;
    CGSize *advances = count == 1 ? &singleAdvance : calloc(count, sizeof(CGSize));
    CTFontGetAdvancesForGlyphs(font, kCTFontOrientationVertical, glyphs, advances, (CFIndex)count);
    CGFloat height = 0;
    for (NSUInteger index = 0; index < count; index++) {
        // CoreText puts the vertical advance in CGSize.width.
        height += MAX(advances[index].width, advances[index].height);
    }
    if (count != 1) free(advances);
    return height;
}

+ (CGFloat)advanceWidthForVariant:(GAGlyphVariant *)variant {
    NSArray<NSNumber *> *glyphIDs = variant.glyphIDs;
    NSUInteger count = glyphIDs.count;
    if (!count) return 0;
    CGGlyph singleGlyph;
    CGGlyph *glyphs = GAGlyphsForIDs(glyphIDs, count, &singleGlyph);
    CGFloat width = GAAdvanceWidthInFontUnits(variant.fontBox, glyphs, count);
    if (count != 1) free(glyphs);
    return width;
}

+ (GAGlyphPage)pageForVariant:(GAGlyphVariant *)variant
           usesVerticalMetrics:(BOOL)usesVerticalMetrics {
    NSArray<NSNumber *> *glyphIDs = variant.glyphIDs;
    NSUInteger count = glyphIDs.count;
    if (count == 0) {
        return (GAGlyphPage){0};
    }
    CGGlyph singleGlyph;
    CGGlyph *glyphs = GAGlyphsForIDs(glyphIDs, count, &singleGlyph);
    CTFontRef font = variant.fontBox.font;
    CGFloat unitsPerEm = CTFontGetUnitsPerEm(font);
    CGFloat shapeToUnits = unitsPerEm / GAFontShapingSize;

    // The raw bounds are in shaping points; the page is in font units.
    CGRect ink = GAInkBounds(font, glyphs, count, variant.positions);
    ink = CGRectMake(CGRectGetMinX(ink) * shapeToUnits,
                     CGRectGetMinY(ink) * shapeToUnits,
                     CGRectGetWidth(ink) * shapeToUnits,
                     CGRectGetHeight(ink) * shapeToUnits);
    BOOL hasVertical = usesVerticalMetrics && variant.fontBox.hasVerticalMetrics;
    CGFloat originUnits = 0;
    if (hasVertical) {
        // CoreText exposes the per-glyph vertical origin (VORG for CFF, a
        // font-wide origin for TrueType). It is stable across variation axes
        // when the font defines no origin variation.
        CGSize translation = CGSizeZero;
        CTFontGetVerticalTranslationsForGlyphs(font, glyphs, &translation, 1);
        originUnits = -translation.height * shapeToUnits;
    }
    CGFloat width = GAAdvanceWidthInFontUnits(variant.fontBox, glyphs, count);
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
    if (count != 1) free(glyphs);

    return (GAGlyphPage){CGSizeMake(width, height), baseline, ink};
}

@end
