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

@implementation GAFontBox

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

- (void)dealloc {
    if (_font) CFRelease(_font);
    CGFontRelease(_graphicsFont);
}

@end

#pragma mark - GAFontDocument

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
    GAGlyphInventory *_glyphInventory;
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
    NSDictionary *coordinates =
        CFBridgingRelease(CTFontDescriptorCopyAttribute(descriptor, kCTFontVariationAttribute));
    _substitutionEngine =
        [[GASubstitutionEngine alloc] initWithFont:_font
                                       coordinates:coordinates
                                           sharing:source ? source->_substitutionEngine : nil];
    CGFloat typoAscender = 0;
    CGFloat typoDescender = 0;
    BOOL hasTypoMetrics = [_substitutionEngine typoMetricsAscender:&typoAscender
                                                         descender:&typoDescender];
    _fontBox = [[GAFontBox alloc] initWithFont:_font
                                  typoAscender:typoAscender
                                 typoDescender:typoDescender
                                hasTypoMetrics:hasTypoMetrics];
    // Language coverage and GSUB script records belong to the face, not an axis setting.
    if (source) {
        _hasRightToLeftLanguages = source.hasRightToLeftLanguages;
        _typesettingLanguageTags = source.typesettingLanguageTags;
        @synchronized(source) {
            _glyphInventory = source->_glyphInventory;
        }
    } else {
        _typesettingLanguageTags = [[_substitutionEngine languageTags] copy];
        NSArray<NSString *> *languages = CFBridgingRelease(CTFontCopySupportedLanguages(_font));
        for (NSString *language in languages) {
            if ([NSLocale characterDirectionForLanguage:language] == NSLocaleLanguageDirectionRightToLeft) {
                _hasRightToLeftLanguages = YES;
                break;
            }
        }
    }
    return self;
}
- (NSString *)fullName {
    NSString *name = CFBridgingRelease(CTFontCopyDisplayName(_font));
    if (!name.length)
        name = CFBridgingRelease(CTFontCopyPostScriptName(_font));
    return name.length ? name : NSLocalizedString(@"Untitled Font", @"Font name fallback");
}
- (void)dealloc {
    if (_font)
        CFRelease(_font);
}
- (GAFontDocument *)documentWithDescriptor:(CTFontDescriptorRef)descriptor {
    return [[GAFontDocument alloc] initWithDescriptor:descriptor URL:_fontURL sourceDocument:self];
}
- (BOOL)positionVariant:(GAGlyphVariant *)variant content:(NSString *)content cancelled:(BOOL (^)(void))cancelled {
    variant.fontBox = _fontBox;
    variant.positioningText = content;
    GASequenceMetrics metrics;
    variant.positions = [_substitutionEngine positionsForSequence:variant content:content
                                                          metrics:&metrics cancelled:cancelled];
    variant.sequenceMetrics = metrics;
    return variant.positions != nil;
}

- (GAGlyphVariant *)rebindVariant:(GAGlyphVariant *)old content:(NSString *)content
                       cancelled:(BOOL (^)(void))cancelled {
    GAGlyphVariant *variant = [old copy];
    return [self positionVariant:variant content:content cancelled:cancelled] ? variant : nil;
}

- (GAGlyphInventory *)glyphInventory {
    @synchronized (self) {
        if (!_glyphInventory) _glyphInventory = [[GAGlyphInventory alloc] initWithFont:_font];
        return _glyphInventory;
    }
}

static NSString *GADisplayLabelForGlyph(GAGlyphLabels *labels, NSNumber *number) {
    return [labels labelForGlyph:number.unsignedIntegerValue]
        ?: [NSString stringWithFormat:@"GID %@", number];
}

- (NSArray<NSNumber *> *)unicodeScalarsForGlyphIDs:(NSArray<NSNumber *> *)glyphIDs {
    if (!glyphIDs.count) return @[];
    GAGlyphInventory *inventory = self.glyphInventory;
    if (glyphIDs.count == 1) return [inventory scalarsForGlyph:glyphIDs.firstObject];
    NSMutableSet<NSNumber *> *scalars = [NSMutableSet set];
    for (NSNumber *glyph in glyphIDs)
        [scalars addObjectsFromArray:[inventory scalarsForGlyph:glyph]];
    return [scalars.allObjects sortedArrayUsingSelector:@selector(compare:)];
}

- (NSNumber *)unicodeScalarForReplacementOfGlyph:(NSNumber *)glyph {
    NSArray<GASubstitutionMatch *> *matches = [_substitutionEngine discoverGlyphIDs:@[glyph]
        markComponents:@[] markLigatures:@[] ligatureStructures:@[] content:nil cancelled:nil];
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
    variant.glyphIDs = glyphIDs;
    variant.markComponents = source.markComponents;
    variant.markLigatures = source.markLigatures;
    variant.ligatureStructures = source.ligatureStructures;
    if (![self positionVariant:variant content:[text substringWithRange:range] cancelled:cancelled]) return nil;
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

#pragma mark - Text queries

static GACharacterGroup *GASourceGroup(NSString *text, NSRange range) {
    GACharacterGroup *group = [[GACharacterGroup alloc] init];
    group.textRange = range;
    group.text = [text substringWithRange:range];
    return group;
}

static NSArray<GACharacterGroup *> *GASourceGroups(NSString *text, NSArray<GASubstitutionMatch *> *matches,
                                                   BOOL (^cancelled)(void)) {
    NSMutableArray<GACharacterGroup *> *groups = [NSMutableArray array];
    for (GASubstitutionMatch *match in matches) {
        if (!match.base) break;
        if (cancelled && cancelled()) return nil;
        [groups addObject:GASourceGroup(text, match.sourceRange)];
    }
    // Base matches form a sorted, disjoint prefix. Add missing composed characters.
    NSUInteger rootCount = groups.count;
    __block NSUInteger root = 0;
    __block BOOL interrupted = NO;
    [text enumerateSubstringsInRange:NSMakeRange(0, text.length)
                             options:NSStringEnumerationByComposedCharacterSequences |
                                     NSStringEnumerationSubstringNotRequired
                          usingBlock:^(NSString *substring, NSRange range, NSRange enclosingRange, BOOL *stop) {
        (void)substring;
        (void)enclosingRange;
        if (cancelled && cancelled()) {
            interrupted = YES;
            *stop = YES;
            return;
        }
        while (root < rootCount && NSMaxRange(groups[root].textRange) <= range.location)
            root++;
        if (root == rootCount || groups[root].textRange.location >= NSMaxRange(range))
            [groups addObject:GASourceGroup(text, range)];
    }];
    if (interrupted) return nil;
    if (groups.count != rootCount) {
        [groups sortUsingComparator:^NSComparisonResult(GACharacterGroup *a, GACharacterGroup *b) {
            return a.textRange.location < b.textRange.location ? NSOrderedAscending
                 : a.textRange.location > b.textRange.location ? NSOrderedDescending : NSOrderedSame;
        }];
    }
    return groups;
}

static NSRange GATargetGroups(NSArray<GACharacterGroup *> *groups, NSRange range) {
    NSUInteger lo = 0, hi = groups.count;
    while (lo < hi) {
        NSUInteger mid = (lo + hi) / 2;
        if (NSMaxRange(groups[mid].textRange) <= range.location)
            lo = mid + 1;
        else
            hi = mid;
    }
    // Nominal ranges are disjoint. If the first covers the end, no second search is needed.
    NSUInteger first = lo;
    if (first == groups.count) return NSMakeRange(first, 0);
    NSRange group = groups[first].textRange;
    if (group.location < NSMaxRange(range) && NSMaxRange(group) >= NSMaxRange(range))
        return NSMakeRange(first, 1);
    hi = groups.count;
    while (lo < hi) {
        NSUInteger mid = (lo + hi) / 2;
        if (groups[mid].textRange.location < NSMaxRange(range))
            lo = mid + 1;
        else
            hi = mid;
    }
    return NSMakeRange(first, lo - first);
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

- (GAGlyphVariant *)variantForMatch:(GASubstitutionMatch *)match content:(NSString *)text
                          ligature:(BOOL)ligature cancelled:(BOOL (^)(void))cancelled {
    GAGlyphVariant *variant = [[GAGlyphVariant alloc] init];
    variant.glyphIDs = match.glyphIDs;
    variant.markComponents = match.markComponents;
    variant.markLigatures = match.markLigatures;
    variant.ligatureStructures = match.ligatureStructures;
    if (![self positionVariant:variant content:text cancelled:cancelled]) return nil;
    [variant addFeatureSources:match.sources];
    variant.ligature = ligature;
    variant.base = match.base && !ligature;
    [self decorateVariant:variant];
    return variant;
}

- (NSArray<GACharacterGroup *> *)scanGroupsForText:(NSString *)text
                                        selections:(NSArray<GAGlyphSelectionRun *> *)selections
                                        incomplete:(BOOL *)incomplete
                                         cancelled:(BOOL (^)(void))cancelled {
    NSArray<GASubstitutionMatch *> *matches = [_substitutionEngine discoverText:text selections:selections
                                                                     incomplete:incomplete cancelled:cancelled];
    if (!matches) return nil;
    NSArray<GACharacterGroup *> *groups = GASourceGroups(text, matches, cancelled);
    if (!groups) return nil;
    NSMutableArray<NSMutableArray<GAGlyphVariant *> *> *lists =
        [NSMutableArray arrayWithCapacity:groups.count];
    for (NSUInteger i = 0; i < groups.count; i++) [lists addObject:[NSMutableArray array]];
    NSMutableDictionary<NSNumber *, NSMutableDictionary *> *indices;
    BOOL seeded = selections.count > 0;
    NSRange previous = {NSNotFound, 0};
    NSString *source;
    NSUInteger target = NSNotFound;
    BOOL ligature = NO;
    for (GASubstitutionMatch *match in matches) {
        if (cancelled && cancelled()) return nil;
        NSRange range = match.sourceRange;
        if (!range.length || NSMaxRange(range) > text.length) continue;
        if (!NSEqualRanges(range, previous)) {
            NSRange targets = GATargetGroups(groups, range);
            if (targets.location >= groups.count || !NSMaxRange(targets)) continue;
            target = NSMaxRange(targets) - 1;
            ligature = targets.length != 1;
            GACharacterGroup *group = groups[target];
            source = NSEqualRanges(range, group.textRange) ? group.text : [text substringWithRange:range];
            previous = range;
        }

        // Only large groups need a hash index. A bucket still uses full identity.
        NSMutableArray<GAGlyphVariant *> *variants = lists[target];
        NSMutableDictionary<NSNumber *, NSMutableArray<GAGlyphVariant *> *> *buckets;
        if (variants.count >= 32) {
            buckets = indices[@(target)];
            if (!buckets) {
                buckets = [NSMutableDictionary dictionary];
                for (GAGlyphVariant *v in variants) {
                    NSNumber *key = GAVariantBucket(v.glyphIDs, v.isLigature, v.sourceTextRange);
                    if (!buckets[key]) buckets[key] = [NSMutableArray array];
                    [buckets[key] addObject:v];
                }
                if (!indices) indices = [NSMutableDictionary dictionary];
                indices[@(target)] = buckets;
            }
        }
        NSNumber *key = buckets ? GAVariantBucket(match.glyphIDs, ligature, range) : nil;
        GAGlyphVariant *existing;
        for (GAGlyphVariant *variant in buckets ? buckets[key] : variants) {
            if (variant.isLigature != ligature || !GAGlyphIdentityFieldsEqual(variant, match)) continue;
            if (ligature && !NSEqualRanges(variant.sourceTextRange, range)) continue;
            existing = variant;
            break;
        }
        if (existing) {
            if (seeded) existing.sourceTextRange = range;
            [existing addFeatureSources:match.sources];
            continue;
        }
        GAGlyphVariant *variant = [self variantForMatch:match content:source ligature:ligature cancelled:cancelled];
        if (!variant) return nil;
        variant.fromGlyphSeed = seeded;
        variant.sourceTextRange = range;
        if (variant.isBase && !variant.unicodeScalars.count)
            variant.unicodeScalars = GAScalarsForString(groups[target].text);
        [variants addObject:variant];
        if (buckets) {
            if (!buckets[key]) buckets[key] = [NSMutableArray array];
            [buckets[key] addObject:variant];
        }
    }
    for (NSUInteger i = 0; i < groups.count; i++) groups[i].variants = lists[i];
    return cancelled && cancelled() ? nil : [groups copy];
}

- (NSArray<NSString *> *)glyphFeatureTags {
    return [_substitutionEngine glyphFeatureTags];
}

- (NSIndexSet *)glyphOutputsForFeatureTag:(NSString *)tag cancelled:(BOOL (^)(void))cancelled {
    return [_substitutionEngine glyphOutputsForFeatureTag:tag cancelled:cancelled];
}

- (NSNumber *)verticalSubstituteForGlyph:(CGGlyph)glyph {
    return [_substitutionEngine verticalGlyph:glyph];
}
- (NSArray<GAGlyphVariant *> *)variantsForSelection:(GAGlyphSelection *)selection
                                          cancelled:(BOOL (^)(void))cancelled {
    if (!selection.glyphIDs.count) return @[];
    NSArray<GASubstitutionMatch *> *matches = [_substitutionEngine discoverGlyphIDs:selection.glyphIDs
        markComponents:selection.markComponents markLigatures:selection.markLigatures
        ligatureStructures:selection.ligatureStructures content:selection.sourceText cancelled:cancelled];
    if (!matches)
        return nil;
    NSMutableArray *variants = [NSMutableArray array];
    for (GASubstitutionMatch *match in matches) {
        if (cancelled && cancelled())
            return nil;
        GAGlyphVariant *variant = [self variantForMatch:match content:selection.sourceText
                                             ligature:NO cancelled:cancelled];
        if (!variant) return nil;
        [variants addObject:variant];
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

+ (CGFloat)advanceWidthForVariant:(GAGlyphVariant *)variant {
    NSArray<NSNumber *> *glyphIDs = variant.glyphIDs;
    NSUInteger count = glyphIDs.count;
    if (!count) return 0;
    if (count > 1 && variant.positions.count == count) return variant.sequenceMetrics.advance;
    CGGlyph singleGlyph;
    CGGlyph *glyphs = GAGlyphsForIDs(glyphIDs, count, &singleGlyph);
    CGFloat width = GAAdvanceWidthInFontUnits(variant.fontBox, glyphs, count);
    if (count != 1) free(glyphs);
    return width;
}

static GAGlyphPage GAPageForGlyphs(GAFontBox *fontBox, const CGGlyph *glyphs, NSUInteger count,
                                   GAGlyphVariant *variant, BOOL usesVerticalMetrics) {
    CTFontRef font = fontBox.font;
    CGFloat unitsPerEm = CTFontGetUnitsPerEm(font);
    CGFloat shapeToUnits = unitsPerEm / GAFontShapingSize;

    // The raw bounds are in shaping points; the page is in font units.
    CGRect ink = GAInkBounds(font, glyphs, count, variant.positions);
    ink = CGRectMake(CGRectGetMinX(ink) * shapeToUnits,
                     CGRectGetMinY(ink) * shapeToUnits,
                     CGRectGetWidth(ink) * shapeToUnits,
                     CGRectGetHeight(ink) * shapeToUnits);
    BOOL hasVertical = usesVerticalMetrics && fontBox.hasVerticalMetrics;
    BOOL positioned = count > 1 && variant.positions.count == count;
    CGGlyph base = glyphs[positioned ? variant.sequenceMetrics.baseIndex : 0];
    CGFloat originUnits = 0;
    if (hasVertical) {
        // CoreText exposes the per-glyph vertical origin (VORG for CFF, a
        // font-wide origin for TrueType). It is stable across variation axes
        // when the font defines no origin variation.
        CGSize translation = CGSizeZero;
        CTFontGetVerticalTranslationsForGlyphs(font, &base, &translation, 1);
        originUnits = -translation.height * shapeToUnits;
    }
    CGFloat width = positioned ? variant.sequenceMetrics.advance : GAAdvanceWidthInFontUnits(fontBox, glyphs, count);
    CGFloat height;
    BOOL hasTypoMetrics = fontBox.hasTypoMetrics;
    CGFloat typoDescender = fabs(fontBox.typoDescender);
    CGFloat baseline;
    if (hasVertical) {
        // A horizontal sequence uses the base glyph's vertical cell only once.
        CGSize advance = CGSizeZero;
        CTFontGetAdvancesForGlyphs(font, kCTFontOrientationVertical, &base, &advance, 1);
        height = MAX(advance.width, advance.height) * shapeToUnits;
        baseline = height - originUnits;
    } else if (hasTypoMetrics) {
        // The horizontal page ignores vmtx and prefers OS/2 typo metrics.
        // Some fonts store the descender as a positive depth.
        height = fontBox.typoAscender + typoDescender;
        baseline = typoDescender;
    } else {
        CGFloat descent = CTFontGetDescent(font);
        height = (CTFontGetAscent(font) + descent) * shapeToUnits;
        baseline = descent * shapeToUnits;
    }
    return (GAGlyphPage){CGSizeMake(width, height), baseline, ink};
}

+ (GAGlyphPage)pageForGlyph:(CGGlyph)glyph fontBox:(GAFontBox *)fontBox {
    return GAPageForGlyphs(fontBox, &glyph, 1, nil, NO);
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
    GAGlyphPage page = GAPageForGlyphs(variant.fontBox, glyphs, count, variant, usesVerticalMetrics);
    if (count != 1) free(glyphs);
    return page;
}

@end
