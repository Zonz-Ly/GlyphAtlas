#import "GAGlyphInput.h"
#import "GAGlyphModels.h"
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

static NSRange GAFindUniqueSubstring(NSString *haystack, NSString *needle) {
    if (needle.length == 0 || haystack.length < needle.length) {
        return NSMakeRange(NSNotFound, 0);
    }
    NSRange search = NSMakeRange(0, haystack.length);
    NSRange found = NSMakeRange(NSNotFound, 0);
    while (search.length > 0) {
        NSRange candidate = [haystack rangeOfString:needle options:0 range:search];
        if (candidate.location == NSNotFound) {
            break;
        }
        if (found.location != NSNotFound) {
            return NSMakeRange(NSNotFound, 0);
        }
        found = candidate;
        // Advance one UTF-16 unit so overlapping occurrences are also
        // detected and treated as ambiguous.
        NSUInteger next = candidate.location + 1;
        if (next >= haystack.length) {
            break;
        }
        search = NSMakeRange(next, haystack.length - next);
    }
    return found;
}

static NSArray<GAGlyphSelectionRun *> *GAValidatedSelectionRuns(NSMutableAttributedString *text,
    NSRange inputSelection, NSAttributedStringKey key, NSArray<NSValue *> **changedRanges) {
    NSMutableArray<GAGlyphSelectionRun *> *runs = [NSMutableArray array];
    NSMutableArray<NSValue *> *rangesToClear = [NSMutableArray array];
    NSMutableArray<GAGlyphSelectionRun *> *trimmedRuns = [NSMutableArray array];
    [text enumerateAttribute:key
                     inRange:NSMakeRange(0, text.length)
                     options:0
                  usingBlock:^(id value, NSRange range, BOOL *stop) {
        (void)stop;
        if (value == nil) {
            return;
        }
        if (![value isKindOfClass:[GAGlyphSelection class]] ||
            range.length == 0) {
            [rangesToClear addObject:[NSValue valueWithRange:range]];
            return;
        }
        GAGlyphSelection *selection = value;
        if (selection.sourceText.length == 0 || selection.glyphIDs.count == 0) {
            [rangesToClear addObject:[NSValue valueWithRange:range]];
            return;
        }

        NSString *current = [text.string substringWithRange:range];
        GAGlyphSelectionRun *run = [[GAGlyphSelectionRun alloc] init];
        run.selection = selection;
        if ([current isEqualToString:selection.sourceText]) {
            run.range = range;
            [runs addObject:run];
            return;
        }

        if (current.length > selection.sourceText.length) {
            // The field editor extends the run's attributes when text is
            // inserted at a run boundary. Use the caret to tell which side
            // grew; this disambiguates duplicate source strings such as "11".
            NSString *source = selection.sourceText;
            NSUInteger insertedLength = current.length - source.length;
            BOOL caretAtStart = inputSelection.location != NSNotFound &&
                inputSelection.length == 0 &&
                inputSelection.location == range.location + insertedLength;
            BOOL caretAtEnd = inputSelection.location != NSNotFound &&
                inputSelection.length == 0 &&
                inputSelection.location == NSMaxRange(range);

            NSRange match;
            if (caretAtEnd && [current hasPrefix:source]) {
                match = NSMakeRange(range.location, source.length);
            } else if (caretAtStart && [current hasSuffix:source]) {
                match = NSMakeRange(NSMaxRange(range) - source.length,
                                    source.length);
            } else {
                match = GAFindUniqueSubstring(current, source);
                if (match.location != NSNotFound) {
                    match.location += range.location;
                }
            }
            if (match.location != NSNotFound) {
                run.range = match;
                [runs addObject:run];
                [trimmedRuns addObject:run];
                [rangesToClear addObject:[NSValue valueWithRange:range]];
                return;
            }
        }

        // The user edited inside the run. The stored source text no longer
        // matches this range, so dissolve the run instead of guessing.
        [rangesToClear addObject:[NSValue valueWithRange:range]];
    }];

    for (NSValue *value in rangesToClear) {
        [text removeAttribute:key
                        range:value.rangeValue];
    }
    for (GAGlyphSelectionRun *run in trimmedRuns) {
        [text addAttribute:key
                     value:run.selection
                     range:run.range];
    }
    *changedRanges = rangesToClear;
    return runs;
}

static NSRange GAFullSelectionRange(NSRange range, NSAttributedString *text, NSAttributedStringKey key) {
    if (range.location == NSNotFound || range.length == 0 || text.length == 0) {
        return range;
    }
    __block NSRange expanded = range;
    [text enumerateAttribute:key
                     inRange:NSMakeRange(0, text.length)
                     options:0
                  usingBlock:^(id value, NSRange candidate, BOOL *stop) {
        (void)stop;
        if (value != nil && NSIntersectionRange(candidate, expanded).length > 0) {
            expanded = NSUnionRange(expanded, candidate);
        }
    }];
    return expanded;
}

NSArray<GAGlyphSelectionRun *> *GASelectionRunsInAttributedText(NSMutableAttributedString *text,
    NSRange inputSelection, NSArray<NSValue *> **changedRanges) {
    return GAValidatedSelectionRuns(text, inputSelection, GAGlyphSelectionAttributeName, changedRanges);
}

NSArray<GAGlyphSelectionRun *> *GADisplaySelectionRunsInAttributedText(NSMutableAttributedString *text,
    NSRange inputSelection, NSArray<NSValue *> **changedRanges) {
    return GAValidatedSelectionRuns(text, inputSelection, GAGlyphDisplaySelectionAttributeName, changedRanges);
}

NSRange GAFullSelectionRangeCoveringRange(NSRange range, NSAttributedString *text) {
    return GAFullSelectionRange(range, text, GAGlyphSelectionAttributeName);
}

NSRange GAFullDisplaySelectionRangeCoveringRange(NSRange range, NSAttributedString *text) {
    return GAFullSelectionRange(range, text, GAGlyphDisplaySelectionAttributeName);
}

GAGlyphSelection *GAGlyphSelectionForVariant(GAGlyphVariant *variant, NSString *sourceText) {
    return [[GAGlyphSelection alloc]
        initWithSourceText:sourceText
                  glyphIDs:variant.glyphIDs
            markComponents:variant.markComponents markLigatures:variant.markLigatures
            ligatureStructures:variant.ligatureStructures
            featureSources:variant.featureSources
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
        [existing.glyphIDs isEqualToArray:selection.glyphIDs] &&
        [existing.markComponents isEqualToArray:selection.markComponents] &&
        [existing.markLigatures isEqualToArray:selection.markLigatures] &&
        [existing.ligatureStructures isEqualToArray:selection.ligatureStructures] &&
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
    // Known removals must not turn into recoverable mapping loss later.
    _needsRecovery = !exact && (_needsRecovery || _range.location != NSNotFound);
    _range = exact ? GARemapSourceRange(_range, edit) : NSMakeRange(NSNotFound, 0);
}
@end
