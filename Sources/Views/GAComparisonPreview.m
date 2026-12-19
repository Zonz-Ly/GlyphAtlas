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
                   area:(NSSize)area pointSize:(CGFloat)size singleLine:(BOOL)single {
    NSFont *font = [sample fontAtSize:size];
    NSTextLayoutOrientation orientation = vertical ? NSTextLayoutOrientationVertical : NSTextLayoutOrientationHorizontal;
    if (self.layoutOrientation != orientation) [self setLayoutOrientation:orientation];
    self.textContainer.containerSize = NSMakeSize(vertical ? area.height : area.width, 0);
    NSTextLayoutManager *layout = self.textLayoutManager;
    if (text.length) {
        GALayoutFontSample(self, text, font);
    } else {
        // Font names remain readable even when the localized name uses another script.
        self.textStorage.attributedString = [[NSAttributedString alloc] initWithString:sample.choice.title
            attributes:GAInputTextAttributes(font, NSColor.textColor)];
        [layout ensureLayoutForRange:layout.documentRange];
    }
    if (single) {
        NSTextLayoutFragment *first = [layout textLayoutFragmentForLocation:layout.documentRange.location];
        if (first.textLineFragments.count > 1) return CGFLOAT_MAX;
    }
    return ceil(NSHeight(layout.usageBoundsForTextContainer));
}

- (CGFloat)fittingSizeForSample:(GAComparisonSample *)sample text:(NSString *)text
                      vertical:(BOOL)vertical area:(NSSize)area
                       maximum:(CGFloat)maximum limit:(CGFloat)limit {
    CGFloat span = vertical ? area.width : area.height;
    CGFloat low = MIN(9, limit), high = limit;
    while (high > low) {
        CGFloat size = high == limit ? high : ceil((low + high) / 2);
        CGFloat extent = [self layoutSample:sample text:text vertical:vertical area:area
                                   pointSize:size singleLine:size > maximum * 0.5];
        if (extent <= span) low = size;
        else high = size - 1;
    }
    return low;
}
@end

@interface GAComparisonRow : NSView
@property (nonatomic) BOOL vertical;
@end
@implementation GAComparisonRow
- (BOOL)isFlipped { return YES; }
// Let the collection locate the row without giving the text view the click.
- (NSView *)hitTest:(NSPoint)point { return [super hitTest:point] ? self : nil; }
- (void)drawRect:(NSRect)dirtyRect {
    [NSColor.separatorColor setFill];
    NSRect line = self.bounds;
    CGFloat pixel = 1.0 / MAX(1, self.window.backingScaleFactor);
    if (self.vertical) { line.origin.x = NSMaxX(line) - pixel; line.size.width = pixel; }
    else { line.origin.y = NSMaxY(line) - pixel; line.size.height = pixel; }
    NSRectFillUsingOperation(line, NSCompositingOperationSourceOver);
}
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

+ (NSSize)previewAreaForSize:(NSSize)size {
    return NSMakeSize(MAX(1, size.width - 32), MAX(1, size.height - 40));
}

- (void)showSample:(GAComparisonSample *)sample text:(NSString *)text
          vertical:(BOOL)vertical pointSize:(CGFloat)pointSize size:(NSSize)size {
    GAComparisonRow *row = (id)self.view;
    row.vertical = vertical;
    row.needsDisplay = YES;
    row.toolTip = [NSString stringWithFormat:@"%@\n%@", sample.choice.title, sample.choice.url.path];
    [row setAccessibilityLabel:sample.choice.title];
    _label.stringValue = sample.choice.title;
    _label.frame = NSMakeRect(15, 7, MAX(1, size.width-30), 18);
    NSSize area = [GAComparisonItem previewAreaForSize:size];
    CGFloat extent = [_preview layoutSample:sample text:text vertical:vertical area:area pointSize:pointSize singleLine:NO];
    CGFloat across = vertical ? area.width : area.height;
    CGFloat offset = MAX(0, floor((across - extent) / 2));
    _preview.frame = vertical
        ? NSMakeRect(16 + offset, 28, area.width - 2 * offset, area.height)
        : NSMakeRect(16, 28 + offset, area.width, area.height - 2 * offset);
    _preview.needsDisplay = YES;
}
@end
