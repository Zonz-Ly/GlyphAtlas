#import "GAComparisonLayout.h"
#import "GAGlyphTextLayout.h"
#import "FontLayout/GASubstitutionEngine.h"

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

// One normal fit probes three limits and the final shared size.
enum { GAComparisonMeasureCount = 4 };
typedef struct {
    CGFloat size;
    NSSize bounds;
} GAComparisonMeasure;

@interface GAFontCollectionMember ()
@property (nonatomic, strong) GAFontChoice *choice;
@end

@implementation GAFontCollectionMember {
    NSDictionary *_missingReference;
}
- (instancetype)initWithChoice:(GAFontChoice *)choice {
    if ((self = [super init])) _choice = choice;
    return self;
}
- (instancetype)initWithMissingReference:(NSDictionary *)reference {
    if ((self = [super init])) _missingReference = reference;
    return self;
}
- (void)resolveWithChoice:(GAFontChoice *)choice {
    if ([_missingReference isEqual:choice.reference]) {
        _choice = choice;
        _missingReference = nil;
    }
}
- (NSDictionary *)reference { return self.choice.reference ?: _missingReference; }
@end

@interface GAComparisonSample ()
@property (nonatomic, copy) NSString *preciseTitle;
@property (nonatomic, copy) NSString *compactAxes;
@property (nonatomic, copy) NSString *sourceLabel;
@property (nonatomic, copy) NSString *compactSourceLabel;
@property (nonatomic, copy) NSString *versionLabel;
@end

@interface GAComparisonTextView ()
- (GAComparisonSample *)measuredRowForSample:(GAComparisonSample *)sample;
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
    return [self initWithMember:[[GAFontCollectionMember alloc] initWithChoice:choice]];
}

- (instancetype)initWithMember:(GAFontCollectionMember *)member {
    if ((self = [super init])) _member = member;
    return self;
}

- (GAFontChoice *)choice { return self.member.choice; }

+ (NSArray<GAComparisonSample *> *)samplesForChoices:(NSArray<GAFontChoice *> *)choices {
    NSMutableArray *samples = [NSMutableArray arrayWithCapacity:choices.count];
    for (GAFontChoice *choice in choices)
        [samples addObject:[[GAComparisonSample alloc] initWithChoice:choice]];
    return samples.copy;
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
        sample.member.choice = [[GAFontChoice alloc] initWithURL:source reference:reference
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

- (BOOL)hasMeasurementsForText:(NSString *)text vertical:(BOOL)vertical length:(CGFloat)length {
    return _measuredText == text && _measuredVertical == vertical && _measuredLength == length;
}

- (BOOL)getMeasuredBounds:(NSSize *)bounds text:(NSString *)text vertical:(BOOL)vertical
                   length:(CGFloat)length pointSize:(CGFloat)size {
    if (![self hasMeasurementsForText:text vertical:vertical length:length]) return NO;
    for (NSUInteger i = 0; i < MIN(_nextMeasurement, GAComparisonMeasureCount); i++) {
        if (_measurements[i].size != size) continue;
        *bounds = _measurements[i].bounds;
        return YES;
    }
    return NO;
}

// Each row must establish its own font and normalized metrics at the original
// first size. The same instance first measured at a different size may round differently.
- (BOOL)canReuseMeasurementsFrom:(GAComparisonSample *)other vertical:(BOOL)vertical pointSize:(CGFloat)size {
    NSFont *font = [self fontAtSize:size];
    [self metricsForFont:font vertical:vertical];
    NSSize metrics = vertical ? _verticalMetrics : _horizontalMetrics;
    NSSize previous = vertical ? other->_verticalMetrics : other->_horizontalMetrics;
    return NSEqualSizes(metrics, previous) && [font isEqual:[other fontAtSize:size]];
}

- (NSSize)measureText:(NSString *)text vertical:(BOOL)vertical area:(NSSize)area
            pointSize:(CGFloat)size usingView:(GAComparisonTextView *)view {
    CGFloat length = vertical ? area.height : area.width;
    if (!text.length) text = self.choice.title;
    NSSize bounds;
    if ([self getMeasuredBounds:&bounds text:text vertical:vertical length:length pointSize:size]) return bounds;
    GAComparisonSample *other = [view measuredRowForSample:self];
    BOOL reuse = other != self &&
        [other getMeasuredBounds:&bounds text:text vertical:vertical length:length pointSize:size] &&
        [self canReuseMeasurementsFrom:other vertical:vertical pointSize:size];
    if (!reuse) {
        CGFloat height = [view layoutSample:self text:text vertical:vertical area:area pointSize:size];
        bounds = NSMakeSize(NSWidth(view.textLayoutManager.usageBoundsForTextContainer), height);
    }
    if (![self hasMeasurementsForText:text vertical:vertical length:length]) {
        _measuredText = text;
        _measuredVertical = vertical;
        _measuredLength = length;
        _nextMeasurement = 0;
    }
    _measurements[_nextMeasurement++ % GAComparisonMeasureCount] = (GAComparisonMeasure){size, bounds};
    return bounds;
}
@end

#pragma mark - TextKit layout

@implementation GAComparisonTextView {
    NSMutableArray<NSNumber *> *_sourceIndices;
    NSMapTable<GAFontChoice *, GAComparisonSample *> *_measuredRows;
}

- (instancetype)initWithTextKit2 {
    if ((self = [super initWithTextKit2])) {
        _glyphColor = NSColor.textColor;
        GAConfigureGlyphTextView(self);
    }
    return self;
}

// Only exact immutable choices share measurements. The measurement view
// never extends the lifetime of a removed row or its font.
- (GAComparisonSample *)measuredRowForSample:(GAComparisonSample *)sample {
    if (!_measuredRows) _measuredRows = [NSMapTable mapTableWithKeyOptions:
        NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
        valueOptions:NSPointerFunctionsWeakMemory];
    GAFontChoice *choice = sample.choice;
    GAComparisonSample *row = [_measuredRows objectForKey:choice];
    // A moved source may have replaced the original row's choice.
    if (row.choice == choice) return row;
    [_measuredRows setObject:sample forKey:choice];
    return sample;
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
    [_sourceIndices removeAllObjects];
    GALineBaselines baselines = GALayoutFontSample(self, text.length ? text : sample.choice.title,
        font, self.glyphColor, _sourceIndices);
    NSSize metrics = [sample metricsForFont:font vertical:vertical];
    _firstLineBaseline = baselines.first;
    _metricStart = baselines.first - metrics.width;
    return baselines.last + metrics.height - _metricStart;
}

@end

#pragma mark - Shared point size and depth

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
