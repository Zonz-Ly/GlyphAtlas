#import "GAMultiGlyphView.h"
#import "GAAppKit.h"
#import "GAGlyphInteraction.h"
#import "GAGlyphHitMapping.h"
#import "GAScrollSupport.h"
#import "GABoundingBoxView.h"
#import "Font/GAUnicode.h"
#import "Font/GAFontFeatures.h"
#import <CoreText/CoreText.h>
#import <CoreText/SFNTLayoutTypes.h>
#import <math.h>

static const CGFloat GAMultiBaseFontSize = 51.0;
// Native attachment metrics normally settle on the next layout. Stop applying
// corrections if TextKit keeps changing its answer for the same display text.
static const NSUInteger GAMaxAttachmentBaselinePasses = 8;

typedef struct {
    CGFloat ascent;
    CGFloat descent;
    CGFloat verticalAscent;
    CGFloat attachmentTop;
    CGFloat attachmentBottom;
} GAFirstBaselineMetrics;

static GAFirstBaselineMetrics GAReadFirstBaselineMetrics(CTFontRef font, BOOL vertical) {
    GAFirstBaselineMetrics metrics = {CTFontGetAscent(font), 0, 0, 0, 0};
    if (vertical) {
        // Vertical layout can use explicit vertical metrics or derive its
        // centerline from horizontal ascent and descent when those are absent.
        metrics.descent = CTFontGetDescent(font);
        CTFontDescriptorRef descriptor = CTFontDescriptorCreateWithAttributes(
            (__bridge CFDictionaryRef)@{
                (__bridge NSString *)kCTFontOrientationAttribute: @(kCTFontOrientationVertical),
            });
        CTFontRef verticalFont = CTFontCreateCopyWithAttributes(font, 0, NULL, descriptor);
        metrics.verticalAscent = CTFontGetAscent(verticalFont);
        CFRelease(verticalFont);
        CFRelease(descriptor);
    }
    return metrics;
}

typedef NS_ENUM(NSUInteger, GAMagnificationControl) {
    GAMagnificationText,
    GAMagnificationBoundingBox,
    GAMagnificationLineHeight,
};

@interface GAMultiGlyphView (PinchTouches)
- (void)readPinchTouches:(NSEvent *)event;
@end

// Direct touches arrive at recognizers, not through NSView's responder methods.
// Read the pair before the native recognizer can begin and lock the operation.
@interface GAMultiMagnificationGestureRecognizer : GAMagnificationGestureRecognizer
@property(nonatomic, weak) GAMultiGlyphView *glyphView;
@end
@implementation GAMultiMagnificationGestureRecognizer
- (void)touchesBeganWithEvent:(NSEvent *)event {
    [self.glyphView readPinchTouches:event];
    [super touchesBeganWithEvent:event];
}
- (void)touchesMovedWithEvent:(NSEvent *)event {
    [self.glyphView readPinchTouches:event];
    [super touchesMovedWithEvent:event];
}
- (void)touchesEndedWithEvent:(NSEvent *)event {
    [self.glyphView readPinchTouches:event];
    [super touchesEndedWithEvent:event];
}
- (void)touchesCancelledWithEvent:(NSEvent *)event {
    [self.glyphView readPinchTouches:event];
    [super touchesCancelledWithEvent:event];
}
@end
/// Twenty zoom-outs and twenty zoom-ins: `1 / GAGlyphZoomStep^20` to `GAGlyphZoomStep^20`.
static CGFloat GAMultiClampTextScale(CGFloat scale) {
    CGFloat maximum = GAGlyphZoomStep10 * GAGlyphZoomStep10;
    return MIN(maximum, MAX(1.0 / maximum, scale));
}

#pragma mark - Display-only text view

/// The text view exists to lay out and draw the text. Clicks and drags belong
/// to the page view so the whole view stays draggable and click-to-select
/// keeps working.
@interface GAMultiTextView : NSTextView
@property(nonatomic) CGFloat firstBaselineOffset;
/// Retains the storage that owns a manually assembled TextKit 2 graph.
@property(nonatomic, strong) NSTextContentStorage *ownedTextContentStorage;
@end

@implementation GAMultiTextView

- (NSPoint)textContainerOrigin {
    NSPoint origin = super.textContainerOrigin;
    // The container's y axis follows the line progression in either writing orientation.
    origin.y -= self.firstBaselineOffset;
    return origin;
}

- (void)setFirstBaselineOffset:(CGFloat)offset {
    if (_firstBaselineOffset == offset) return;
    _firstBaselineOffset = offset;
    [self invalidateTextContainerOrigin];
}

- (NSView *)hitTest:(NSPoint)point {
    return nil;
}

- (void)resetCursorRects {
    [self addCursorRect:self.bounds cursor:[NSCursor arrowCursor]];
}

- (BOOL)acceptsFirstResponder {
    return NO;
}

- (BOOL)isOpaque {
    return NO;
}

@end

#pragma mark - Color

static NSColor *GAResolvedColor(NSColor *color, NSAppearance *appearance) {
    __block NSColor *resolved = color;
    [(appearance ?: NSApp.effectiveAppearance) performAsCurrentDrawingAppearance:^{
        resolved = [color colorUsingColorSpace:[NSColorSpace sRGBColorSpace]] ?: color;
    }];
    return resolved;
}

#pragma mark - Display declarations

NS_ASSUME_NONNULL_BEGIN

@interface NSTextLayoutManager (GAGlyphReadback)
@property(nonatomic) BOOL requiresCTLineRef;
@end

NS_ASSUME_NONNULL_END

@interface NSTextLineFragment (GAGlyphReadback)
@property(nonatomic, readonly, nullable) CTLineRef lineRef;
@end

static GAMultiTextView *GACreateMultiTextView(void) {
    GAMultiTextView *textView;
    // The SDK omits this convenience initializer's availability annotation.
    if ([GAMultiTextView instancesRespondToSelector:@selector(initUsingTextLayoutManager:)]) {
        textView = [[GAMultiTextView alloc] initUsingTextLayoutManager:YES];
    } else {
        NSTextLayoutManager *layout = [[NSTextLayoutManager alloc] init];
        NSTextContainer *container = [[NSTextContainer alloc] initWithSize:NSZeroSize];
        layout.textContainer = container;
        NSTextContentStorage *storage = [[NSTextContentStorage alloc] init];
        [storage addTextLayoutManager:layout];
        textView = [[GAMultiTextView alloc] initWithFrame:NSZeroRect textContainer:container];
        textView.ownedTextContentStorage = storage;
    }
    textView.hidden = YES;
    textView.editable = NO;
    textView.selectable = NO;
    textView.drawsBackground = NO;
    textView.textContainer.lineFragmentPadding = 0;
    textView.textContainer.widthTracksTextView = NO;
    textView.verticallyResizable = NO;
    textView.menu = nil;
    NSTextLayoutManager *layout = textView.textLayoutManager;
    if ([layout respondsToSelector:@selector(setRequiresCTLineRef:)])
        layout.requiresCTLineRef = YES;
    return textView;
}

static NSTextLineFragment *GAFirstLineBaseline(NSTextLayoutManager *layout, CGFloat *baseline) {
    NSTextLayoutFragment *fragment =
        [layout textLayoutFragmentForLocation:layout.documentRange.location];
    NSTextLineFragment *line = fragment.textLineFragments.firstObject;
    if (line && baseline) {
        *baseline = NSMinY(fragment.layoutFragmentFrame) +
                    NSMinY(line.typographicBounds) + line.glyphOrigin.y;
    }
    return line;
}

/// Measure only this displayed line at native leading; keep its fonts and attributes.
static GAMultiTextView *GACreateNaturalLineReference(GAMultiTextView *source, NSTextLineFragment *line) {
    NSMutableAttributedString *text =
        [[line.attributedString attributedSubstringFromRange:line.characterRange] mutableCopy];
    NSMutableParagraphStyle *paragraph =
        [[text attribute:NSParagraphStyleAttributeName atIndex:0 effectiveRange:NULL] mutableCopy];
    paragraph.lineHeightMultiple = 1.0;
    [text addAttribute:NSParagraphStyleAttributeName value:paragraph range:NSMakeRange(0, text.length)];
    GAMultiTextView *reference = GACreateMultiTextView();
    reference.frame = source.frame;
    reference.textContainerInset = source.textContainerInset;
    [reference setLayoutOrientation:source.layoutOrientation];
    reference.textContainer.containerSize = source.textContainer.containerSize;
    reference.textStorage.attributedString = text;
    [reference.textLayoutManager ensureLayoutForRange:reference.textLayoutManager.documentRange];
    return reference;
}

typedef struct {
    CGFloat baselineOffset;
    CGFloat height;
} GANaturalLineBox;

static BOOL GAApplyNaturalLineBox(GAMultiTextView *textView, NSTextRange *segment,
    NSMapTable<NSTextLineFragment *, NSValue *> *lineBoxes, NSRect *frame) {
    NSTextLayoutManager *layout = textView.textLayoutManager;
    NSTextLayoutFragment *fragment = [layout textLayoutFragmentForLocation:segment.location];
    if (!fragment) return NO;
    NSInteger relative = [layout.textContentManager offsetFromLocation:fragment.rangeInElement.location
                                                           toLocation:segment.location];
    for (NSTextLineFragment *line in fragment.textLineFragments) {
        if (relative < 0 || !NSLocationInRange((NSUInteger)relative, line.characterRange)) continue;
        GANaturalLineBox box;
        NSValue *cached = [lineBoxes objectForKey:line];
        if (cached) {
            [cached getValue:&box size:sizeof(box)];
        } else {
            GAMultiTextView *reference = GACreateNaturalLineReference(textView, line);
            NSTextLineFragment *natural = GAFirstLineBaseline(reference.textLayoutManager, NULL);
            if (!natural) return NO;
            box = (GANaturalLineBox){line.glyphOrigin.y - natural.glyphOrigin.y, NSHeight(natural.typographicBounds)};
            if (lineBoxes) [lineBoxes setObject:[NSValue value:&box withObjCType:@encode(GANaturalLineBox)] forKey:line];
        }
        // Keep this segment's advance and baseline, using the native line height.
        frame->origin.y += box.baselineOffset;
        frame->size.height = box.height;
        return YES;
    }
    return NO;
}

static NSPoint GAGlyphLineDistance(NSRect candidate, NSRect anchor) {
    CGFloat gap = MAX(0, MAX(NSMinY(candidate) - NSMaxY(anchor), NSMinY(anchor) - NSMaxY(candidate)));
    return NSMakePoint(gap, fabs(NSMidY(candidate) - NSMidY(anchor)));
}

static NSComparisonResult GACompareGlyphLineDistances(NSPoint a, NSPoint b) {
    if (a.x != b.x) return a.x < b.x ? NSOrderedAscending : NSOrderedDescending;
    if (a.y != b.y) return a.y < b.y ? NSOrderedAscending : NSOrderedDescending;
    return NSOrderedSame;
}

#pragma mark - Display copy

/// Only these group fields affect the native display copy and source mapping.
/// Copy their values so in-place changes cannot make an old snapshot appear equal.
static NSArray *GAMultiGroupIdentity(NSArray<GACharacterGroup *> *groups) {
    NSMutableArray *identity = [NSMutableArray arrayWithCapacity:groups.count * 7];
    for (GACharacterGroup *group in groups) {
        NSRange range = group.textRange;
        [identity addObject:@(range.location)];
        [identity addObject:@(range.length)];
        [identity addObject:group.text.copy ?: @""];
        [identity addObject:@(group.seeded)];
        [identity addObject:@(group.variants.firstObject.base)];
        [identity addObject:@(group.insertedLigature)];
        [identity addObject:group.variants.firstObject.glyphIDs.copy ?: @[]];
    }
    return identity;
}

static CGFloat GADisplayGlyphAdvance(NSFont *font, CGGlyph glyph, CTFontOrientation orientation) {
    CGSize advance = CGSizeZero;
    CTFontGetAdvancesForGlyphs((__bridge CTFontRef)font, orientation, &glyph, &advance, 1);
    return orientation == kCTFontOrientationVertical ? MAX(advance.width, advance.height) : advance.width;
}

/// Older TextKit versions reject GID 0. Keep native attachment layout, while
/// the shared glyph renderer draws that GID from the current font instance.
@interface GAMissingGlyphAttachment : NSTextAttachment
- (instancetype)initWithFont:(NSFont *)font fontBox:(GAFontBox *)fontBox
                     upright:(BOOL)upright strokeWidth:(CGFloat)stroke;
- (BOOL)updateNativeBaselineOffset:(CGFloat)offset;
@end

@implementation GAMissingGlyphAttachment {
    GAGlyphVariant *_variant;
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
    _variant = [GAGlyphVariant new];
    _variant.fontBox = fontBox;
    _variant.glyphIDs = @[@0];
    _scale = font.pointSize / CTFontGetSize(fontBox.font);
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
    (void)attributes; (void)location; (void)textContainer; (void)proposedLineFragment; (void)position;
    // This attachment supplies its image dynamically rather than through -image.
    return self.bounds;
}

- (NSImage *)imageForBounds:(CGRect)bounds attributes:(NSDictionary<NSAttributedStringKey, id> *)attributes
                  location:(id<NSTextLocation>)location textContainer:(NSTextContainer *)textContainer {
    (void)location; (void)textContainer;
    GAGlyphVariant *variant = _variant;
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
    return [NSImage imageWithSize:bounds.size flipped:NO drawingHandler:^BOOL(NSRect rect) {
        (void)rect;
        CGContextRef context = NSGraphicsContext.currentContext.CGContext;
        CGContextSaveGState(context);
        CGContextTranslateCTM(context, x, y);
        if (upright) CGContextRotateCTM(context, M_PI_2);
        CGContextScaleCTM(context, scale, scale);
        CGContextSetTextMatrix(context, CGAffineTransformIdentity);
        CGContextSetFillColorWithColor(context, color.CGColor);
        CGContextSetStrokeColorWithColor(context, color.CGColor);
        CGContextSetTextDrawingMode(context, stroke > 0 ? kCGTextStroke : kCGTextFill);
        CGContextSetLineWidth(context, CTFontGetSize(variant.fontBox.font) * fabs(stroke) / 100);
        GADrawGlyphVariant(variant, context);
        CGContextRestoreGState(context);
        return YES;
    }];
}
@end

/// Replaces a display range and updates its UTF-16 source map.
static void GAReplaceSeedDisplayRange(NSMutableAttributedString *display,
                              NSMutableArray<NSNumber *> *sourceIndices,
                              NSRange sourceRange, NSAttributedString *replacement) {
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
    NSUInteger first = GADisplayIndexForSource(indices, source.location);
    NSUInteger end = GADisplayIndexForSource(indices, NSMaxRange(source));
    return first == end ? NSMakeRange(NSNotFound, 0) : NSMakeRange(first, end - first);
}

#pragma mark - Native TextKit readback

/// Reads native GIDs, preserving composed characters and explicit selections.
static NSArray<GAGlyphLayoutRun *> *GAReadDisplayGlyphRuns(
    NSTextLayoutManager *layout, NSArray<NSNumber *> *sourceIndices,
    NSArray<NSValue *> *atomicRanges, NSString *sourceText, NSString *fontName,
    NSMutableIndexSet *foreignCharacters, BOOL updateAttachmentBaselines,
    BOOL *attachmentsChanged, NSRange displayRange) {
    NSTextContentManager *content = layout.textContentManager;
    id<NSTextLocation> start = content.documentRange.location;
    NSMutableArray *result = [NSMutableArray array];
    id<NSTextLocation> location = displayRange.location == NSNotFound ? nil
        : [content locationFromLocation:start withOffset:displayRange.location];
    [layout enumerateTextLayoutFragmentsFromLocation:location
                                            options:0
                                        usingBlock:^BOOL(NSTextLayoutFragment *fragment) {
        NSInteger offset = [content offsetFromLocation:start
                                           toLocation:fragment.rangeInElement.location];
        if (offset < 0) return YES;
        if (displayRange.location != NSNotFound && (NSUInteger)offset >= NSMaxRange(displayRange))
            return NO;
        for (NSTextLineFragment *line in fragment.textLineFragments) {
            CTLineRef native = [line respondsToSelector:@selector(lineRef)] ? line.lineRef : NULL;
            if (!native || !line.characterRange.length)
                continue;
            NSMutableArray<GAGlyphLayoutRun *> *atoms = [NSMutableArray array];
            NSMutableIndexSet *boundaries =
                [NSMutableIndexSet indexSetWithIndex:NSMaxRange(line.characterRange)];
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
                if (runFont && !missingAttachment) {
                    NSString *runName = CFBridgingRelease(CTFontCopyPostScriptName(runFont));
                    if (![runName isEqualToString:fontName]) {
                        if (offset >= 0 && range.location >= 0 && range.length > 0) {
                            NSRange foreignRange = NSIntersectionRange(
                                NSMakeRange(range.location, range.length), line.characterRange);
                            if (foreignRange.length && offset + NSMaxRange(foreignRange) <= sourceIndices.count) {
                                foreignRange.location += offset;
                                [foreignCharacters addIndexesInRange:foreignRange];
                            }
                        }
                        continue;
                    }
                }
                NSMutableData *glyphData = [NSMutableData dataWithLength:count * sizeof(CGGlyph)];
                NSMutableData *indexData = [NSMutableData dataWithLength:count * sizeof(CFIndex)];
                CGGlyph *glyphs = glyphData.mutableBytes;
                CFIndex *indices = indexData.mutableBytes;
                CTRunGetGlyphs(run, CFRangeMake(0, 0), glyphs);
                CTRunGetStringIndices(run, CFRangeMake(0, 0), indices);
                for (CFIndex i = 0; i < count;) {
                    NSUInteger index = (NSUInteger)indices[i];
                    NSMutableArray *ids = [NSMutableArray array];
                    do {
                        [ids addObject:missingAttachment ? @0 : @(glyphs[i])];
                        i++;
                    } while (i < count && (NSUInteger)indices[i] == index);
                    if (!NSLocationInRange(index, line.characterRange) ||
                        index >= sourceIndices.count || (NSUInteger)offset >= sourceIndices.count - index)
                        continue;
                    [boundaries addIndex:index];
                    if (sourceIndices[(NSUInteger)offset + index].unsignedIntegerValue == NSNotFound)
                        continue;
                    GAGlyphLayoutRun *hit = [GAGlyphLayoutRun new];
                    hit.range = NSMakeRange(index, 0);
                    hit.glyphIDs = ids;
                    hit.missing = ids.count == 1 && [ids.firstObject isEqual:@0];
                    [atoms addObject:hit];
                }
            }
            // Logical boundaries define source spans; keep native glyph order.
            for (GAGlyphLayoutRun *hit in atoms) {
                NSUInteger index = hit.range.location;
                hit.range = NSMakeRange((NSUInteger)offset + index,
                                       [boundaries indexGreaterThanIndex:index] - index);
                [result addObject:hit];
            }
        }
        return YES;
    }];
    return GAMapDisplayRunsToSource(result, sourceIndices, atomicRanges, sourceText);
}

#pragma mark - View

@interface GAMultiGlyphView () <GAPrimaryClickOwner>
@property(nonatomic, strong) GAGlyphInteraction *interaction;
- (nullable GAGlyphLayoutRun *)glyphHitAtPoint:(NSPoint)point;
- (BOOL)getRect:(NSRect *)rect forGlyphHit:(GAGlyphLayoutRun *)hit atPoint:(NSPoint)point;
@property (nonatomic, strong) GAMultiTextView *textView;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) NSArray<NSNumber *> *displaySourceIndices;
@property(nonatomic, copy) NSArray *displayGroupIdentity;
@property (nonatomic, copy, readonly) NSArray<GACharacterGroup *> *groups;
@property(nonatomic, copy) NSArray<GAGlyphLayoutRun *> *glyphHits;
@property (nonatomic) NSSize pageContentSize;
@property(nonatomic) CGFloat naturalFirstBaseline;
@property(nonatomic) BOOL hasNaturalFirstBaseline;
@property(nonatomic) GAFirstBaselineMetrics naturalBaselineMetrics;
@property(nonatomic, strong) NSFont *displayFont;
@property(nonatomic, strong) NSFont *sourceGlyphFont;
@property(nonatomic, strong) NSFont *sourceGlyphBaseFont;
@property(nonatomic, strong) NSFont *baselineMetricsFont;
@property(nonatomic, strong) NSColor *displayForegroundColor;
@property(nonatomic) BOOL layoutPending;
@property(nonatomic) BOOL pinchHasPair;
@property(nonatomic) GAMagnificationControl pinchCandidate;
@property(nonatomic) GAMagnificationControl magnificationControl;
@end

@implementation GAMultiGlyphView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _previewColors = [GAPreviewColors new];
        _sideInsetFraction = GABoundingBoxDefaultSideInsetFraction;
        _showsMetrics = YES;
        _textScale = 1.0;
        _layoutActive = YES;
        _lineHeightMultiple = 1.0;
        _baseWritingDirection = NSWritingDirectionNatural;
        _typesettingLanguage = @"";
        self.allowedTouchTypes = NSTouchTypeMaskIndirect;
        self.wantsRestingTouches = YES;
        _featureSettings = @[];

        GAMultiTextView *textView = GACreateMultiTextView();
        self.textView = textView;
        [self addSubview:textView];
        _interaction = [[GAGlyphInteraction alloc] initWithView:self];
        _interaction.pressEnabled = NO;
        __weak typeof(self) weakSelf = self;
        _interaction.hasGlyphAtPoint = ^BOOL(NSPoint point) { return [weakSelf glyphHitAtPoint:point] != nil; };
        _interaction.onClick = ^(NSPoint point, BOOL doubleClick) {
            GAMultiGlyphView *view = weakSelf;
            GAGlyphLayoutRun *hit = [view glyphHitAtPoint:point];
            if (view.onPrimaryClick) view.onPrimaryClick(view);
            if (hit && view.onGlyphSelected)
                view.onGlyphSelected(hit.glyphIDs, hit.range, hit.leadingGlyphIDs, hit.leadingRange, doubleClick);
        };
        _interaction.onPress = ^(NSPoint point) {
            GAMultiGlyphView *view = weakSelf;
            GAGlyphLayoutRun *hit = [view glyphHitAtPoint:point];
            NSRect rect;
            if (hit && view.onGlyphPressed && [view getRect:&rect forGlyphHit:hit atPoint:point])
                view.onGlyphPressed(hit, rect, view);
        };
        _interaction.onDismiss = ^{ if (weakSelf.onDismissGlyphPopover) weakSelf.onDismissGlyphPopover(); };

        GAMultiMagnificationGestureRecognizer *magnification =
            [[GAMultiMagnificationGestureRecognizer alloc] initWithTarget:self
                                                               action:@selector(handleMagnification:)];
        magnification.glyphView = self;
        _interaction.magnificationGesture = magnification;
    }
    return self;
}

- (BOOL)isOpaque {
    return YES;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    return YES;
}

#pragma mark - State

- (void)setLayoutActive:(BOOL)active {
    if (_layoutActive == active) return;
    _layoutActive = active;
    if (active && self.layoutPending) [self rebuildLayout];
}

- (void)setDocument:(GAFontDocument *)document {
    // A window keeps its font; variation changes invalidate the baseline only
    // when the applied display font's native baseline metrics change.
    if (_document.fontBox != document.fontBox) self.displayFont = nil;
    _document = document;
    self.sourceGlyphFont = nil;
    [self rebuildLayout];
}

- (void)setText:(NSString *)text groups:(NSArray<GACharacterGroup *> *)groups {
    NSArray *identity = GAMultiGroupIdentity(groups);
    BOOL unchanged = [_text isEqualToString:text] &&
        [self.displayGroupIdentity isEqualToArray:identity];
    _text = [text copy];
    _groups = [groups copy] ?: @[];
    self.displayGroupIdentity = identity;
    if (!unchanged) [self rebuildLayout];
}

- (void)setSideInsetFraction:(CGFloat)sideInsetFraction {
    CGFloat clamped = GAClampSideInsetFraction(sideInsetFraction);
    if (fabs(clamped - _sideInsetFraction) < 1e-9) {
        return;
    }
    GAPreserveScrollPosition(self.enclosingScrollView, ^{
        self->_sideInsetFraction = clamped;
        [self rebuildLayout];
        if (self.onSideInsetFractionChanged) {
            self.onSideInsetFractionChanged(clamped);
        }
    });
}

- (void)setShowsMetrics:(BOOL)showsMetrics {
    _showsMetrics = showsMetrics;
    [self setNeedsDisplay:YES];
}

- (void)setUnderlined:(BOOL)enabled {
    if (_underlined == enabled) return;
    _underlined = enabled;
    [self rebuildLayout];
}

- (void)setStruckThrough:(BOOL)enabled {
    if (_struckThrough == enabled) return;
    _struckThrough = enabled;
    [self rebuildLayout];
}

- (void)setOutlined:(BOOL)enabled {
    if (_outlined == enabled) return;
    _outlined = enabled;
    [self rebuildLayout];
}

- (void)setBaseWritingDirection:(NSWritingDirection)direction {
    if (_baseWritingDirection == direction) return;
    _baseWritingDirection = direction;
    [self rebuildLayout];
}

- (void)setTypesettingLanguage:(NSString *)language {
    if ([_typesettingLanguage isEqualToString:language]) return;
    _typesettingLanguage = language.copy;
    [self rebuildLayout];
}

- (void)resetLayoutScale {
    CGFloat defaultInset = GABoundingBoxDefaultSideInsetFraction;
    BOOL insetChanged = fabs(_sideInsetFraction - defaultInset) >= 1e-9;
    if (!insetChanged && fabs(_textScale - 1.0) < 1e-9 && fabs(_lineHeightMultiple - 1.0) < 1e-9) return;
    GAPreserveScrollPosition(self.enclosingScrollView, ^{
        if (fabs(self->_textScale - 1.0) >= 1e-9) {
            self.hasNaturalFirstBaseline = NO;
            self.displayFont = nil;
        }
        self->_textScale = 1.0;
        self->_lineHeightMultiple = 1.0;
        self->_sideInsetFraction = defaultInset;
        [self rebuildLayout];
        if (insetChanged && self.onSideInsetFractionChanged)
            self.onSideInsetFractionChanged(defaultInset);
    });
}

- (void)setTextScale:(CGFloat)textScale {
    CGFloat clamped = GAMultiClampTextScale(textScale);
    if (fabs(clamped - _textScale) < 1e-9) return;
    GAPreserveScrollPosition(self.enclosingScrollView, ^{
        self->_textScale = clamped;
        self.displayFont = nil;
        self.hasNaturalFirstBaseline = NO;
        [self rebuildLayout];
    });
}

- (void)setTextAlignment:(NSTextAlignment)textAlignment {
    if (_textAlignment == textAlignment) {
        return;
    }
    _textAlignment = textAlignment;
    [self rebuildLayout];
}

- (void)setLineHeightMultiple:(CGFloat)multiple {
    CGFloat maximum = GAGlyphZoomStep10;
    multiple = MIN(maximum, MAX(1.0 / maximum, multiple));
    if (fabs(_lineHeightMultiple - multiple) < 1e-9) return;
    GAPreserveScrollPosition(self.enclosingScrollView, ^{
        self->_lineHeightMultiple = multiple;
        [self rebuildLayout];
    });
}

- (void)refreshPreviewColors {
    NSColor *color = GAResolvedColor([self.previewColors colorForRole:GAPreviewColorGlyph],
                                    self.effectiveAppearance);
    if (![self.displayForegroundColor isEqual:color]) {
        NSTextStorage *storage = self.textView.textStorage;
        [storage beginEditing];
        [storage enumerateAttribute:NSForegroundColorAttributeName
                            inRange:NSMakeRange(0, storage.length) options:0
                         usingBlock:^(id value, NSRange range, BOOL *stop) {
            (void)stop;
            if (value) [storage addAttribute:NSForegroundColorAttributeName value:color range:range];
        }];
        [storage endEditing];
        self.displayForegroundColor = color;
    }
    self.textView.needsDisplay = YES;
    self.needsDisplay = YES;
}

- (void)setFeatureSettings:(NSArray<NSDictionary *> *)settings {
    if ([_featureSettings isEqualToArray:settings]) return;
    _featureSettings = settings.copy;
    self.displayFont = nil;
    [self rebuildLayout];
}

- (void)setVertical:(BOOL)vertical {
    if (_vertical == vertical) {
        return;
    }
    _vertical = vertical;
    self.hasNaturalFirstBaseline = NO;
    [self rebuildLayout];
}

- (void)setViewportSize:(NSSize)viewportSize toolbarTopInset:(CGFloat)toolbarTopInset {
    if (NSEqualSizes(_viewportSize, viewportSize) && _toolbarTopInset == toolbarTopInset) return;
    NSSize previousPage = self.pageArea.size;
    _viewportSize = viewportSize;
    _toolbarTopInset = toolbarTopInset;
    NSSize page = self.pageArea.size;
    BOOL wrappingChanged = self.vertical ? previousPage.height != page.height
                                         : previousPage.width != page.width;
    if (wrappingChanged || !self.layoutActive || self.layoutPending || self.textView.hidden ||
        viewportSize.width < 1 || viewportSize.height < 1) {
        [self rebuildLayout];
    } else {
        [self updateTextContainerInset];
        self.needsDisplay = YES;
        if (self.onContentSizeChanged) self.onContentSizeChanged();
        [self positionTextView];
    }
}

- (void)zoomTextIn {
    self.textScale *= GAGlyphZoomStep;
}

- (void)zoomTextOut {
    self.textScale /= GAGlyphZoomStep;
}

- (void)viewDidMoveToSuperview {
    [super viewDidMoveToSuperview];
    [self.interaction viewDidMoveToSuperview];
}

- (void)readPinchTouches:(NSEvent *)event {
    NSView *touchView = event.type == NSEventTypeDirectTouch ? nil : self;
    NSArray<NSTouch *> *touches = [[event touchesMatchingPhase:NSTouchPhaseTouching inView:touchView] allObjects];
    self.pinchHasPair = touches.count == 2;
    if (!self.pinchHasPair) return;
    NSTouch *a = touches[0], *b = touches[1];
    self.pinchHasPair = a.type == b.type;
    if (!self.pinchHasPair) return;
    CGFloat dx, dy;
    if (a.type == NSTouchTypeDirect) {
        NSPoint first = [a locationInView:self], second = [b locationInView:self];
        dx = fabs(first.x - second.x);
        dy = fabs(first.y - second.y);
    } else {
        self.pinchHasPair = [a.device isEqual:b.device];
        if (!self.pinchHasPair) return;
        dx = fabs(a.normalizedPosition.x - b.normalizedPosition.x) * a.deviceSize.width;
        dy = fabs(a.normalizedPosition.y - b.normalizedPosition.y) * a.deviceSize.height;
    }
    self.pinchHasPair = dx > 0 || dy > 0;
    if (!self.pinchHasPair) return;
    CGFloat angle = atan2(dy, dx) * 180.0 / M_PI;
    self.pinchCandidate = angle <= 35 ? GAMagnificationBoundingBox
        : angle >= 75 ? GAMagnificationLineHeight : GAMagnificationText;
}

- (void)touchesBeganWithEvent:(NSEvent *)event { [self readPinchTouches:event]; }
- (void)touchesMovedWithEvent:(NSEvent *)event { [self readPinchTouches:event]; }
- (void)touchesEndedWithEvent:(NSEvent *)event { [self readPinchTouches:event]; }
- (void)touchesCancelledWithEvent:(NSEvent *)event {
    (void)event;
    self.pinchHasPair = NO;
}

- (void)handleMagnification:(GAMagnificationGestureRecognizer *)recognizer {
    if (recognizer.state == NSGestureRecognizerStateBegan) {
        self.magnificationControl = self.pinchHasPair ? self.pinchCandidate : GAMagnificationText;
        // Keep the physical angle bands; exchange only the vertical-writing actions.
        if (self.vertical && self.magnificationControl != GAMagnificationText)
            self.magnificationControl = self.magnificationControl == GAMagnificationBoundingBox
                ? GAMagnificationLineHeight : GAMagnificationBoundingBox;
    }
    if (recognizer.state == NSGestureRecognizerStateBegan ||
        recognizer.state == NSGestureRecognizerStateChanged) {
        CGFloat scale = [recognizer consumeScaleWithTrackpadSensitivity:0.8];
        switch (self.magnificationControl) {
            case GAMagnificationBoundingBox:
                self.sideInsetFraction = 0.5 * (1.0 - GABoundingBoxPageFractionForScale(
                    1.0 - 2.0 * self.sideInsetFraction, scale));
                break;
            case GAMagnificationLineHeight:
                self.lineHeightMultiple *= scale;
                break;
            case GAMagnificationText:
                self.textScale *= scale;
                break;
        }
    }
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self refreshPreviewColors];
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self positionTextView];
}

#pragma mark - Layout

- (void)updateTextContainerInset {
    // The horizontal frame includes the page inset; the rotated vertical
    // frame stays on the page so that its container origin remains aligned.
    NSPoint inset = [self pageArea].origin;
    self.textView.textContainerInset = self.vertical
        ? NSZeroSize : NSMakeSize(inset.x, inset.y);
}

- (CGGlyph)glyphForCharacter:(unichar)character font:(NSFont *)font {
    CGGlyph glyph = 0;
    return CTFontGetGlyphsForCharacters((__bridge CTFontRef)font,
                                       &character, &glyph, 1) ? glyph : 0;
}

- (BOOL)glyphIsFullWidth:(CGGlyph)glyph font:(NSFont *)font {
    CGFloat advance = GADisplayGlyphAdvance(font, glyph, kCTFontOrientationHorizontal);
    if (advance <= 0.01) {
        return NO;
    }
    if (fabs(advance - font.pointSize) < 0.01) {
        return YES;
    }
    CGGlyph ideographGlyph = [self glyphForCharacter:0x5B57 font:font];  // 字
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
- (nullable NSString *)replacementBaseForOriginal:(NSString *)original
                                            glyph:(CGGlyph)glyph
                                             font:(NSFont *)font {
    NSUInteger length = original.length;
    if (!self.vertical || length == 0 || length > 2) return nil;

    uint32_t scalar;
    NSRange scalarRange = GAUnicodeScalarRangeAtIndex(original, 0, &scalar);
    if (scalarRange.length != length || (scalar >= 0xD800 && scalar <= 0xDFFF)) return nil;
    BOOL rotated = GAVerticalScalarRotates(scalar);
    BOOL fullWidth = [self glyphIsFullWidth:glyph font:font];
    if (rotated && fullWidth && [self glyphForCharacter:0x5B57 font:font] != 0) {
        return @"字";
    }
    if (!rotated && !fullWidth && [self glyphForCharacter:0x41 font:font] != 0) {
        return @"A";
    }
    return nil;
}

/// A source glyph explicitly chosen by the user must not be substituted again.
/// Preserve native shaping elsewhere, and leave literal/nonbase replacements
/// on their existing path. Use the font's actual substitution tags rather than
/// assuming a fixed collection of OpenType features.
- (NSFont *)fontForExplicitSourceGlyph:(NSFont *)font {
    if (self.sourceGlyphFont && self.sourceGlyphBaseFont == font) return self.sourceGlyphFont;
    NSMutableArray *settings = [NSMutableArray arrayWithArray:@[
        @{(__bridge NSString *)kCTFontFeatureTypeIdentifierKey:@(kAllTypographicFeaturesType),
          (__bridge NSString *)kCTFontFeatureSelectorIdentifierKey:@(kAllTypeFeaturesOffSelector)},
        @{(__bridge NSString *)kCTFontFeatureTypeIdentifierKey:@(kCursiveConnectionType),
          (__bridge NSString *)kCTFontFeatureSelectorIdentifierKey:@(kUnconnectedSelector)},
    ]];
    for (NSString *tag in self.document.glyphFeatureTags) {
        if (tag.length == 4) [settings addObject:@{
            (__bridge NSString *)kCTFontOpenTypeFeatureTag:tag,
            (__bridge NSString *)kCTFontOpenTypeFeatureValue:@0}];
    }
    CTFontDescriptorRef descriptor = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)@{
        (__bridge NSString *)kCTFontFeatureSettingsAttribute:settings});
    self.sourceGlyphFont = CFBridgingRelease(CTFontCreateCopyWithAttributes((__bridge CTFontRef)font, 0, NULL, descriptor));
    CFRelease(descriptor);
    self.sourceGlyphBaseFont = font;
    return self.sourceGlyphFont;
}

/// Builds fixed-GID display text without changing the user's source text.
- (nullable NSAttributedString *)displayStringForGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
                                     baseString:(NSString *)baseString font:(NSFont *)font
                                     attributes:(NSDictionary<NSAttributedStringKey, id> *)attributes {
    NSMutableAttributedString *result = [[NSMutableAttributedString alloc] init];
    for (NSNumber *number in glyphIDs) {
        CGGlyph glyph = number.unsignedShortValue;
        NSString *base = [self replacementBaseForOriginal:baseString glyph:glyph font:font] ?: baseString;
        NSMutableAttributedString *component;
        if (glyph == 0 && NSProcessInfo.processInfo.operatingSystemVersion.majorVersion < 15) {
            uint32_t scalar = 0;
            if (base.length) GAUnicodeScalarRangeAtIndex(base, 0, &scalar);
            GAMissingGlyphAttachment *attachment = [[GAMissingGlyphAttachment alloc]
                initWithFont:font fontBox:self.document.fontBox
                upright:self.vertical && !GAVerticalScalarRotates(scalar)
                strokeWidth:[attributes[NSStrokeWidthAttributeName] doubleValue]];
            component = [[NSMutableAttributedString alloc] initWithString:@"\uFFFC" attributes:attributes];
            [component addAttribute:NSAttachmentAttributeName value:attachment range:NSMakeRange(0, 1)];
            // Otherwise old TextKit rotates the attachment run's position, but
            // draws its image without that transform, overlapping preceding text.
            if (self.vertical) [component addAttribute:NSVerticalGlyphFormAttributeName value:@NO range:NSMakeRange(0, 1)];
        } else {
            NSGlyphInfo *info;
            if (glyph == 0) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
                info = [NSGlyphInfo glyphInfoWithCharacterIdentifier:0
                    collection:NSIdentityMappingCharacterCollection baseString:base];
#pragma clang diagnostic pop
            } else {
                info = [NSGlyphInfo glyphInfoWithCGGlyph:glyph forFont:font baseString:base];
            }
            if (!info) return nil;
            component = [[NSMutableAttributedString alloc] initWithString:base attributes:attributes];
            [component addAttribute:NSGlyphInfoAttributeName value:info range:NSMakeRange(0, component.length)];
        }
        [result appendAttributedString:component];
    }
    return result;
}

// The caller excludes explicit seeds and inserted ligature groups.
- (nullable NSNumber *)verticalQuoteGlyphForGroup:(GACharacterGroup *)group
                                             font:(NSFont *)font {
    // A manually seeded quote must not override a native vertical-forms Off.
    for (NSDictionary *setting in self.featureSettings) {
        NSNumber *type = setting[(__bridge NSString *)kCTFontFeatureTypeIdentifierKey];
        NSNumber *selector = setting[(__bridge NSString *)kCTFontFeatureSelectorIdentifierKey];
        NSString *tag = setting[(__bridge NSString *)kCTFontOpenTypeFeatureTag];
        NSNumber *value = setting[(__bridge NSString *)kCTFontOpenTypeFeatureValue];
        if ((type && type.integerValue == kVerticalSubstitutionType && selector.integerValue == kSubstituteVerticalFormsOffSelector) ||
            (([tag isEqualToString:@"vert"] || [tag isEqualToString:@"vrt2"]) && value && !value.boolValue)) return nil;
    }
    if (!self.vertical || group.text.length != 1) {
        return nil;
    }
    unichar quote = [group.text characterAtIndex:0];
    BOOL opening = quote == 0x2018 || quote == 0x201C;
    BOOL closing = quote == 0x2019 || quote == 0x201D;
    if (!opening && !closing) {
        return nil;
    }
    GAGlyphVariant *variant = group.variants.firstObject;
    NSNumber *baseGlyph = variant.glyphIDs.firstObject;
    if (baseGlyph.unsignedShortValue == 0) {
        return nil;
    }
    NSNumber *vertical = [self.document
        verticalSubstituteForGlyph:(CGGlyph)baseGlyph.unsignedShortValue];
    if (vertical.unsignedShortValue == 0 ||
        vertical.unsignedShortValue == baseGlyph.unsignedShortValue) {
        return nil;
    }
    // Do not replace a glyph that is already the encoded vertical presentation
    // form for this quote: U+FE41/U+FE43 for ‘/“, U+FE42/U+FE44 for ’/”.
    unichar presentation = opening ? 0xFE41 : 0xFE42;
    unichar whitePresentation = opening ? 0xFE43 : 0xFE44;
    CGGlyph verticalGlyph = (CGGlyph)vertical.unsignedShortValue;
    if ([self glyphForCharacter:presentation font:font] == verticalGlyph ||
        [self glyphForCharacter:whitePresentation font:font] == verticalGlyph) {
        return nil;
    }
    return vertical;
}

- (BOOL)groupHasVisibleRange:(GACharacterGroup *)group inLength:(NSUInteger)length {
    if (group.insertedLigature) {
        return NO;
    }
    NSRange range = group.textRange;
    return range.location != NSNotFound && range.length > 0 &&
           NSMaxRange(range) <= length;
}

/// TextKit silently ignores a lone variation selector instead of producing a
/// foreign run. The query already identifies its missing nominal glyph.
static BOOL GAGroupNeedsFixedGlyphDisplay(GACharacterGroup *group, NSString *text) {
    if (group.seeded) return YES;
    if (![group.variants.firstObject.glyphIDs containsObject:@0] ||
        group.textRange.location >= text.length) return NO;
    NSString *cluster = [text substringWithRange:
        [text rangeOfComposedCharacterSequenceAtIndex:group.textRange.location]];
    static NSRegularExpression *selectors;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        selectors = [NSRegularExpression regularExpressionWithPattern:
            @"\\A\\p{Variation_Selector}+\\z" options:0 error:NULL];
    });
    return [selectors firstMatchInString:cluster options:0 range:NSMakeRange(0, cluster.length)] != nil;
}

- (NSMutableAttributedString *)displayAttributedStringForFont:(NSFont *)font
                                                sourceIndices:(NSMutableArray<NSNumber *> *)sourceIndices
                                               hasFixedGroups:(BOOL)hasFixedGroups {
    NSMutableParagraphStyle *paragraph = [[NSMutableParagraphStyle alloc] init];
    paragraph.alignment = self.textAlignment;
    paragraph.baseWritingDirection = self.baseWritingDirection;
    paragraph.lineHeightMultiple = self.lineHeightMultiple;
    self.displayForegroundColor =
        GAResolvedColor([self.previewColors colorForRole:GAPreviewColorGlyph], self.effectiveAppearance);
    NSMutableDictionary<NSAttributedStringKey, id> *attributes = [@{
        NSFontAttributeName : font,
        NSForegroundColorAttributeName : self.displayForegroundColor,
        NSParagraphStyleAttributeName : paragraph,
    } mutableCopy];
    if (self.underlined) attributes[NSUnderlineStyleAttributeName] = @(NSUnderlineStyleSingle);
    if (self.struckThrough) attributes[NSStrikethroughStyleAttributeName] = @(NSUnderlineStyleSingle);
    if (self.outlined) attributes[NSStrokeWidthAttributeName] = @3;
    if (self.typesettingLanguage.length)
        attributes[(__bridge NSString *)kCTLanguageAttributeName] = self.typesettingLanguage;

    NSMutableAttributedString *display =
        [[NSMutableAttributedString alloc] initWithString:self.text attributes:attributes];
    for (NSUInteger i = 0; i < self.text.length; i++)
        [sourceIndices addObject:@(i)];
    if (!self.vertical && !hasFixedGroups) return display;

    // Descending replacements leave earlier source ranges valid even when a
    // multiple substitution expands one source character into several glyphs.
    NSArray *ordered = [self.groups
        sortedArrayUsingComparator:^NSComparisonResult(GACharacterGroup *a, GACharacterGroup *b) {
          return a.textRange.location > b.textRange.location   ? NSOrderedAscending
                 : a.textRange.location < b.textRange.location ? NSOrderedDescending
                                                               : NSOrderedSame;
        }];
    BOOL horizontal = !self.vertical;
    NSDictionary *sourceGlyphAttributes = nil;
    for (GACharacterGroup *group in ordered) {
        BOOL fixed = GAGroupNeedsFixedGlyphDisplay(group, self.text);
        if (horizontal && !fixed) continue;
        if (![self groupHasVisibleRange:group inLength:self.text.length]) {
            continue;
        }
        GAGlyphVariant *variant = group.variants.firstObject;
        if (variant.glyphIDs.count == 0) {
            continue;
        }
        NSArray<NSNumber *> *glyphIDs = variant.glyphIDs;
        NSString *base = [self.text substringWithRange:group.textRange];
        if (fixed) {
            if (glyphIDs.count > 1)
                base = [base substringWithRange:[base rangeOfComposedCharacterSequenceAtIndex:0]];
        } else {
            NSNumber *vertical = [self verticalQuoteGlyphForGroup:group font:font];
            if (!vertical)
                continue;
            glyphIDs = @[vertical];
        }
        // Only display-only base selections retain the base flag in multiGroups.
        NSDictionary *glyphAttributes = attributes;
        if (fixed && variant.isBase) {
            if (!sourceGlyphAttributes) {
                NSMutableDictionary *sourceAttributes = [attributes mutableCopy];
                sourceAttributes[NSFontAttributeName] = [self fontForExplicitSourceGlyph:font];
                sourceGlyphAttributes = sourceAttributes;
            }
            glyphAttributes = sourceGlyphAttributes;
        }
        NSFont *glyphFont = glyphAttributes[NSFontAttributeName];
        NSAttributedString *replacement = [self displayStringForGlyphIDs:glyphIDs baseString:base
            font:glyphFont attributes:glyphAttributes];
        if (replacement)
            GAReplaceSeedDisplayRange(display, sourceIndices, group.textRange, replacement);
    }
    return display;
}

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

/// Retry selectors/joiners first, then repair only the missing components of a
/// foreign cluster. Supported components retain native shaping on that retry.
static NSDictionary<NSValue *, NSNumber *> *GAForeignGlyphsToReplace(
    NSAttributedString *display, NSIndexSet *foreign, NSFont *font, NSMutableIndexSet *controls) {
    NSMutableDictionary<NSValue *, NSNumber *> *glyphs = [NSMutableDictionary dictionary];
    NSString *text = display.string;
    __block BOOL hasMissing = NO;
    [foreign enumerateRangesUsingBlock:^(NSRange range, BOOL *stop) {
        (void)stop;
        for (NSUInteger i = range.location; i < NSMaxRange(range);) {
            NSRange fixedRange;
            NSGlyphInfo *fixed = [display attribute:NSGlyphInfoAttributeName atIndex:i effectiveRange:&fixedRange];
            uint32_t scalar;
            NSRange source = GAUnicodeScalarRangeAtIndex(text, i, &scalar);
            i = NSMaxRange(source);
            if (!fixed) {
                if (scalar == 0xFE0E || scalar == 0xFE0F || scalar == 0x200D)
                    [controls addIndexesInRange:source];
                if (scalar <= 0xFFFF && GAIsTextLayoutControl((unichar)scalar)) continue;
                if (GAIsAttachedIgnorable(text, source)) continue;
            } else {
                source = fixedRange;
                i = NSMaxRange(source);
                // GID 0 is the final repair, not another request to retry it.
                if (fixed.glyphID == 0) continue;
            }
            unichar units[2];
            CGGlyph nominal[2] = {0, 0};
            if (!fixed) {
                [text getCharacters:units range:source];
                CTFontGetGlyphsForCharacters((__bridge CTFontRef)font, units, nominal, source.length);
            }
            glyphs[[NSValue valueWithRange:source]] = @(nominal[0]);
            hasMissing = hasMissing || nominal[0] == 0;
        }
    }];
    if (hasMissing) {
        for (NSValue *range in glyphs.allKeys)
            if (glyphs[range].unsignedShortValue) [glyphs removeObjectForKey:range];
    }
    return glyphs;
}

- (CGFloat)lineStride {
    if (self.textView.hidden) return 0;
    __block BOOL hasFirst = NO;
    __block CGFloat first = 0, stride = 0, height = 0;
    NSTextLayoutManager *layout = self.textView.textLayoutManager;
    [layout enumerateTextLayoutFragmentsFromLocation:layout.documentRange.location options:0
        usingBlock:^BOOL(NSTextLayoutFragment *fragment) {
            for (NSTextLineFragment *line in fragment.textLineFragments) {
                if (!line.characterRange.length) continue;
                CGFloat baseline = NSMinY(fragment.layoutFragmentFrame) +
                    NSMinY(line.typographicBounds) + line.glyphOrigin.y;
                if (hasFirst) {
                    stride = fabs(baseline - first);
                    if (stride > 0) return NO;
                } else {
                    first = baseline;
                    height = NSHeight(line.typographicBounds);
                    hasFirst = YES;
                }
            }
            return YES;
        }];
    return stride > 0 ? stride : height;
}

- (void)updateFirstBaselineOffsetForFont:(NSFont *)font {
    CGFloat baseline = 0;
    NSTextLineFragment *line = GAFirstLineBaseline(self.textView.textLayoutManager, &baseline);
    if (!line) return;
    __block GAFirstBaselineMetrics metrics = self.naturalBaselineMetrics;
    if (!self.hasNaturalFirstBaseline || self.baselineMetricsFont != font)
        metrics = GAReadFirstBaselineMetrics((__bridge CTFontRef)font, self.vertical);
    metrics.attachmentTop = metrics.attachmentBottom = 0;
    [line.attributedString enumerateAttribute:NSAttachmentAttributeName inRange:line.characterRange options:0
        usingBlock:^(GAMissingGlyphAttachment *attachment, NSRange range, BOOL *stop) {
            (void)range; (void)stop;
            if (![attachment isKindOfClass:GAMissingGlyphAttachment.class]) return;
            metrics.attachmentTop = MAX(metrics.attachmentTop, CGRectGetMaxY(attachment.bounds));
            metrics.attachmentBottom = MAX(metrics.attachmentBottom, -CGRectGetMinY(attachment.bounds));
        }];
    GAFirstBaselineMetrics previous = self.naturalBaselineMetrics;
    if (metrics.ascent != previous.ascent || metrics.descent != previous.descent ||
        metrics.verticalAscent != previous.verticalAscent ||
        metrics.attachmentTop != previous.attachmentTop || metrics.attachmentBottom != previous.attachmentBottom)
        self.hasNaturalFirstBaseline = NO;
    if (self.hasNaturalFirstBaseline && self.lineHeightMultiple == 1.0) {
        self.baselineMetricsFont = font;
        return;
    }
    if (!self.hasNaturalFirstBaseline) {
        if (self.lineHeightMultiple == 1.0) {
            self.naturalFirstBaseline = baseline;
        } else {
            if (!line.characterRange.length) return;
            GAMultiTextView *reference = GACreateNaturalLineReference(self.textView, line);
            CGFloat naturalBaseline = 0;
            if (!GAFirstLineBaseline(reference.textLayoutManager, &naturalBaseline)) return;
            self.naturalFirstBaseline = naturalBaseline;
        }
        self.naturalBaselineMetrics = metrics;
        self.hasNaturalFirstBaseline = YES;
    }
    self.baselineMetricsFont = font;
    self.textView.firstBaselineOffset = baseline - self.naturalFirstBaseline;
}

/// Rebuilds display text and source mapping, replaces native textStorage, and
/// lays out and repairs native fragments before returning source-mapped runs.
/// Retains full text context; sourceRange.location == NSNotFound requests full
/// layout, otherwise only fragments covering that source range are requested.
/// Optionally returns the display-to-source map through displayIndices.
/// Does not publish glyphHits, page geometry or baseline metrics, or clear
/// layoutPending. rebuildLayout publishes complete results; hidden partial
/// queries leave those states intact so later activation still lays out fully.
- (NSArray<GAGlyphLayoutRun *> *)layoutAndReadNativeGlyphRunsForFont:(NSFont *)font
                                                    sourceRange:(NSRange)sourceRange
                                                 displayIndices:(NSArray<NSNumber *> **)displayIndices {
    NSSize page = self.pageArea.size;
    CGFloat lineLength = self.vertical ? page.height : page.width;
    [self updateTextContainerInset];
    [self.textView setLayoutOrientation:self.vertical
        ? NSTextLayoutOrientationVertical
        : NSTextLayoutOrientationHorizontal];
    self.textView.textContainer.containerSize = NSMakeSize(lineLength, 0);
    NSMutableArray *atomic = [NSMutableArray array];
    BOOL hasFixedGroups = NO;
    for (GACharacterGroup *group in self.groups) {
        BOOL fixed = GAGroupNeedsFixedGlyphDisplay(group, self.text);
        hasFixedGroups = hasFixedGroups || fixed;
        if (fixed || [group.variants.firstObject.glyphIDs containsObject:@0])
            [atomic addObject:[NSValue valueWithRange:group.textRange]];
    }

    NSMutableArray<NSNumber *> *sourceIndices = [NSMutableArray arrayWithCapacity:self.text.length];
    NSMutableAttributedString *display = [self displayAttributedStringForFont:font
                                                               sourceIndices:sourceIndices
                                                              hasFixedGroups:hasFixedGroups];
    NSString *fontName = CFBridgingRelease(CTFontCopyPostScriptName((__bridge CTFontRef)font));
    NSTextLayoutManager *layout = self.textView.textLayoutManager;
    BOOL partial = sourceRange.location != NSNotFound;
    NSArray<GAGlyphLayoutRun *> *result;
    NSUInteger attachmentBaselinePasses = 0;
    while (YES) {
        self.textView.textStorage.attributedString = display;
        NSRange readRange = NSMakeRange(NSNotFound, 0);
        NSTextRange *layoutRange = layout.documentRange;
        if (partial) {
            readRange = GADisplayRangeForSourceRange(sourceIndices, sourceRange);
            if (readRange.location == NSNotFound) return @[];
            NSTextContentManager *content = layout.textContentManager;
            id<NSTextLocation> start = content.documentRange.location;
            layoutRange = [[NSTextRange alloc]
                initWithLocation:[content locationFromLocation:start withOffset:readRange.location]
                endLocation:[content locationFromLocation:start withOffset:NSMaxRange(readRange)]];
        }
        [layout ensureLayoutForRange:layoutRange];
        NSMutableIndexSet *foreign = [NSMutableIndexSet indexSet];
        BOOL attachmentsChanged = NO;
        NSArray *hits = GAReadDisplayGlyphRuns(layout,
            sourceIndices, atomic, self.text, fontName, foreign,
            !partial && attachmentBaselinePasses < GAMaxAttachmentBaselinePasses,
            &attachmentsChanged, readRange);
        if (attachmentsChanged) {
            attachmentBaselinePasses++;
            continue;
        }
        NSMutableIndexSet *controls = [NSMutableIndexSet indexSet];
        NSDictionary<NSValue *, NSNumber *> *replacements = foreign.count
            ? GAForeignGlyphsToReplace(display, foreign, font, controls) : nil;
        if (controls.count) {
            [controls enumerateRangesWithOptions:NSEnumerationReverse usingBlock:^(NSRange range, BOOL *stop) {
                (void)stop;
                [sourceIndices removeObjectsInRange:range];
                [display deleteCharactersInRange:range];
            }];
            attachmentBaselinePasses = 0;
            continue;
        }
        if (!replacements.count) {
            result = hits;
            break;
        }
        NSArray<NSValue *> *ranges = [replacements.allKeys sortedArrayUsingComparator:
            ^NSComparisonResult(NSValue *a, NSValue *b) {
                return a.rangeValue.location > b.rangeValue.location ? NSOrderedAscending : NSOrderedDescending;
            }];
        BOOL displayChanged = NO;
        for (NSValue *value in ranges) {
            NSRange range = value.rangeValue;
            NSString *base = [display.string substringWithRange:range];
            NSDictionary *attributes = [display attributesAtIndex:range.location effectiveRange:NULL];
            NSMutableDictionary *native = [attributes mutableCopy];
            native[NSFontAttributeName] = font;
            [native removeObjectForKey:NSGlyphInfoAttributeName];
            NSAttributedString *replacement = [self displayStringForGlyphIDs:@[replacements[value]]
                baseString:base font:font attributes:native];
            if (replacement && ![replacement isEqualToAttributedString:
                    [display attributedSubstringFromRange:range]]) {
                GAReplaceSeedDisplayRange(display, sourceIndices, range, replacement);
                displayChanged = YES;
            }
        }
        if (!displayChanged) {
            result = hits;
            break;
        }
        attachmentBaselinePasses = 0;
    }
    if (displayIndices) *displayIndices = sourceIndices;
    return result;
}

- (NSFont *)fontForCurrentLayout {
    if (!(self.document && self.text.length && self.viewportSize.width >= 1 && self.viewportSize.height >= 1))
        return nil;
    if (!self.displayFont)
        self.displayFont = (__bridge_transfer NSFont *)GACopyFontWithFeatureSettings(
            self.document.fontBox.font, GAMultiBaseFontSize * self.textScale, self.featureSettings);
    return self.displayFont;
}

- (void)rebuildLayout {
    self.layoutPending = YES;
    if (!self.layoutActive) return;
    self.layoutPending = NO;
    if (self.onDismissGlyphPopover) self.onDismissGlyphPopover();
    self.glyphHits = @[];
    self.pageContentSize = NSZeroSize;
    self.textView.firstBaselineOffset = 0;
    NSRect area = [self pageArea];
    NSFont *font = [self fontForCurrentLayout];
    NSSize page = font ? area.size : NSZeroSize;
    if (font == nil || page.width < 1 || page.height < 1) {
        self.textView.hidden = YES;
        [self setNeedsDisplay:YES];
        if (self.onContentSizeChanged) {
            self.onContentSizeChanged();
        }
        return;
    }

    NSArray<NSNumber *> *indices;
    self.glyphHits = [self layoutAndReadNativeGlyphRunsForFont:font
        sourceRange:NSMakeRange(NSNotFound, 0) displayIndices:&indices];
    self.displaySourceIndices = indices;

    [self updateFirstBaselineOffsetForFont:font];
    NSRect usage = self.textView.textLayoutManager.usageBoundsForTextContainer;
    CGFloat extent = MAX(1.0, ceil(usage.size.height - self.textView.firstBaselineOffset));
    CGFloat pageWidth = self.vertical ? extent : page.width;
    CGFloat pageHeight = self.vertical ? page.height : extent;
    self.pageContentSize = NSMakeSize(pageWidth, pageHeight);
    self.textView.hidden = NO;
    [self.textView setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
    if (self.onContentSizeChanged) {
        self.onContentSizeChanged();
    }
    [self positionTextView];
}

- (void)positionTextView {
    if (self.textView.hidden || self.pageContentSize.width <= 0.5) {
        return;
    }
    NSRect page = [self pageRect];
    NSPoint inset = [self pageArea].origin;
    if (self.vertical) {
        // Keep vertical clipping on the page; the first-baseline offset is
        // applied separately in the container's rotated coordinates.
        [self.textView setFrame:page];
    } else {
        // Unrotated bounds: expand the frame by the side inset so ink can
        // overhang the page without moving the text container.
        [self.textView setFrame:NSMakeRect(NSMinX(page) - inset.x,
                                           NSMinY(page) - inset.y,
                                           NSWidth(page) + 2 * inset.x,
                                           NSHeight(page) + 2 * inset.y)];
    }
}

#pragma mark - Geometry

- (NSRect)pageArea {
    NSRect viewport = NSMakeRect(0, 0, self.viewportSize.width, self.viewportSize.height);
    NSRect area = GAInsetRectByFraction(viewport, self.sideInsetFraction);
    if (self.vertical) {
        // Keep the bottom margin, and wrap below any toolbar exceeding the top margin.
        CGFloat top = MIN(NSMaxY(area), NSHeight(viewport) - self.toolbarTopInset);
        area.size.height = MAX(0, top - NSMinY(area));
    }
    return area;
}

- (CGFloat)pageVerticalMargin {
    CGFloat centeredMargin =
        (self.viewportSize.height - self.pageContentSize.height) * 0.5;
    return MAX([self pageArea].origin.y, centeredMargin);
}

- (NSSize)documentSize {
    NSSize viewport = self.viewportSize;
    NSPoint inset = [self pageArea].origin;
    NSSize page = self.pageContentSize;
    CGFloat width = self.vertical ? MAX(viewport.width, page.width + 2 * inset.x) : viewport.width;
    CGFloat height;
    if (self.vertical) {
        height = MAX(0, viewport.height - self.toolbarTopInset);
    } else if (self.toolbarTopInset > 0) {
        CGFloat margin = [self pageVerticalMargin];
        height = MAX(viewport.height - self.toolbarTopInset,
                     page.height + margin + MAX(0, margin - self.toolbarTopInset));
    } else {
        height = MAX(viewport.height, page.height + 2 * inset.y);
    }
    return NSMakeSize(width, height);
}

- (NSRect)pageRect {
    NSSize viewport = self.viewportSize;
    NSPoint inset = [self pageArea].origin;
    NSSize page = self.pageContentSize;
    if (page.width <= 0 || page.height <= 0) {
        return NSZeroRect;
    }
    CGFloat y = inset.y;
    if (self.toolbarTopInset > 0) {
        CGFloat topGap = MAX(0, [self pageVerticalMargin] - self.toolbarTopInset);
        y = NSHeight(self.bounds) - page.height - topGap;
    } else if (!self.vertical) {
        y = page.height <= viewport.height ? (NSHeight(self.bounds) - page.height) * 0.5
                                          : NSHeight(self.bounds) - inset.y - page.height;
    }
    if (self.vertical) {
        CGFloat x = page.width <= viewport.width
            ? (NSWidth(self.bounds) - page.width) * 0.5
            : NSWidth(self.bounds) - inset.x - page.width;
        return NSMakeRect(x, y, page.width, page.height);
    }
    return NSMakeRect(inset.x, y, page.width, page.height);
}

- (void)drawRect:(NSRect)dirtyRect {
    [[self.previewColors colorForRole:GAPreviewColorBackground] setFill];
    NSRectFill(self.bounds);
    if (self.pageContentSize.width <= 0 || self.pageContentSize.height <= 0) {
        return;
    }
    if (self.showsMetrics) {
        GADrawPage([self pageRect], self.effectiveAppearance, self.previewColors);
    }
}

#pragma mark - Hit testing

- (void)mouseDown:(NSEvent *)event { [self.interaction mouseDown:event]; }

- (void)setAllowsGlyphInspection:(BOOL)enabled {
    _allowsGlyphInspection = enabled;
    self.interaction.pressEnabled = enabled;
}

- (GAGlyphLayoutRun *)glyphHitAtPoint:(NSPoint)point {
    if (self.textView.hidden) {
        return nil;
    }
    NSPoint local = [self.textView convertPoint:point fromView:self];
    NSPoint containerOrigin = self.textView.textContainerOrigin;
    local.x -= containerOrigin.x;
    local.y -= containerOrigin.y;
    NSTextLayoutManager *layoutManager = self.textView.textLayoutManager;
    NSTextContentManager *contentManager = layoutManager.textContentManager;
    id<NSTextLocation> documentStart = contentManager.documentRange.location;
    __block NSInteger hitIndex = NSNotFound;
    [layoutManager enumerateTextLayoutFragmentsFromLocation:nil
                                                    options:0
                                                usingBlock:^BOOL(NSTextLayoutFragment *fragment) {
        NSInteger fragmentStart =
            [contentManager offsetFromLocation:documentStart
                                    toLocation:fragment.rangeInElement.location];
        for (NSTextLineFragment *line in fragment.textLineFragments) {
            CGRect typographic = line.typographicBounds;
            CGPoint linePoint = CGPointMake(
                local.x - NSMinX(fragment.layoutFragmentFrame) - NSMinX(typographic),
                local.y - NSMinY(fragment.layoutFragmentFrame) - NSMinY(typographic));
            CGRect lineBounds = CGRectMake(0, 0, typographic.size.width,
                                           typographic.size.height);
            if (fragmentStart == 0 && line == fragment.textLineFragments.firstObject) {
                // Tight leading places part of the first glyph above its native line box.
                CGFloat top = MIN(0.0, self.textView.firstBaselineOffset);
                lineBounds.origin.y = top;
                lineBounds.size.height -= top;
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
            hitIndex = fragmentStart + relative;
            return NO;
        }
        return YES;
    }];
    if (hitIndex == NSNotFound || hitIndex < 0 || hitIndex >= (NSInteger)self.displaySourceIndices.count) {
        return nil;
    }
    NSUInteger sourceIndex = self.displaySourceIndices[(NSUInteger)hitIndex].unsignedIntegerValue;
    if (sourceIndex == NSNotFound) return nil;
    return [self glyphHitInTextRange:NSMakeRange(sourceIndex, 1)];
}

/// Native typographic segments preserve RTL, vertical transforms and advances.
/// If a source spans several visual fragments, anchor to the one being pressed.
- (BOOL)getRect:(NSRect *)rect forGlyphHit:(GAGlyphLayoutRun *)hit atPoint:(NSPoint)point {
    return [self getRect:rect forGlyphHit:hit atPoint:point lineBoxes:nil];
}

- (BOOL)getRect:(NSRect *)rect forGlyphHit:(GAGlyphLayoutRun *)hit atPoint:(NSPoint)point
    lineBoxes:(NSMapTable<NSTextLineFragment *, NSValue *> *)lineBoxes {
    NSRange displayRange = GADisplayRangeForSourceRange(self.displaySourceIndices, hit.range);
    if (displayRange.location == NSNotFound) return NO;
    NSTextLayoutManager *layout = self.textView.textLayoutManager;
    NSTextContentManager *content = layout.textContentManager;
    id<NSTextLocation> start = content.documentRange.location;
    NSTextRange *range = [[NSTextRange alloc]
        initWithLocation:[content locationFromLocation:start withOffset:displayRange.location]
        endLocation:[content locationFromLocation:start withOffset:NSMaxRange(displayRange)]];
    __block NSRect nearest = NSZeroRect;
    __block CGFloat distance = CGFLOAT_MAX;
    NSPoint origin = self.textView.textContainerOrigin;
    [layout enumerateTextSegmentsInRange:range type:NSTextLayoutManagerSegmentTypeStandard
        options:0
        usingBlock:^BOOL(NSTextRange *segment, CGRect frame, CGFloat baseline, NSTextContainer *container) {
            (void)baseline; (void)container;
            if (self.lineHeightMultiple != 1.0 && !GAApplyNaturalLineBox(self.textView, segment, lineBoxes, &frame))
                return YES;
            NSRect candidate = [self convertRect:NSOffsetRect(frame, origin.x, origin.y) fromView:self.textView];
            CGFloat dx = MAX(NSMinX(candidate) - point.x, MAX(0, point.x - NSMaxX(candidate)));
            CGFloat dy = MAX(NSMinY(candidate) - point.y, MAX(0, point.y - NSMaxY(candidate)));
            CGFloat squared = dx * dx + dy * dy;
            if (squared < distance) { distance = squared; nearest = candidate; }
            return distance != 0;
        }];
    if (distance == CGFLOAT_MAX) return NO;
    *rect = nearest;
    return YES;
}

- (NSDictionary<NSValue *, NSMutableIndexSet *> *)horizontalSourceIndexesByDistanceFromRect:(NSRect)rect
    lineBoxes:(NSMapTable<NSTextLineFragment *, NSValue *> *)lineBoxes {
    NSTextLayoutManager *layout = self.textView.textLayoutManager;
    NSTextContentManager *content = layout.textContentManager;
    id<NSTextLocation> start = content.documentRange.location;
    NSPoint origin = self.textView.textContainerOrigin;
    NSMutableDictionary<NSValue *, NSMutableIndexSet *> *lines = [NSMutableDictionary dictionary];
    [layout enumerateTextSegmentsInRange:layout.documentRange type:NSTextLayoutManagerSegmentTypeStandard
        options:0
        usingBlock:^BOOL(NSTextRange *segment, CGRect frame, CGFloat baseline, NSTextContainer *container) {
            (void)baseline; (void)container;
            NSInteger first = [content offsetFromLocation:start toLocation:segment.location];
            NSInteger end = [content offsetFromLocation:start toLocation:segment.endLocation];
            if (first < 0 || end <= first || (NSUInteger)end > self.displaySourceIndices.count) return YES;
            if (lineBoxes && !GAApplyNaturalLineBox(self.textView, segment, lineBoxes, &frame)) return YES;
            NSRect line = [self convertRect:NSOffsetRect(frame, origin.x, origin.y) fromView:self.textView];
            NSValue *distance = [NSValue valueWithPoint:GAGlyphLineDistance(line, rect)];
            NSUInteger sourceStart = self.displaySourceIndices[(NSUInteger)first].unsignedIntegerValue;
            NSUInteger sourceEnd = self.displaySourceIndices[(NSUInteger)end - 1].unsignedIntegerValue;
            NSMutableIndexSet *sources = lines[distance];
            if (!sources) lines[distance] = sources = [NSMutableIndexSet indexSet];
            [sources addIndexesInRange:NSMakeRange(sourceStart, sourceEnd - sourceStart + 1)];
            return YES;
        }];
    return lines;
}

- (GAGlyphLayoutRun *)neighborOfGlyphHit:(GAGlyphLayoutRun *)hit rect:(NSRect)rect
                               forward:(BOOL)forward neighborRect:(NSRect *)neighborRect {
    NSPoint origin = NSMakePoint(NSMidX(rect), NSMidY(rect));
    if (self.vertical) {
        NSUInteger current = [self.glyphHits indexOfObjectPassingTest:^BOOL(GAGlyphLayoutRun *candidate,
                                                                         NSUInteger index, BOOL *stop) {
            (void)index; (void)stop;
            return NSEqualRanges(candidate.range, hit.range);
        }];
        if (current == NSNotFound) return nil;
        NSInteger step = forward ? 1 : -1;
        for (NSInteger index = (NSInteger)current + step;
             index >= 0 && index < (NSInteger)self.glyphHits.count; index += step) {
            GAGlyphLayoutRun *candidate = self.glyphHits[(NSUInteger)index];
            if ([self getRect:neighborRect forGlyphHit:candidate atPoint:origin]) return candidate;
        }
        return nil;
    }
    NSMapTable<NSTextLineFragment *, NSValue *> *lineBoxes = self.lineHeightMultiple == 1.0
        ? nil : NSMapTable.strongToStrongObjectsMapTable;
    NSDictionary<NSValue *, NSMutableIndexSet *> *lines =
        [self horizontalSourceIndexesByDistanceFromRect:rect lineBoxes:lineBoxes];
    NSArray<NSValue *> *distances = [lines.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSValue *a, NSValue *b) {
        return GACompareGlyphLineDistances(a.pointValue, b.pointValue);
    }];
    NSMutableIndexSet *remaining = [NSMutableIndexSet indexSetWithIndexesInRange:NSMakeRange(0, self.glyphHits.count)];
    for (NSValue *distance in distances) {
        NSRect candidate;
        GAGlyphLayoutRun *neighbor = [self horizontalNeighborOfGlyphHit:hit rect:rect forward:forward
            sourceIndexes:lines[distance] remaining:remaining lineBoxes:lineBoxes neighborRect:&candidate];
        if (!neighbor) continue;
        // A glyph can span several segments. Check which segment actually supplied its anchor.
        NSComparisonResult order = GACompareGlyphLineDistances(GAGlyphLineDistance(candidate, rect), distance.pointValue);
        if (order == NSOrderedAscending) break;
        if (order == NSOrderedSame) {
            *neighborRect = candidate;
            return neighbor;
        }
    }
    return [self horizontalNeighborOfGlyphHit:hit rect:rect forward:forward sourceIndexes:nil
        remaining:remaining lineBoxes:lineBoxes neighborRect:neighborRect];
}

- (GAGlyphLayoutRun *)horizontalNeighborOfGlyphHit:(GAGlyphLayoutRun *)hit rect:(NSRect)rect
    forward:(BOOL)forward sourceIndexes:(NSIndexSet *)sources remaining:(NSMutableIndexSet *)remaining
    lineBoxes:(NSMapTable<NSTextLineFragment *, NSValue *> *)lineBoxes neighborRect:(NSRect *)neighborRect {
    NSPoint origin = NSMakePoint(NSMidX(rect), NSMidY(rect));
    GAGlyphLayoutRun *nearest = nil;
    NSRect nearestRect = NSZeroRect;
    NSPoint bestLine = NSMakePoint(CGFLOAT_MAX, CGFLOAT_MAX);
    CGFloat bestAlong = CGFLOAT_MAX;
    for (NSUInteger index = remaining.firstIndex; index != NSNotFound; index = [remaining indexGreaterThanIndex:index]) {
        GAGlyphLayoutRun *candidate = self.glyphHits[index];
        if (NSEqualRanges(candidate.range, hit.range)) continue;
        if (sources && ![sources intersectsIndexesInRange:candidate.range]) continue;
        NSRect frame;
        BOOL positioned = [self getRect:&frame forGlyphHit:candidate atPoint:origin lineBoxes:lineBoxes];
        CGFloat along = positioned ? (NSMidX(frame) - origin.x) * (forward ? 1 : -1) : 0;
        if (along <= 0) {
            // The origin and direction are fixed for this movement, even if a hit spans lines.
            [remaining removeIndex:index];
            continue;
        }
        NSPoint line = GAGlyphLineDistance(frame, rect);
        NSComparisonResult order = GACompareGlyphLineDistances(line, bestLine);
        if (order == NSOrderedAscending || (order == NSOrderedSame && along < bestAlong)) {
            nearest = candidate;
            nearestRect = frame;
            bestLine = line;
            bestAlong = along;
        }
    }
    if (nearest) *neighborRect = nearestRect;
    return nearest;
}

- (GAGlyphLayoutRun *)glyphHitInTextRange:(NSRange)range {
    if (self.textView.hidden || range.location == NSNotFound || !range.length) return nil;
    GAGlyphLayoutRun *match = nil;
    for (GAGlyphLayoutRun *hit in self.glyphHits) {
        if (hit.range.location >= NSMaxRange(range)) break;
        if (NSIntersectionRange(range, hit.range).length) {
            if (match) return nil;
            match = hit;
        }
    }
    return match;
}

- (NSDictionary<NSValue *, NSNumber *> *)singleGlyphsForSourceRanges:(NSSet<NSValue *> *)ranges {
    NSArray<GAGlyphLayoutRun *> *hits = self.glyphHits;
    if (self.layoutPending) {
        if (self.layoutActive) {
            [self rebuildLayout];
            hits = self.glyphHits;
        } else {
            NSFont *font = [self fontForCurrentLayout];
            NSSize page = self.pageArea.size;
            if (!font || page.width < 1 || page.height < 1 || !ranges.count) return @{};
            NSRange extent = ranges.anyObject.rangeValue;
            for (NSValue *value in ranges) extent = NSUnionRange(extent, value.rangeValue);
            hits = [self layoutAndReadNativeGlyphRunsForFont:font sourceRange:extent displayIndices:NULL];
        }
    }
    NSMutableDictionary *glyphs = [NSMutableDictionary dictionary];
    for (GAGlyphLayoutRun *hit in hits) {
        NSValue *key = [NSValue valueWithRange:hit.range];
        if ([ranges containsObject:key] && !hit.missing && hit.glyphIDs.count == 1 &&
            hit.glyphIDs.firstObject.unsignedIntegerValue != 0)
            glyphs[key] = hit.glyphIDs.firstObject;
    }
    return glyphs;
}

@end
