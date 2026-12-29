#import "GAGlyphTextLayout.h"
#import "Font/GAGlyphModels.h"
#import "Font/GAUnicode.h"
#import "Font/GASourceRanges.h"
#import <CoreText/CoreText.h>

@interface NSTextLayoutManager (GAGlyphReadback)
@property(nonatomic) BOOL requiresCTLineRef;
@end

@interface NSTextLineFragment (GAGlyphReadback)
@property(nonatomic, readonly, nullable) CTLineRef lineRef;
@end

// On macOS 12–13, a uniform display-only attribute keeps simple lines
// backed by CTLine so hit testing can read the actual glyphs.
static BOOL GAUsesLegacyLineMarker(void) {
    if (@available(macOS 14.0, *)) return NO;
    return YES;
}

void GAConfigureGlyphTextView(NSTextView *textView) {
    textView.selectable = NO;
    textView.drawsBackground = NO;
    textView.textContainer.lineFragmentPadding = 0;
    textView.textContainer.widthTracksTextView = NO;
    textView.verticallyResizable = NO;
    textView.menu = nil;
    NSTextLayoutManager *layout = textView.textLayoutManager;
    if (!GAUsesLegacyLineMarker() && [layout respondsToSelector:@selector(setRequiresCTLineRef:)])
        layout.requiresCTLineRef = YES;
}

void GAReadVerticalMetrics(CTFontRef font, CGFloat *ascent, CGFloat *descent) {
    NSDictionary *attributes = @{(__bridge NSString *)kCTFontOrientationAttribute: @(kCTFontOrientationVertical)};
    CTFontDescriptorRef descriptor = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)attributes);
    CTFontRef column = CTFontCreateCopyWithAttributes(font, 0, NULL, descriptor);
    *ascent = CTFontGetAscent(column);
    if (descent) *descent = CTFontGetDescent(column);
    CFRelease(column);
    CFRelease(descriptor);
}

void GASetGlyphTextColor(NSTextView *view, NSColor *color) {
    // Leave fixed glyphs, attachments and their source indices in place.
    NSTextStorage *storage = view.textStorage;
    [storage addAttribute:NSForegroundColorAttributeName value:color range:NSMakeRange(0, storage.length)];
}

NSPoint GALineBaselineOrigin(NSTextLayoutFragment *fragment, NSTextLineFragment *line) {
    NSRect frame = fragment.layoutFragmentFrame, box = line.typographicBounds;
    return NSMakePoint(NSMinX(frame) + NSMinX(box), NSMinY(frame) + NSMinY(box) + line.glyphOrigin.y);
}

#pragma mark - Missing glyph attachments

// Native attachment metrics normally settle on the next layout. Stop applying
// corrections if TextKit keeps changing its answer for the same display text.
static const NSUInteger GAMaxAttachmentBaselinePasses = 8;

static CGFloat GADisplayGlyphAdvance(NSFont *font, CGGlyph glyph, CTFontOrientation orientation) {
    CGSize advance = CGSizeZero;
    CTFontGetAdvancesForGlyphs((__bridge CTFontRef)font, orientation, &glyph, &advance, 1);
    return orientation == kCTFontOrientationVertical ? MAX(advance.width, advance.height) : advance.width;
}

/// Older TextKit versions reject GID 0. Keep native attachment layout, while
/// Core Text draws that GID from the current font instance.
@interface GAMissingGlyphAttachment : NSTextAttachment
- (instancetype)initWithFont:(NSFont *)font fontBox:(GAFontBox *)fontBox
                     upright:(BOOL)upright strokeWidth:(CGFloat)stroke;
- (BOOL)updateNativeBaselineOffset:(CGFloat)offset;
@end

@implementation GAMissingGlyphAttachment {
    NSFont *_drawingFont;
    CGFloat _scale;
    CGFloat _advance;
    CGSize _translation;
    CGRect _ink;
    CGFloat _nativeBaselineOffset;
    BOOL _upright;
}

- (instancetype)initWithFont:(NSFont *)font fontBox:(GAFontBox *)fontBox
                     upright:(BOOL)upright strokeWidth:(CGFloat)stroke {
    self = [super initWithData:nil ofType:nil];
    if (!self) return nil;
    // Multi uses its original shaping size. Collection previews only retain the display font.
    _drawingFont = fontBox ? (__bridge NSFont *)fontBox.font : font;
    _scale = font.pointSize / _drawingFont.pointSize;
    _upright = upright;
    CTFontRef native = (__bridge CTFontRef)font;
    CGGlyph glyph = 0;
    _advance = GADisplayGlyphAdvance(font, glyph,
        upright ? kCTFontOrientationVertical : kCTFontOrientationHorizontal);
    _ink = CTFontGetBoundingRectsForGlyphs(native, kCTFontOrientationHorizontal, &glyph, NULL, 1);
    if (!CGRectIsEmpty(_ink) && stroke) {
        CGFloat outset = font.pointSize * fabs(stroke) / 200;
        _ink = CGRectInset(_ink, -outset, -outset);
    }
    if (upright) {
        CTFontGetVerticalTranslationsForGlyphs(native, &glyph, &_translation, 1);
        // The vertical origin, not the horizontal baseline, places upright ink.
        _ink = CGRectMake(-_translation.height - CGRectGetMaxY(_ink),
                          _translation.width + CGRectGetMinX(_ink),
                          _ink.size.height, _ink.size.width);
    }
    [self updateBounds];
    // AppKit's attachment cell also requires an image object to reserve space;
    // imageForBounds: supplies the actual scalable glyph image when drawing.
    self.image = [[NSImage alloc] initWithSize:self.bounds.size];
    return self;
}

- (void)updateBounds {
    // Font attributes retain native line metrics. The attachment contributes
    // only its actual ink height, without adding a second ascent/descent box.
    CGFloat bottom = CGRectGetMinY(_ink) - (_upright ? _nativeBaselineOffset : 0);
    self.bounds = CGRectMake(0, bottom, _advance, _ink.size.height);
    // Padding expands only the rendered image, retaining the glyph's advance.
    CGFloat overhang = MAX(0, MAX(-CGRectGetMinX(_ink), CGRectGetMaxX(_ink) - _advance));
    self.lineLayoutPadding = -overhang;
}

- (BOOL)updateNativeBaselineOffset:(CGFloat)offset {
    if (!_upright || _nativeBaselineOffset == offset) return NO;
    _nativeBaselineOffset = offset;
    [self updateBounds];
    return YES;
}

- (CGRect)attachmentBoundsForAttributes:(NSDictionary<NSAttributedStringKey, id> *)attributes
                              location:(id<NSTextLocation>)location textContainer:(NSTextContainer *)textContainer
                  proposedLineFragment:(CGRect)proposedLineFragment position:(CGPoint)position {
    // This attachment supplies its image dynamically rather than through -image.
    return self.bounds;
}

- (NSImage *)imageForBounds:(CGRect)bounds attributes:(NSDictionary<NSAttributedStringKey, id> *)attributes
                  location:(id<NSTextLocation>)location textContainer:(NSTextContainer *)textContainer {
    NSFont *drawingFont = _drawingFont;
    CGFloat scale = _scale;
    BOOL upright = _upright;
    CGFloat x = -self.lineLayoutPadding;
    CGFloat y = -self.bounds.origin.y;
    if (upright) {
        x -= _translation.height;
        y += _translation.width - _nativeBaselineOffset;
    }
    NSColor *color = attributes[NSForegroundColorAttributeName];
    CGFloat stroke = [attributes[NSStrokeWidthAttributeName] doubleValue];
    return [NSImage imageWithSize:bounds.size flipped:NO drawingHandler:^BOOL(__unused NSRect rect) {
        CGContextRef context = NSGraphicsContext.currentContext.CGContext;
        CGContextSaveGState(context);
        CGContextTranslateCTM(context, x, y);
        if (upright) CGContextRotateCTM(context, M_PI_2);
        CGContextScaleCTM(context, scale, scale);
        CGContextSetTextMatrix(context, CGAffineTransformIdentity);
        CGContextSetFillColorWithColor(context, color.CGColor);
        CGContextSetStrokeColorWithColor(context, color.CGColor);
        CGContextSetTextDrawingMode(context, stroke > 0 ? kCGTextStroke : kCGTextFill);
        CGContextSetLineWidth(context, drawingFont.pointSize * fabs(stroke) / 100);
        CGGlyph glyph = 0;
        CGPoint origin = CGPointZero;
        CTFontDrawGlyphs((__bridge CTFontRef)drawingFont, &glyph, &origin, 1, context);
        CGContextRestoreGState(context);
        return YES;
    }];
}
@end

void GAGetAttachmentExtents(NSTextLineFragment *line, CGFloat *top, CGFloat *bottom) {
    *top = *bottom = 0;
    [line.attributedString enumerateAttribute:NSAttachmentAttributeName inRange:line.characterRange options:0
        usingBlock:^(GAMissingGlyphAttachment *attachment, __unused NSRange range, __unused BOOL *stop) {
            if (![attachment isKindOfClass:GAMissingGlyphAttachment.class]) return;
            *top = MAX(*top, CGRectGetMaxY(attachment.bounds));
            *bottom = MAX(*bottom, -CGRectGetMinY(attachment.bounds));
        }];
}

#pragma mark - Source mapping

// A map is only materialized when display offsets no longer identify their source.
static void GASeedSourceIndices(NSMutableArray<NSNumber *> *indices, NSUInteger length) {
    if (!indices || indices.count) return;
    for (NSUInteger i = 0; i < length; i++) [indices addObject:@(i)];
}

/// Replaces a display range and updates its UTF-16 source map.
static void GAReplaceSeedDisplayRange(NSMutableAttributedString *display,
                              NSMutableArray<NSNumber *> *sourceIndices,
                              NSRange sourceRange, NSAttributedString *replacement) {
    BOOL unchanged = sourceRange.length == replacement.length &&
        (sourceRange.length == 1 || !sourceIndices.count);
    if (!sourceIndices || unchanged) {
        [display replaceCharactersInRange:sourceRange withAttributedString:replacement];
        return;
    }
    GASeedSourceIndices(sourceIndices, display.length);
    NSCParameterAssert(sourceRange.length > 0);
    NSCParameterAssert(display.length == sourceIndices.count);
    NSCParameterAssert(NSMaxRange(sourceRange) <= display.length);
    NSNumber *source = sourceIndices[sourceRange.location];
    NSMutableArray *indices = [NSMutableArray arrayWithCapacity:replacement.length];
    for (NSUInteger i = 0; i < replacement.length; i++)
        [indices addObject:source];
    [display replaceCharactersInRange:sourceRange withAttributedString:replacement];
    [sourceIndices replaceObjectsInRange:sourceRange withObjectsFromArray:indices];
}

/// Display construction only repeats or removes entries from the ordered source indices.
static NSUInteger GADisplayIndexForSource(NSArray<NSNumber *> *indices, NSUInteger source) {
    NSUInteger start = 0, end = indices.count;
    while (start < end) {
        NSUInteger mid = start + (end - start) / 2;
        if (indices[mid].unsignedIntegerValue < source) start = mid + 1;
        else end = mid;
    }
    return start;
}

static NSRange GADisplayRangeForSourceRange(NSArray<NSNumber *> *indices, NSRange source) {
    if (!indices.count) return source;
    NSUInteger first = GADisplayIndexForSource(indices, source.location);
    NSUInteger end = GADisplayIndexForSource(indices, NSMaxRange(source));
    return first == end ? NSMakeRange(NSNotFound, 0) : NSMakeRange(first, end - first);
}

static NSTextRange *GATextRangeForDisplayRange(NSTextContentManager *content, NSRange range) {
    id<NSTextLocation> start = content.documentRange.location;
    return [[NSTextRange alloc] initWithLocation:[content locationFromLocation:start withOffset:range.location]
                                     endLocation:[content locationFromLocation:start withOffset:NSMaxRange(range)]];
}

NSTextRange *GATextRangeForSource(NSTextContentManager *content, NSArray<NSNumber *> *indices, NSRange source) {
    NSRange range = GADisplayRangeForSourceRange(indices, source);
    return range.location == NSNotFound ? nil : GATextRangeForDisplayRange(content, range);
}

#pragma mark - Native TextKit readback

// Core Text may expose run storage directly. Read individual entries only
// when the run does not have a contiguous buffer.
static CFIndex GARunStringIndex(CTRunRef run, const CFIndex *indices, CFIndex index) {
    if (indices) return indices[index];
    CFIndex source;
    CTRunGetStringIndices(run, CFRangeMake(index, 1), &source);
    return source;
}

static NSNumber *GARunGlyph(CTRunRef run, const CGGlyph *glyphs, CFIndex index, BOOL missing) {
    if (missing) return @0;
    if (glyphs) return @(glyphs[index]);
    CGGlyph glyph;
    CTRunGetGlyphs(run, CFRangeMake(index, 1), &glyph);
    return @(glyph);
}

static NSArray<NSNumber *> *GARunGlyphIDs(CTRunRef run, const CGGlyph *glyphs,
    CFIndex first, CFIndex end, BOOL missing) {
    if (end == first + 1) return @[GARunGlyph(run, glyphs, first, missing)];
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:end - first];
    for (CFIndex i = first; i < end; i++) [result addObject:GARunGlyph(run, glyphs, i, missing)];
    return result;
}

/// Read native GIDs in display coordinates. Only the final pass needs source mapping.
static NSArray<GAGlyphLayoutRun *> *GAReadDisplayGlyphRuns(
    NSTextLayoutManager *layout, NSUInteger displayLength, NSString *fontName,
    NSMutableIndexSet *foreignCharacters, BOOL updateAttachmentBaselines,
    BOOL *attachmentsChanged, NSRange displayRange, GALineBaselines *baselines) {
    NSTextContentManager *content = layout.textContentManager;
    id<NSTextLocation> start = content.documentRange.location;
    // Collection previews need the native baselines and fallback runs, but no hit list.
    NSMutableArray<GAGlyphLayoutRun *> *result = baselines ? nil : [NSMutableArray array];
    id<NSTextLocation> location = displayRange.location == NSNotFound ? nil
        : [content locationFromLocation:start withOffset:displayRange.location];
    // Include the final empty paragraph and keep TextKit's native baseline gaps.
    __block BOOL foundBaseline = NO;
    // Runs from the same font share its PostScript name during this read.
    __block NSFont *matchedFont = nil;
    if (baselines) *baselines = (GALineBaselines){0};
    NSTextLayoutFragmentEnumerationOptions options = baselines ?
        NSTextLayoutFragmentEnumerationOptionsEnsuresLayout |
        NSTextLayoutFragmentEnumerationOptionsEnsuresExtraLineFragment : 0;
    [layout enumerateTextLayoutFragmentsFromLocation:location options:options
                                        usingBlock:^BOOL(NSTextLayoutFragment *fragment) {
        NSInteger offset = [content offsetFromLocation:start
                                           toLocation:fragment.rangeInElement.location];
        if (offset < 0) return YES;
        if (displayRange.location != NSNotFound && (NSUInteger)offset >= NSMaxRange(displayRange))
            return NO;
        NSArray<NSTextLineFragment *> *lines = fragment.textLineFragments;
        if (baselines && lines.count) {
            baselines->last = GALineBaselineOrigin(fragment, lines.lastObject).y;
            if (!foundBaseline) baselines->first = lines.count == 1
                ? baselines->last : GALineBaselineOrigin(fragment, lines.firstObject).y;
            foundBaseline = YES;
        }
        for (NSTextLineFragment *line in lines) {
            CTLineRef native = [line respondsToSelector:@selector(lineRef)] ? line.lineRef : NULL;
            if (!native) continue;
            NSRange characters = line.characterRange;
            if (!characters.length) continue;
            NSUInteger lineStart = result.count;
            NSMutableIndexSet *boundaries = result
                ? [NSMutableIndexSet indexSetWithIndex:NSMaxRange(characters)] : nil;
            for (id object in (__bridge NSArray *)CTLineGetGlyphRuns(native)) {
                CTRunRef run = (__bridge CTRunRef)object;
                CFRange range = CTRunGetStringRange(run);
                [boundaries addIndex:(NSUInteger)(range.location + range.length)];
                CFIndex count = CTRunGetGlyphCount(run);
                if (!count)
                    continue;
                NSDictionary *attributes = (__bridge NSDictionary *)CTRunGetAttributes(run);
                GAMissingGlyphAttachment *attachment = attributes[NSAttachmentAttributeName];
                BOOL missingAttachment = [attachment isKindOfClass:GAMissingGlyphAttachment.class];
                if (missingAttachment && updateAttachmentBaselines) {
                    CGPoint position;
                    CTRunGetPositions(run, CFRangeMake(0, 1), &position);
                    if ([attachment updateNativeBaselineOffset:position.y]) *attachmentsChanged = YES;
                }
                CTFontRef runFont = (__bridge CTFontRef)attributes[(__bridge NSString *)kCTFontAttributeName];
                if (runFont && !missingAttachment && runFont != (__bridge CTFontRef)matchedFont) {
                    NSString *runName = CFBridgingRelease(CTFontCopyPostScriptName(runFont));
                    if (![runName isEqualToString:fontName]) {
                        if (range.length > 0) {
                            NSRange foreignRange = NSIntersectionRange(
                                NSMakeRange(range.location, range.length), characters);
                            if (foreignRange.length && offset + NSMaxRange(foreignRange) <= displayLength) {
                                foreignRange.location += offset;
                                [foreignCharacters addIndexesInRange:foreignRange];
                            }
                        }
                        continue;
                    }
                    matchedFont = (__bridge NSFont *)runFont;
                }
                if (!result) continue;
                const CGGlyph *glyphs = CTRunGetGlyphsPtr(run);
                const CFIndex *indices = CTRunGetStringIndicesPtr(run);
                // Keep the first index of the next group. Each glyph is read once,
                // without assuming that the source indices are increasing.
                NSUInteger next = (NSUInteger)GARunStringIndex(run, indices, 0);
                for (CFIndex i = 0; i < count;) {
                    CFIndex start = i;
                    NSUInteger index = next;
                    while (++i < count) {
                        next = (NSUInteger)GARunStringIndex(run, indices, i);
                        if (next != index) break;
                    }
                    if (!NSLocationInRange(index, characters) ||
                        index >= displayLength || (NSUInteger)offset >= displayLength - index)
                        continue;
                    [boundaries addIndex:index];
                    GAGlyphLayoutRun *hit = [GAGlyphLayoutRun new];
                    hit.range = NSMakeRange(index, 0);
                    hit.glyphIDs = GARunGlyphIDs(run, glyphs, start, i, missingAttachment);
                    [result addObject:hit];
                }
            }
            // Logical boundaries define source spans; keep native glyph order.
            NSUInteger lineEnd = result.count;
            for (NSUInteger i = lineStart; i < lineEnd; i++) {
                GAGlyphLayoutRun *hit = result[i];
                NSUInteger index = hit.range.location;
                hit.range = NSMakeRange((NSUInteger)offset + index,
                                       [boundaries indexGreaterThanIndex:index] - index);
            }
        }
        return YES;
    }];
    return result;
}

#pragma mark - Fixed glyphs

CGGlyph GAGlyphForCharacter(unichar character, NSFont *font) {
    CGGlyph glyph = 0;
    return CTFontGetGlyphsForCharacters((__bridge CTFontRef)font,
                                       &character, &glyph, 1) ? glyph : 0;
}

static BOOL GAGlyphIsFullWidth(CGGlyph glyph, NSFont *font) {
    CGFloat advance = GADisplayGlyphAdvance(font, glyph, kCTFontOrientationHorizontal);
    if (advance <= 0.01) {
        return NO;
    }
    if (fabs(advance - font.pointSize) < 0.01) {
        return YES;
    }
    CGGlyph ideographGlyph = GAGlyphForCharacter(0x5B57, font);  // 字
    if (ideographGlyph != 0) {
        CGFloat ideographAdvance =
            GADisplayGlyphAdvance(font, ideographGlyph, kCTFontOrientationHorizontal);
        if (fabs(advance - ideographAdvance) < 0.01) {
            return YES;
        }
    }
    return NO;
}

/// TextKit decides a seed's vertical orientation from its base character. If a
/// full-width GID replaces a rotated character, use 字 as the base so the glyph
/// turns upright; if a narrow GID replaces an upright character, use A as the
/// base so the glyph turns. The GID itself never changes.
static NSString *GAReplacementBase(NSString *original, CGGlyph glyph, NSFont *font, BOOL vertical) {
    NSUInteger length = original.length;
    if (!vertical || length == 0 || length > 2) return nil;

    uint32_t scalar;
    NSRange scalarRange = GAUnicodeScalarRangeAtIndex(original, 0, &scalar);
    if (scalarRange.length != length || (scalar >= 0xD800 && scalar <= 0xDFFF)) return nil;
    BOOL rotated = GAVerticalScalarRotates(scalar);
    BOOL fullWidth = GAGlyphIsFullWidth(glyph, font);
    if (rotated && fullWidth && GAGlyphForCharacter(0x5B57, font) != 0) {
        return @"字";
    }
    if (!rotated && !fullWidth && GAGlyphForCharacter(0x41, font) != 0) {
        return @"A";
    }
    return nil;
}

/// A single fixed glyph is also the unit of a foreign-run repair.
static NSAttributedString *GAFixedGlyph(CGGlyph glyph, NSString *original, NSFont *font,
    NSDictionary<NSAttributedStringKey, id> *attributes, BOOL vertical, GAFontBox *fontBox) {
    NSString *base = GAReplacementBase(original, glyph, font, vertical) ?: original;
    NSMutableDictionary *native = [attributes mutableCopy];
    native[NSFontAttributeName] = font;
    NSGlyphInfo *info;
    if (glyph != 0) {
        info = [NSGlyphInfo glyphInfoWithCGGlyph:glyph forFont:font baseString:base];
    } else if (@available(macOS 15.0, *)) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        info = [NSGlyphInfo glyphInfoWithCharacterIdentifier:0
            collection:NSIdentityMappingCharacterCollection baseString:base];
#pragma clang diagnostic pop
    } else {
        uint32_t scalar = 0;
        if (base.length) GAUnicodeScalarRangeAtIndex(base, 0, &scalar);
        GAMissingGlyphAttachment *attachment = [[GAMissingGlyphAttachment alloc]
            initWithFont:font fontBox:fontBox
            upright:vertical && !GAVerticalScalarRotates(scalar)
            strokeWidth:[attributes[NSStrokeWidthAttributeName] doubleValue]];
        [native removeObjectForKey:NSGlyphInfoAttributeName];
        native[NSAttachmentAttributeName] = attachment;
        // Otherwise old TextKit rotates the attachment run's position, but
        // draws its image without that transform, overlapping preceding text.
        if (vertical) native[NSVerticalGlyphFormAttributeName] = @NO;
        return [[NSAttributedString alloc] initWithString:@"\uFFFC" attributes:native];
    }
    if (!info) return nil;
    native[NSGlyphInfoAttributeName] = info;
    return [[NSAttributedString alloc] initWithString:base attributes:native];
}

void GASetFixedGlyphs(NSMutableAttributedString *display, NSMutableArray<NSNumber *> *indices,
    NSRange range, NSArray<NSNumber *> *glyphIDs, NSString *base,
    NSDictionary<NSAttributedStringKey, id> *attributes, BOOL vertical, GAFontBox *fontBox) {
    // Multi-unit choices map every displayed component to the start, even at equal length.
    if (range.length > 1) GASeedSourceIndices(indices, display.length);
    NSFont *font = attributes[NSFontAttributeName];
    NSMutableAttributedString *sequence = glyphIDs.count > 1 ? [NSMutableAttributedString new] : nil;
    for (NSNumber *number in glyphIDs) {
        NSAttributedString *component = GAFixedGlyph(number.unsignedShortValue, base, font, attributes, vertical, fontBox);
        if (!component) return;
        if (sequence) [sequence appendAttributedString:component];
        else GAReplaceSeedDisplayRange(display, indices, range, component);
    }
    if (sequence) GAReplaceSeedDisplayRange(display, indices, range, sequence);
}

static NSRegularExpression *GAVariationSelectors(void) {
    static NSRegularExpression *selectors;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        selectors = [NSRegularExpression regularExpressionWithPattern:
            @"\\p{Variation_Selector}+" options:0 error:NULL];
    });
    return selectors;
}

/// TextKit silently ignores a standalone variation selector without producing a foreign run.
BOOL GAIsStandaloneVariationSelector(NSString *text, NSUInteger index) {
    NSRange range = [text rangeOfComposedCharacterSequenceAtIndex:index];
    return NSEqualRanges([GAVariationSelectors() rangeOfFirstMatchInString:text options:0 range:range], range);
}

#pragma mark - Native fallback repair

/// Preserve nonprinting components of a grapheme unless an emoji-control retry
/// is needed. A standalone unsupported selector still has a missing glyph.
static BOOL GAIsAttachedIgnorable(NSString *text, NSRange range) {
    if (NSEqualRanges(range, [text rangeOfComposedCharacterSequenceAtIndex:range.location])) return NO;
    static NSRegularExpression *pattern;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pattern = [NSRegularExpression regularExpressionWithPattern:
            @"\\A\\p{Default_Ignorable_Code_Point}+\\z" options:0 error:NULL];
    });
    return [pattern firstMatchInString:text options:0 range:range] != nil;
}

static CGGlyph GANominalGlyphForScalar(NSFont *font, NSString *text, NSRange source) {
    unichar units[2];
    CGGlyph glyphs[2] = {0};
    [text getCharacters:units range:source];
    CTFontGetGlyphsForCharacters((__bridge CTFontRef)font, units, glyphs, source.length);
    return glyphs[0];
}

typedef struct {
    NSRange range;
    CGGlyph glyph;
} GAGlyphRepair;

/// Retry selectors/joiners first, then repair only the missing components of a
/// foreign cluster. Supported components retain native shaping on that retry.
static BOOL GARepairForeignGlyphs(NSMutableAttributedString *display, NSIndexSet *foreign,
    NSFont *font, BOOL vertical, GAFontBox *fontBox, NSMutableArray<NSNumber *> *sourceIndices) {
    NSString *text = display.string;
    NSMutableIndexSet *controls = [NSMutableIndexSet indexSet];
    // At most one repair per foreign UTF-16 unit, already in source order.
    NSMutableData *buffer = [NSMutableData dataWithLength:foreign.count * sizeof(GAGlyphRepair)];
    GAGlyphRepair *repairs = buffer.mutableBytes;
    NSUInteger count = 0;
    BOOL hasMissing = NO;
    NSRange source;
    for (NSUInteger i = foreign.firstIndex; i != NSNotFound;
         i = [foreign indexGreaterThanOrEqualToIndex:NSMaxRange(source)]) {
        NSGlyphInfo *fixed = [display attribute:NSGlyphInfoAttributeName atIndex:i effectiveRange:&source];
        if (fixed) {
            // A fixed glyph can span several fallback runs. GID 0 is final.
            if (!fixed.glyphID) continue;
        } else {
            uint32_t scalar;
            source = GAUnicodeScalarRangeAtIndex(text, i, &scalar);
            if (scalar == 0xFE0E || scalar == 0xFE0F || scalar == 0x200D)
                [controls addIndexesInRange:source];
            if (controls.count || (scalar <= 0xFFFF && GAIsTextLayoutControl((unichar)scalar))) continue;
            if (GAIsAttachedIgnorable(text, source)) continue;
        }
        CGGlyph nominal = fixed ? 0 : GANominalGlyphForScalar(font, text, source);
        if (hasMissing && nominal) continue;
        if (!hasMissing && !nominal) {
            count = 0;
            hasMissing = YES;
        }
        repairs[count++] = (GAGlyphRepair){source, nominal};
    }
    if (controls.count) {
        GASeedSourceIndices(sourceIndices, display.length);
        [controls enumerateRangesWithOptions:NSEnumerationReverse usingBlock:^(NSRange range, __unused BOOL *stop) {
            [sourceIndices removeObjectsInRange:range];
            [display deleteCharactersInRange:range];
        }];
        return YES;
    }
    // Replacements may change length. Apply them from the end.
    BOOL changed = NO;
    while (count) {
        GAGlyphRepair repair = repairs[--count];
        NSRange range = repair.range;
        NSString *base = [display.string substringWithRange:range];
        NSDictionary *attributes = [display attributesAtIndex:range.location effectiveRange:NULL];
        NSAttributedString *replacement = GAFixedGlyph(repair.glyph, base, font, attributes, vertical, fontBox);
        if (!replacement) continue;
        if (attributes[NSGlyphInfoAttributeName] &&
            [replacement isEqualToAttributedString:[display attributedSubstringFromRange:range]]) continue;
        GAReplaceSeedDisplayRange(display, sourceIndices, range, replacement);
        changed = YES;
    }
    return changed;
}

#pragma mark - Layout

// With the same collection preview text, update attributes in place. A repaired
// display can have several runs. Publish them as a single TextKit edit.
static void GAInstallDisplay(NSTextStorage *storage, NSAttributedString *display, BOOL collectionPreview) {
    NSUInteger length = display.length;
    if (!collectionPreview || !length || ![storage.string isEqualToString:display.string]) {
        storage.attributedString = display;
        return;
    }
    NSRange range;
    NSDictionary *attributes = [display attributesAtIndex:0 effectiveRange:&range];
    BOOL batch = range.length < length;
    if (batch) [storage beginEditing];
    while (YES) {
        [storage setAttributes:attributes range:range];
        if (NSMaxRange(range) == length) break;
        attributes = [display attributesAtIndex:NSMaxRange(range) effectiveRange:&range];
    }
    if (batch) [storage endEditing];
}

/// Repair foreign runs in the actual TextKit layout. Only Multi needs mapped glyph hits.
static NSArray<GAGlyphLayoutRun *> *GALayoutAndRepairDisplay(NSTextView *textView,
    NSMutableAttributedString *display, NSFont *font, BOOL vertical, GAFontBox *fontBox,
    NSMutableArray<NSNumber *> *sourceIndices, NSRange sourceRange, GALineBaselines *baselines) {
    if (GAUsesLegacyLineMarker())
        [display addAttribute:@"org.glyphatlas.nativeLine" value:@YES range:NSMakeRange(0, display.length)];
    NSString *fontName = CFBridgingRelease(CTFontCopyPostScriptName((__bridge CTFontRef)font));
    NSTextLayoutManager *layout = textView.textLayoutManager;
    BOOL partial = sourceRange.location != NSNotFound;
    NSUInteger attachmentBaselinePasses = 0;
    while (YES) {
        GAInstallDisplay(textView.textStorage, display, baselines != NULL);
        NSRange readRange = NSMakeRange(NSNotFound, 0);
        if (partial) {
            readRange = GADisplayRangeForSourceRange(sourceIndices, sourceRange);
            readRange = NSIntersectionRange(readRange, NSMakeRange(0, display.length));
            if (!readRange.length) return @[];
            [layout ensureLayoutForRange:GATextRangeForDisplayRange(layout.textContentManager, readRange)];
        } else if (!baselines) {
            [layout ensureLayoutForRange:layout.documentRange];
        }
        NSMutableIndexSet *foreign = [NSMutableIndexSet indexSet];
        BOOL attachmentsChanged = NO;
        // A collection preview tracks repaired offsets without building the full glyph hit list.
        NSArray *hits = GAReadDisplayGlyphRuns(layout, display.length, fontName, foreign,
            !partial && attachmentBaselinePasses < GAMaxAttachmentBaselinePasses,
            &attachmentsChanged, readRange, baselines);
        if (attachmentsChanged) {
            attachmentBaselinePasses++;
            continue;
        }
        if (!foreign.count) return hits;
        // Multi maps even equal-length repairs of a surrogate pair to one source.
        if (!baselines) GASeedSourceIndices(sourceIndices, display.length);
        if (!GARepairForeignGlyphs(display, foreign, font, vertical, fontBox, sourceIndices)) return hits;
        attachmentBaselinePasses = 0;
    }
}

NSArray<GAGlyphLayoutRun *> *GALayoutGlyphRuns(NSTextView *view, NSMutableAttributedString *display,
    NSFont *font, GAFontBox *fontBox, NSMutableArray<NSNumber *> *indices,
    NSArray<NSValue *> *atomic, NSString *text, NSRange sourceRange) {
    BOOL vertical = view.layoutOrientation == NSTextLayoutOrientationVertical;
    NSArray *runs = GALayoutAndRepairDisplay(view, display, font, vertical, fontBox, indices, sourceRange, NULL);
    return GAMapDisplayRunsToSource(runs, indices, atomic, text);
}

NSMutableDictionary<NSAttributedStringKey, id> *GAPreviewTextStyle(
    NSParagraphStyle *paragraph, GATextDecorations decorations) {
    NSMutableDictionary *style = [NSMutableDictionary dictionaryWithObject:paragraph forKey:NSParagraphStyleAttributeName];
    if (decorations & GATextDecorationUnderline) style[NSUnderlineStyleAttributeName] = @(NSUnderlineStyleSingle);
    if (decorations & GATextDecorationStrikethrough) style[NSStrikethroughStyleAttributeName] = @(NSUnderlineStyleSingle);
    if (decorations & GATextDecorationOutline) style[NSStrokeWidthAttributeName] = @3;
    return style;
}

GALineBaselines GALayoutFontSample(NSTextView *view, NSString *text,
    NSDictionary<NSAttributedStringKey, id> *attributes,
    NSMutableArray<NSNumber *> *sourceIndices) {
    NSFont *font = attributes[NSFontAttributeName];
    // TextKit sizes the final empty paragraph using the typing font.
    view.typingAttributes = attributes;
    NSMutableAttributedString *display = [[NSMutableAttributedString alloc] initWithString:text attributes:attributes];
    BOOL vertical = view.layoutOrientation == NSTextLayoutOrientationVertical;
    // A collection preview has no query groups to seed unsupported, standalone selectors.
    NSArray<NSTextCheckingResult *> *selectors = [GAVariationSelectors() matchesInString:text
        options:0 range:NSMakeRange(0, text.length)];
    for (NSTextCheckingResult *match in selectors.reverseObjectEnumerator) {
        NSRange range = match.range;
        if (!NSEqualRanges(range, [text rangeOfComposedCharacterSequenceAtIndex:range.location])) continue;
        for (NSUInteger end = NSMaxRange(range); end > range.location;) {
            uint32_t scalar;
            NSRange source = GAUnicodeScalarRangeAtIndex(text, end - 1, &scalar);
            end = source.location;
            if (GANominalGlyphForScalar(font, text, source)) continue;
            NSAttributedString *fixed = GAFixedGlyph(0, [text substringWithRange:source],
                font, [display attributesAtIndex:source.location effectiveRange:NULL], vertical, nil);
            if (fixed) GAReplaceSeedDisplayRange(display, sourceIndices, source, fixed);
        }
    }
    GALineBaselines baselines;
    GALayoutAndRepairDisplay(view, display, font, vertical, nil, sourceIndices, NSMakeRange(NSNotFound, 0), &baselines);
    return baselines;
}

#pragma mark - Hit testing

// A native ligature can contain several character positions. Anchor the whole
// glyph to the first logical position in its run, including right-to-left text.
static NSInteger GAGlyphStartInLine(NSTextLineFragment *line, NSInteger index) {
    CTLineRef native = [line respondsToSelector:@selector(lineRef)] ? line.lineRef : NULL;
    if (!native) return index;
    for (id object in (__bridge NSArray *)CTLineGetGlyphRuns(native)) {
        CTRunRef run = (__bridge CTRunRef)object;
        CFRange range = CTRunGetStringRange(run);
        if (index < range.location || index >= range.location + range.length) continue;
        NSInteger first = range.location;
        CFIndex count = CTRunGetGlyphCount(run);
        const CFIndex *indices = CTRunGetStringIndicesPtr(run);
        for (CFIndex i = 0; i < count; i++) {
            CFIndex start = GARunStringIndex(run, indices, i);
            if (start == index) return index;
            if (start < index && start > first) first = start;
        }
        return MAX(first, (NSInteger)line.characterRange.location);
    }
    return index;
}

NSTextLineFragment *GALineAtLocation(NSTextLayoutManager *layout, id<NSTextLocation> location, NSPoint *anchor) {
    NSTextLayoutFragment *fragment = [layout textLayoutFragmentForLocation:location];
    if (!fragment) return nil;
    NSInteger offset = [layout.textContentManager offsetFromLocation:fragment.rangeInElement.location toLocation:location];
    if (offset < 0) return nil;
    NSArray<NSTextLineFragment *> *lines = fragment.textLineFragments;
    NSUInteger i = GAFirstSourceEndingAfter(lines.count, (NSUInteger)offset, ^NSRange(NSUInteger index) {
        return lines[index].characterRange;
    });
    if (i == lines.count) return nil;
    NSTextLineFragment *line = lines[i];
    if (!NSLocationInRange((NSUInteger)offset, line.characterRange)) return nil;
    if (anchor) {
        NSInteger start = GAGlyphStartInLine(line, offset);
        CGFloat advance = [line locationForCharacterAtIndex:start].x;
        *anchor = GALineBaselineOrigin(fragment, line);
        anchor->x += advance;
    }
    return line;
}

static NSUInteger GAIndexAtPoint(NSTextView *view, NSPoint local, CGFloat firstBaselineOffset,
    NSUInteger (^sampleIndex)(NSTextLineFragment *, NSUInteger, NSInteger)) {
    NSPoint containerOrigin = view.textContainerOrigin;
    local.x -= containerOrigin.x;
    local.y -= containerOrigin.y;
    NSTextLayoutManager *layoutManager = view.textLayoutManager;
    NSTextContentManager *contentManager = layoutManager.textContentManager;
    id<NSTextLocation> documentStart = contentManager.documentRange.location;
    __block NSUInteger hitIndex = NSNotFound;
    [layoutManager enumerateTextLayoutFragmentsFromLocation:nil
                                                    options:0
                                                usingBlock:^BOOL(NSTextLayoutFragment *fragment) {
        NSInteger fragmentStart =
            [contentManager offsetFromLocation:documentStart
                                    toLocation:fragment.rangeInElement.location];
        if (fragmentStart < 0) return YES;
        NSArray<NSTextLineFragment *> *lines = fragment.textLineFragments;
        NSRect frame = fragment.layoutFragmentFrame;
        NSPoint point = NSMakePoint(local.x - NSMinX(frame), local.y - NSMinY(frame));
        for (NSTextLineFragment *line in lines) {
            CGRect typographic = line.typographicBounds;
            CGPoint linePoint = CGPointMake(point.x - NSMinX(typographic), point.y - NSMinY(typographic));
            CGRect lineBounds = (CGRect){CGPointZero, typographic.size};
            if (firstBaselineOffset < 0 && fragmentStart == 0 && line == lines.firstObject) {
                // Tight leading places part of the first glyph above its native line box.
                lineBounds.origin.y = firstBaselineOffset;
                lineBounds.size.height -= firstBaselineOffset;
            }
            if (!NSPointInRect(linePoint, lineBounds)) {
                continue;
            }
            NSInteger relative = [line characterIndexForPoint:linePoint];
            if (relative < 0) {
                continue;
            }
            if (line.characterRange.length)
                relative = MIN(relative, (NSInteger)NSMaxRange(line.characterRange) - 1);
            hitIndex = sampleIndex ? sampleIndex(line, fragmentStart, relative) : fragmentStart + relative;
            return NO;
        }
        return YES;
    }];
    return hitIndex;
}

NSUInteger GADisplayIndexAtPoint(NSTextView *view, NSPoint point, CGFloat firstBaselineOffset) {
    return GAIndexAtPoint(view, point, firstBaselineOffset, nil);
}

NSUInteger GAFontSampleIndexAtPoint(NSTextView *view, NSPoint point, NSArray<NSNumber *> *sourceIndices,
    NSString *text) {
    return GAIndexAtPoint(view, point, 0, ^NSUInteger(NSTextLineFragment *line, NSUInteger offset, NSInteger hit) {
        NSUInteger start = GAGlyphStartInLine(line, hit);
        NSUInteger display = offset + start;
        NSUInteger length = sourceIndices.count ?: view.string.length;
        if (display >= length) return NSNotFound;
        NSUInteger index = GASourceIndexAtDisplayIndex(sourceIndices, display);
        if (index >= text.length) return NSNotFound;
        index = [text rangeOfComposedCharacterSequenceAtIndex:index].location;
        unichar c = [text characterAtIndex:index];
        NSCharacterSet *spaces = NSCharacterSet.whitespaceAndNewlineCharacterSet;
        if (![spaces characterIsMember:c]) return index;
        if (c == '\t' || [NSCharacterSet.newlineCharacterSet characterIsMember:c]) return NSNotFound;

        // An interword space has an advance and text on both sides on this
        // actual line. Wrapped trailing spaces can still have a hit box.
        NSRange range = line.characterRange;
        if (NSMaxRange(range) > length - offset || start <= range.location || start + 1 >= NSMaxRange(range) ||
            [line locationForCharacterAtIndex:start].x == [line locationForCharacterAtIndex:start + 1].x)
            return NSNotFound;
        NSUInteger first = GASourceIndexAtDisplayIndex(sourceIndices, offset + range.location);
        NSUInteger last = GASourceIndexAtDisplayIndex(sourceIndices, offset + NSMaxRange(range) - 1);
        if (first >= index || last <= index || last >= text.length) return NSNotFound;
        NSCharacterSet *content = spaces.invertedSet;
        if ([text rangeOfCharacterFromSet:content options:NSBackwardsSearch
                                   range:NSMakeRange(first, index - first)].location == NSNotFound ||
            [text rangeOfCharacterFromSet:content options:0
                                   range:NSMakeRange(index + 1, last - index)].location == NSNotFound)
            return NSNotFound;
        return index;
    });
}

// Read the clicked preview's actual glyphs, including vertical forms and ligatures.
// Without offset-changing repairs the source index is already the display index.
GAGlyphLayoutRun *GAFontSampleGlyphAtIndex(NSTextView *view, NSString *text,
    NSArray<NSNumber *> *sourceIndices, NSUInteger sourceIndex) {
    if (sourceIndex >= text.length) return nil;
    NSRange source = NSMakeRange(sourceIndex, 1);
    NSRange range = GADisplayRangeForSourceRange(sourceIndices, source);
    // Removing a lone joiner can leave both the display and its map empty.
    if (range.location >= view.textStorage.length) return nil;
    NSFont *font = [view.textStorage attribute:NSFontAttributeName atIndex:range.location effectiveRange:NULL];
    NSArray *runs = GAReadDisplayGlyphRuns(view.textLayoutManager, view.textStorage.length,
        font.fontName, nil, NO, NULL, range, NULL);
    return GAUniqueGlyphHit(GAMapDisplayRunsToSource(runs, sourceIndices, @[], text), source);
}

// Work in TextKit line coordinates for both orientations. Never derive the
// anchor from the ink bounds or from a separately shaped prefix.
BOOL GAFontSampleAnchor(NSTextView *view, NSArray<NSNumber *> *sourceIndices, NSUInteger sourceIndex,
    NSPoint *anchor) {
    NSUInteger index = GADisplayRangeForSourceRange(sourceIndices, NSMakeRange(sourceIndex, 1)).location;
    if (index >= view.string.length) return NO;
    NSTextLayoutManager *layout = view.textLayoutManager;
    NSTextContentManager *content = layout.textContentManager;
    id<NSTextLocation> location = [content locationFromLocation:layout.documentRange.location withOffset:index];
    return GALineAtLocation(layout, location, anchor) != nil;
}
