#import "GATextQueryModel.h"
#import "GAFontEngine.h"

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
        GACharacterGroup *group = [[GACharacterGroup alloc] init];
        group.text = source.text;
        group.textRange = source.textRange;
        group.variants = variants;
        [groups addObject:group];
    }
    if (cancelled && cancelled()) return NO;
    // The previous snapshot may still be displayed. Publish only a complete replacement.
    _document = document;
    _groups = [groups copy];
    return YES;
}
@end

#pragma mark - Display groups

static GACharacterGroup *DisplayCopy(GACharacterGroup *group) {
    GACharacterGroup *copy = [[GACharacterGroup alloc] init];
    copy.text = group.text;
    copy.textRange = group.textRange;
    // Share the original array unless a ligature has to be dropped.
    NSArray<GAGlyphVariant *> *variants = group.variants;
    NSMutableArray<GAGlyphVariant *> *filtered = nil;
    for (NSUInteger index = 0; index < variants.count; index++) {
        GAGlyphVariant *variant = variants[index];
        if (variant.isLigature) {
            if (!filtered) filtered = [[variants subarrayWithRange:NSMakeRange(0, index)] mutableCopy];
        } else {
            [filtered addObject:variant];
        }
    }
    copy.variants = filtered ?: variants;
    return copy;
}

static GACharacterGroup *SelectionGroup(GAGlyphSelectionRun *run, GAFontDocument *document,
                                        BOOL (^cancelled)(void)) {
    GAGlyphSelection *selection = run.selection;
    NSArray<GAGlyphVariant *> *variants = [document variantsForSelection:selection cancelled:cancelled];
    GAGlyphVariant *base = variants.firstObject;
    if (base == nil) {
        return nil;
    }

    if (selection.ligature) {
        base.ligature = YES;
        base.sourceTextRange = run.range;
    }

    GACharacterGroup *group = [[GACharacterGroup alloc] init];
    group.text = selection.sourceText;
    group.textRange = run.range;
    group.variants = variants;
    group.seeded = YES;
    return group;
}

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

static NSUInteger GACountOverlappingSources(NSRange range, const NSUInteger *starts,
                                           const NSUInteger *ends, NSUInteger count) {
    NSUInteger beforeEnd = GASourceEndpointCount(starts, count, NSMaxRange(range), NO);
    NSUInteger throughStart = GASourceEndpointCount(ends, count, range.location, YES);
    return beforeEnd - throughStart;
}

static BOOL IntersectsSelection(NSRange range, NSArray<GAGlyphSelectionRun *> *runs,
                                  const NSUInteger *starts, const NSUInteger *ends,
                                  NSUInteger count) {
    if (range.location == NSNotFound || range.length == 0) return NO;
    if (starts)
        return GACountOverlappingSources(range, starts, ends, count) != 0;
    for (GAGlyphSelectionRun *run in runs)
        if (NSIntersectionRange(range, run.range).length > 0) return YES;
    return NO;
}

static GAGlyphVariant *GAMatchingVariant(NSArray<GAGlyphVariant *> *variants, GAGlyphVariant *candidate) {
    for (GAGlyphVariant *existing in variants)
        if (GAGlyphIdentityFieldsEqual(existing, candidate)) return existing;
    return nil;
}

static BOOL GAMergeSelectionCandidate(GAGlyphVariant *candidate, NSMutableArray *variants,
                                       GAFontDocument *document, NSString *text, BOOL (^cancelled)(void)) {
    GAGlyphVariant *existing = GAMatchingVariant(variants, candidate);
    if (existing) {
        [existing addFeatureSources:candidate.featureSources];
        return YES;
    }
    GAGlyphVariant *copy = [document rebindVariant:candidate content:text cancelled:cancelled];
    if (!copy) return NO;
    copy.base = NO;
    [variants addObject:copy];
    return YES;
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
    // Counting starts before the range end minus ends at/before its start
    // handles overlapping, unordered and duplicate source groups alike.
    // Small projections retain the cheaper direct scan.
    BOOL indexed = scanGroups.count >= 64 && byRange.count >= 16;
    NSMutableData *startData = indexed
        ? [NSMutableData dataWithLength:scanGroups.count * sizeof(NSUInteger)] : nil;
    NSMutableData *endData = indexed
        ? [NSMutableData dataWithLength:scanGroups.count * sizeof(NSUInteger)] : nil;
    NSUInteger *starts = startData.mutableBytes, *ends = endData.mutableBytes;
    NSUInteger count = 0;
    if (indexed) {
        for (GACharacterGroup *group in scanGroups) {
            NSRange source = group.textRange;
            if (source.location == NSNotFound || !source.length) continue;
            if (NSMaxRange(source) < source.location) { indexed = NO; break; }
            starts[count] = source.location;
            ends[count++] = NSMaxRange(source);
        }
        if (indexed) {
            qsort(starts, count, sizeof(NSUInteger), GACompareSourceEndpoints);
            qsort(ends, count, sizeof(NSUInteger), GACompareSourceEndpoints);
        }
    }
    for (NSValue *rangeValue in byRange) {
        NSRange range = rangeValue.rangeValue;
        NSUInteger spanLength = 0;
        if (indexed) {
            spanLength = GACountOverlappingSources(range, starts, ends, count);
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

        GACharacterGroup *ligatureGroup = [[GACharacterGroup alloc] init];
        ligatureGroup.text = [text substringWithRange:range];
        ligatureGroup.textRange = range;
        ligatureGroup.variants = unique;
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
    BOOL indexSelections = groups.count >= 256 && selections.count >= 8;
    NSMutableDictionary<NSValue *, NSMutableArray<GAGlyphVariant *> *> *seedCandidates =
        indexSelections ? [NSMutableDictionary dictionary] : nil;
    if (indexSelections) {
        for (GACharacterGroup *source in groups) {
            if (cancelled && cancelled()) return nil;
            for (GAGlyphVariant *candidate in source.variants) {
                if (cancelled && cancelled()) return nil;
                if (!candidate.fromGlyphSeed || candidate.isLigature ||
                    !NSIntersectionRange(source.textRange, candidate.sourceTextRange).length) continue;
                NSValue *key = [NSValue valueWithRange:candidate.sourceTextRange];
                if (!seedCandidates[key]) seedCandidates[key] = [NSMutableArray array];
                [seedCandidates[key] addObject:candidate];
            }
        }
    }
    NSMutableArray<GAGlyphSelectionRun *> *validSelections = [NSMutableArray array];
    NSMutableArray<GACharacterGroup *> *selectionGroups = [NSMutableArray array];
    for (GAGlyphSelectionRun *run in selections) {
        if (cancelled && cancelled())
            return nil;
        GACharacterGroup *selectionGroup = SelectionGroup(run, document, cancelled);
        if (selectionGroup != nil) {
            NSMutableArray *variants = [selectionGroup.variants mutableCopy];
            if (indexSelections) {
                for (GAGlyphVariant *candidate in seedCandidates[[NSValue valueWithRange:run.range]]) {
                    if (cancelled && cancelled()) return nil;
                    if (!GAMergeSelectionCandidate(candidate, variants, document, selectionGroup.text, cancelled))
                        return nil;
                }
            } else for (GACharacterGroup *source in groups) {
                if (cancelled && cancelled()) return nil;
                if (!NSIntersectionRange(source.textRange, run.range).length) continue;
                for (GAGlyphVariant *candidate in source.variants) {
                    if (cancelled && cancelled()) return nil;
                    if (candidate.fromGlyphSeed && !candidate.isLigature &&
                        NSEqualRanges(candidate.sourceTextRange, run.range) &&
                        !GAMergeSelectionCandidate(candidate, variants, document, selectionGroup.text, cancelled))
                        return nil;
                }
            }
            selectionGroup.variants = variants;
            [validSelections addObject:run];
            [selectionGroups addObject:selectionGroup];
        }
    }

    NSMutableDictionary<NSValue *, NSMutableArray<GAGlyphSelectionRun *> *> *selectedRanges =
        indexSelections ? [NSMutableDictionary dictionary] : nil;
    NSMutableData *selectionStarts = indexSelections
        ? [NSMutableData dataWithLength:validSelections.count * sizeof(NSUInteger)] : nil;
    NSMutableData *selectionEnds = indexSelections
        ? [NSMutableData dataWithLength:validSelections.count * sizeof(NSUInteger)] : nil;
    NSUInteger *selectedStarts = selectionStarts.mutableBytes, *selectedEnds = selectionEnds.mutableBytes;
    NSUInteger selectedCount = 0;
    BOOL validEndpoints = indexSelections;
    if (indexSelections) for (GAGlyphSelectionRun *run in validSelections) {
        NSValue *key = [NSValue valueWithRange:run.range];
        if (!selectedRanges[key]) selectedRanges[key] = [NSMutableArray array];
        [selectedRanges[key] addObject:run];
        NSRange range = run.range;
        if (!range.length) continue;
        if (range.location == NSNotFound || NSMaxRange(range) < range.location) {
            validEndpoints = NO;
            continue;
        }
        selectedStarts[selectedCount] = range.location;
        selectedEnds[selectedCount++] = NSMaxRange(range);
    }
    if (validEndpoints) {
        qsort(selectedStarts, selectedCount, sizeof(NSUInteger), GACompareSourceEndpoints);
        qsort(selectedEnds, selectedCount, sizeof(NSUInteger), GACompareSourceEndpoints);
    } else {
        selectedStarts = selectedEnds = NULL;
    }

    NSMutableArray<GAGlyphVariant *> *ligatureVariants = [NSMutableArray array];
    for (GACharacterGroup *group in groups) {
        if (cancelled && cancelled())
            return nil;
        for (GAGlyphVariant *variant in group.variants) {
            if (cancelled && cancelled())
                return nil;
            if (variant.isLigature && variant.sourceTextRange.length > 0 &&
                variant.sourceTextRange.location <= text.length &&
                variant.sourceTextRange.length <= text.length - variant.sourceTextRange.location) {
                BOOL sameAsInput = NO;
                NSArray *matchingSelections = indexSelections
                    ? selectedRanges[[NSValue valueWithRange:variant.sourceTextRange]] : validSelections;
                for (GAGlyphSelectionRun *run in matchingSelections)
                    if (NSEqualRanges(run.range, variant.sourceTextRange) &&
                        GAGlyphIdentityFieldsEqual(run.selection, variant)) {
                        sameAsInput = YES;
                        break;
                    }
                if (sameAsInput)
                    continue;
                // The current scan already positioned this combination for its source text.
                // A separate record lets the sidebar assign its own base variant.
                GAGlyphVariant *copy = variant.fontBox == document.fontBox
                    ? [variant copy]
                    : [document rebindVariant:variant
                                     content:[text substringWithRange:variant.sourceTextRange] cancelled:cancelled];
                if (!copy) return nil;
                [ligatureVariants addObject:copy];
            }
        }
    }

    NSMutableArray<GACharacterGroup *> *sourceGroups = [NSMutableArray array];
    for (GACharacterGroup *group in groups) {
        if (cancelled && cancelled())
            return nil;
        if (([group.text isEqualToString:@"\n"]) ||
            IntersectsSelection(group.textRange, validSelections,
                                selectedStarts, selectedEnds, selectedCount)) {
            continue;
        }
        [sourceGroups addObject:DisplayCopy(group)];
    }
    // Filtering the disjoint source ranges preserves their order.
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
