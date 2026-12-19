#import "GAComparisonPreview.h"
#import "GAMultiGlyphView.h"

@implementation GAComparisonSample {
    NSFont *_font;
}

- (instancetype)initWithChoice:(GAFontChoice *)choice {
    if ((self = [super init])) _choice = choice;
    return self;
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

@end

@implementation GAComparisonTextView
- (instancetype)initWithTextKit2 {
    if ((self = [super initWithTextKit2])) {
        _glyphColor = NSColor.textColor;
        self.editable = NO;
        self.selectable = NO;
        self.drawsBackground = NO;
        self.textContainer.lineFragmentPadding = 0;
        self.textContainer.widthTracksTextView = NO;
        self.textContainer.heightTracksTextView = NO;
        self.verticallyResizable = NO;
        self.horizontallyResizable = NO;
        self.textContainerInset = NSZeroSize;
        self.menu = nil;
        GAEnableGlyphReadback(self.textLayoutManager);
    }
    return self;
}

- (CGFloat)layoutSample:(GAComparisonSample *)sample text:(NSString *)text vertical:(BOOL)vertical
                   area:(NSSize)area pointSize:(CGFloat)size {
    NSFont *font = [sample fontAtSize:size];
    NSTextLayoutOrientation orientation = vertical ? NSTextLayoutOrientationVertical : NSTextLayoutOrientationHorizontal;
    if (self.layoutOrientation != orientation) [self setLayoutOrientation:orientation];
    self.textContainer.containerSize = NSMakeSize(vertical ? area.height : area.width, 0);
    // TextKit sizes the final empty paragraph using the typing font.
    self.typingAttributes = GAInputTextAttributes(font, self.glyphColor);
    NSTextLayoutManager *layout = self.textLayoutManager;
    if (text.length) {
        GALayoutFontSample(self, text, font, self.glyphColor);
    } else {
        // Font names remain readable even when the localized name uses another script.
        self.textStorage.attributedString = [[NSAttributedString alloc] initWithString:sample.choice.title
            attributes:GAInputTextAttributes(font, self.glyphColor)];
        [layout ensureLayoutForRange:layout.documentRange];
    }
    return ceil(NSHeight(layout.usageBoundsForTextContainer));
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

- (void)includeSample:(GAComparisonSample *)sample text:(NSString *)text usingView:(GAComparisonTextView *)view {
    CGFloat length = _vertical ? _area.height : _area.width;
    CGFloat depth = _vertical ? _area.width : _area.height;
    // TextKit reports usage in line coordinates for both writing directions.
    CGFloat (^extent)(CGFloat) = ^CGFloat(CGFloat size) {
        CGFloat height = [view layoutSample:sample text:text vertical:self->_vertical area:self->_area pointSize:size];
        return NSWidth(view.textLayoutManager.usageBoundsForTextContainer) <= length ? height : INFINITY;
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
            CGFloat low = 9;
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
    CGFloat extent = [view layoutSample:sample text:text vertical:_vertical area:_area pointSize:size];
    _usedDepth = MAX(_usedDepth, extent);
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

@interface GAComparisonRow : NSView
@end
@implementation GAComparisonRow
- (BOOL)isFlipped { return YES; }
// Let the collection locate the row without giving the text view the click.
- (NSView *)hitTest:(NSPoint)point { return [super hitTest:point] ? self : nil; }
@end

@implementation GAComparisonItem {
    NSTextField *_label;
    GAComparisonTextView *_preview;
}
- (void)loadView {
    self.view = [[GAComparisonRow alloc] initWithFrame:NSZeroRect];
    _label = [NSTextField labelWithString:@""];
    _label.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightMedium];
    _label.textColor = NSColor.secondaryLabelColor;
    _label.lineBreakMode = NSLineBreakByTruncatingTail;
    _preview = [[GAComparisonTextView alloc] initWithTextKit2];
    [self.view addSubview:_label];
    [self.view addSubview:_preview];
}

// Work in horizontal coordinates. A vertical column is the same cell turned clockwise.
static const CGFloat GALabelTop = 5, GALabelHeight = 18, GALabelGap = 1;
static const CGFloat GAPreviewSide = 16, GAPreviewBottom = 6;

+ (NSSize)itemSizeForLength:(CGFloat)length depth:(CGFloat)depth vertical:(BOOL)vertical {
    CGFloat across = GALabelTop + GALabelHeight + GALabelGap + depth + GAPreviewBottom;
    return vertical ? NSMakeSize(across, length) : NSMakeSize(length, across);
}

+ (NSSize)previewAreaForSize:(NSSize)size vertical:(BOOL)vertical {
    NSSize padding = [self itemSizeForLength:2 * GAPreviewSide depth:0 vertical:vertical];
    return NSMakeSize(MAX(1, size.width - padding.width), MAX(1, size.height - padding.height));
}

- (void)showSample:(GAComparisonSample *)sample text:(NSString *)text
          vertical:(BOOL)vertical pointSize:(CGFloat)pointSize size:(NSSize)size color:(NSColor *)color {
    _preview.glyphColor = color;
    NSView *row = self.view;
    [row setAccessibilityLabel:sample.choice.title];
    _label.stringValue = sample.choice.title;
    CGFloat length = vertical ? size.height : size.width;
    _label.frameRotation = vertical ? 90 : 0;
    NSPoint origin = vertical ? NSMakePoint(size.width - GALabelTop, 15) : NSMakePoint(15, GALabelTop);
    _label.frame = NSMakeRect(origin.x, origin.y, MAX(1, length - 30), GALabelHeight);
    NSSize area = [GAComparisonItem previewAreaForSize:size vertical:vertical];
    CGFloat extent = [_preview layoutSample:sample text:text vertical:vertical area:area pointSize:pointSize];
    CGFloat across = vertical ? area.width : area.height;
    CGFloat offset = MAX(0, floor((across - extent) / 2));
    _preview.frame = vertical
        ? NSMakeRect(GAPreviewBottom + offset, GAPreviewSide, area.width - 2 * offset, area.height)
        : NSMakeRect(GAPreviewSide, GALabelTop + GALabelHeight + GALabelGap + offset,
                     area.width, area.height - 2 * offset);
    _preview.needsDisplay = YES;
}
@end
