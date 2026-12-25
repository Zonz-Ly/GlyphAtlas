#import "GAMultiGlyphView.h"
#import "GAAppKit.h"
#import "GAInput.h"
#import "GAGlyphInteraction.h"
#import "GAGlyphTextLayout.h"
#import "GAScrollSupport.h"
#import "GABoundingBoxView.h"
#import "Font/GAFontFeatures.h"
#import <CoreText/CoreText.h>
#import <CoreText/SFNTLayoutTypes.h>
#import <math.h>

static const CGFloat GAMultiBaseFontSize = 51.0;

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
#pragma mark - Display-only text view

/// The text view exists to lay out and draw the text. Clicks and drags belong
/// to the page view so the whole view stays draggable and click-to-select
/// keeps working.
@interface GAMultiTextView : GATextKit2View
@property(nonatomic) CGFloat firstBaselineOffset;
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

static GAMultiTextView *GACreateMultiTextView(void) {
    GAMultiTextView *textView = [[GAMultiTextView alloc] initWithTextKit2];
    textView.hidden = YES;
    GAConfigureGlyphTextView(textView);
    return textView;
}

static NSTextLineFragment *GAFirstLineBaseline(NSTextLayoutManager *layout, CGFloat *baseline) {
    NSTextLayoutFragment *fragment =
        [layout textLayoutFragmentForLocation:layout.documentRange.location];
    NSTextLineFragment *line = fragment.textLineFragments.firstObject;
    if (line && baseline) *baseline = GALineBaseline(fragment, line);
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
        _sideInsetFraction = GABoundingBoxDefaultSideInsetFraction;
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
        [_interaction setPressEnabled:NO];
        __weak typeof(self) weakSelf = self;
        _interaction.hasGlyphAtPoint = ^BOOL(NSPoint point) { return [weakSelf glyphHitAtPoint:point] != nil; };
        _interaction.onClick = ^(NSPoint point, BOOL doubleClick) {
            GAMultiGlyphView *view = weakSelf;
            GAGlyphLayoutRun *hit = [view glyphHitAtPoint:point];
            if (view.onPrimaryClick) view.onPrimaryClick(view);
            if (hit && view.onGlyphSelected) view.onGlyphSelected(hit, doubleClick);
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
    BOOL textScaleChanged = fabs(_textScale - 1.0) >= 1e-9;
    if (!textScaleChanged && fabs(_lineHeightMultiple - 1.0) < 1e-9 &&
        fabs(_sideInsetFraction - GABoundingBoxDefaultSideInsetFraction) < 1e-9) return;
    GAPreserveScrollPosition(self.enclosingScrollView, ^{
        if (textScaleChanged) {
            self.hasNaturalFirstBaseline = NO;
            self.displayFont = nil;
        }
        self->_textScale = 1.0;
        self->_lineHeightMultiple = 1.0;
        self->_sideInsetFraction = GABoundingBoxDefaultSideInsetFraction;
        [self rebuildLayout];
    });
}

- (void)setTextScale:(CGFloat)textScale {
    CGFloat clamped = GAClampTextZoom(textScale, 1);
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
    multiple = GAClampTenStepZoom(multiple);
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
    if (wrappingChanged || !self.layoutActive || self.textView.hidden ||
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
                self.sideInsetFraction = GAScaledSideInsetFraction(self.sideInsetFraction, scale);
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

// The caller excludes explicit seeds and inserted ligature groups.
- (nullable NSNumber *)verticalQuoteGlyphForGroup:(GACharacterGroup *)group
                                             font:(NSFont *)font {
    if (!self.vertical || group.text.length != 1) {
        return nil;
    }
    unichar quote = [group.text characterAtIndex:0];
    BOOL opening = quote == 0x2018 || quote == 0x201C;
    BOOL closing = quote == 0x2019 || quote == 0x201D;
    if (!opening && !closing) {
        return nil;
    }
    // A manually seeded quote must not override a native vertical-forms Off.
    for (NSDictionary *setting in self.featureSettings) {
        NSNumber *type = setting[(__bridge NSString *)kCTFontFeatureTypeIdentifierKey];
        NSNumber *selector = setting[(__bridge NSString *)kCTFontFeatureSelectorIdentifierKey];
        NSString *tag = setting[(__bridge NSString *)kCTFontOpenTypeFeatureTag];
        NSNumber *value = setting[(__bridge NSString *)kCTFontOpenTypeFeatureValue];
        if ((type && type.integerValue == kVerticalSubstitutionType && selector.integerValue == kSubstituteVerticalFormsOffSelector) ||
            (([tag isEqualToString:@"vert"] || [tag isEqualToString:@"vrt2"]) && value && !value.boolValue)) return nil;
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
    if (GAGlyphForCharacter(presentation, font) == verticalGlyph ||
        GAGlyphForCharacter(whitePresentation, font) == verticalGlyph) {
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
    GASeedSourceIndices(sourceIndices, self.text.length);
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
        GASetFixedGlyphs(display, sourceIndices, group.textRange, glyphIDs, base,
                         glyphAttributes, self.vertical, self.document.fontBox);
    }
    return display;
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
                CGFloat baseline = GALineBaseline(fragment, line);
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

- (NSUInteger)fullyVisibleLineCount {
    if (self.textView.hidden) return 0;
    NSClipView *clip = self.enclosingScrollView.contentView;
    // TextKit's container y follows rows horizontally and columns in vertical text.
    NSRect visible = [self.textView convertRect:clip.safeAreaRect fromView:clip];
    visible.origin.y -= self.textView.textContainerOrigin.y;
    __block NSUInteger count = 0;
    NSTextLayoutManager *layout = self.textView.textLayoutManager;
    NSTextLayoutFragment *first = [layout textLayoutFragmentForPosition:NSMakePoint(0, NSMinY(visible))];
    [layout enumerateTextLayoutFragmentsFromLocation:first.rangeInElement.location options:0
        usingBlock:^BOOL(NSTextLayoutFragment *fragment) {
            CGRect frame = fragment.layoutFragmentFrame;
            if (NSMaxY(frame) < NSMinY(visible)) return YES;
            for (NSTextLineFragment *line in fragment.textLineFragments) {
                if (!line.characterRange.length) continue;
                CGRect box = line.typographicBounds;
                CGFloat top = NSMinY(frame) + NSMinY(box);
                if (top > NSMaxY(visible)) return NO;
                if (top >= NSMinY(visible) && top + NSHeight(box) <= NSMaxY(visible)) count++;
            }
            return YES;
        }];
    return count;
}

- (void)updateFirstBaselineOffsetForFont:(NSFont *)font {
    CGFloat baseline = 0;
    NSTextLineFragment *line = GAFirstLineBaseline(self.textView.textLayoutManager, &baseline);
    if (!line) return;
    GAFirstBaselineMetrics metrics = self.naturalBaselineMetrics;
    if (!self.hasNaturalFirstBaseline || self.baselineMetricsFont != font)
        metrics = GAReadFirstBaselineMetrics((__bridge CTFontRef)font, self.vertical);
    GAGetAttachmentExtents(line, &metrics.attachmentTop, &metrics.attachmentBottom);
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
    NSArray *result = GALayoutGlyphRuns(self.textView, display, font, self.document.fontBox,
        sourceIndices, atomic, self.text, sourceRange);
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
    [self.interaction setPressEnabled:enabled];
}

- (GAGlyphLayoutRun *)glyphHitAtPoint:(NSPoint)point {
    if (self.textView.hidden) {
        return nil;
    }
    NSPoint local = [self.textView convertPoint:point fromView:self];
    NSUInteger hitIndex = GADisplayIndexAtPoint(self.textView, local, self.textView.firstBaselineOffset);
    if (hitIndex >= self.displaySourceIndices.count) return nil;
    NSUInteger sourceIndex = self.displaySourceIndices[hitIndex].unsignedIntegerValue;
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
    NSTextLayoutManager *layout = self.textView.textLayoutManager;
    NSTextRange *range = GATextRangeForSource(layout.textContentManager, self.displaySourceIndices, hit.range);
    if (!range) return NO;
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

- (GAGlyphLayoutRun *)singleGlyphForSuffixOfRange:(NSRange)range {
    NSArray<GAGlyphLayoutRun *> *hits;
    if (self.layoutPending) {
        NSFont *font = [self fontForCurrentLayout];
        NSSize page = self.pageArea.size;
        if (!font || page.width < 1 || page.height < 1) return nil;
        hits = [self layoutAndReadNativeGlyphRunsForFont:font sourceRange:range displayIndices:NULL];
    } else {
        hits = self.glyphHits;
    }
    // Mapped hits are ordered and disjoint. Only one can end at the commit boundary.
    NSUInteger end = NSMaxRange(range);
    for (GAGlyphLayoutRun *hit in hits) {
        NSRange source = hit.range;
        if (NSMaxRange(source) < end) continue;
        if (NSMaxRange(source) != end || source.location < range.location ||
            hit.missing || hit.glyphIDs.count != 1 || !hit.glyphIDs.firstObject.unsignedIntegerValue) return nil;
        return hit;
    }
    return nil;
}

@end
