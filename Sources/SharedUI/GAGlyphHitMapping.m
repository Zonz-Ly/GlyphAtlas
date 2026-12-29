#import "GAGlyphHitMapping.h"
#import "Font/GASourceRanges.h"
#import "Font/GAUnicode.h"

@implementation GAGlyphLayoutRun
- (void)setGlyphIDs:(NSArray<NSNumber *> *)glyphIDs {
    _glyphIDs = [glyphIDs copy];
    _missing = _glyphIDs.count == 1 && !_glyphIDs.firstObject.unsignedShortValue;
}

- (NSArray<NSNumber *> *)leadingGlyphIDs { return _leadingGlyphIDs ?: _glyphIDs; }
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

        // Reordering alone does not change a hit or its leading component.
        if (end == first + 1) {
            [result addObject:atoms[positions[first].index]];
            continue;
        }
        qsort_b(positions + first, end - first, sizeof(*positions), ^int(const void *a, const void *b) {
            const GAHitPosition *x = a, *y = b;
            return GAComparePositions(x->index, y->index);
        });
        GAGlyphLayoutRun *head = atoms[positions[first].index], *leading = head;
        NSMutableArray *glyphs = [head.glyphIDs mutableCopy], *leadingGlyphs;
        for (NSUInteger i = first + 1; i < end; i++) {
            GAGlyphLayoutRun *atom = atoms[positions[i].index];
            [glyphs addObjectsFromArray:atom.glyphIDs];
            if (atom.leadingRange.location < leading.leadingRange.location) {
                leading = atom;
                leadingGlyphs = nil;
            } else if (NSEqualRanges(leading.leadingRange, atom.leadingRange)) {
                if (!leadingGlyphs) leadingGlyphs = [leading.glyphIDs mutableCopy];
                [leadingGlyphs addObjectsFromArray:atom.glyphIDs];
            }
        }
        GAGlyphLayoutRun *hit = [GAGlyphLayoutRun new];
        hit.range = range;
        hit.glyphIDs = glyphs;
        hit.leadingRange = leading.leadingRange;
        hit.leadingGlyphIDs = leadingGlyphs ?: leading.glyphIDs;
        [result addObject:hit];
    }
    return result;
}

NSArray<GAGlyphLayoutRun *> *GAMapDisplayRunsToSource(
    NSArray<GAGlyphLayoutRun *> *hits, NSArray<NSNumber *> *sourceIndices,
    NSArray<NSValue *> *atomicRanges, NSString *sourceText) {
    // Ordered, disjoint selections are already an interval index. Keep the
    // original pass for small lists and for overlapping or unordered sources,
    // whose one-pass expansion depends on their original order.
    BOOL indexed = atomicRanges.count >= 8 && GAHasOrderedDisjointRanges(atomicRanges.count, ^NSRange(NSUInteger i) {
        return atomicRanges[i].rangeValue;
    });
    NSUInteger mappedLength = sourceIndices.count;
    NSUInteger displayLength = mappedLength ?: sourceText.length;
    NSMutableArray<GAGlyphLayoutRun *> *atoms = [NSMutableArray arrayWithCapacity:hits.count];
    NSMutableIndexSet *missingSources;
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
        // A missing glyph owns only its exact component, including atomic choices.
        BOOL missing = display.missing;
        NSRange range = missing ? component : [sourceText rangeOfComposedCharacterSequencesForRange:component];
        NSUInteger start = 0, end = atomicRanges.count;
        if (indexed) {
            start = GAFirstSourceEndingAfter(end, range.location, ^NSRange(NSUInteger i) {
                return atomicRanges[i].rangeValue;
            });
        }
        for (NSUInteger i = start; i < end; i++) {
            NSRange atomic = atomicRanges[i].rangeValue;
            if (indexed && atomic.location >= NSMaxRange(range)) break;
            if (!NSIntersectionRange(range, atomic).length) continue;
            range = NSUnionRange(range, atomic);
            if (NSIntersectionRange(component, atomic).length) component = NSUnionRange(component, atomic);
        }
        // The caller owns these fresh native hit records; no other consumer
        // needs their display-space ranges after this source mapping.
        display.range = range;
        display.leadingRange = component;
        if (missing) {
            if (!missingSources) missingSources = [NSMutableIndexSet indexSet];
            [missingSources addIndexesInRange:range];
        }
        [atoms addObject:display];
    }
    // A visible .notdef owns its exact source. Neighboring native glyphs
    // must not expand across it merely because they share a grapheme.
    if (missingSources) {
        for (GAGlyphLayoutRun *hit in atoms) {
            NSRange component = hit.leadingRange;
            if ([missingSources intersectsIndexesInRange:component]) continue;
            NSRange range = hit.range;
            NSUInteger start = range.location, end = NSMaxRange(range);
            NSUInteger before = [missingSources indexLessThanIndex:component.location];
            NSUInteger after = [missingSources indexGreaterThanOrEqualToIndex:NSMaxRange(component)];
            if (before != NSNotFound) start = MAX(start, before + 1);
            if (after != NSNotFound) end = MIN(end, after);
            hit.range = NSMakeRange(start, end - start);
        }
    }
    BOOL ordered = GAHasOrderedDisjointRanges(atoms.count, ^NSRange(NSUInteger i) {
        return atoms[i].range;
    });
    return ordered ? atoms : GAMergeLayoutHits(atoms);
}

