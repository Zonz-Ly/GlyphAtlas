#import "GACollectionPreview.h"
#import "SharedUI/GAPreviewColors.h"
#import <QuartzCore/QuartzCore.h>

void GADrawCollectionSeparator(NSRect frame, BOOL vertical, BOOL leading, CGFloat pixel) {
    NSRectEdge edge = vertical ? (leading ? NSMaxXEdge : NSMinXEdge) : (leading ? NSMinYEdge : NSMaxYEdge);
    NSRect line, remainder;
    NSDivideRect(frame, &line, &remainder, pixel, edge);
    NSRectFillUsingOperation(line, NSCompositingOperationSourceOver);
}

@interface GACollectionPreviewRow : NSView
@property (nonatomic, strong) GAPreviewColors *pinnedColors;
@property (nonatomic) BOOL vertical;
@end
@implementation GACollectionPreviewRow
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    if (!self.pinnedColors) return;
    [[self.pinnedColors colorForRole:GAPreviewColorBackground] setFill];
    NSRectFill(self.bounds);
    [self.pinnedColors.collectionSeparatorColor setFill];
    GADrawCollectionSeparator(self.bounds, self.vertical, NO, 1 / MAX(1, self.window.backingScaleFactor));
}
// Let the collection locate the row without giving the text view the click.
- (NSView *)hitTest:(NSPoint)point { return [super hitTest:point] ? self : nil; }
@end

@implementation GACollectionPreviewItem {
    NSSize _sampleSize;
    NSImageView *_pin;
    GACollectionPin _pinState;
    GACollectionTextView *_label;
    GACollectionTextView *_preview;
    GACollectionTextView *_reference;
    __weak GACollectionSample *_referenceSample;
    NSString *_fullLabel;
    CGFloat _availableLabelLength;
    NSString *_compactSource;
    NSString *_compactAxes;
    NSUInteger _sourceSuffixLength;
}
- (void)loadView {
    self.view = [[GACollectionPreviewRow alloc] initWithFrame:NSZeroRect];
    self.view.clipsToBounds = YES;
    _label = [[GACollectionTextView alloc] initWithTextKit2];
    _label.textContainer.maximumNumberOfLines = 1;
    // On macOS 12, requesting tail truncation detaches the TextKit 2 layout manager.
    if (@available(macOS 13.0, *)) _label.textContainer.lineBreakMode = NSLineBreakByTruncatingTail;
    _preview = [[GACollectionTextView alloc] initForPreview];
    [self.view addSubview:_label];
    [self.view addSubview:_preview];
}

// The accessible group is the collection item. Its view is skipped, and the
// visible title may have been shortened to fit the row.
- (NSString *)accessibilityLabel { return _fullLabel; }

// NSCollectionViewItem does not forward the label to its legacy AX attributes.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
- (NSArray<NSAccessibilityAttributeName> *)accessibilityAttributeNames {
    NSArray *names = [super accessibilityAttributeNames];
    return [names containsObject:NSAccessibilityDescriptionAttribute] ? names
        : [names arrayByAddingObject:NSAccessibilityDescriptionAttribute];
}

- (id)accessibilityAttributeValue:(NSAccessibilityAttributeName)attribute {
    if ([attribute isEqual:NSAccessibilityDescriptionAttribute]) return self.accessibilityLabel;
    return [super accessibilityAttributeValue:attribute];
}
#pragma clang diagnostic pop

- (NSArray<NSView *> *)draggingViews {
    return ((GACollectionPreviewRow *)self.view).pinnedColors ? @[_label, _preview, _pin] : @[self.view];
}

- (void)setDragHidden:(BOOL)hidden lifting:(BOOL)lifting {
    CABasicAnimation *hold = nil;
    if (lifting) {
        // Bridge the first frame until AppKit presents the drag image.
        hold = [CABasicAnimation animationWithKeyPath:@"hidden"];
        hold.fromValue = hold.toValue = @NO;
        hold.duration = 1.0 / MAX(60, self.view.window.screen.maximumFramesPerSecond);
    }
    for (NSView *part in self.draggingViews) {
        part.hidden = hidden;
        if (hold) [part.layer addAnimation:hold forKey:@"lift"];
    }
}

- (NSArray<NSDraggingImageComponent *> *)draggingImageComponents {
    GACollectionPreviewRow *row = (id)self.view;
    if (!row.pinnedColors) return super.draggingImageComponents;

    // Keep the opaque backdrop and separator on the stationary row.
    NSMutableArray *components = [NSMutableArray array];
    for (NSView *part in self.draggingViews) {
        NSRect frame = NSIntersectionRect(row.bounds, part.frame);
        if (part.hidden || NSIsEmptyRect(frame)) continue;
        NSRect rect = [part convertRect:frame fromView:row];
        NSBitmapImageRep *bitmap = [part bitmapImageRepForCachingDisplayInRect:rect];
        if (!bitmap) continue;
        [part cacheDisplayInRect:rect toBitmapImageRep:bitmap];
        NSImage *image = [[NSImage alloc] initWithSize:frame.size];
        [image addRepresentation:bitmap];
        NSDraggingImageComponentKey key = part == _preview ? NSDraggingImageComponentIconKey :
                                          part == _label ? NSDraggingImageComponentLabelKey : @"pin";
        NSDraggingImageComponent *component = [NSDraggingImageComponent draggingImageComponentWithKey:key];
        // AppKit measures drag components from the bottom left of the item.
        frame.origin.y = NSMaxY(row.bounds) - NSMaxY(frame);
        component.frame = frame;
        component.contents = image;
        [components addObject:component];
    }
    return components;
}

// Use the actual TextKit writing direction, with native truncation disabled
// until the most useful parts of the title have been fitted.
- (BOOL)labelFits:(NSAttributedString *)label length:(CGFloat)length {
    _label.textStorage.attributedString = label;
    NSTextLayoutManager *layout = _label.textLayoutManager;
    [layout ensureLayoutForRange:layout.documentRange];
    return NSWidth(layout.usageBoundsForTextContainer) <= length;
}

- (BOOL)shortenLabel:(NSMutableAttributedString *)label range:(NSRange)range
              middle:(BOOL)middle length:(CGFloat)length {
    if (!range.length) return NO;
    // Search by whole characters so a family can retain both its name and its regional suffix.
    NSMutableArray<NSNumber *> *edges = [NSMutableArray arrayWithObject:@(range.location)];
    [label.string enumerateSubstringsInRange:range
        options:NSStringEnumerationByComposedCharacterSequences | NSStringEnumerationSubstringNotRequired
        usingBlock:^(__unused NSString *substring, NSRange cluster, __unused NSRange enclosing, __unused BOOL *stop) {
            [edges addObject:@(NSMaxRange(cluster))];
        }];
    NSUInteger count = edges.count - 1;
    NSRange (^omitted)(NSUInteger) = ^NSRange(NSUInteger keep) {
        NSUInteger tail = middle && keep > 1 ? (keep + 1) / 2 : 0;
        NSUInteger start = edges[keep - tail].unsignedIntegerValue;
        return NSMakeRange(start, edges[count - tail].unsignedIntegerValue - start);
    };
    NSUInteger low = 0, high = count - 1;
    while (low < high) {
        NSUInteger keep = (low + high + 1) / 2;
        NSMutableAttributedString *candidate = label.mutableCopy;
        [candidate replaceCharactersInRange:omitted(keep) withString:@"…"];
        if ([self labelFits:candidate length:length]) low = keep;
        else high = keep - 1;
    }
    [label replaceCharactersInRange:omitted(low) withString:@"…"];
    return [self labelFits:label length:length];
}

- (void)showLabelForSample:(GACollectionSample *)sample vertical:(BOOL)vertical length:(CGFloat)length
                    colors:(GAPreviewColors *)colors {
    GAFontChoice *choice = sample.choice;
    NSString *name = sample.preciseTitle ?: choice.title;
    NSString *source = sample.sourceLabel;
    NSString *version = sample.versionLabel;
    if (version) source = [NSString stringWithFormat:@"%@, %@", version, source];
    NSString *title = source ? [name stringByAppendingFormat:@" (%@)", source] : name;
    if (_label.glyphColor == colors.collectionTitleColor && [_fullLabel isEqual:title] &&
        (_compactAxes == sample.compactAxes || [_compactAxes isEqual:sample.compactAxes]) &&
        (_compactSource == sample.compactSourceLabel || [_compactSource isEqual:sample.compactSourceLabel]) &&
        _availableLabelLength == length &&
        (_label.layoutOrientation == NSTextLayoutOrientationVertical) == vertical) return;
    _fullLabel = title;
    _availableLabelLength = length;
    _compactSource = sample.compactSourceLabel;
    _compactAxes = sample.compactAxes;
    _label.glyphColor = colors.collectionTitleColor;
    NSString *family = choice.resource.displayFamily;
    CGFloat size = NSFont.smallSystemFontSize;
    NSMutableAttributedString *label = [[NSMutableAttributedString alloc] initWithString:title
        attributes:@{NSFontAttributeName:[NSFont systemFontOfSize:size],
                     NSForegroundColorAttributeName:_label.glyphColor}];
    [label addAttribute:NSFontAttributeName value:[NSFont systemFontOfSize:size weight:NSFontWeightMedium]
                  range:NSMakeRange(0, family.length)];
    if (source) [label addAttribute:NSForegroundColorAttributeName value:colors.collectionSourceColor
                             range:NSMakeRange(name.length, title.length - name.length)];
    [_label setVertical:vertical length:0];
    BOOL fits = [self labelFits:label length:length];
    // Drop the optional version before shortening any identifying text.
    if (!fits && version) {
        [label deleteCharactersInRange:NSMakeRange(name.length + 2, version.length + 2)];
        source = sample.sourceLabel;
        fits = [self labelFits:label length:length];
    }
    if (!fits && _compactSource) {
        [label replaceCharactersInRange:NSMakeRange(name.length + 2, source.length)
                             withString:_compactSource];
        fits = [self labelFits:label length:length];
    }
    // Keep the source suffix intact while shortening the title.
    _sourceSuffixLength = label.length - name.length;
    // Preserve the distinguishing source, then the style or VF coordinates.
    if (!fits) {
        fits = [self shortenLabel:label range:NSMakeRange(0, family.length) middle:YES length:length];
        // If the family has shrunk to an ellipsis, preserve the differing axes first.
        if (!fits && _compactAxes.length) {
            NSRange style = NSMakeRange(1, name.length - family.length);
            [label replaceCharactersInRange:style withString:[@" " stringByAppendingString:_compactAxes]];
            fits = [self labelFits:label length:length];
        }
        if (!fits && source && name.length > family.length) {
            NSUInteger styleLength = label.length - _sourceSuffixLength - 1;
            fits = [self shortenLabel:label range:NSMakeRange(1, styleLength) middle:NO length:length];
        }
        // Supply the final ellipsis on macOS 12 if a style or filename still overflows.
        if (!fits && _label.textContainer.lineBreakMode != NSLineBreakByTruncatingTail) {
            NSUInteger sourceStart = label.length - _sourceSuffixLength;
            [self shortenLabel:label range:NSMakeRange(0, label.length) middle:NO length:length];
            _sourceSuffixLength = label.length > sourceStart ? label.length - sourceStart : 0;
        }
    }
    // The last fit measured the final title, including any shortened source or axes.
    CGFloat used = ceil(NSWidth(_label.textLayoutManager.usageBoundsForTextContainer));
    [_label setVertical:vertical length:MIN(length, MAX(1, used))];
}

- (void)refreshColors:(GAPreviewColors *)colors {
    NSColor *glyph = [colors colorForRole:GAPreviewColorGlyph];
    [_preview refreshGlyphColor:glyph];
    [_reference refreshGlyphColor:glyph];

    // The title and its source tint are invalidated together.
    NSColor *title = colors.collectionTitleColor;
    if (_label.glyphColor != title) {
        NSTextStorage *label = _label.textStorage;
        [label beginEditing];
        [_label refreshGlyphColor:title];
        if (_sourceSuffixLength) {
            [label addAttribute:NSForegroundColorAttributeName value:colors.collectionSourceColor
                          range:NSMakeRange(label.length - _sourceSuffixLength, _sourceSuffixLength)];
        }
        [label endEditing];
    }
    GACollectionPreviewRow *row = (id)self.view;
    if (row.pinnedColors) {
        row.pinnedColors = colors;
        row.needsDisplay = YES;
        _pin.contentTintColor = title;
    }
}

static const CGFloat GALabelHeight = 32, GALabelLineHeight = 14, GAPreviewSide = 16;
static const CGFloat GAPinSize = 10, GAPinGap = 4;

// The preview overlaps the title band by exactly the amount left at the far edge.
static const CGFloat GAPreviewEnd = 14;

static CGFloat GALabelInset(BOOL vertical) {
    // Optical correction for the vertical title on the right.
    return (GALabelHeight - GALabelLineHeight) / 2 + (vertical ? 1 : 0);
}

+ (NSSize)itemSizeForLength:(CGFloat)length depth:(CGFloat)depth vertical:(BOOL)vertical {
    CGFloat across = GALabelHeight + depth;
    return vertical ? NSMakeSize(across, length) : NSMakeSize(length, across);
}

+ (NSSize)previewAreaForSize:(NSSize)size vertical:(BOOL)vertical {
    NSSize padding = [self itemSizeForLength:2 * GAPreviewSide depth:0 vertical:vertical];
    return NSMakeSize(MAX(1, size.width - padding.width), MAX(1, size.height - padding.height));
}

+ (NSRect)contentRectForFrame:(NSRect)frame vertical:(BOOL)vertical {
    // Count both the title and the preview when checking visibility.
    CGFloat start = GALabelInset(vertical);
    if (vertical) {
        return NSMakeRect(NSMinX(frame) + GAPreviewEnd, NSMinY(frame) + GAPreviewSide,
                          NSWidth(frame) - GAPreviewEnd - start, NSHeight(frame) - 2 * GAPreviewSide);
    }
    return NSMakeRect(NSMinX(frame) + GAPreviewSide, NSMinY(frame) + start,
                      NSWidth(frame) - 2 * GAPreviewSide, NSHeight(frame) - start - GAPreviewEnd);
}

- (void)showSample:(GACollectionSample *)sample text:(NSString *)text
          vertical:(BOOL)vertical pointSize:(CGFloat)pointSize size:(NSSize)size centerOffset:(CGFloat)centerOffset
             style:(NSDictionary<NSAttributedStringKey, id> *)style colors:(GAPreviewColors *)colors pin:(GACollectionPin)pin {
    self.representedObject = sample;
    // Reused rows can enter a held comparison before AppKit sets their frame.
    _sampleSize = size;
    // Any change to the sample, text or geometry invalidates the alternate.
    if (_reference) {
        [_reference removeFromSuperview];
        _reference = nil;
        _referenceSample = nil;
        _preview.hidden = NO;
    }
    GACollectionPreviewRow *row = (id)self.view;
    BOOL pinned = pin != GACollectionPinNone;
    // Reuse can switch which views carry the hidden state.
    if (pinned != (row.pinnedColors != nil)) [self setDragHidden:NO lifting:NO];
    if (pinned || row.pinnedColors) {
        row.pinnedColors = pinned ? colors : nil;
        row.vertical = vertical;
        row.needsDisplay = YES;
    }
    _preview.sampleStyle = style;
    _preview.glyphColor = [colors colorForRole:GAPreviewColorGlyph];
    NSSize area = [GACollectionPreviewItem previewAreaForSize:size vertical:vertical];
    CGFloat prefix = pinned ? GAPinSize + GAPinGap : 0;
    CGFloat length = MAX(1, (vertical ? area.height : area.width) - prefix);
    [self showLabelForSample:sample vertical:vertical length:length colors:colors];
    // Align the pin and title as one unit along the reading direction.
    NSParagraphStyle *paragraph = style[NSParagraphStyleAttributeName];
    CGFloat labelLength = _label.textContainer.containerSize.width;
    // Keep the same fitting width for all alignments. Center the title, pin
    // and preview on the whole pane using the available side padding.
    CGFloat side = GAPreviewSide;
    if (paragraph.alignment == NSTextAlignmentCenter)
        side += MAX(-GAPreviewSide, MIN(GAPreviewSide, centerOffset));
    CGFloat leading = side;
    if (paragraph.alignment == NSTextAlignmentCenter) leading += (length - labelLength) / 2;
    else if (paragraph.alignment == NSTextAlignmentRight) leading += length - labelLength;
    CGFloat inset = GALabelInset(vertical);
    _label.frame = vertical
        ? NSMakeRect(size.width - inset - GALabelLineHeight, leading + prefix, GALabelLineHeight, labelLength)
        : NSMakeRect(leading + prefix, inset, labelLength, GALabelLineHeight);
    if (pinned) {
        if (!_pin) {
            _pin = [[NSImageView alloc] initWithFrame:NSZeroRect];
            _pin.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:GAPinSize
                                                                                        weight:NSFontWeightRegular];
            [row addSubview:_pin];
        }
        if (_pinState != pin) {
            BOOL member = pin == GACollectionPinMember;
            NSString *label = member
                ? NSLocalizedString(@"Pinned in This Collection", @"Accessibility label for a pinned member")
                : NSLocalizedString(@"Pinned from Another Collection", @"Accessibility label for a carried pin");
            _pin.image = [NSImage imageWithSystemSymbolName:member ? @"pin.fill" : @"pin"
                                   accessibilityDescription:label];
            _pinState = pin;
        }
        _pin.contentTintColor = colors.collectionTitleColor;
        _pin.frame = vertical
            ? NSMakeRect(NSMidX(_label.frame) - GAPinSize / 2, leading, GAPinSize, GAPinSize)
            : NSMakeRect(leading, NSMidY(_label.frame) - GAPinSize / 2, GAPinSize, GAPinSize);
    }
    _pin.hidden = !pinned;
    CGFloat extent = [_preview layoutSample:sample text:text vertical:vertical area:area pointSize:pointSize];
    CGFloat across = vertical ? area.width : area.height;
    CGFloat offset = MAX(0, (across - extent) / 2) - _preview.metricStart;
    // Leave room for the native line box even when it exceeds the metric box.
    CGFloat span = MAX(1, across + GAPreviewEnd - offset);
    _preview.frame = vertical
        ? NSMakeRect(0, side, span, area.height)
        : NSMakeRect(side, GALabelHeight - GAPreviewEnd + offset, area.width, span);
    _preview.needsDisplay = YES;
}

- (NSUInteger)sourceIndexAtPoint:(NSPoint)point text:(NSString *)text {
    if (!NSPointInRect(point, _preview.frame)) return NSNotFound;
    NSPoint local = [_preview convertPoint:point fromView:self.view];
    return [_preview sourceIndexAtPoint:local text:text];
}

- (GAGlyphLayoutRun *)glyphAtSourceIndex:(NSUInteger)index text:(NSString *)text {
    return [_preview glyphAtSourceIndex:index text:text];
}

- (void)showReference:(GACollectionSample *)reference text:(NSString *)text pointSize:(CGFloat)pointSize
        atSourceIndex:(NSUInteger)index {
    BOOL vertical = _preview.layoutOrientation == NSTextLayoutOrientationVertical;
    if (!_reference) {
        // The row clips both previews, including shifts into the side margins.
        _reference = [[GACollectionTextView alloc] initForPreview];
        // First layer attachment can round a fractional baseline offset.
        _reference.wantsLayer = YES;
        [self.view addSubview:_reference positioned:NSWindowBelow relativeTo:_preview];
        _reference.sampleStyle = _preview.sampleStyle;
        _reference.glyphColor = _preview.glyphColor;
    }
    // Consecutive Space presses can use different rows without a layout change.
    if (_referenceSample != reference) {
        NSSize area = [GACollectionPreviewItem previewAreaForSize:_sampleSize vertical:vertical];
        // The displayed string can already contain this row's .notdef attachments.
        GACollectionSample *row = self.representedObject;
        [_reference layoutSample:reference text:text.length ? text : row.choice.title
                        vertical:vertical area:area pointSize:pointSize];
        _referenceSample = reference;
    }
    NSPoint target, source;
    CGFloat along = 0, across = _preview.firstLineBaseline - _reference.firstLineBaseline;
    if (index != NSNotFound && [_preview getAnchor:&target atSourceIndex:index] &&
        [_reference getAnchor:&source atSourceIndex:index]) {
        along = target.x - source.x;
        across = target.y - source.y;
    }
    NSRect frame = _preview.frame;
    if (vertical) {
        frame.origin.y += along;
        frame.size.width = MAX(1, frame.size.width - across);
    } else {
        frame.origin.x += along;
        frame.origin.y += across;
        frame.size.height = MAX(1, frame.size.height - across);
    }
    _reference.frame = frame;
    _preview.hidden = YES;
    _reference.hidden = NO;
}

- (void)hideReference {
    _reference.hidden = YES;
    _preview.hidden = NO;
}
@end
