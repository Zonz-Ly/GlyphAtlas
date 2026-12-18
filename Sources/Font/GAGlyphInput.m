#import "GAGlyphInput.h"
#import "GAUnicode.h"

/// Prefer a non-C0/DEL mapping for input, keeping the first if none qualifies.
NSNumber *GAInputScalarForGlyph(NSArray<NSNumber *> *scalars) {
    for (NSNumber *scalar in scalars) {
        uint32_t value = scalar.unsignedIntValue;
        if (value > 0x1F && value != 0x7F) {
            return scalar;
        }
    }
    return scalars.firstObject;
}

/// AppKit can extend a selection's attributes when inserting at either boundary.
static NSRange GATrimmedSelectionRange(NSString *current, NSString *source, NSRange range, NSRange inputSelection) {
    NSRange missing = NSMakeRange(NSNotFound, 0);
    if (current.length <= source.length) return missing;

    // The caret disambiguates repeated text such as "11".
    if (!inputSelection.length && inputSelection.location != NSNotFound) {
        if (inputSelection.location == NSMaxRange(range) && [current hasPrefix:source])
            return NSMakeRange(range.location, source.length);
        NSUInteger start = NSMaxRange(range) - source.length;
        if (inputSelection.location == start && [current hasSuffix:source])
            return NSMakeRange(start, source.length);
    }

    NSRange match = [current rangeOfString:source];
    if (match.location == NSNotFound) return missing;
    // Restart one UTF-16 unit after the first start to include overlapping matches.
    NSUInteger next = match.location + 1;
    if (next < current.length &&
        [current rangeOfString:source options:0 range:NSMakeRange(next, current.length - next)].location != NSNotFound)
        return missing;
    return NSMakeRange(range.location + match.location, match.length);
}

NSArray<GAGlyphSelectionRun *> *GAValidatedSelectionRuns(NSMutableAttributedString *text,
    NSRange inputSelection, NSAttributedStringKey key, NSArray<NSValue *> **changedRanges) {
    NSMutableArray<GAGlyphSelectionRun *> *runs = [NSMutableArray array];
    NSMutableArray<NSValue *> *rangesToClear = [NSMutableArray array];
    NSMutableArray<GAGlyphSelectionRun *> *trimmedRuns = [NSMutableArray array];
    [text enumerateAttribute:key
                     inRange:NSMakeRange(0, text.length)
                     options:0
                  usingBlock:^(id value, NSRange range, BOOL *stop) {
        (void)stop;
        if (!value) return;
        GAGlyphSelection *selection = [value isKindOfClass:GAGlyphSelection.class] ? value : nil;
        NSString *source = selection.sourceText;
        if (!range.length || !source.length || !selection.glyphIDs.count) {
            [rangesToClear addObject:[NSValue valueWithRange:range]];
            return;
        }

        NSString *current = [text.string substringWithRange:range];
        BOOL changed = ![current isEqualToString:source];
        if (changed) {
            [rangesToClear addObject:[NSValue valueWithRange:range]];
            range = GATrimmedSelectionRange(current, source, range, inputSelection);
            if (range.location == NSNotFound) return;
        }
        GAGlyphSelectionRun *run = [GAGlyphSelectionRun new];
        run.selection = selection;
        run.range = range;
        [runs addObject:run];
        if (changed) [trimmedRuns addObject:run];
    }];

    for (NSValue *value in rangesToClear)
        [text removeAttribute:key range:value.rangeValue];
    for (GAGlyphSelectionRun *run in trimmedRuns)
        [text addAttribute:key value:run.selection range:run.range];
    *changedRanges = rangesToClear;
    return runs;
}

NSRange GAFullSelectionRange(NSRange range, NSAttributedString *text, NSAttributedStringKey key) {
    if (range.location == NSNotFound || range.length == 0 || text.length == 0) {
        return range;
    }
    NSRange all = NSMakeRange(0, text.length);
    NSRange overlap = NSIntersectionRange(range, all);
    if (!overlap.length) return range;
    NSRange expanded = range, boundary;
    // Attribute runs are disjoint. Only runs touching the two endpoints can
    // extend the replacement; interior runs already lie inside its range.
    if ([text attribute:key atIndex:overlap.location longestEffectiveRange:&boundary inRange:all])
        expanded = NSUnionRange(expanded, boundary);
    if (overlap.length > 1 &&
        [text attribute:key atIndex:NSMaxRange(overlap) - 1 longestEffectiveRange:&boundary inRange:all])
        expanded = NSUnionRange(expanded, boundary);
    return expanded;
}

GAGlyphSelection *GAGlyphSelectionForVariant(GAGlyphVariant *variant, NSString *sourceText) {
    return [[GAGlyphSelection alloc]
        initWithSourceText:sourceText
                  glyphIDs:variant.glyphIDs
            markComponents:variant.markComponents markLigatures:variant.markLigatures
            ligatureStructures:variant.ligatureStructures
                  ligature:variant.isLigature || sourceText.length > 1];
}

GAGlyphSelection *GAReuseUnchangedGlyphSelection(GAGlyphSelection *selection,
    NSAttributedString *text, NSAttributedStringKey key, NSRange range) {
    NSRange existingRange;
    GAGlyphSelection *existing = [text attribute:key atIndex:range.location
        longestEffectiveRange:&existingRange inRange:NSMakeRange(0, text.length)];
    if (NSEqualRanges(existingRange, range) &&
        [existing isKindOfClass:GAGlyphSelection.class] &&
        [existing.sourceText isEqualToString:selection.sourceText] &&
        GAGlyphIdentityFieldsEqual(existing, selection) &&
        existing.isLigature == selection.isLigature) {
        return existing;
    }
    return selection;
}

/// Returns the text that activation puts at the source range. An encoded glyph
/// contributes its preferred input scalar; an unencoded glyph contributes the
/// existing source text and a run through `outSelection`.
/// The caller must provide a variable to receive the optional selection.
NSString *GAActivationPayloadForVariant(GAGlyphVariant *variant, NSString *sourceText,
    GAGlyphSelection **outSelection) {
    NSArray<NSNumber *> *scalars = variant.unicodeScalars;
    // A combining mark can share its GID with a spacing accent.
    uint32_t scalar;
    if (variant.isBase && !variant.isLigature && variant.glyphIDs.count == 1 && sourceText.length &&
        GAUnicodeScalarRangeAtIndex(sourceText, 0, &scalar).length == sourceText.length &&
        [NSCharacterSet.nonBaseCharacterSet longCharacterIsMember:scalar] && [scalars containsObject:@(scalar)]) {
        *outSelection = nil;
        return sourceText;
    }
    if (variant.glyphIDs.count == 1 && scalars.count > 0) {
        NSString *replacement =
            GAStringFromUnicodeScalars(@[GAInputScalarForGlyph(scalars)]);
        if (replacement.length == 0) {
            return nil;
        }
        *outSelection = nil;
        return replacement;
    }
    if (variant.glyphIDs.count == 0) {
        *outSelection = nil;
        return @""; // A multiple-substitution deletion removes its source.
    }
    *outSelection = GAGlyphSelectionForVariant(variant, sourceText);
    return sourceText;
}

GASourceEdit GASourceEditBetween(NSString *before, NSString *after) {
    if (before == nil || after == nil || [before isEqualToString:after])
        return (GASourceEdit){ NSMakeRange(NSNotFound, 0), 0 };
    NSUInteger prefix = 0, suffix = 0;
    NSUInteger common = MIN(before.length, after.length);
    while (prefix < common && [before characterAtIndex:prefix] == [after characterAtIndex:prefix])
        prefix++;
    while (suffix < common - prefix &&
           [before characterAtIndex:before.length - suffix - 1] ==
               [after characterAtIndex:after.length - suffix - 1])
        suffix++;
    return (GASourceEdit){ NSMakeRange(prefix, before.length - prefix - suffix),
                          (NSInteger)after.length - (NSInteger)before.length };
}

NSRange GARemapSourceRange(NSRange range, GASourceEdit edit) {
    if (range.location == NSNotFound || edit.changed.location == NSNotFound ||
        NSMaxRange(range) <= edit.changed.location)
        return range;
    if (range.location >= NSMaxRange(edit.changed))
        return NSMakeRange((NSUInteger)((NSInteger)range.location + edit.shift), range.length);
    return NSMakeRange(NSNotFound, 0);
}

NSRange GARemapSourceRangeThroughEdits(NSRange range, NSData *recordedEdits) {
    const GASourceEdit *edits = recordedEdits.bytes;
    NSUInteger count = recordedEdits.length / sizeof(*edits);
    for (NSUInteger index = 0; index < count && range.location != NSNotFound; index++) {
        range = GARemapSourceRange(range, edits[index]);
    }
    return range;
}

@implementation GAInputSourceAnchor
- (instancetype)initWithRange:(NSRange)range {
    self = [super init];
    if (self) _range = range;
    return self;
}
- (void)applyEdit:(GASourceEdit)edit exact:(BOOL)exact {
    _range = exact ? GARemapSourceRange(_range, edit) : NSMakeRange(NSNotFound, 0);
}
- (void)restoreRangeAfterCancelledComposition:(NSRange)range {
    _range = range;
}
@end
