#import "GATextQueryModel.h"
#import "GAFontEngine.h"
#import "GASourceRanges.h"

static GACharacterGroup *GAQueryGroup(NSString *text, NSRange range, NSArray<GAGlyphVariant *> *variants) {
    GACharacterGroup *group = [GACharacterGroup new];
    group.text = text;
    group.textRange = range;
    group.variants = variants;
    return group;
}

#pragma mark - Query state

@implementation GATextQueryModel {
    GAFontDocument *_document;
    GAGlyphQueryIdentity *_identity;
}
- (instancetype)initWithFontDocument:(GAFontDocument *)document {
    self = [super init];
    if (self) {
        _document = document;
        _groups = @[];
    }
    return self;
}
- (BOOL)analyzeText:(NSString *)text
         selections:(NSArray<GAGlyphSelectionRun *> *)selections
          cancelled:(BOOL (^)(void))cancelled {
    if (cancelled && cancelled())
        return NO;
    GAGlyphQueryIdentity *identity = GAGlyphQueryKey(text, selections);
    if ([_identity isEqual:identity])
        return YES;
    BOOL incomplete = NO;
    NSArray<GACharacterGroup *> *groups = [_document scanGroupsForText:text selections:selections
                                                           incomplete:&incomplete cancelled:cancelled];
    if (!groups)
        return NO;
    _identity = incomplete ? nil : identity;
    _groups = groups;
    return YES;
}
- (BOOL)updateFontDocument:(GAFontDocument *)document cancelled:(BOOL (^)(void))cancelled {
    if (cancelled && cancelled())
        return NO;
    NSMutableArray *groups = [NSMutableArray arrayWithCapacity:_groups.count];
    for (GACharacterGroup *source in _groups) {
        if (cancelled && cancelled()) return NO;
        NSMutableArray *variants = [NSMutableArray arrayWithCapacity:source.variants.count];
        for (GAGlyphVariant *old in source.variants) {
            GAGlyphVariant *variant = [document rebindVariant:old content:old.positioningText cancelled:cancelled];
            if (!variant) return NO;
            [variants addObject:variant];
        }
        [groups addObject:GAQueryGroup(source.text, source.textRange, variants)];
    }
    if (cancelled && cancelled()) return NO;
    // The previous snapshot may still be displayed. Publish only a complete replacement.
    _document = document;
    _groups = [groups copy];
    return YES;
}
@end

#pragma mark - Display groups

static int GACompareSourceEndpoints(const void *a, const void *b) {
    NSUInteger x = *(const NSUInteger *)a, y = *(const NSUInteger *)b;
    return (x > y) - (x < y);
}

static NSUInteger GASourceEndpointCount(const NSUInteger *points, NSUInteger count,
                                         NSUInteger edge, BOOL includeEqual) {
    NSUInteger first = 0;
    while (first < count) {
        NSUInteger mid = (first + count) / 2;
        if (points[mid] < edge || (includeEqual && points[mid] == edge)) first = mid + 1;
        else count = mid;
    }
    return first;
}

typedef NSUInteger (^GAOverlapCount)(NSRange range);

/// Starts before the query end, minus ends through the query start. Count
/// repeated and overlapping sources separately, in any input order.
static GAOverlapCount GAIndexOverlaps(NSUInteger count, NSRange (NS_NOESCAPE ^rangeAt)(NSUInteger)) {
    NSMutableData *startData = [NSMutableData dataWithLength:count * sizeof(NSUInteger)];
    NSMutableData *endData = [NSMutableData dataWithLength:count * sizeof(NSUInteger)];
    NSUInteger *starts = startData.mutableBytes, *ends = endData.mutableBytes;
    NSUInteger used = 0;
    for (NSUInteger i = 0; i < count; i++) {
        NSRange range = rangeAt(i);
        if (!range.length) continue;
        if (range.location == NSNotFound || NSMaxRange(range) < range.location) return nil;
        starts[used] = range.location;
        ends[used++] = NSMaxRange(range);
    }
    if (!used) return nil;
    qsort(starts, used, sizeof(NSUInteger), GACompareSourceEndpoints);
    qsort(ends, used, sizeof(NSUInteger), GACompareSourceEndpoints);
    return ^NSUInteger(NSRange range) {
        return GASourceEndpointCount(startData.bytes, used, NSMaxRange(range), NO) -
               GASourceEndpointCount(endData.bytes, used, range.location, YES);
    };
}

static BOOL GAInputContainsVariant(NSArray<GAGlyphSelectionRun *> *runs, BOOL ordered, GAGlyphVariant *variant) {
    NSRange range = variant.sourceTextRange;
    NSRange indexes = ordered ? GAIntersectingSourceIndexes(runs.count, range, ^NSRange(NSUInteger i) {
        return runs[i].range;
    }) : NSMakeRange(0, runs.count);
    for (NSUInteger i = indexes.location; i < NSMaxRange(indexes); i++) {
        GAGlyphSelectionRun *run = runs[i];
        if (NSEqualRanges(run.range, range) && GAGlyphIdentityFieldsEqual(run.selection, variant)) return YES;
    }
    return NO;
}

static GAGlyphVariant *GAMatchingVariant(NSArray<GAGlyphVariant *> *variants, GAGlyphVariant *candidate) {
    for (GAGlyphVariant *existing in variants)
        if (GAGlyphIdentityFieldsEqual(existing, candidate)) return existing;
    return nil;
}

static BOOL GAAddSelectionCandidates(GACharacterGroup *selection, NSArray<GACharacterGroup *> *groups,
                                     BOOL ordered, GAFontDocument *document, BOOL (^cancelled)(void)) {
    NSRange range = selection.textRange;
    NSRange indexes = ordered ? GAIntersectingSourceIndexes(groups.count, range, ^NSRange(NSUInteger i) {
        return groups[i].textRange;
    }) : NSMakeRange(0, groups.count);
    NSMutableArray *variants = nil;
    for (NSUInteger i = indexes.location; i < NSMaxRange(indexes); i++) {
        if (cancelled && cancelled()) return NO;
        GACharacterGroup *group = groups[i];
        if (!NSIntersectionRange(group.textRange, range).length) continue;
        for (GAGlyphVariant *candidate in group.variants) {
            if (cancelled && cancelled()) return NO;
            if (!candidate.fromGlyphSeed || candidate.isLigature ||
                !NSEqualRanges(candidate.sourceTextRange, range)) continue;
            GAGlyphVariant *existing = GAMatchingVariant(variants ?: selection.variants, candidate);
            if (existing) {
                [existing addFeatureSources:candidate.featureSources];
                continue;
            }
            GAGlyphVariant *copy = [document rebindVariant:candidate content:selection.text cancelled:cancelled];
            if (!copy) return NO;
            copy.base = NO;
            if (!variants) variants = [selection.variants mutableCopy];
            [variants addObject:copy];
        }
    }
    if (variants) selection.variants = variants;
    return YES;
}

static BOOL GASelectionCoversRange(NSRange range, NSArray<GAGlyphSelectionRun *> *runs, GAOverlapCount selected) {
    if (!range.length || range.location == NSNotFound) return NO;
    if (selected) return selected(range) != 0;
    for (GAGlyphSelectionRun *run in runs)
        if (NSIntersectionRange(range, run.range).length) return YES;
    return NO;
}

static NSArray<GAGlyphVariant *> *GAUniqueCombinations(NSArray<GAGlyphVariant *> *variants) {
    if (variants.count < 2) return variants;
    NSMutableArray<GAGlyphVariant *> *unique = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, NSMutableArray<GAGlyphVariant *> *> *glyphBuckets =
        [NSMutableDictionary dictionary];
    for (GAGlyphVariant *variant in variants) {
        NSNumber *key = @(GAGlyphSequenceHash(variant.glyphIDs));
        NSMutableArray<GAGlyphVariant *> *bucket = glyphBuckets[key];
        if (GAMatchingVariant(bucket, variant)) continue;
        if (!bucket) {
            bucket = [NSMutableArray array];
            glyphBuckets[key] = bucket;
        }
        [bucket addObject:variant];
        [unique addObject:variant];
    }
    return unique;
}

/// Inserts browsing-only combinations after the projected source and selection rows.
static NSArray<GACharacterGroup *> *GAInsertCombinationGroups(
    NSArray<GACharacterGroup *> *scanGroups, NSArray<GACharacterGroup *> *sourceGroups,
    NSArray<GAGlyphVariant *> *ligatureVariants, NSString *text, BOOL (^cancelled)(void)) {
    if (!ligatureVariants.count) return sourceGroups;
    NSMutableDictionary<NSValue *, NSMutableArray<GAGlyphVariant *> *> *byRange =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSValue *, NSNumber *> *spanLengths = [NSMutableDictionary dictionary];
    for (GAGlyphVariant *variant in ligatureVariants) {
        if (cancelled && cancelled())
            return nil;
        NSRange range = variant.sourceTextRange;
        NSValue *rangeValue = [NSValue valueWithRange:range];
        NSMutableArray<GAGlyphVariant *> *variants = byRange[rangeValue];
        if (variants == nil) {
            variants = [NSMutableArray array];
            byRange[rangeValue] = variants;
        }
        [variants addObject:variant];
    }
    GAOverlapCount spanCount = nil;
    if (scanGroups.count >= 64 && byRange.count >= 16) {
        spanCount = GAIndexOverlaps(scanGroups.count, ^NSRange(NSUInteger i) {
            NSRange range = scanGroups[i].textRange;
            return range.location == NSNotFound ? NSMakeRange(0, 0) : range;
        });
    }
    for (NSValue *rangeValue in byRange) {
        NSRange range = rangeValue.rangeValue;
        NSUInteger spanLength = 0;
        if (spanCount) {
            spanLength = spanCount(range);
        } else {
            for (GACharacterGroup *group in scanGroups)
                if (group.textRange.location != NSNotFound &&
                    NSIntersectionRange(group.textRange, range).length > 0) spanLength++;
        }
        spanLengths[rangeValue] = @(spanLength);
    }
    // Order combination groups by the number of source character groups,
    // then by source position. Each is inserted after its final source
    // character below.
    NSArray<NSValue *> *rangeOrder =
        [byRange.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSValue *a, NSValue *b) {
          NSUInteger lengthA = spanLengths[a].unsignedIntegerValue;
          NSUInteger lengthB = spanLengths[b].unsignedIntegerValue;
          if (lengthA != lengthB) {
              return lengthA < lengthB ? NSOrderedAscending : NSOrderedDescending;
          }
          NSRange rangeA = a.rangeValue;
          NSRange rangeB = b.rangeValue;
          if (rangeA.location != rangeB.location) {
              return rangeA.location < rangeB.location ? NSOrderedAscending : NSOrderedDescending;
          }
          return NSOrderedSame;
        }];
    NSMutableDictionary<NSNumber *, NSMutableArray<GACharacterGroup *> *> *ligaturesAtEnd =
        [NSMutableDictionary dictionary];
    NSMutableArray<NSNumber *> *endOrder = [NSMutableArray array];
    for (NSValue *rangeValue in rangeOrder) {
        if (cancelled && cancelled())
            return nil;
        NSRange range = rangeValue.rangeValue;
        NSArray<GAGlyphVariant *> *unique = GAUniqueCombinations(byRange[rangeValue]);
        GAGlyphVariant *base = unique.firstObject;
        for (GAGlyphVariant *variant in unique)
            variant.base = (variant == base);

        GACharacterGroup *ligatureGroup = GAQueryGroup([text substringWithRange:range], range, unique);
        ligatureGroup.insertedLigature = YES;

        NSNumber *end = @(NSMaxRange(range));
        NSMutableArray<GACharacterGroup *> *atEnd = ligaturesAtEnd[end];
        if (!atEnd) {
            atEnd = [NSMutableArray array];
            ligaturesAtEnd[end] = atEnd;
            [endOrder addObject:end];
        }
        [atEnd addObject:ligatureGroup];
    }

    // The last source group with a matching end anchors the whole bucket.
    // Unanchored combinations keep their first-appearance order at the end.
    NSMutableDictionary<NSNumber *, NSNumber *> *anchors = [NSMutableDictionary dictionary];
    [sourceGroups enumerateObjectsUsingBlock:^(GACharacterGroup *group, NSUInteger index, BOOL *stop) {
        (void)stop;
        NSNumber *end = @(NSMaxRange(group.textRange));
        if (ligaturesAtEnd[end]) anchors[end] = @(index);
    }];
    NSMutableArray<GACharacterGroup *> *display =
        [NSMutableArray arrayWithCapacity:sourceGroups.count + rangeOrder.count];
    for (NSUInteger index = 0; index < sourceGroups.count; ++index) {
        if (cancelled && cancelled()) return nil;
        GACharacterGroup *group = sourceGroups[index];
        [display addObject:group];
        NSNumber *end = @(NSMaxRange(group.textRange));
        NSNumber *anchor = anchors[end];
        if (anchor && anchor.unsignedIntegerValue == index)
            [display addObjectsFromArray:ligaturesAtEnd[end]];
    }
    for (NSNumber *end in endOrder) {
        if (cancelled && cancelled()) return nil;
        if (!anchors[end]) [display addObjectsFromArray:ligaturesAtEnd[end]];
    }

    return display;
}

NSArray<GACharacterGroup *> *GABuildDisplayGroups(NSArray<GACharacterGroup *> *groups,
                                                  NSString *text,
                                                  NSArray<GAGlyphSelectionRun *> *selections,
                                                  GAFontDocument *document,
                                                  BOOL (^cancelled)(void)) {
    BOOL orderedGroups = selections.count && GAHasOrderedDisjointRanges(groups.count, ^NSRange(NSUInteger i) {
        return groups[i].textRange;
    });
    NSMutableArray<GAGlyphSelectionRun *> *validSelections = [NSMutableArray arrayWithCapacity:selections.count];
    NSMutableArray<GACharacterGroup *> *selectionGroups = [NSMutableArray arrayWithCapacity:selections.count];
    for (GAGlyphSelectionRun *run in selections) {
        if (cancelled && cancelled()) return nil;
        GAGlyphSelection *selection = run.selection;
        NSArray<GAGlyphVariant *> *variants = [document variantsForSelection:selection cancelled:cancelled];
        if (!variants.count) continue;
        if (selection.ligature) {
            variants.firstObject.ligature = YES;
            variants.firstObject.sourceTextRange = run.range;
        }
        GACharacterGroup *group = GAQueryGroup(selection.sourceText, run.range, variants);
        group.seeded = YES;
        if (!GAAddSelectionCandidates(group, groups, orderedGroups, document, cancelled)) return nil;
        [validSelections addObject:run];
        [selectionGroups addObject:group];
    }

    NSRange (^selectionRange)(NSUInteger) = ^NSRange(NSUInteger i) { return validSelections[i].range; };
    BOOL orderedSelections = GAHasOrderedDisjointRanges(validSelections.count, selectionRange);
    GAOverlapCount selected = nil;
    if (groups.count >= 256 && selections.count >= 8) {
        selected = GAIndexOverlaps(validSelections.count, selectionRange);
    }

    NSMutableArray<GACharacterGroup *> *sourceGroups = [NSMutableArray arrayWithCapacity:groups.count];
    NSMutableArray<GAGlyphVariant *> *ligatureVariants = [NSMutableArray array];
    for (GACharacterGroup *group in groups) {
        if (cancelled && cancelled()) return nil;
        BOOL include = ![group.text isEqualToString:@"\n"] &&
            (!validSelections.count || !GASelectionCoversRange(group.textRange, validSelections, selected));
        // Share the scan array until the first browsing-only combination.
        NSArray<GAGlyphVariant *> *variants = group.variants;
        NSMutableArray *filtered = nil;
        for (NSUInteger i = 0; i < variants.count; i++) {
            if (cancelled && cancelled()) return nil;
            GAGlyphVariant *variant = variants[i];
            if (!variant.isLigature) {
                [filtered addObject:variant];
                continue;
            }
            if (include && !filtered) filtered = [[variants subarrayWithRange:NSMakeRange(0, i)] mutableCopy];
            NSRange range = variant.sourceTextRange;
            if (!range.length || range.location >= text.length || range.length > text.length - range.location ||
                GAInputContainsVariant(validSelections, orderedSelections, variant)) continue;
            // The combination needs its own base flag even when its positions can be reused.
            GAGlyphVariant *copy = variant.fontBox == document.fontBox ? [variant copy] :
                [document rebindVariant:variant content:[text substringWithRange:range] cancelled:cancelled];
            if (!copy) return nil;
            [ligatureVariants addObject:copy];
        }
        if (include) [sourceGroups addObject:GAQueryGroup(group.text, group.textRange, filtered ?: variants)];
    }
    // Only inserted selection rows need to be merged back into source order.
    if (selectionGroups.count) {
        [sourceGroups addObjectsFromArray:selectionGroups];
        [sourceGroups sortUsingComparator:^NSComparisonResult(GACharacterGroup *a, GACharacterGroup *b) {
            if (a.textRange.location != b.textRange.location)
                return a.textRange.location < b.textRange.location ? NSOrderedAscending : NSOrderedDescending;
            if (a.textRange.length != b.textRange.length)
                return a.textRange.length < b.textRange.length ? NSOrderedAscending : NSOrderedDescending;
            return NSOrderedSame;
        }];
    }

    if (cancelled && cancelled()) return nil;
    return GAInsertCombinationGroups(groups, sourceGroups, ligatureVariants, text, cancelled);
}

#pragma mark - Preview projection

@implementation GAMultiGlyphSource

- (instancetype)initWithText:(NSString *)text range:(NSRange)range
                    glyphIDs:(NSArray<NSNumber *> *)glyphIDs origin:(GAMultiGlyphOrigin)origin {
    self = [super init];
    if (self) {
        _range = range;
        _text = [text copy];
        _glyphIDs = [glyphIDs copy];
        _origin = origin;
    }
    return self;
}

- (BOOL)isEqual:(id)object {
    if (object == self) return YES;
    if (![object isKindOfClass:GAMultiGlyphSource.class]) return NO;
    GAMultiGlyphSource *source = object;
    return _origin == source.origin && NSEqualRanges(_range, source.range) &&
        [_text isEqualToString:source.text] &&
        [(_glyphIDs ?: @[]) isEqualToArray:(source.glyphIDs ?: @[])];
}

- (NSUInteger)hash {
    return _range.location ^ _range.length ^ _origin ^ _glyphIDs.count;
}

@end

@implementation GAScanDisplaySnapshot

- (instancetype)initWithText:(NSString *)text display:(NSArray<GACharacterGroup *> *)display
                  selections:(NSArray<GAGlyphSelectionRun *> *)selections
           displaySelections:(NSArray<GAGlyphSelectionRun *> *)displaySelections
                   cancelled:(BOOL (^)(void))cancelled {
    self = [super init];
    if (!self) return nil;
    _text = [text copy];
    _display = display;
    _selections = [selections copy];

    // Display-only choices replace whole nominal sources, leaving the sidebar untouched.
    NSMutableIndexSet *covered = displaySelections.count ? [NSMutableIndexSet indexSet] : nil;
    for (GAGlyphSelectionRun *run in displaySelections) {
        if (cancelled && cancelled()) return nil;
        [covered addIndexesInRange:run.range];
    }
    NSMutableArray<GAMultiGlyphSource *> *sources = [NSMutableArray arrayWithCapacity:display.count];
    for (GACharacterGroup *group in display) {
        if (cancelled && cancelled()) return nil;
        if (group.insertedLigature) continue;
        NSRange range = group.textRange;
        if (!range.length || range.location >= text.length || range.length > text.length - range.location ||
            [covered intersectsIndexesInRange:range]) continue;
        // A literal choice can retain the spelling of the original selection.
        NSString *original = group.seeded ? [text substringWithRange:range] : group.text;
        [sources addObject:[[GAMultiGlyphSource alloc] initWithText:original range:range
            glyphIDs:group.variants.firstObject.glyphIDs origin:group.seeded ? GAMultiGlyphLiteral : GAMultiGlyphNative]];
    }
    for (GAGlyphSelectionRun *run in displaySelections) {
        if (cancelled && cancelled()) return nil;
        [sources addObject:[[GAMultiGlyphSource alloc] initWithText:run.selection.sourceText range:run.range
            glyphIDs:run.selection.glyphIDs origin:GAMultiGlyphExplicit]];
    }
    if (displaySelections.count) {
        [sources sortUsingComparator:^NSComparisonResult(GAMultiGlyphSource *a, GAMultiGlyphSource *b) {
            return a.range.location < b.range.location ? NSOrderedAscending :
                a.range.location > b.range.location ? NSOrderedDescending : NSOrderedSame;
        }];
    }
    _multiSources = sources.copy;
    return self;
}

@end
