#import "GAGlyphViews.h"
#import "Font/GAFontEngine.h"
#import "Font/GAUnicode.h"
#import "GAPreviewColors.h"
#import "GAAppKit.h"
#import "GAInput.h"

static const CGFloat GAVariantNameHeight = 16.0;
static const CGFloat GAVariantVerticalPadding = 5.0;
static const CGFloat GAGlyphSide = 34.0;
// Source-list rows add 6 pt of system content inset, so 4 pt here yields a
// 10 pt visible inset from the sidebar edge.
static const CGFloat GAVariantHorizontalInset = 4.0;
static const CGFloat GACodeLineHeight = 13.0;
// The glyph em and outer insets are product choices; the 54 pt selection
// follows the user's Finder measurement and remains independent of glyph size.
// The requested 0.5 em is the gap BETWEEN advance boxes, independent of
// the gallery's outer inset and the information popover's content margins.
static const CGFloat GAGlyphGalleryEmSize = 44.0;
static const CGFloat GAGlyphGallerySpacingEm = 0.5;
static const CGFloat GAGlyphGallerySelectionSide = 54.0; // User-measured visible Finder highlight.
static const NSTimeInterval GAGlyphGalleryHoverDelay = 0.8; // Finder 14 gallery's initial title delay.
static const CGFloat GAGlyphGalleryInfoHorizontalInset = 10.0;
static const CGFloat GAGlyphGalleryInfoVerticalInset = 4.0;
static const CGFloat GAGlyphGalleryInfoMaxWidth = 400.0;
static NSEdgeInsets GAGlyphGalleryInsets(BOOL showsScroller) {
    CGFloat outer = 11, scrollerBottom = 18;
    if (@available(macOS 26.0, *)) {
        outer = 12;
        scrollerBottom = 17;
    }
    return NSEdgeInsetsMake(outer, outer, showsScroller ? scrollerBottom : outer, outer);
}

static BOOL GAGlyphGalleryShowsLegacyScroller(NSScrollView *scrollView) {
    return scrollView.scrollerStyle == NSScrollerStyleLegacy &&
        scrollView.hasHorizontalScroller && !scrollView.horizontalScroller.hidden;
}

CGFloat GAGlyphGalleryHeightForScrollView(NSScrollView *scrollView) {
    NSEdgeInsets insets = GAGlyphGalleryInsets(GAGlyphGalleryShowsLegacyScroller(scrollView));
    return GAGlyphGallerySelectionSide + insets.top + insets.bottom;
}

static NSRect GAGlyphGallerySelectionRect(NSRect item) {
    return NSMakeRect(NSMidX(item) - GAGlyphGallerySelectionSide * 0.5,
        NSMidY(item) - GAGlyphGallerySelectionSide * 0.5,
        GAGlyphGallerySelectionSide, GAGlyphGallerySelectionSide);
}

NSRect GAGlyphGalleryRevealRect(NSRect item) {
    CGFloat advance = NSWidth(item) - GAGlyphGalleryEmSize * GAGlyphGallerySpacingEm;
    CGFloat width = MAX(advance, GAGlyphGallerySelectionSide);
    NSEdgeInsets insets = GAGlyphGalleryInsets(NO);
    return NSMakeRect(NSMidX(item) - width * 0.5 - insets.left, NSMinY(item),
                      width + insets.left + insets.right, NSHeight(item));
}

NSString *GAVariantDisplayName(GAGlyphVariant *variant) {
    if (variant.glyphName.length) return variant.glyphName;
    NSMutableArray<NSString *> *gids = [NSMutableArray arrayWithCapacity:variant.glyphIDs.count];
    for (NSNumber *glyph in variant.glyphIDs)
        [gids addObject:[NSString stringWithFormat:@"GID %@", glyph]];
    return gids.count ? [gids componentsJoinedByString:@" + "] : @"GID ?";
}

#pragma mark - Glyph view

/// Draws only the glyph itself. List presentations provide selection and
/// background; this view deliberately does not draw chrome.
@interface GAGlyphView : NSView
@property (nonatomic, strong, nullable) GAGlyphVariant *variant;
@property (nonatomic, strong, nullable) NSColor *foregroundColor;
@property (nonatomic) CGFloat emSize;
- (void)setBackgroundStyle:(NSBackgroundStyle)backgroundStyle;
@end

@implementation GAGlyphView {
    NSBackgroundStyle _backgroundStyle;
    GAGlyphPage _glyphPage;
}

- (void)setVariant:(GAGlyphVariant *)variant {
    _variant = variant;
    if (variant != nil) {
        _glyphPage = [GAFontDocument pageForVariant:variant usesVerticalMetrics:NO];
    }
    [self setNeedsDisplay:YES];
}

- (void)setBackgroundStyle:(NSBackgroundStyle)backgroundStyle {
    _backgroundStyle = backgroundStyle;
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    if (self.variant == nil) {
        return;
    }
    NSColor *color = _backgroundStyle == NSBackgroundStyleEmphasized
        ? [NSColor alternateSelectedControlTextColor]
        : (self.foregroundColor ?: NSColor.labelColor);

    GAGlyphVariant *variant = self.variant;
    NSUInteger count = variant.glyphIDs.count;
    if (count == 0 || CGRectIsEmpty(_glyphPage.ink)) {
        return;
    }

    CGFloat side = self.emSize > 0 ? self.emSize
        : MAX(1.0, MIN(NSWidth(self.bounds), NSHeight(self.bounds)) - 2.0);
    // The glyph size stays real relative to the em; the page metric only
    // decides where the advance box and baseline sit inside the icon.
    CGFloat scale = side / GAFontShapingSize;
    CGFloat unitScale = side / MAX(1.0, CTFontGetUnitsPerEm(variant.fontBox.font));
    CGFloat pageWidth = _glyphPage.size.width * unitScale;
    CGFloat pageHeight = _glyphPage.size.height * unitScale;
    CGFloat originX = NSMidX(self.bounds) - pageWidth * 0.5;
    CGFloat originY = NSMidY(self.bounds) - pageHeight * 0.5 +
        _glyphPage.baseline * unitScale;

    CGContextRef context = NSGraphicsContext.currentContext.CGContext;
    // Work around right-edge clipping in PingFang UI SC variable-font previews.
    // Fill before every glyph draw: a one-time fill did not prevent later clipping.
    // Transparent Source Over preserves the native row background.
    CGContextSaveGState(context);
    CGContextSetBlendMode(context, kCGBlendModeNormal);
    CGContextSetFillColorWithColor(context, NSColor.clearColor.CGColor);
    CGContextFillRect(context, dirtyRect);
    CGContextRestoreGState(context);

    CGContextSaveGState(context);
    CGContextTranslateCTM(context, originX, originY);
    CGContextScaleCTM(context, scale, scale);
    CGContextSetTextMatrix(context, CGAffineTransformIdentity);
    CGContextSetFillColorWithColor(context, color.CGColor);
    GADrawGlyphVariant(variant, context);
    CGContextRestoreGState(context);
}

@end

#pragma mark - Unicode badges

static const CGFloat GABadgeHeight = 16.0;
static const CGFloat GABadgeGap = 3.0;
static const CGFloat GABadgeHorizontalPadding = 4.0;

static NSFont *GABadgeFont(void) {
    return [NSFont monospacedDigitSystemFontOfSize:NSFont.labelFontSize weight:NSFontWeightRegular];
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
@property (nonatomic, strong, readonly) GAUnicodeBadgeLabel *label;
@property (nonatomic) NSBackgroundStyle backgroundStyle;
@property (nonatomic, readonly) CGFloat badgeWidth;
- (instancetype)initWithText:(NSString *)text scalar:(uint32_t)scalar;
+ (CGFloat)widthForText:(NSString *)text;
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

- (CGFloat)badgeWidth {
    return [self.class widthForText:_label.stringValue];
}

+ (CGFloat)widthForText:(NSString *)text {
    NSDictionary *attributes = @{NSFontAttributeName: GABadgeFont()};
    return ceil([text sizeWithAttributes:attributes].width) +
           GABadgeHorizontalPadding * 2;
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

/// A vertical column of Unicode code badges.
@interface GAUnicodeCodesView : NSView
@property (nonatomic, getter=isRowSelected) BOOL rowSelected;
@property (nonatomic, copy) NSArray<NSNumber *> *unicodeScalars;
- (void)setUnicodeScalars:(NSArray<NSNumber *> *)unicodeScalars;
+ (CGFloat)heightForScalars:(NSArray<NSNumber *> * _Nonnull)scalars;
+ (CGFloat)widthForScalars:(NSArray<NSNumber *> * _Nonnull)scalars;
@property (nonatomic, strong) NSMutableArray<GAUnicodeBadgeView *> *labels;
@property (nonatomic) NSBackgroundStyle backgroundStyle;
@end

@implementation GAUnicodeCodesView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        _labels = [NSMutableArray array];
    }
    return self;
}

- (BOOL)isFlipped {
    return YES;
}

+ (NSString *)codeTextForScalar:(uint32_t)scalar {
    return [NSString stringWithFormat:@"%04X", scalar];
}

- (void)setUnicodeScalars:(NSArray<NSNumber *> *)unicodeScalars {
    if ([_unicodeScalars isEqualToArray:unicodeScalars])
        return;
    _unicodeScalars = [unicodeScalars copy];
    for (GAUnicodeBadgeView *badge in self.labels) {
        [badge removeFromSuperview];
    }
    [self.labels removeAllObjects];

    NSMutableArray<NSString *> *codes = [NSMutableArray array];
    for (NSNumber *scalarNumber in unicodeScalars) {
        uint32_t scalar = scalarNumber.unsignedIntValue;
        NSString *text = [self.class codeTextForScalar:scalar];
        [codes addObject:text];
        GAUnicodeBadgeView *badge = [[GAUnicodeBadgeView alloc] initWithText:text scalar:scalar];
        badge.backgroundStyle = self.backgroundStyle;
        badge.label.rowSelected = self.isRowSelected;
        badge.translatesAutoresizingMaskIntoConstraints = NO;
        GAUnicodeBadgeView *previous = self.labels.lastObject;
        [self addSubview:badge];
        [NSLayoutConstraint activateConstraints:@[
            [badge.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [badge.widthAnchor constraintEqualToConstant:badge.badgeWidth],
            [badge.heightAnchor constraintEqualToConstant:GABadgeHeight],
            previous
                ? [badge.topAnchor constraintEqualToAnchor:previous.bottomAnchor constant:GABadgeGap]
                : [badge.topAnchor constraintEqualToAnchor:self.topAnchor],
        ]];
        [self.labels addObject:badge];
    }
    self.accessibilityLabel = [codes componentsJoinedByString:@", "];
    [self setNeedsLayout:YES];
    [self setNeedsDisplay:YES];
}

- (void)setRowSelected:(BOOL)rowSelected {
    _rowSelected = rowSelected;
    for (GAUnicodeBadgeView *badge in self.labels) {
        badge.label.rowSelected = rowSelected;
    }
}

- (void)setBackgroundStyle:(NSBackgroundStyle)backgroundStyle {
    _backgroundStyle = backgroundStyle;
    for (GAUnicodeBadgeView *badge in self.labels) {
        badge.backgroundStyle = backgroundStyle;
    }
}

+ (CGFloat)heightForScalars:(NSArray<NSNumber *> *)scalars {
    if (scalars.count == 0) {
        return 0;
    }
    return scalars.count * GABadgeHeight + (scalars.count - 1) * GABadgeGap;
}

+ (CGFloat)widthForScalars:(NSArray<NSNumber *> *)scalars {
    CGFloat width = 0;
    for (NSNumber *scalarNumber in scalars) {
        NSString *text = [self codeTextForScalar:scalarNumber.unsignedIntValue];
        width = MAX(width, [GAUnicodeBadgeView widthForText:text]);
    }
    return width;
}

@end

#pragma mark - Variant row

@interface GAVariantCellView ()
@property (nonatomic) BOOL showsGlyphThumbnail;
@property (nonatomic, strong) GAGlyphView *glyphView;
@property (nonatomic, strong) NSTextField *nameLabel;
@property (nonatomic, strong) NSTextField *sourceLabel;
@property (nonatomic, strong) GAUnicodeCodesView *codesView;
@property (nonatomic, strong) NSLayoutConstraint *nameTopConstraint;
@property (nonatomic, strong) NSLayoutConstraint *nameLeadingConstraint;
@property (nonatomic, strong) NSLayoutConstraint *sourceTopConstraint;
@property (nonatomic, strong) NSLayoutConstraint *sourceHeightConstraint;
@property (nonatomic, strong) NSLayoutConstraint *codesWidthConstraint;
@property (nonatomic, strong) NSLayoutConstraint *codesHeightConstraint;
- (void)applyBackgroundStyle:(NSBackgroundStyle)backgroundStyle;
@end

@implementation GAVariantCellView

+ (CGFloat)sourceHeightForVariant:(GAGlyphVariant *)variant {
    return variant.featureSources.count > 0 ? GACodeLineHeight : 0;
}

+ (CGFloat)nameBlockHeightForVariant:(GAGlyphVariant *)variant {
    CGFloat nameHeight = GAVariantNameHeight;
    if (variant.featureSources.count > 0) {
        nameHeight += 1.0 + [self sourceHeightForVariant:variant];
    }
    return nameHeight;
}

+ (CGFloat)rowHeightForVariant:(GAGlyphVariant *)variant {
    CGFloat nameHeight = [self nameBlockHeightForVariant:variant];
    CGFloat codeHeight = [GAUnicodeCodesView heightForScalars:variant.unicodeScalars];
    CGFloat contentHeight = MAX(nameHeight, codeHeight);
    return MAX(44.0, contentHeight + GAVariantVerticalPadding * 2);
}

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _glyphView = [[GAGlyphView alloc] initWithFrame:NSZeroRect];
        _glyphView.translatesAutoresizingMaskIntoConstraints = NO;

        _nameLabel = [NSTextField labelWithString:@""];
        _nameLabel.textColor = [NSColor labelColor];

        _sourceLabel = [NSTextField labelWithString:@""];
        _sourceLabel.font = [NSFont labelFontOfSize:0];
        _sourceLabel.textColor = [NSColor secondaryLabelColor];
        for (NSTextField *label in @[_nameLabel, _sourceLabel]) {
            label.translatesAutoresizingMaskIntoConstraints = NO;
            label.lineBreakMode = NSLineBreakByTruncatingTail;
            label.maximumNumberOfLines = 1;
            label.allowsExpansionToolTips = YES;
        }

        _codesView = [[GAUnicodeCodesView alloc] initWithFrame:NSZeroRect];

        [self addSubview:_glyphView];
        [self addSubview:_nameLabel];
        [self addSubview:_sourceLabel];
        [self addSubview:_codesView];

        _nameTopConstraint = [_nameLabel.topAnchor constraintEqualToAnchor:self.topAnchor
                                                                   constant:5];
        _sourceTopConstraint = [_sourceLabel.topAnchor constraintEqualToAnchor:_nameLabel.bottomAnchor
                                                                       constant:1];
        _sourceHeightConstraint = [_sourceLabel.heightAnchor constraintEqualToConstant:0];
        _codesWidthConstraint = [_codesView.widthAnchor constraintEqualToConstant:0];
        _codesHeightConstraint = [_codesView.heightAnchor constraintEqualToConstant:0];
        _nameLeadingConstraint = [_nameLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor
            constant:GAVariantHorizontalInset + GAGlyphSide + 8];
        _showsGlyphThumbnail = YES;

        [NSLayoutConstraint activateConstraints:@[
            [_glyphView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor
                                                      constant:GAVariantHorizontalInset],
            [_glyphView.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_glyphView.widthAnchor constraintEqualToConstant:GAGlyphSide],
            [_glyphView.heightAnchor constraintEqualToConstant:GAGlyphSide],

            _nameLeadingConstraint,
            [_nameLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_codesView.leadingAnchor
                                                                 constant:-8],
            _nameTopConstraint,

            [_sourceLabel.leadingAnchor constraintEqualToAnchor:_nameLabel.leadingAnchor],
            [_sourceLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_codesView.leadingAnchor
                                                                   constant:-8],
            _sourceTopConstraint,
            _sourceHeightConstraint,

            [_codesView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor
                                                       constant:-GAVariantHorizontalInset],
            [_codesView.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            _codesWidthConstraint,
            _codesHeightConstraint,
        ]];
    }
    return self;
}

- (void)setShowsGlyphThumbnail:(BOOL)showsGlyphThumbnail {
    _showsGlyphThumbnail = showsGlyphThumbnail;
    self.glyphView.hidden = !showsGlyphThumbnail;
    self.nameLeadingConstraint.constant = GAVariantHorizontalInset +
        (showsGlyphThumbnail ? GAGlyphSide + 8 : 0);
}

- (void)configureWithVariant:(GAGlyphVariant *)variant {
    self.glyphView.variant = variant;

    NSString *name = GAVariantDisplayName(variant);
    self.nameLabel.stringValue = name;
    self.nameLabel.textColor = variant.isTemporary ? NSColor.secondaryLabelColor : NSColor.labelColor;
    self.nameLabel.font = variant.isBase
        ? [NSFont boldSystemFontOfSize:0]
        : [NSFont systemFontOfSize:0];

    NSArray<NSString *> *sources = variant.featureSources;
    NSString *sourceText = [sources componentsJoinedByString:@", "];
    self.sourceLabel.stringValue = sourceText;
    self.sourceLabel.hidden = sources.count == 0;
    self.sourceTopConstraint.active = sources.count > 0;
    self.sourceHeightConstraint.constant = [self.class sourceHeightForVariant:variant];

    CGFloat codeHeight = [GAUnicodeCodesView heightForScalars:variant.unicodeScalars];
    CGFloat codeWidth = [GAUnicodeCodesView widthForScalars:variant.unicodeScalars];
    [self.codesView setUnicodeScalars:variant.unicodeScalars];
    self.codesHeightConstraint.constant = codeHeight;
    self.codesWidthConstraint.constant = codeWidth;
    self.codesView.hidden = codeHeight <= 0;

    CGFloat rowHeight = [self.class rowHeightForVariant:variant];
    CGFloat contentHeight = [self.class nameBlockHeightForVariant:variant];
    self.nameTopConstraint.constant = (rowHeight - contentHeight) * 0.5;

    [self applyBackgroundStyle:self.backgroundStyle];

    NSMutableArray<NSString *> *descriptionParts = [NSMutableArray arrayWithObject:name];
    if (sources.count > 0) {
        [descriptionParts addObject:sourceText];
    }
    if (variant.unicodeScalars.count > 0) {
        [descriptionParts addObject:self.codesView.accessibilityLabel];
    }
    self.accessibilityLabel = [descriptionParts componentsJoinedByString:@", "];
}

- (NSSize)fullyExpandedSize {
    CGFloat labelWidth = MAX(self.nameLabel.intrinsicContentSize.width,
        self.sourceLabel.hidden ? 0 : self.sourceLabel.intrinsicContentSize.width);
    CGFloat width = self.nameLeadingConstraint.constant + GAVariantHorizontalInset + labelWidth + 8 +
        self.codesWidthConstraint.constant;
    return NSMakeSize(ceil(width), [self.class rowHeightForVariant:self.glyphView.variant]);
}

- (void)applyBackgroundStyle:(NSBackgroundStyle)backgroundStyle {
    [self.glyphView setBackgroundStyle:backgroundStyle];
    [self.sourceLabel setTextColor:backgroundStyle == NSBackgroundStyleEmphasized
        ? [NSColor alternateSelectedControlTextColor]
        : [NSColor secondaryLabelColor]];
    [self.codesView setBackgroundStyle:backgroundStyle];
}

- (void)setBackgroundStyle:(NSBackgroundStyle)backgroundStyle {
    [super setBackgroundStyle:backgroundStyle];
    [self applyBackgroundStyle:backgroundStyle];
}

@end

@implementation GAVariantRowView

- (void)updateBadgeSelectionInView:(NSView *)view {
    if ([view isKindOfClass:GAVariantCellView.class])
        ((GAVariantCellView *)view).codesView.rowSelected = self.isSelected;
}

- (void)didAddSubview:(NSView *)subview {
    [super didAddSubview:subview];
    [self updateBadgeSelectionInView:subview];
}

- (void)setSelected:(BOOL)selected {
    [super setSelected:selected];
    for (NSView *subview in self.subviews) {
        [self updateBadgeSelectionInView:subview];
    }
}

@end

#pragma mark - Horizontal glyph gallery

/// Contiguous advance-sized hit regions keep hovering alive between glyphs.
/// The square selection is drawn behind items, independent of their widths.
@interface GAGlyphGalleryLayout : NSCollectionViewFlowLayout
@end

@implementation GAGlyphGalleryLayout {
    NSArray<NSCollectionViewLayoutAttributes *> *_items;
    NSSize _contentSize;
}

- (instancetype)init {
    self = [super init];
    if (self) self.scrollDirection = NSCollectionViewScrollDirectionHorizontal;
    return self;
}

- (void)prepareLayout {
    [super prepareLayout];
    NSCollectionView *gallery = self.collectionView;
    NSScrollView *scrollView = gallery.enclosingScrollView;
    CGFloat viewport = scrollView.contentSize.width;
    CGFloat height = GAGlyphGalleryHeightForScrollView(scrollView);
    if (GAGlyphGalleryShowsLegacyScroller(scrollView))
        height -= [NSScroller scrollerWidthForControlSize:NSControlSizeRegular scrollerStyle:NSScrollerStyleLegacy];
    height = MAX(height, scrollView.contentSize.height);
    NSUInteger count = (NSUInteger)[gallery numberOfItemsInSection:0];
    NSMutableArray<NSNumber *> *widths = [NSMutableArray arrayWithCapacity:count];
    CGFloat total = 0;
    for (NSUInteger index = 0; index < count; index++) {
        GAGlyphVariant *variant = [(id<GAGlyphGalleryDataSource>)gallery.dataSource glyphGalleryVariantAtIndex:index];
        GAGlyphPage page = [GAFontDocument pageForVariant:variant usesVerticalMetrics:NO];
        CGFloat units = MAX(1, CTFontGetUnitsPerEm(variant.fontBox.font));
        CGFloat width = page.size.width * GAGlyphGalleryEmSize / units + GAGlyphGalleryEmSize * GAGlyphGallerySpacingEm;
        [widths addObject:@(width)];
        total += width;
    }
    CGFloat y = GAGlyphGalleryInsets(NO).top;
    CGFloat leading = 0, trailing = 0;
    if (count) {
        NSRect first = NSMakeRect(0, y, widths.firstObject.doubleValue, GAGlyphGallerySelectionSide);
        NSRect last = NSMakeRect(0, y, widths.lastObject.doubleValue, GAGlyphGallerySelectionSide);
        leading = -NSMinX(GAGlyphGalleryRevealRect(first));
        trailing = NSMaxX(GAGlyphGalleryRevealRect(last)) - NSWidth(last);
    }
    CGFloat scrollWidth = total + leading + trailing;
    // Center by advances until either end reaches its clearance, then pin
    // that end while the other consumes its slack before scrolling begins.
    CGFloat x = MAX(leading, MIN((viewport - total) * 0.5, viewport - total - trailing));
    NSMutableArray *items = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger index = 0; index < count; index++) {
        NSCollectionViewLayoutAttributes *attributes = [NSCollectionViewLayoutAttributes
            layoutAttributesForItemWithIndexPath:[NSIndexPath indexPathForItem:(NSInteger)index inSection:0]];
        attributes.frame = NSMakeRect(x, y,
                                      widths[index].doubleValue, GAGlyphGallerySelectionSide);
        [items addObject:attributes];
        x = NSMaxX(attributes.frame);
    }
    _items = items;
    _contentSize = NSMakeSize(MAX(viewport, scrollWidth), height);
}

- (NSSize)collectionViewContentSize { return _contentSize; }

- (BOOL)shouldInvalidateLayoutForBoundsChange:(NSRect)newBounds {
    return !NSEqualSizes(self.collectionView.bounds.size, newBounds.size);
}

- (NSCollectionViewLayoutAttributes *)layoutAttributesForItemAtIndexPath:(NSIndexPath *)path {
    return path.item >= 0 && (NSUInteger)path.item < _items.count ? [_items[(NSUInteger)path.item] copy] : nil;
}

- (NSArray<NSCollectionViewLayoutAttributes *> *)layoutAttributesForElementsInRect:(NSRect)rect {
    NSMutableArray *visible = [NSMutableArray array];
    for (NSCollectionViewLayoutAttributes *item in _items)
        if (NSIntersectsRect(rect, item.frame)) [visible addObject:[item copy]];
    return visible;
}

@end

@interface GAGlyphGallerySelectionView : NSView
@property (nonatomic, weak) GAGlyphGalleryView *gallery;
@end

@implementation GAGlyphGallerySelectionView
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    GAGlyphGalleryView *gallery = self.gallery;
    CGFloat radius = 4;
    if (@available(macOS 26.0, *)) radius = 8;
    NSColor *color = gallery.window.isKeyWindow
        ? NSColor.selectedContentBackgroundColor : NSColor.unemphasizedSelectedContentBackgroundColor;
    [color setFill];
    for (NSIndexPath *path in gallery.selectionIndexPaths) {
        NSRect item = [gallery layoutAttributesForItemAtIndexPath:path].frame;
        NSRect square = GAGlyphGallerySelectionRect(item);
        [[NSBezierPath bezierPathWithRoundedRect:[self convertRect:square fromView:gallery]
                                       xRadius:radius yRadius:radius] fill];
    }
}
@end

@implementation GAGlyphGalleryItem {
    GAGlyphView *_glyphView;
}

- (void)loadView {
    _glyphView = [[GAGlyphView alloc] initWithFrame:NSMakeRect(0, 0, GAGlyphGallerySelectionSide, GAGlyphGallerySelectionSide)];
    _glyphView.emSize = GAGlyphGalleryEmSize;
    self.view = _glyphView;
}

- (void)configureWithVariant:(GAGlyphVariant *)variant {
    [self view];
    self.representedObject = variant;
    _glyphView.variant = variant;
    self.view.accessibilityLabel = GAVariantDisplayName(variant);
    self.view.accessibilityElement = YES;
    self.view.accessibilityRole = NSAccessibilityButtonRole;
    [self refreshAppearance];
}

- (void)setSelected:(BOOL)selected {
    [super setSelected:selected];
    [self refreshAppearance];
    self.collectionView.backgroundView.needsDisplay = YES;
}

- (void)refreshAppearance {
    if (!self.isViewLoaded) return;
    GAGlyphGalleryView *gallery = (GAGlyphGalleryView *)self.collectionView;
    BOOL emphasized = self.isSelected && gallery.window.isKeyWindow;
    _glyphView.foregroundColor = self.isSelected && !emphasized
        ? NSColor.unemphasizedSelectedTextColor : [gallery.previewColors colorForRole:GAPreviewColorGlyph];
    [_glyphView setBackgroundStyle:emphasized ? NSBackgroundStyleEmphasized : NSBackgroundStyleNormal];
}

@end

@implementation GAGlyphGalleryView {
    NSTrackingArea *_nameTrackingArea;
    NSIndexPath *_hoveredIndexPath;
    NSPopover *_namePopover;
    GAVariantCellView *_informationView;
    NSLayoutConstraint *_informationHeightConstraint;
    NSArray<id> *_nameObservers;
    NSSize _layoutViewportSize;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.collectionViewLayout = [GAGlyphGalleryLayout new];
        GAGlyphGallerySelectionView *background = [GAGlyphGallerySelectionView new];
        background.gallery = self;
        self.backgroundView = background;
        self.backgroundColors = @[NSColor.clearColor];
        self.selectable = YES;
        self.allowsEmptySelection = NO;
        [self registerClass:GAGlyphGalleryItem.class forItemWithIdentifier:@"Glyph"];
    }
    return self;
}

- (void)copy:(id)sender {
    [self.commandTarget copy:sender];
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    return [self.commandTarget validateUserInterfaceItem:item];
}

- (void)keyDown:(NSEvent *)event {
    [self closeNamePopover];
    if (![self.commandTarget performGlyphListKeyEvent:event horizontal:YES])
        [super keyDown:event];
}

- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:self];
    NSIndexPath *path = [self selectGlyphForMouseEvent:event];
    if (path && event.clickCount == 2)
        [self.commandTarget activateSelectedVariantWithModifiers:event.modifierFlags];
}

- (void)mouseDragged:(NSEvent *)event {
    [self autoscroll:event];
    [self selectGlyphForMouseEvent:event];
}

- (NSIndexPath *)selectGlyphForMouseEvent:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    NSIndexPath *path = NSPointInRect(point, self.visibleRect) ? [self indexPathForItemAtPoint:point] : nil;
    if (path && ![self.selectionIndexPaths containsObject:path])
        [self.commandTarget selectGlyphGalleryItemAtIndex:(NSUInteger)path.item];
    [self updateHoveredNameAtPoint:point];
    return path;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_nameTrackingArea) [self removeTrackingArea:_nameTrackingArea];
    _nameTrackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved |
                NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
        owner:self userInfo:nil];
    [self addTrackingArea:_nameTrackingArea];
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self closeNamePopover];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (id token in _nameObservers) [center removeObserver:token];
    _nameObservers = nil;
    if (!self.window) return;
    __weak typeof(self) weakSelf = self;
    NSMutableArray *tokens = [NSMutableArray array];
    NSArray *sources = @[
        @[NSWindowDidBecomeKeyNotification, self.window],
        @[NSWindowDidResignKeyNotification, self.window],
        @[NSViewBoundsDidChangeNotification, self.enclosingScrollView.contentView],
        @[NSMenuDidBeginTrackingNotification, NSNull.null],
    ];
    for (NSArray *source in sources) {
        id object = source[1] == NSNull.null ? nil : source[1];
        [tokens addObject:[center addObserverForName:source[0] object:object queue:nil
            usingBlock:^(NSNotification *notification) { [weakSelf galleryEvent:notification]; }]];
    }
    _nameObservers = tokens;
}

- (void)viewDidHide {
    [self closeNamePopover];
    [super viewDidHide];
}

- (void)dealloc {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    for (id token in _nameObservers) [NSNotificationCenter.defaultCenter removeObserver:token];
}

- (void)galleryEvent:(NSNotification *)notification {
    if ([notification.name isEqualToString:NSViewBoundsDidChangeNotification]) {
        self.backgroundView.needsDisplay = YES;
        NSSize size = self.enclosingScrollView.contentView.bounds.size;
        if (!NSEqualSizes(size, _layoutViewportSize)) {
            _layoutViewportSize = size;
            [self.collectionViewLayout invalidateLayout];
        }
        [self updateHoveredName];
    }
    else {
        [self closeNamePopover];
        if ([notification.name isEqualToString:NSWindowDidBecomeKeyNotification] ||
            [notification.name isEqualToString:NSWindowDidResignKeyNotification]) [self refreshAppearance];
    }
}

- (void)mouseEntered:(NSEvent *)event {
    (void)event;
    [self updateHoveredName];
}

- (void)mouseMoved:(NSEvent *)event {
    (void)event;
    [self updateHoveredName];
}

- (void)mouseExited:(NSEvent *)event {
    (void)event;
    [self closeNamePopover];
}

- (void)updateHoveredName {
    NSPoint point = [self convertPoint:[self.window convertPointFromScreen:NSEvent.mouseLocation] fromView:nil];
    [self updateHoveredNameAtPoint:point];
}

- (void)updateHoveredNameAtPoint:(NSPoint)point {
    if (self.hiddenOrHasHiddenAncestor || !self.window.isKeyWindow) return;
    if (!NSPointInRect(point, self.visibleRect)) { [self closeNamePopover]; return; }
    NSIndexPath *path = [self indexPathForItemAtPoint:point];
    if (!path) return;
    if ([_hoveredIndexPath isEqual:path]) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showHoveredName) object:nil];
    _hoveredIndexPath = path;
    if (_namePopover.isShown) [self showHoveredName];
    else [self performSelector:@selector(showHoveredName) withObject:nil afterDelay:GAGlyphGalleryHoverDelay
                      inModes:@[NSRunLoopCommonModes]];
}

- (void)showHoveredName {
    if (!_hoveredIndexPath || self.hiddenOrHasHiddenAncestor || !self.window.isKeyWindow) return;
    GAGlyphGalleryItem *item = (GAGlyphGalleryItem *)[self itemAtIndexPath:_hoveredIndexPath];
    GAGlyphVariant *variant = item.representedObject;
    if (!variant) return;
    NSPopover *popover = [self informationPopoverForVariant:variant];
    popover.animates = NO;
    [popover showRelativeToRect:item.view.bounds ofView:item.view preferredEdge:NSRectEdgeMaxY];
}

- (NSPopover *)informationPopoverForVariant:(GAGlyphVariant *)variant {
    if (!_namePopover) {
        _informationView = [[GAVariantCellView alloc] initWithFrame:NSZeroRect];
        _informationView.showsGlyphThumbnail = NO;
        _informationView.translatesAutoresizingMaskIntoConstraints = NO;
        NSViewController *content = [NSViewController new];
        content.view = [[NSView alloc] initWithFrame:NSZeroRect];
        [content.view addSubview:_informationView];
        _informationHeightConstraint = [content.view.heightAnchor constraintEqualToConstant:0];
        [NSLayoutConstraint activateConstraints:@[
            [content.view.widthAnchor constraintLessThanOrEqualToConstant:GAGlyphGalleryInfoMaxWidth],
            [_informationView.leadingAnchor constraintEqualToAnchor:content.view.leadingAnchor constant:GAGlyphGalleryInfoHorizontalInset],
            [_informationView.trailingAnchor constraintEqualToAnchor:content.view.trailingAnchor constant:-GAGlyphGalleryInfoHorizontalInset],
            [_informationView.topAnchor constraintEqualToAnchor:content.view.topAnchor constant:GAGlyphGalleryInfoVerticalInset],
            [_informationView.bottomAnchor constraintEqualToAnchor:content.view.bottomAnchor constant:-GAGlyphGalleryInfoVerticalInset],
        ]];
        _namePopover = [NSPopover new];
        _namePopover.contentViewController = content;
    }
    [_informationView configureWithVariant:variant];
    NSSize size = _informationView.fullyExpandedSize;
    NSSize contentSize = NSMakeSize(MIN(GAGlyphGalleryInfoMaxWidth,
        size.width + 2 * GAGlyphGalleryInfoHorizontalInset), size.height + 2 * GAGlyphGalleryInfoVerticalInset);
    // NSPopover uses Auto Layout's fitting height on its first presentation.
    _informationHeightConstraint.constant = contentSize.height;
    _informationHeightConstraint.active = YES;
    _namePopover.contentSize = contentSize;
    return _namePopover;
}

- (void)closeNamePopover {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showHoveredName) object:nil];
    _hoveredIndexPath = nil;
    _namePopover.animates = YES;
    [_namePopover close];
}

- (void)reloadData {
    [self closeNamePopover];
    [super reloadData];
}

- (void)refreshAppearance {
    self.backgroundView.needsDisplay = YES;
    for (GAGlyphGalleryItem *item in self.visibleItems) [item refreshAppearance];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self refreshAppearance];
}

@end

@implementation GAGlyphGalleryScrollView

- (void)setScrollerStyle:(NSScrollerStyle)style {
    NSScrollerStyle previous = self.scrollerStyle;
    [super setScrollerStyle:style];
    if (@available(macOS 26.0, *)) {
        if (previous != style && self.hasHorizontalScroller && !self.horizontalScroller.hidden) {
            // Recreate the visible horizontal scroller on either style change
            // so it does not retain drawing state from the previous style.
            NSScroller *scroller = self.horizontalScroller;
            self.horizontalScroller = [[NSScroller alloc] initWithFrame:scroller.frame];
            [self reflectScrolledClipView:self.contentView];
        }
    }
}

- (void)scrollWheel:(NSEvent *)event {
    [(GAGlyphGalleryView *)self.documentView closeNamePopover];
    BOOL gesture = event.phase != NSEventPhaseNone || event.momentumPhase != NSEventPhaseNone;
    if (!gesture && GAModifiersAre(event.modifierFlags, 0) &&
        fabs(event.scrollingDeltaY) > fabs(event.scrollingDeltaX)) {
        NSRect proposed = self.contentView.bounds;
        CGFloat unit = event.hasPreciseScrollingDeltas ? 1 : self.horizontalLineScroll;
        proposed.origin.x -= event.scrollingDeltaY * unit;
        GAScrollToProposedBounds(self, proposed);
        return;
    }
    BOOL handled = self.onScrollWheel && self.onScrollWheel(event);
    // A zero-delta begin may already have reached NSScrollView. Finish its
    // native gesture even when the drawer consumed the vertical motion.
    if (!handled || (event.phase & (NSEventPhaseEnded | NSEventPhaseCancelled)))
        [super scrollWheel:event];
}

@end
