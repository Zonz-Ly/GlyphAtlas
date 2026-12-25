#import "GAComparisonPreview.h"
#import "GAMultiGlyphView.h"
#import "FontLayout/GASubstitutionEngine.h"
#import <QuartzCore/QuartzCore.h>

// Extend only matching suffixes until each path is distinguishable.
static NSDictionary<NSString *, NSString *> *GAFontPathLabels(NSArray<NSString *> *paths) {
    NSMutableDictionary *labels = [NSMutableDictionary dictionary];
    for (NSString *path in paths) labels[path] = path.lastPathComponent;
    while (YES) {
        NSCountedSet *counts = [[NSCountedSet alloc] initWithArray:labels.allValues];
        if (counts.count == paths.count) break;
        for (NSString *path in paths) {
            NSString *suffix = labels[path];
            if ([counts countForObject:suffix] == 1) continue;
            NSString *parent = [path substringToIndex:path.length - suffix.length];
            labels[path] = [parent.lastPathComponent stringByAppendingPathComponent:suffix];
        }
    }
    return labels;
}

@interface GAComparisonTextView ()
- (CGFloat)layoutSample:(GAComparisonSample *)sample text:(NSString *)text vertical:(BOOL)vertical
                   area:(NSSize)area pointSize:(CGFloat)size;
@end

// One normal fit probes three limits and the final shared size.
enum { GAComparisonMeasureCount = 4 };
typedef struct {
    CGFloat size;
    NSSize bounds;
} GAComparisonMeasure;

@interface GAComparisonSample ()
@property (nonatomic, strong) GAFontChoice *choice;
@property (nonatomic, copy) NSString *preciseTitle;
@property (nonatomic, copy) NSString *compactAxes;
@property (nonatomic, copy) NSString *sourceLabel;
@property (nonatomic, copy) NSString *compactSourceLabel;
@property (nonatomic, copy) NSString *versionLabel;
@end

@implementation GAComparisonSample {
    NSFont *_font;
    NSSize _horizontalMetrics, _verticalMetrics;
    __weak NSString *_measuredText;
    CGFloat _measuredLength;
    BOOL _measuredVertical;
    GAComparisonMeasure _measurements[GAComparisonMeasureCount];
    NSUInteger _nextMeasurement;
}

- (instancetype)initWithChoice:(GAFontChoice *)choice {
    if ((self = [super init])) _choice = choice;
    return self;
}

// Resolve each source once per refresh, including collections and variable fonts.
+ (BOOL)refreshFileLocations:(NSArray<GAComparisonSample *> *)samples {
    // A single file can have several working links. Keep each opening URL
    // separate without using pairs of URLs as equal-length array keys.
    NSMutableDictionary *locations = [NSMutableDictionary dictionary];
    BOOL changed = NO;
    for (GAComparisonSample *sample in samples) {
        GAFontChoice *choice = sample.choice;
        NSURL *reference = choice.fileReference;
        if (!reference) continue;
        NSMutableDictionary *paths = locations[reference];
        if (!paths) locations[reference] = paths = [NSMutableDictionary dictionary];
        NSURL *source = paths[choice.url];
        if (!source) {
            source = choice.currentURL;
            paths[choice.url] = source;
        }
        if (source == choice.url || [choice.url.path isEqual:source.path]) continue;
        sample.choice = [[GAFontChoice alloc] initWithURL:source reference:reference
                                               resource:choice.resource instance:choice.instance];
        changed = YES;
    }
    return changed;
}

- (void)appendSourceDetail:(NSString *)detail {
    self.sourceLabel = self.sourceLabel ? [self.sourceLabel stringByAppendingFormat:@", %@", detail] : detail;
    if (self.compactSourceLabel)
        self.compactSourceLabel = [self.compactSourceLabel stringByAppendingFormat:@", %@", detail];
}

// Same-named instances in one face need only the axes that distinguish them.
+ (void)appendAxisLabels:(NSArray<GAComparisonSample *> *)group {
    if (group.count < 2) return;
    NSMutableArray<GAFontInstance *> *instances = [NSMutableArray arrayWithCapacity:group.count];
    NSDictionary *first = group.firstObject.choice.instance.coordinates;
    NSMutableSet *different = [NSMutableSet set];
    for (GAComparisonSample *sample in group) {
        GAFontInstance *instance = sample.choice.instance;
        if (!instance) return;
        [instances addObject:instance];
        for (NSNumber *key in first)
            if (![first[key] isEqual:instance.coordinates[key]]) [different addObject:key];
    }
    if (!different.count) return;
    NSArray *labels = GAFontAxisLabels(instances, [different.allObjects sortedArrayUsingSelector:@selector(compare:)]);
    for (NSUInteger i = 0; i < group.count; i++) {
        GAComparisonSample *sample = group[i];
        NSArray *parts = labels[i];
        NSString *values = [parts componentsJoinedByString:@", "];
        NSArray *axes = instances[i].nameAxes;
        if (axes.count) {
            // The coordinates already are the style name. Only refine the row heading.
            sample.preciseTitle = [sample.choice.resource.name stringByAppendingFormat:@" %@", values];
            // A narrow row can omit shared axes before truncating the distinguishing digits.
            if (axes.count > different.count) {
                NSMutableArray *compact = [NSMutableArray array];
                for (NSUInteger j = 0; j < axes.count; j++)
                    if ([different containsObject:axes[j]]) [compact addObject:parts[j]];
                sample.compactAxes = [compact componentsJoinedByString:@", "];
            }
            continue;
        }
        [sample appendSourceDetail:values];
    }
}

+ (void)updateSourceLabels:(NSArray<GAComparisonSample *> *)samples {
    NSMutableDictionary<NSString *, NSMutableArray *> *groups = [NSMutableDictionary dictionary];
    for (GAComparisonSample *sample in samples) {
        sample.preciseTitle = nil;
        sample.compactAxes = nil;
        sample.sourceLabel = nil;
        sample.compactSourceLabel = nil;
        sample.versionLabel = nil;
        NSString *title = sample.choice.title;
        if (!groups[title]) groups[title] = [NSMutableArray array];
        [groups[title] addObject:sample];
    }
    for (NSArray<GAComparisonSample *> *group in groups.objectEnumerator) {
        if (group.count < 2) continue;
        // Count distinct faces per path, not occurrences or VF instances.
        NSMutableDictionary *files = [NSMutableDictionary dictionary];
        for (GAComparisonSample *sample in group) {
            NSDictionary *ref = sample.choice.reference;
            NSString *path = ref[@"file"], *face = ref[@"face"];
            NSMutableDictionary *faces = files[path];
            if (!faces) files[path] = faces = [NSMutableDictionary dictionary];
            if (!faces[face]) faces[face] = [NSMutableArray array];
            [faces[face] addObject:sample];
        }
        if (files.count > 1) [self updatePathLabels:group paths:files.allKeys];
        for (NSDictionary *faces in files.objectEnumerator) {
            for (NSString *face in faces) {
                NSArray *rows = faces[face];
                if (faces.count > 1)
                    for (GAComparisonSample *sample in rows) [sample appendSourceDetail:face];
                [self appendAxisLabels:rows];
            }
        }
    }
}

+ (void)updatePathLabels:(NSArray<GAComparisonSample *> *)group paths:(NSArray<NSString *> *)paths {
    NSDictionary *labels = GAFontPathLabels(paths);
    NSMutableSet *versions = [NSMutableSet set], *versionedPaths = [NSMutableSet set];
    for (GAComparisonSample *sample in group) {
        NSString *version = sample.choice.resource.versionNumber;
        if (!version) continue;
        [versions addObject:version];
        [versionedPaths addObject:sample.choice.reference[@"file"]];
    }
    // A short label such as "2025/…" must still identify just one file.
    NSCountedSet *prefixes = [NSCountedSet set];
    NSString *common = labels.allValues.firstObject;
    for (NSString *label in labels.allValues) {
        common = [common commonPrefixWithString:label options:0];
        for (NSUInteger i = 0; i < label.length; i++)
            if ([label characterAtIndex:i] == '/') [prefixes addObject:[label substringToIndex:i + 1]];
    }
    for (GAComparisonSample *sample in group) {
        NSString *label = labels[sample.choice.reference[@"file"]];
        sample.sourceLabel = label;
        if (versions.count > 1 && versionedPaths.count > 1)
            sample.versionLabel = sample.choice.resource.versionNumber;
        for (NSUInteger i = 0; i < label.length; i++) {
            if ([label characterAtIndex:i] != '/') continue;
            NSString *prefix = [label substringToIndex:i + 1];
            if ([prefixes countForObject:prefix] == 1) {
                sample.compactSourceLabel = [prefix stringByAppendingString:@"…"];
                break;
            }
        }
        if (!sample.compactSourceLabel && common.length > 1 && common.length < label.length) {
            NSUInteger start = [label rangeOfComposedCharacterSequenceAtIndex:common.length].location;
            if (start > 1) sample.compactSourceLabel = [@"…" stringByAppendingString:[label substringFromIndex:start]];
        }
    }
}

// Adding or removing a row often leaves the exact same probes for the
// remaining fonts. Only cache geometry, never the text view or its glyph hits.
- (NSSize)measureText:(NSString *)text vertical:(BOOL)vertical area:(NSSize)area
            pointSize:(CGFloat)size usingView:(GAComparisonTextView *)view {
    CGFloat length = vertical ? area.height : area.width;
    if (!text.length) text = self.choice.title;
    if (_measuredText != text || _measuredVertical != vertical || _measuredLength != length) {
        _measuredText = text;
        _measuredVertical = vertical;
        _measuredLength = length;
        _nextMeasurement = 0;
    }
    for (NSUInteger i = 0; i < MIN(_nextMeasurement, GAComparisonMeasureCount); i++)
        if (_measurements[i].size == size) return _measurements[i].bounds;

    CGFloat height = [view layoutSample:self text:text vertical:vertical area:area pointSize:size];
    NSSize bounds = NSMakeSize(NSWidth(view.textLayoutManager.usageBoundsForTextContainer), height);
    _measurements[_nextMeasurement++ % GAComparisonMeasureCount] = (GAComparisonMeasure){size, bounds};
    return bounds;
}

- (NSFont *)fontAtSize:(CGFloat)size {
    if (!_font) {
        CTFontDescriptorRef descriptor = [self.choice copyDescriptor];
        _font = CFBridgingRelease(CTFontCreateWithFontDescriptor(descriptor, size, NULL));
        CFRelease(descriptor);
    }
    if (_font.pointSize == size) return _font;
    return CFBridgingRelease(CTFontCreateCopyWithAttributes((__bridge CTFontRef)_font, size, NULL, NULL));
}

// Distances before and after the baseline, cached in em units per instance.
- (NSSize)metricsForFont:(NSFont *)font vertical:(BOOL)vertical {
    NSSize *metrics = vertical ? &_verticalMetrics : &_horizontalMetrics;
    CTFontRef face = (__bridge CTFontRef)font;
    if (NSEqualSizes(*metrics, NSZeroSize)) {
        CGFloat before, after;
        CGFloat units = font.pointSize;
        NSData *vhea = vertical ? CFBridgingRelease(CTFontCopyTable(face, kCTFontTableVhea, 0)) : nil;
        if (vertical && vhea.length < 36) {
            // Without vhea Core Text may synthesize a column from the entire
            // font bounding box. Center the horizontal metric span instead.
            NSSize horizontal = [self metricsForFont:font vertical:NO];
            before = after = (horizontal.width + horizontal.height) / 2;
        } else if (vertical) {
            NSDictionary *attributes = @{(__bridge NSString *)kCTFontOrientationAttribute:
                @(kCTFontOrientationVertical)};
            CTFontDescriptorRef descriptor = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)attributes);
            CTFontRef column = CTFontCreateCopyWithAttributes(face, 0, NULL, descriptor);
            before = CTFontGetAscent(column);
            after = CTFontGetDescent(column);
            CFRelease(column);
            CFRelease(descriptor);
        } else if (GAReadTypoMetrics(face, self.choice.instance.coordinates, &before, &after)) {
            units = CTFontGetUnitsPerEm(face);
        } else {
            before = CTFontGetAscent(face);
            after = CTFontGetDescent(face);
        }
        *metrics = NSMakeSize(before / units, fabs(after) / units);
    }
    return NSMakeSize(metrics->width * font.pointSize, metrics->height * font.pointSize);
}
@end

@implementation GAComparisonTextView {
    CGFloat _metricStart;
    CGFloat _firstLineBaseline;
    NSMutableArray<NSNumber *> *_sourceIndices;
}
- (CGFloat)metricStart { return _metricStart; }
- (CGFloat)firstLineBaseline { return _firstLineBaseline; }

- (instancetype)initWithTextKit2 {
    if ((self = [super initWithTextKit2])) {
        _glyphColor = NSColor.textColor;
        GAConfigureGlyphTextView(self);
    }
    return self;
}

- (instancetype)initForPreview {
    if ((self = [self initWithTextKit2])) _sourceIndices = [NSMutableArray array];
    return self;
}

- (void)refreshGlyphColor:(NSColor *)color {
    if (_glyphColor == color) return;
    _glyphColor = color;
    // Preserve fixed glyphs, missing-glyph attachments and their source indices.
    [self.textStorage addAttribute:NSForegroundColorAttributeName value:color
                             range:NSMakeRange(0, self.textStorage.length)];
    self.needsDisplay = YES;
}

- (NSUInteger)sourceIndexAtPoint:(NSPoint)point text:(NSString *)text {
    return GAFontSampleIndexAtPoint(self, point, _sourceIndices, text);
}

- (GAGlyphLayoutRun *)glyphAtSourceIndex:(NSUInteger)index text:(NSString *)text {
    return GAFontSampleGlyphAtIndex(self, text, _sourceIndices, index);
}

- (BOOL)getAnchor:(NSPoint *)anchor atSourceIndex:(NSUInteger)index {
    return GAFontSampleAnchor(self, _sourceIndices, index, anchor);
}

- (void)setVertical:(BOOL)vertical length:(CGFloat)length {
    NSTextLayoutOrientation orientation = vertical ? NSTextLayoutOrientationVertical : NSTextLayoutOrientationHorizontal;
    if (self.layoutOrientation != orientation) [self setLayoutOrientation:orientation];
    self.textContainer.containerSize = NSMakeSize(length, 0);
}

- (CGFloat)layoutSample:(GAComparisonSample *)sample text:(NSString *)text vertical:(BOOL)vertical
                   area:(NSSize)area pointSize:(CGFloat)size {
    NSFont *font = [sample fontAtSize:size];
    [self setVertical:vertical length:vertical ? area.height : area.width];
    NSTextLayoutManager *layout = self.textLayoutManager;
    [_sourceIndices removeAllObjects];
    GALayoutFontSample(self, text.length ? text : sample.choice.title, font, self.glyphColor, _sourceIndices);
    // TextKit reports both writing directions in line coordinates. Include
    // the final empty paragraph and keep every native baseline gap intact.
    __block CGFloat first = 0, last = 0;
    __block BOOL found = NO;
    [layout enumerateTextLayoutFragmentsFromLocation:nil
        options:NSTextLayoutFragmentEnumerationOptionsEnsuresLayout |
                NSTextLayoutFragmentEnumerationOptionsEnsuresExtraLineFragment
        usingBlock:^BOOL(NSTextLayoutFragment *fragment) {
            NSArray<NSTextLineFragment *> *lines = fragment.textLineFragments;
            if (lines.count) {
                if (!found) first = GALineBaseline(fragment, lines.firstObject);
                last = GALineBaseline(fragment, lines.lastObject);
                found = YES;
            }
            return YES;
        }];
    NSSize metrics = [sample metricsForFont:font vertical:vertical];
    _firstLineBaseline = first;
    _metricStart = first - metrics.width;
    return last + metrics.height - _metricStart;
}

@end

@implementation GAComparisonFit {
    NSSize _area;
    BOOL _vertical;
    CGFloat _limits[3];
    GAComparisonSample *_limiting[3];
}

- (instancetype)initWithArea:(NSSize)area vertical:(BOOL)vertical {
    if ((self = [super init])) {
        _area = area;
        _vertical = vertical;
        _limits[0] = _limits[1] = _limits[2] = vertical ? area.width : area.height;
    }
    return self;
}

- (BOOL)matchesArea:(NSSize)area vertical:(BOOL)vertical {
    return _vertical == vertical && NSEqualSizes(_area, area);
}

- (void)includeSample:(GAComparisonSample *)sample text:(NSString *)text usingView:(GAComparisonTextView *)view {
    CGFloat length = _vertical ? _area.height : _area.width;
    CGFloat depth = _vertical ? _area.width : _area.height;
    // TextKit reports usage in line coordinates for both writing directions.
    CGFloat (^extent)(CGFloat) = ^CGFloat(CGFloat size) {
        NSSize bounds = [sample measureText:text vertical:self->_vertical area:self->_area pointSize:size usingView:view];
        return bounds.width <= length ? bounds.height : INFINITY;
    };

    // A smaller region cannot fit a larger size. Reuse the last layout when
    // the next region starts at the same upper bound.
    CGFloat previous = 0, height = 0;
    const CGFloat step = 1.0 / 32;
    for (NSInteger i = 2; i >= 0; i--) {
        CGFloat span = depth * (i + 2) / 4;
        CGFloat high = i == 2 ? _limits[i] : MIN(_limits[i], _limits[i + 1]);
        if (high != previous) height = extent(high);
        if (height > span) {
            // Search on a fixed grid so measuring the limiting fonts first
            // gives the same result as measuring in list order.
            // Zero asks Core Text for a default size. Use the first positive grid point.
            CGFloat low = step;
            high -= step;
            while (high > low) {
                CGFloat size = ceil((low + high) / (2 * step)) * step;
                CGFloat measured = extent(size);
                if (measured <= span) {
                    low = size;
                    height = measured;
                } else high = size - step;
            }
            high = low;
        }
        if (high < _limits[i]) {
            _limits[i] = high;
            _limiting[i] = sample;
        }
        previous = high;
    }
}

- (CGFloat)pointSize {
    // Soften the plateaus before a new line fits, without exceeding the full region.
    return (_limits[0] + _limits[1] + 2 * _limits[2]) / 4;
}

// Different fonts can wrap differently at the final shared size.
- (void)measureDepthOfSample:(GAComparisonSample *)sample text:(NSString *)text
                  pointSize:(CGFloat)size usingView:(GAComparisonTextView *)view {
    if (_measuredPointSize != size) {
        _measuredPointSize = size;
        _usedDepth = 0;
    }
    NSSize bounds = [sample measureText:text vertical:_vertical area:_area pointSize:size usingView:view];
    _usedDepth = MAX(_usedDepth, ceil(bounds.height));
}

- (NSArray<GAComparisonSample *> *)limitingSamples {
    NSMutableArray *samples = [NSMutableArray arrayWithCapacity:3];
    for (NSUInteger i = 0; i < 3; i++) {
        GAComparisonSample *sample = _limiting[i];
        if (sample && ![samples containsObject:sample]) [samples addObject:sample];
    }
    return samples;
}
@end

void GADrawComparisonSeparator(NSRect frame, BOOL vertical, BOOL leading, CGFloat pixel) {
    NSRectEdge edge = vertical ? (leading ? NSMaxXEdge : NSMinXEdge) : (leading ? NSMinYEdge : NSMaxYEdge);
    NSRect line, remainder;
    NSDivideRect(frame, &line, &remainder, pixel, edge);
    NSRectFillUsingOperation(line, NSCompositingOperationSourceOver);
}

@interface GAComparisonRow : NSView
@property (nonatomic, strong) GAPreviewColors *pinnedColors;
@property (nonatomic) BOOL vertical;
@end
@implementation GAComparisonRow
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    if (!self.pinnedColors) return;
    [[self.pinnedColors colorForRole:GAPreviewColorBackground] setFill];
    NSRectFill(self.bounds);
    [self.pinnedColors.comparisonSeparatorColor setFill];
    GADrawComparisonSeparator(self.bounds, self.vertical, NO, 1 / MAX(1, self.window.backingScaleFactor));
}
// Let the collection locate the row without giving the text view the click.
- (NSView *)hitTest:(NSPoint)point { return [super hitTest:point] ? self : nil; }
@end

@implementation GAComparisonItem {
    NSSize _sampleSize;
    NSImageView *_pin;
    GAComparisonPin _pinState;
    GAComparisonTextView *_label;
    GAComparisonTextView *_preview;
    GAComparisonTextView *_reference;
    __weak GAComparisonSample *_referenceSample;
    NSString *_fullLabel;
    NSString *_compactSource;
    NSString *_compactAxes;
    NSUInteger _sourceSuffixLength;
}
- (void)loadView {
    self.view = [[GAComparisonRow alloc] initWithFrame:NSZeroRect];
    _label = [[GAComparisonTextView alloc] initWithTextKit2];
    _label.textContainer.maximumNumberOfLines = 1;
    _label.textContainer.lineBreakMode = NSLineBreakByTruncatingTail;
    _preview = [[GAComparisonTextView alloc] initForPreview];
    [self.view addSubview:_label];
    [self.view addSubview:_preview];
}

- (NSArray<NSView *> *)draggingViews {
    return ((GAComparisonRow *)self.view).pinnedColors ? @[_label, _preview, _pin] : @[self.view];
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
    GAComparisonRow *row = (id)self.view;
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

- (void)showLabelForSample:(GAComparisonSample *)sample vertical:(BOOL)vertical length:(CGFloat)length
                    colors:(GAPreviewColors *)colors {
    GAFontChoice *choice = sample.choice;
    NSString *name = sample.preciseTitle ?: choice.title;
    NSString *source = sample.sourceLabel;
    NSString *version = sample.versionLabel;
    if (version) source = [NSString stringWithFormat:@"%@, %@", version, source];
    NSString *title = source ? [name stringByAppendingFormat:@" (%@)", source] : name;
    if (_label.glyphColor == colors.comparisonTitleColor && [_fullLabel isEqual:title] &&
        (_compactAxes == sample.compactAxes || [_compactAxes isEqual:sample.compactAxes]) &&
        (_compactSource == sample.compactSourceLabel || [_compactSource isEqual:sample.compactSourceLabel]) &&
        _label.textContainer.containerSize.width == length &&
        (_label.layoutOrientation == NSTextLayoutOrientationVertical) == vertical) return;
    _fullLabel = title;
    _compactSource = sample.compactSourceLabel;
    _compactAxes = sample.compactAxes;
    _label.glyphColor = colors.comparisonTitleColor;
    [self.view setAccessibilityLabel:title];
    NSString *family = choice.resource.displayFamily;
    CGFloat size = NSFont.smallSystemFontSize;
    NSMutableAttributedString *label = [[NSMutableAttributedString alloc] initWithString:title
        attributes:@{NSFontAttributeName:[NSFont systemFontOfSize:size],
                     NSForegroundColorAttributeName:_label.glyphColor}];
    [label addAttribute:NSFontAttributeName value:[NSFont systemFontOfSize:size weight:NSFontWeightMedium]
                  range:NSMakeRange(0, family.length)];
    if (source) [label addAttribute:NSForegroundColorAttributeName value:colors.comparisonSourceColor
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
    // Only the title can shrink from here. Keep the fitted suffix for recoloring.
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
            [self shortenLabel:label range:NSMakeRange(1, styleLength) middle:NO length:length];
        }
    }
    [_label setVertical:vertical length:length];
}

- (void)refreshColors:(GAPreviewColors *)colors {
    NSColor *glyph = [colors colorForRole:GAPreviewColorGlyph];
    [_preview refreshGlyphColor:glyph];
    [_reference refreshGlyphColor:glyph];

    NSTextStorage *label = _label.textStorage;
    [label beginEditing];
    [_label refreshGlyphColor:colors.comparisonTitleColor];
    if (_sourceSuffixLength) {
        [label addAttribute:NSForegroundColorAttributeName value:colors.comparisonSourceColor
                      range:NSMakeRange(label.length - _sourceSuffixLength, _sourceSuffixLength)];
    }
    [label endEditing];
    GAComparisonRow *row = (id)self.view;
    if (row.pinnedColors) {
        row.pinnedColors = colors;
        row.needsDisplay = YES;
        _pin.contentTintColor = colors.comparisonTitleColor;
    }
}

static const CGFloat GALabelHeight = 32, GALabelLineHeight = 14, GALabelGap = -2;
static const CGFloat GAPreviewEnd = 28, GAPreviewSide = 16;
static const CGFloat GAPinSize = 10, GAPinGap = 4;

+ (NSSize)itemSizeForLength:(CGFloat)length depth:(CGFloat)depth vertical:(BOOL)vertical {
    CGFloat across = GALabelHeight + GALabelGap + GAPreviewEnd + depth;
    return vertical ? NSMakeSize(across, length) : NSMakeSize(length, across);
}

+ (NSSize)previewAreaForSize:(NSSize)size vertical:(BOOL)vertical {
    NSSize padding = [self itemSizeForLength:2 * GAPreviewSide depth:0 vertical:vertical];
    return NSMakeSize(MAX(1, size.width - padding.width), MAX(1, size.height - padding.height));
}

// From the title line to the far edge of the shared preview area.
+ (NSRect)contentRectForFrame:(NSRect)frame vertical:(BOOL)vertical {
    CGFloat start = (GALabelHeight - GALabelLineHeight) / 2;
    if (vertical) {
        start += 1; // Optical inset of the vertical title on the right.
        return NSMakeRect(NSMinX(frame) + GAPreviewEnd, NSMinY(frame) + GAPreviewSide,
                          NSWidth(frame) - GAPreviewEnd - start, NSHeight(frame) - 2 * GAPreviewSide);
    }
    return NSMakeRect(NSMinX(frame) + GAPreviewSide, NSMinY(frame) + start,
                      NSWidth(frame) - 2 * GAPreviewSide, NSHeight(frame) - start - GAPreviewEnd);
}

- (void)showSample:(GAComparisonSample *)sample text:(NSString *)text
          vertical:(BOOL)vertical pointSize:(CGFloat)pointSize size:(NSSize)size
            colors:(GAPreviewColors *)colors pin:(GAComparisonPin)pin {
    self.representedObject = sample;
    // Reused rows can enter a held comparison before AppKit sets their frame.
    _sampleSize = size;
    // Any change to the sample, text or geometry invalidates the alternate.
    if (_reference) {
        [_reference.superview removeFromSuperview];
        _reference = nil;
        _referenceSample = nil;
        _preview.hidden = NO;
    }
    GAComparisonRow *row = (id)self.view;
    BOOL pinned = pin != GAComparisonPinNone;
    // Reuse can switch which views carry the hidden state.
    if (pinned != (row.pinnedColors != nil)) [self setDragHidden:NO lifting:NO];
    if (pinned || row.pinnedColors) {
        row.pinnedColors = pinned ? colors : nil;
        row.vertical = vertical;
        row.needsDisplay = YES;
    }
    _preview.glyphColor = [colors colorForRole:GAPreviewColorGlyph];
    NSSize area = [GAComparisonItem previewAreaForSize:size vertical:vertical];
    CGFloat prefix = pinned ? GAPinSize + GAPinGap : 0;
    CGFloat length = MAX(1, (vertical ? area.height : area.width) - prefix);
    [self showLabelForSample:sample vertical:vertical length:length colors:colors];
    NSRect content = [GAComparisonItem contentRectForFrame:(NSRect){NSZeroPoint, size} vertical:vertical];
    _label.frame = vertical
        ? NSMakeRect(NSMaxX(content) - GALabelLineHeight, NSMinY(content) + prefix, GALabelLineHeight, length)
        : NSMakeRect(NSMinX(content) + prefix, NSMinY(content), length, GALabelLineHeight);
    if (pinned) {
        if (!_pin) {
            _pin = [[NSImageView alloc] initWithFrame:NSZeroRect];
            _pin.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:GAPinSize
                                                                                        weight:NSFontWeightRegular];
            [_pin setAccessibilityElement:NO];
            [row addSubview:_pin];
        }
        if (_pinState != pin) {
            NSString *symbol = pin == GAComparisonPinInList ? @"pin.fill" : @"pin";
            _pin.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
            _pinState = pin;
        }
        _pin.contentTintColor = colors.comparisonTitleColor;
        _pin.frame = vertical
            ? NSMakeRect(NSMidX(_label.frame) - GAPinSize / 2, GAPreviewSide, GAPinSize, GAPinSize)
            : NSMakeRect(GAPreviewSide, NSMidY(_label.frame) - GAPinSize / 2, GAPinSize, GAPinSize);
    }
    _pin.hidden = !pinned;
    CGFloat extent = [_preview layoutSample:sample text:text vertical:vertical area:area pointSize:pointSize];
    CGFloat across = vertical ? area.width : area.height;
    CGFloat offset = MAX(0, (across - extent) / 2) - _preview.metricStart;
    // Leave room for the native line box even when it exceeds the metric box.
    CGFloat span = MAX(1, across + GAPreviewEnd - offset);
    _preview.frame = vertical
        ? NSMakeRect(0, GAPreviewSide, span, area.height)
        : NSMakeRect(GAPreviewSide, GALabelHeight + GALabelGap + offset, area.width, span);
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

- (void)showReference:(GAComparisonSample *)reference text:(NSString *)text pointSize:(CGFloat)pointSize
        atSourceIndex:(NSUInteger)index {
    BOOL vertical = _preview.layoutOrientation == NSTextLayoutOrientationVertical;
    if (!_reference) {
        // The entire line may use the side margins. Keep shifted lines out of
        // the title and neighboring rows without changing the wrapping width.
        NSRect bounds = {NSZeroPoint, _sampleSize};
        if (vertical) bounds.size.width = NSMinX(_label.frame);
        else {
            bounds.origin.y = NSMaxY(_label.frame);
            bounds.size.height -= bounds.origin.y;
        }
        GAComparisonRow *clip = [[GAComparisonRow alloc] initWithFrame:bounds];
        clip.clipsToBounds = YES;
        [self.view addSubview:clip positioned:NSWindowBelow relativeTo:_label];
        _reference = [[GAComparisonTextView alloc] initForPreview];
        // First layer attachment can round a fractional baseline offset.
        _reference.wantsLayer = YES;
        [clip addSubview:_reference];
        _reference.glyphColor = _preview.glyphColor;
    }
    // Consecutive Space presses can use different rows without a layout change.
    if (_referenceSample != reference) {
        NSSize area = [GAComparisonItem previewAreaForSize:_sampleSize vertical:vertical];
        // The displayed string can already contain this row's .notdef attachments.
        GAComparisonSample *row = self.representedObject;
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
    NSRect frame = [_reference.superview convertRect:_preview.frame fromView:self.view];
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
    _reference.superview.hidden = NO;
}

- (void)hideReference {
    _reference.superview.hidden = YES;
    _preview.hidden = NO;
}
@end
