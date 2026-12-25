#import "GAUnicodeCodesView.h"
#import "Font/GAUnicode.h"

static const CGFloat GACodeColumnLeadingInset = 8.0;

static const CGFloat GABadgeHeight = 16.0;
static const CGFloat GABadgeGap = 3.0;
static const CGFloat GABadgeHorizontalPadding = 4.0;

static NSFont *GABadgeFont(void) {
    return [NSFont monospacedDigitSystemFontOfSize:NSFont.labelFontSize weight:NSFontWeightRegular];
}

static CGFloat GABadgeWidth(NSString *text, NSDictionary *attributes) {
    return ceil([text sizeWithAttributes:attributes].width) + 2 * GABadgeHorizontalPadding;
}

@interface GAUnicodeBadgeLabel : NSTextField
@property (nonatomic, getter=isRowSelected) BOOL rowSelected;
+ (instancetype)labelWithText:(NSString *)text scalar:(uint32_t)scalar;
@end

@implementation GAUnicodeBadgeLabel {
    uint32_t _scalar;
    BOOL _didResolveName;
    NSTextFieldCell *_expansionCell;
}

+ (instancetype)labelWithText:(NSString *)text scalar:(uint32_t)scalar {
    GAUnicodeBadgeLabel *label = [self labelWithString:text];
    label->_scalar = scalar;
    label.font = GABadgeFont();
    label.alignment = NSTextAlignmentCenter;
    label.lineBreakMode = NSLineBreakByClipping;
    label.accessibilityElement = NO;
    label.allowsExpansionToolTips = YES;
    return label;
}

- (void)setRowSelected:(BOOL)rowSelected {
    _rowSelected = rowSelected;
    self.alphaValue = rowSelected ? 1.0 : 0.75;
}

- (NSRect)expansionFrameWithFrame:(NSRect)contentFrame {
    if (!_didResolveName) {
        _didResolveName = YES;
        NSString *name = GAUnicodeNameForScalar(_scalar);
        if (name.length) {
            _expansionCell = [[NSTextFieldCell alloc] initTextCell:name];
            _expansionCell.font = self.font;
            _expansionCell.lineBreakMode = NSLineBreakByClipping;
        }
    }
    if (!_expansionCell) return NSZeroRect;
    NSView *badge = self.superview;
    if (badge) contentFrame = [self convertRect:badge.bounds fromView:badge];
    BOOL rtl = self.userInterfaceLayoutDirection == NSUserInterfaceLayoutDirectionRightToLeft;
    _expansionCell.alignment = rtl ? NSTextAlignmentRight : NSTextAlignmentLeft;
    CGFloat width = ceil(_expansionCell.cellSize.width) + 2 * GABadgeHorizontalPadding;
    if (rtl) contentFrame.origin.x = NSMaxX(contentFrame) - width;
    contentFrame.size.width = width;
    return contentFrame;
}

- (void)drawWithExpansionFrame:(NSRect)contentFrame inView:(NSView *)view {
    _expansionCell.textColor = self.isRowSelected ? NSColor.labelColor : NSColor.secondaryLabelColor;
    CGFloat verticalInset = MAX(0, (NSHeight(contentFrame) - _expansionCell.cellSize.height) / 2);
    [_expansionCell drawInteriorWithFrame:NSInsetRect(contentFrame, GABadgeHorizontalPadding, verticalInset)
                                  inView:view];
}

@end

@interface GAUnicodeBadgeView : NSView
@property (nonatomic) NSUInteger index;
@property (nonatomic, strong, readonly) GAUnicodeBadgeLabel *label;
@property (nonatomic) NSBackgroundStyle backgroundStyle;
- (instancetype)initWithText:(NSString *)text scalar:(uint32_t)scalar;
@end

@implementation GAUnicodeBadgeView

- (instancetype)initWithText:(NSString *)text scalar:(uint32_t)scalar {
    self = [super initWithFrame:NSZeroRect];
    if (self) {
        _label = [GAUnicodeBadgeLabel labelWithText:text scalar:scalar];
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_label];
        [NSLayoutConstraint activateConstraints:@[
            [_label.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_label.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_label.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        ]];
    }
    return self;
}

- (void)setBackgroundStyle:(NSBackgroundStyle)backgroundStyle {
    _backgroundStyle = backgroundStyle;
    _label.textColor = backgroundStyle == NSBackgroundStyleEmphasized
        ? NSColor.alternateSelectedControlTextColor : NSColor.secondaryLabelColor;
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    BOOL emphasized = self.backgroundStyle == NSBackgroundStyleEmphasized;
    NSColor *background = emphasized
        ? [[NSColor alternateSelectedControlTextColor] colorWithAlphaComponent:0.16]
        : [[NSColor labelColor] colorWithAlphaComponent:0.07];
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:self.bounds
                                                        xRadius:4
                                                        yRadius:4];
    [background setFill];
    [path fill];
}

@end

/// Long cmap alias lists keep their full height and width, but only install nearby labels.
static const NSUInteger GAEagerBadgeCount = 64;

static NSString *GACodeText(uint32_t scalar) {
    return [NSString stringWithFormat:@"%04X", scalar];
}

// Decimal figures have a common advance in GABadgeFont. Keep the number
// of digits and every A–F in place, including the implied leading zeroes.
static uint32_t GABadgeWidthKey(uint32_t scalar) {
    // Seven width classes per hex digit. The initial 1 distinguishes lengths.
    uint32_t key = 1;
    for (unsigned n = 0; n < 4 || scalar; n++, scalar >>= 4)
        key = key * 7 + (MAX(9u, scalar & 15) - 9);
    return key;
}

@implementation GAUnicodeCodesView {
    NSRange _installed;
    __weak NSClipView *_clip;
}

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) self.translatesAutoresizingMaskIntoConstraints = NO;
    return self;
}

- (BOOL)isFlipped { return YES; }

+ (CGFloat)heightForScalars:(NSArray<NSNumber *> *)scalars {
    return scalars.count ? scalars.count * (GABadgeHeight + GABadgeGap) - GABadgeGap : 0;
}

+ (CGFloat)widthForScalars:(NSArray<NSNumber *> *)scalars {
    if (!scalars.count) return 0;
    CGFloat width = 0;
    NSDictionary *attributes = @{NSFontAttributeName:GABadgeFont()};
    NSMutableIndexSet *seen = scalars.count > GAEagerBadgeCount ? [NSMutableIndexSet indexSet] : nil;
    for (NSNumber *number in scalars) {
        uint32_t scalar = number.unsignedIntValue;
        if (seen) {
            NSUInteger key = GABadgeWidthKey(scalar);
            if ([seen containsIndex:key]) continue;
            [seen addIndex:key];
        }
        width = MAX(width, GABadgeWidth(GACodeText(scalar), attributes));
    }
    return width + GACodeColumnLeadingInset;
}

- (void)trackViewport {
    NSClipView *clip = _unicodeScalars.count > GAEagerBadgeCount && self.window
        ? self.enclosingScrollView.contentView : nil;
    if (clip == _clip) return;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSString *name in @[NSViewBoundsDidChangeNotification, NSViewFrameDidChangeNotification]) {
        if (_clip) [center removeObserver:self name:name object:_clip];
        if (clip) [center addObserver:self selector:@selector(viewportChanged:) name:name object:clip];
    }
    _clip = clip;
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self trackViewport];
    if (_unicodeScalars.count > GAEagerBadgeCount) self.needsLayout = YES;
}

- (void)viewportChanged:(NSNotification *)notification {
    (void)notification;
    [self updateViewport];
}

- (void)setUnicodeScalars:(NSArray<NSNumber *> *)unicodeScalars {
    if ([_unicodeScalars isEqualToArray:unicodeScalars]) return;
    _unicodeScalars = [unicodeScalars copy];
    [self trackViewport];
    self.subviews = @[];
    _installed = NSMakeRange(0, 0);
    if (_unicodeScalars.count > GAEagerBadgeCount) {
        _columnWidth = [self.class widthForScalars:_unicodeScalars];
        self.needsLayout = YES;
    } else {
        _columnWidth = [self installBadgesInRange:NSMakeRange(0, _unicodeScalars.count)];
    }
}

- (CGFloat)installBadgesInRange:(NSRange)range {
    for (GAUnicodeBadgeView *badge in self.subviews.copy)
        if (!NSLocationInRange(badge.index, range)) [badge removeFromSuperview];
    CGFloat width = 0;
    for (NSUInteger i = range.location; i < NSMaxRange(range); i++) {
        if (NSLocationInRange(i, _installed)) continue;
        uint32_t scalar = _unicodeScalars[i].unsignedIntValue;
        NSString *text = GACodeText(scalar);
        GAUnicodeBadgeView *badge = [[GAUnicodeBadgeView alloc] initWithText:text scalar:scalar];
        badge.index = i;
        badge.backgroundStyle = self.backgroundStyle;
        badge.label.rowSelected = self.isRowSelected;
        badge.translatesAutoresizingMaskIntoConstraints = NO;
        CGFloat badgeWidth = GABadgeWidth(text, @{NSFontAttributeName:badge.label.font});
        width = MAX(width, badgeWidth + GACodeColumnLeadingInset);
        [self addSubview:badge];
        [NSLayoutConstraint activateConstraints:@[
            [badge.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [badge.widthAnchor constraintEqualToConstant:badgeWidth],
            [badge.heightAnchor constraintEqualToConstant:GABadgeHeight],
            [badge.topAnchor constraintEqualToAnchor:self.topAnchor constant:i * (GABadgeHeight + GABadgeGap)],
        ]];
    }
    _installed = range;
    return width;
}

- (void)layout {
    [self updateViewport];
    [super layout];
}

- (void)updateViewport {
    if (_unicodeScalars.count <= GAEagerBadgeCount || !self.window) return;
    NSClipView *clip = _clip;
    NSRect viewport = clip ? [self convertRect:clip.bounds fromView:clip] : self.visibleRect;
    NSRect visible = NSIntersectionRect(viewport, self.bounds);
    if (NSIsEmptyRect(visible)) return;

    // Install in small batches and retain the overlap during smooth scrolling.
    const NSUInteger batch = 8;
    CGFloat step = GABadgeHeight + GABadgeGap;
    NSUInteger first = floor(NSMinY(visible) / step);
    NSUInteger end = ceil(NSMaxY(visible) / step);
    first -= first % batch;
    end = MIN(_unicodeScalars.count, ((end + batch - 1) / batch) * batch);
    if (first >= end) return;
    NSRange range = NSMakeRange(first, end - first);
    if (!NSEqualRanges(range, _installed)) [self installBadgesInRange:range];
}

- (void)setRowSelected:(BOOL)rowSelected {
    _rowSelected = rowSelected;
    for (GAUnicodeBadgeView *badge in self.subviews) badge.label.rowSelected = rowSelected;
}

- (void)setBackgroundStyle:(NSBackgroundStyle)backgroundStyle {
    _backgroundStyle = backgroundStyle;
    for (GAUnicodeBadgeView *badge in self.subviews) badge.backgroundStyle = backgroundStyle;
}

- (NSString *)accessibilityLabel {
    NSMutableArray *codes = [NSMutableArray arrayWithCapacity:_unicodeScalars.count];
    for (NSNumber *number in _unicodeScalars) [codes addObject:GACodeText(number.unsignedIntValue)];
    return [codes componentsJoinedByString:@", "];
}
@end
