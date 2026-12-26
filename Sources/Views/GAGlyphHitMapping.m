#import "GAGlyphHitMapping.h"
#import "Font/GASourceRanges.h"
#import "Font/GAUnicode.h"

@implementation GAGlyphLayoutRun
@end

NSRange GAGlyphHitIndexes(NSArray<GAGlyphLayoutRun *> *hits, NSRange source) {
    return GAIntersectingSourceIndexes(hits.count, source, ^NSRange(NSUInteger i) {
        return hits[i].range;
    });
}

GAGlyphLayoutRun *GAUniqueGlyphHit(NSArray<GAGlyphLayoutRun *> *hits, NSRange source) {
    NSRange indexes = GAGlyphHitIndexes(hits, source);
    return indexes.length == 1 ? hits[indexes.location] : nil;
}

typedef struct {
    NSRange range;
    NSUInteger index;
} GAHitPosition;

static int GAComparePositions(NSUInteger a, NSUInteger b) {
    return (a > b) - (a < b);
}

/// Group by overlapping source ranges, then read each group in native glyph order.
static NSArray<GAGlyphLayoutRun *> *GAMergeLayoutHits(NSArray<GAGlyphLayoutRun *> *atoms) {
    NSUInteger count = atoms.count;
    NSMutableData *storage = [NSMutableData dataWithLength:count * sizeof(GAHitPosition)];
    GAHitPosition *positions = storage.mutableBytes;
    for (NSUInteger i = 0; i < count; i++) positions[i] = (GAHitPosition){atoms[i].range, i};
    qsort_b(positions, count, sizeof(*positions), ^int(const void *a, const void *b) {
        const GAHitPosition *x = a, *y = b;
        return GAComparePositions(x->range.location, y->range.location);
    });

    NSMutableArray *result = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger first = 0, end; first < count; first = end) {
        NSRange range = positions[first].range;
        end = first + 1;
        while (end < count && NSIntersectionRange(range, positions[end].range).length) {
            range = NSUnionRange(range, positions[end].range);
            end++;
        }

        GAGlyphLayoutRun *hit = [GAGlyphLayoutRun new];
        hit.range = range;
        [result addObject:hit];
        if (end == first + 1) {
            GAGlyphLayoutRun *atom = atoms[positions[first].index];
            hit.leadingRange = atom.leadingRange;
            hit.glyphIDs = hit.leadingGlyphIDs = atom.glyphIDs;
            continue;
        }

        qsort_b(positions + first, end - first, sizeof(*positions), ^int(const void *a, const void *b) {
            const GAHitPosition *x = a, *y = b;
            return GAComparePositions(x->index, y->index);
        });
        NSMutableArray *glyphs = [NSMutableArray array], *leading = [NSMutableArray array];
        for (NSUInteger i = first; i < end; i++) {
            GAGlyphLayoutRun *atom = atoms[positions[i].index];
            [glyphs addObjectsFromArray:atom.glyphIDs];
            if (i == first || atom.leadingRange.location < hit.leadingRange.location) {
                hit.leadingRange = atom.leadingRange;
                [leading removeAllObjects];
            }
            if (NSEqualRanges(hit.leadingRange, atom.leadingRange))
                [leading addObjectsFromArray:atom.glyphIDs];
        }
        hit.glyphIDs = glyphs;
        hit.leadingGlyphIDs = leading;
    }
    return result;
}

NSArray<GAGlyphLayoutRun *> *GAMapDisplayRunsToSource(
    NSArray<GAGlyphLayoutRun *> *hits, NSArray<NSNumber *> *sourceIndices,
    NSArray<NSValue *> *atomicRanges, NSString *sourceText) {
    // Ordered, disjoint selections are already an interval index. Keep the
    // original pass for small lists and for overlapping or unordered sources,
    // whose one-pass expansion depends on their original order.
    BOOL indexed = atomicRanges.count >= 8;
    NSUInteger previousEnd = 0;
    if (indexed) for (NSValue *value in atomicRanges) {
        NSRange range = value.rangeValue;
        NSUInteger end = NSMaxRange(range);
        if (range.location == NSNotFound || range.location < previousEnd || end < range.location) {
            indexed = NO;
            break;
        }
        previousEnd = end;
    }
    NSUInteger mappedLength = sourceIndices.count;
    NSUInteger displayLength = mappedLength ?: sourceText.length;
    NSMutableArray *atoms = [NSMutableArray arrayWithCapacity:hits.count];
    NSMutableIndexSet *missingSources = nil;
    for (GAGlyphLayoutRun *display in hits) {
        NSRange span = display.range;
        if (!span.length || span.location >= displayLength || span.length > displayLength - span.location) continue;
        NSUInteger first = span.location, last = NSMaxRange(span) - 1;
        if (mappedLength) {
            first = NSUIntegerMax;
            last = 0;
            for (NSUInteger i = span.location; i < NSMaxRange(span); i++) {
                NSUInteger source = sourceIndices[i].unsignedIntegerValue;
                if (source == NSNotFound) continue;
                first = MIN(first, source);
                last = MAX(last, source);
            }
            if (first == NSUIntegerMax || last >= sourceText.length) continue;
        }
        uint32_t scalar;
        NSRange component = GAUnicodeScalarRangeAtIndex(sourceText, first, &scalar);
        if (last >= NSMaxRange(component))
            component = NSUnionRange(component, GAUnicodeScalarRangeAtIndex(sourceText, last, &scalar));
        NSRange range = [sourceText rangeOfComposedCharacterSequencesForRange:component];
        NSUInteger start = 0, end = atomicRanges.count;
        if (indexed) {
            start = GAFirstSourceEndingAfter(end, range.location, ^NSRange(NSUInteger i) {
                return atomicRanges[i].rangeValue;
            });
        }
        for (NSUInteger i = start; i < end; i++) {
            NSRange atomic = atomicRanges[i].rangeValue;
            if (indexed && atomic.location >= NSMaxRange(range)) break;
            if (NSIntersectionRange(range, atomic).length) range = NSUnionRange(range, atomic);
            if (NSIntersectionRange(component, atomic).length) component = NSUnionRange(component, atomic);
        }
        // The caller owns these fresh native hit records; no other consumer
        // needs their display-space ranges after this source mapping.
        display.range = display.missing ? component : range;
        display.leadingRange = component;
        if (display.missing) {
            if (!missingSources) missingSources = [NSMutableIndexSet indexSet];
            [missingSources addIndexesInRange:component];
        }
        [atoms addObject:display];
    }
    BOOL ordered = YES;
    NSUInteger mappedEnd = 0;
    for (GAGlyphLayoutRun *hit in atoms) {
        NSRange range = hit.range, component = hit.leadingRange;
        // A visible .notdef owns its exact source. Neighboring native glyphs
        // must not expand across it merely because they share a grapheme.
        if (missingSources && !hit.missing && ![missingSources intersectsIndexesInRange:component]) {
            NSUInteger start = range.location, end = NSMaxRange(range);
            NSUInteger before = [missingSources indexLessThanIndex:component.location];
            NSUInteger after = [missingSources indexGreaterThanOrEqualToIndex:NSMaxRange(component)];
            if (before != NSNotFound) start = MAX(start, before + 1);
            if (after != NSNotFound) end = MIN(end, after);
            hit.range = range = NSMakeRange(start, end - start);
        }
        NSUInteger end = NSMaxRange(range);
        ordered = ordered && range.length && range.location >= mappedEnd && end >= range.location;
        mappedEnd = end;
    }
    if (!ordered) return GAMergeLayoutHits(atoms);
    // Disjoint hits in source order already form the final ranges.
    for (GAGlyphLayoutRun *hit in atoms)
        hit.leadingGlyphIDs = hit.glyphIDs;
    return atoms;
}

