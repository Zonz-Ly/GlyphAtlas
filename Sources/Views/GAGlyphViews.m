#import "GAGlyphViews.h"
#import "Font/GAFontEngine.h"
#import "Font/GAUnicode.h"

static const CGFloat GAVariantNameHeight = 16.0;
static const CGFloat GAVariantVerticalPadding = 5.0;
static const CGFloat GAGlyphSide = 34.0;
// Source-list rows add 6 pt of system content inset, so 4 pt here yields a
// 10 pt visible inset from the sidebar edge.
static const CGFloat GAVariantHorizontalInset = 4.0;
static const CGFloat GACodeLineHeight = 13.0;
static const CGFloat GACodeColumnLeadingInset = 8.0;
NSString *GAVariantDisplayName(GAGlyphVariant *variant) {
    if (variant.glyphName.length) return variant.glyphName;
    NSMutableArray<NSString *> *gids = [NSMutableArray arrayWithCapacity:variant.glyphIDs.count];
    for (NSNumber *glyph in variant.glyphIDs)
        [gids addObject:[NSString stringWithFormat:@"GID %@", glyph]];
    return gids.count ? [gids componentsJoinedByString:@" + "] : @"GID ?";
}

#pragma mark - Glyph view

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

/// A vertical column of Unicode code badges, including their leading separation.
@interface GAUnicodeCodesView : NSView
@property (nonatomic, getter=isRowSelected) BOOL rowSelected;
@property (nonatomic, copy) NSArray<NSNumber *> *unicodeScalars;
@property (nonatomic, readonly) CGFloat columnWidth;
+ (CGFloat)heightForScalars:(NSArray<NSNumber *> * _Nonnull)scalars;
@property (nonatomic, strong) NSMutableArray<GAUnicodeBadgeView *> *badges;
@property (nonatomic) NSBackgroundStyle backgroundStyle;
@end

@implementation GAUnicodeCodesView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        _badges = [NSMutableArray array];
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
    for (GAUnicodeBadgeView *badge in self.badges) {
        [badge removeFromSuperview];
    }
    [self.badges removeAllObjects];
    _columnWidth = 0;

    NSMutableArray<NSString *> *codes = [NSMutableArray array];
    for (NSNumber *scalarNumber in unicodeScalars) {
        uint32_t scalar = scalarNumber.unsignedIntValue;
        NSString *text = [self.class codeTextForScalar:scalar];
        [codes addObject:text];
        GAUnicodeBadgeView *badge = [[GAUnicodeBadgeView alloc] initWithText:text scalar:scalar];
        badge.backgroundStyle = self.backgroundStyle;
        badge.label.rowSelected = self.isRowSelected;
        badge.translatesAutoresizingMaskIntoConstraints = NO;
        CGFloat width = [GAUnicodeBadgeView widthForText:text];
        _columnWidth = MAX(_columnWidth, width + GACodeColumnLeadingInset);
        GAUnicodeBadgeView *previous = self.badges.lastObject;
        [self addSubview:badge];
        [NSLayoutConstraint activateConstraints:@[
            [badge.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [badge.widthAnchor constraintEqualToConstant:width],
            [badge.heightAnchor constraintEqualToConstant:GABadgeHeight],
            previous
                ? [badge.topAnchor constraintEqualToAnchor:previous.bottomAnchor constant:GABadgeGap]
                : [badge.topAnchor constraintEqualToAnchor:self.topAnchor],
        ]];
        [self.badges addObject:badge];
    }
    self.accessibilityLabel = [codes componentsJoinedByString:@", "];
    [self setNeedsLayout:YES];
    [self setNeedsDisplay:YES];
}

- (void)setRowSelected:(BOOL)rowSelected {
    _rowSelected = rowSelected;
    for (GAUnicodeBadgeView *badge in self.badges) {
        badge.label.rowSelected = rowSelected;
    }
}

- (void)setBackgroundStyle:(NSBackgroundStyle)backgroundStyle {
    _backgroundStyle = backgroundStyle;
    for (GAUnicodeBadgeView *badge in self.badges) {
        badge.backgroundStyle = backgroundStyle;
    }
}

+ (CGFloat)heightForScalars:(NSArray<NSNumber *> *)scalars {
    if (scalars.count == 0) {
        return 0;
    }
    return scalars.count * GABadgeHeight + (scalars.count - 1) * GABadgeGap;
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
    CGFloat sourceHeight = [self sourceHeightForVariant:variant];
    return GAVariantNameHeight + (sourceHeight > 0 ? 1.0 + sourceHeight : 0);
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
            [_nameLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_codesView.leadingAnchor],
            _nameTopConstraint,

            [_sourceLabel.leadingAnchor constraintEqualToAnchor:_nameLabel.leadingAnchor],
            [_sourceLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_codesView.leadingAnchor],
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

- (void)configureLabelsForVariant:(GAGlyphVariant *)variant {
    self.nameLabel.stringValue = GAVariantDisplayName(variant);
    self.nameLabel.textColor = variant.isTemporary ? NSColor.secondaryLabelColor : NSColor.labelColor;
    self.nameLabel.font = variant.isBase
        ? [NSFont boldSystemFontOfSize:0]
        : [NSFont systemFontOfSize:0];

    self.sourceLabel.stringValue = [variant.featureSources componentsJoinedByString:@", "];
    self.sourceLabel.hidden = variant.featureSources.count == 0;
}

- (void)updateThumbnail:(GAGlyphVariant *)variant {
    self.glyphView.variant = variant;
}

- (void)configureWithVariant:(GAGlyphVariant *)variant {
    [self updateThumbnail:variant];
    [self configureLabelsForVariant:variant];
    self.sourceTopConstraint.active = variant.featureSources.count > 0;
    self.sourceHeightConstraint.constant = [self.class sourceHeightForVariant:variant];

    CGFloat codeHeight = [GAUnicodeCodesView heightForScalars:variant.unicodeScalars];
    [self.codesView setUnicodeScalars:variant.unicodeScalars];
    self.codesHeightConstraint.constant = codeHeight;
    self.codesWidthConstraint.constant = self.codesView.columnWidth;
    self.codesView.hidden = codeHeight <= 0;

    CGFloat rowHeight = [self.class rowHeightForVariant:variant];
    CGFloat contentHeight = [self.class nameBlockHeightForVariant:variant];
    self.nameTopConstraint.constant = (rowHeight - contentHeight) * 0.5;

    [self applyBackgroundStyle:self.backgroundStyle];

    NSMutableArray<NSString *> *descriptionParts = [NSMutableArray arrayWithObject:self.nameLabel.stringValue];
    if (variant.featureSources.count > 0) {
        [descriptionParts addObject:self.sourceLabel.stringValue];
    }
    if (variant.unicodeScalars.count > 0) {
        [descriptionParts addObject:self.codesView.accessibilityLabel];
    }
    self.accessibilityLabel = [descriptionParts componentsJoinedByString:@", "];
}

- (NSSize)expandedSizeForVariant:(GAGlyphVariant *)variant codeWidth:(CGFloat)codeWidth {
    CGFloat labelWidth = MAX(self.nameLabel.intrinsicContentSize.width,
        self.sourceLabel.hidden ? 0 : self.sourceLabel.intrinsicContentSize.width);
    CGFloat width = self.nameLeadingConstraint.constant + GAVariantHorizontalInset + labelWidth + codeWidth;
    return NSMakeSize(ceil(width), [self.class rowHeightForVariant:variant]);
}

- (NSSize)fullyExpandedSize {
    return [self expandedSizeForVariant:self.glyphView.variant codeWidth:self.codesWidthConstraint.constant];
}

- (NSSize)measureVariant:(GAGlyphVariant *)variant {
    [self configureLabelsForVariant:variant];
    CGFloat width = 0;
    for (NSNumber *scalar in variant.unicodeScalars) {
        NSString *text = [GAUnicodeCodesView codeTextForScalar:scalar.unsignedIntValue];
        width = MAX(width, [GAUnicodeBadgeView widthForText:text] + GACodeColumnLeadingInset);
    }
    return [self expandedSizeForVariant:variant codeWidth:width];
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

static const CGFloat GAInformationHorizontalInset = 10;
static const CGFloat GAInformationVerticalInset = 4;
const CGFloat GAGlyphPopoverMaximumWidth = 400;

@interface GAGlyphInformationView : NSView
@property (nonatomic, weak) GAGlyphInformationController *controller;
@end
@implementation GAGlyphInformationView
- (BOOL)acceptsFirstResponder { return self.controller.onNavigationKey != nil; }
- (void)keyDown:(NSEvent *)event {
    if (!self.controller.onNavigationKey || !self.controller.onNavigationKey(event)) [super keyDown:event];
}
@end

@implementation GAGlyphInformationController {
    GAVariantCellView *_informationView;
    NSLayoutConstraint *_heightConstraint;
}
- (void)loadView {
    GAGlyphInformationView *view = [[GAGlyphInformationView alloc] initWithFrame:NSZeroRect];
    view.controller = self;
    self.view = view;
    _informationView = [[GAVariantCellView alloc] initWithFrame:NSZeroRect];
    _informationView.showsGlyphThumbnail = NO;
    _informationView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_informationView];
    _heightConstraint = [self.view.heightAnchor constraintEqualToConstant:0];
    [NSLayoutConstraint activateConstraints:@[
        [self.view.widthAnchor constraintLessThanOrEqualToConstant:GAGlyphPopoverMaximumWidth],
        [_informationView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:GAInformationHorizontalInset],
        [_informationView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-GAInformationHorizontalInset],
        [_informationView.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:GAInformationVerticalInset],
        [_informationView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-GAInformationVerticalInset],
    ]];
}
- (void)setVariant:(GAGlyphVariant *)variant {
    [self view];
    [_informationView configureWithVariant:variant];
    NSSize size = _informationView.fullyExpandedSize;
    self.preferredContentSize = NSMakeSize(MIN(GAGlyphPopoverMaximumWidth, size.width + 2 * GAInformationHorizontalInset), size.height + 2 * GAInformationVerticalInset);
    _heightConstraint.constant = self.preferredContentSize.height;
    _heightConstraint.active = YES;
}
- (void)viewDidAppear {
    [super viewDidAppear];
    if (self.onNavigationKey) [self.view.window makeFirstResponder:self.view];
}
@end
