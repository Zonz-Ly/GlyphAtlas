#import "GAGlyphViews.h"
#import "GAInputSidebarController.h"
#import "Font/GAFontEngine.h"
#import "GAUnicodeCodesView.h"

static const CGFloat GAVariantNameHeight = 16.0;
static const CGFloat GAVariantVerticalPadding = 5.0;
static const CGFloat GAGlyphSide = 34.0;
// Source-list rows add 6 pt of system content inset, so 4 pt here yields a
// 10 pt visible inset from the sidebar edge.
static const CGFloat GAVariantHorizontalInset = 4.0;
static const CGFloat GACodeLineHeight = 13.0;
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
    GAGlyphVariant *variant = self.variant;
    if (!variant.glyphIDs.count || CGRectIsEmpty(_glyphPage.ink)) return;
    NSColor *color = _backgroundStyle == NSBackgroundStyleEmphasized
        ? [NSColor alternateSelectedControlTextColor]
        : (self.foregroundColor ?: NSColor.labelColor);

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
}

- (NSString *)accessibilityLabel {
    NSMutableArray *parts = [NSMutableArray arrayWithObject:self.nameLabel.stringValue];
    if (!self.sourceLabel.hidden) [parts addObject:self.sourceLabel.stringValue];
    if (self.codesView.unicodeScalars.count) [parts addObject:self.codesView.accessibilityLabel];
    return [parts componentsJoinedByString:@", "];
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
    CGFloat width = [GAUnicodeCodesView widthForScalars:variant.unicodeScalars];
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

@implementation GASourceListRowView {
    BOOL _inSidebar;
}

// Keep sidebar selection emphasized while editing the input. The glyph
// popover uses the same variant rows with AppKit's usual focus behavior.
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    _inSidebar = [self.enclosingScrollView.documentView isKindOfClass:GAInputSidebarTable.class];
    if (_inSidebar) self.emphasized = self.window.isKeyWindow;
}

- (BOOL)isEmphasized {
    return _inSidebar ? self.window.isKeyWindow : [super isEmphasized];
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
const CGFloat GAGlyphPopoverHeightFraction = 0.80;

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
    NSScrollView *_scroll;
}
- (void)loadView {
    GAGlyphInformationView *view = [[GAGlyphInformationView alloc] initWithFrame:NSZeroRect];
    view.controller = self;
    self.view = view;
    _informationView = [[GAVariantCellView alloc] initWithFrame:NSZeroRect];
    _informationView.showsGlyphThumbnail = NO;
    _heightConstraint = [view.heightAnchor constraintEqualToConstant:0];
    [view.widthAnchor constraintLessThanOrEqualToConstant:GAGlyphPopoverMaximumWidth].active = YES;
    [self attachContent:_informationView];
}

- (void)attachContent:(NSView *)content {
    NSView *view = self.view;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [view addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:GAInformationHorizontalInset],
        [content.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-GAInformationHorizontalInset],
        [content.topAnchor constraintEqualToAnchor:view.topAnchor constant:GAInformationVerticalInset],
        [content.bottomAnchor constraintEqualToAnchor:view.bottomAnchor constant:-GAInformationVerticalInset],
    ]];
}

- (BOOL)isScrollable { return _scroll != nil; }

- (void)setVariant:(GAGlyphVariant *)variant inWindow:(NSWindow *)window {
    [self view];
    [_informationView configureWithVariant:variant];
    NSSize size = _informationView.fullyExpandedSize;
    CGFloat windowHeight = NSHeight(window.contentView.bounds);
    CGFloat screenHeight = NSHeight((window.screen ?: NSScreen.mainScreen).visibleFrame);
    if (!screenHeight) screenHeight = windowHeight;
    CGFloat width = MIN(GAGlyphPopoverMaximumWidth, size.width + 2 * GAInformationHorizontalInset);
    CGFloat height = size.height + 2 * GAInformationVerticalInset;
    if (height > screenHeight) {
        // A single GID can have more encodings than will ever fit on a screen.
        height = MIN(screenHeight, windowHeight) * GAGlyphPopoverHeightFraction;
        if (!_scroll) {
            [_informationView removeFromSuperview];
            _informationView.translatesAutoresizingMaskIntoConstraints = YES;
            _informationView.autoresizingMask = NSViewWidthSizable;
            _scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
            _scroll.drawsBackground = NO;
            _scroll.hasVerticalScroller = YES;
            [self attachContent:_scroll];
        }
        if (_scroll.scrollerStyle == NSScrollerStyleLegacy)
            width = MIN(GAGlyphPopoverMaximumWidth, width +
                [NSScroller scrollerWidthForControlSize:NSControlSizeRegular scrollerStyle:NSScrollerStyleLegacy]);
        _scroll.frame = NSMakeRect(0, 0, width - 2 * GAInformationHorizontalInset,
                                    height - 2 * GAInformationVerticalInset);
        _informationView.frame = NSMakeRect(0, 0, _scroll.contentSize.width, size.height);
        if (!_scroll.documentView) _scroll.documentView = _informationView;
        CGFloat top = _informationView.isFlipped ? 0 : MAX(0, size.height - _scroll.contentSize.height);
        [_scroll.contentView scrollToPoint:NSMakePoint(0, top)];
    } else if (_scroll) {
        _scroll.documentView = nil;
        [_scroll removeFromSuperview];
        _scroll = nil;
        [self attachContent:_informationView];
    }
    self.preferredContentSize = NSMakeSize(width, height);
    _heightConstraint.constant = height;
    _heightConstraint.active = YES;
}

- (void)viewDidAppear {
    [super viewDidAppear];
    if (self.onNavigationKey) [self.view.window makeFirstResponder:self.view];
}
@end
