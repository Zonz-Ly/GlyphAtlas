#import "GADetailViewController.h"
#import "GAGlyphInteraction.h"
#import "GAScrollSupport.h"
#import "GABoundingBoxView.h"
#import "GAAllGlyphsView.h"
#import "GAMultiGlyphView.h"
#import "GAGlyphGalleryView.h"
#import "App/GAAppDelegate.h"
#import <math.h>

@interface GADetailContainerView : NSView
@property (nonatomic, copy, nullable) void (^resizeHandler)(void (^changes)(void));
@property (nonatomic, strong) GAPreviewColors *previewColors;
@end

@implementation GADetailContainerView

- (void)drawRect:(NSRect)dirtyRect {
    if (self.previewColors) {
        [[self.previewColors colorForRole:GAPreviewColorBackground] setFill];
        NSRectFill(dirtyRect);
    }
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    if (self.previewColors) self.needsDisplay = YES;
}

- (void)setFrameSize:(NSSize)newSize {
    if (self.resizeHandler == nil || NSEqualSizes(self.frame.size, newSize)) {
        [super setFrameSize:newSize];
        return;
    }
    self.resizeHandler(^{
        [super setFrameSize:newSize];
        self.needsLayout = YES;
        [self layoutSubtreeIfNeeded];
    });
}

@end

@interface GADetailViewController ()
@property(nonatomic, strong) GAPreviewColors *previewColors;
@property (nonatomic, strong) GABoundingBoxView *boundingBoxView;
@property (nonatomic, strong) GAAllGlyphsView *allGlyphsView;
@property (nonatomic, strong) GAMultiGlyphView *multiView;
@property (nonatomic, strong) NSScrollView *multiScrollView;
@property (nonatomic) BOOL updatingMultiLayout;
@property (nonatomic, strong) NSLayoutConstraint *galleryHeightConstraint;
@property (nonatomic, strong) NSLayoutConstraint *galleryBottomConstraint;
@property (nonatomic) NSUInteger galleryTransition;
@end

@implementation GADetailViewController

#pragma mark - View creation

- (void)loadView {
    GADetailContainerView *container =
        [[GADetailContainerView alloc] initWithFrame:NSMakeRect(0, 0, 900, 760)];
    self.view = container;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.previewColors = [[GAPreviewColors alloc] init];
    ((GADetailContainerView *)self.view).previewColors = self.previewColors;

    self.boundingBoxView = [[GABoundingBoxView alloc] initWithFrame:NSZeroRect];
    self.boundingBoxView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.boundingBoxView];

    self.allGlyphsView = [[GAAllGlyphsView alloc] initWithFrame:NSZeroRect];
    self.allGlyphsView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.allGlyphsView];

    self.multiScrollView = [[GAGlyphPreviewScrollView alloc] initWithFrame:NSZeroRect];
    self.multiScrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.multiScrollView.hasVerticalScroller = YES;
    self.multiScrollView.hasHorizontalScroller = YES;
    self.multiScrollView.autohidesScrollers = YES;
    self.multiScrollView.backgroundColor = [self.previewColors colorForRole:GAPreviewColorBackground];
    self.multiScrollView.automaticallyAdjustsContentInsets = NO;
    [self.view addSubview:self.multiScrollView];

    self.multiView = [[GAMultiGlyphView alloc] initWithFrame:NSMakeRect(0, 0, 900, 760)];
    self.multiScrollView.documentView = self.multiView;
    NSNotificationCenter *notifications = NSNotificationCenter.defaultCenter;
    for (NSScrollView *scrollView in @[self.allGlyphsView.scrollView, self.multiScrollView]) {
        [notifications addObserver:self selector:@selector(scrollGeometryDidChange:)
                              name:NSViewBoundsDidChangeNotification object:scrollView.contentView];
        [notifications addObserver:self selector:@selector(scrollGeometryDidChange:)
                              name:NSViewFrameDidChangeNotification object:scrollView.documentView];
        scrollView.contentView.postsBoundsChangedNotifications = YES;
        scrollView.documentView.postsFrameChangedNotifications = YES;
    }
    self.boundingBoxView.previewColors = self.previewColors;
    self.multiView.previewColors = self.previewColors;
    [self.allGlyphsView applyPreviewColors:self.previewColors];

    // Tahoe extends this container beneath the sidebar. Only its background
    // fills that region; glyph geometry stays in the unobscured right pane.
    NSLayoutXAxisAnchor *contentLeading = GAUsesMacOS26Layout()
        ? self.view.safeAreaLayoutGuide.leadingAnchor : self.view.leadingAnchor;
    [NSLayoutConstraint activateConstraints:@[
        [self.view.trailingAnchor constraintGreaterThanOrEqualToAnchor:contentLeading constant:GAMinimumPreviewDimension],
        [self.view.heightAnchor constraintGreaterThanOrEqualToConstant:GAMinimumPreviewDimension],
    ]];
    for (NSView *view in @[self.boundingBoxView, self.allGlyphsView, self.multiScrollView]) {
        [NSLayoutConstraint activateConstraints:@[
            [view.leadingAnchor constraintEqualToAnchor:contentLeading],
            [view.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
            [view.topAnchor constraintEqualToAnchor:self.view.topAnchor],
            [view.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        ]];
    }

    __weak typeof(self) weakSelf = self;
    [self updateGalleryScrollHandler];
    self.boundingBoxView.onBottomContentInsetChanged = ^(CGFloat inset) {
        GADetailViewController *controller = weakSelf;
        // One AppKit-animated value drives both the canvas and drawer. Do not
        // start a second implicit frame animation for each intermediate value.
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
            context.duration = 0;
            context.allowsImplicitAnimation = NO;
            controller.galleryBottomConstraint.constant = controller.galleryHeightConstraint.constant - inset;
            [controller.view layoutSubtreeIfNeeded];
        } completionHandler:nil];
    };
    GADetailContainerView *container = (GADetailContainerView *)self.view;
    container.resizeHandler = ^(void (^changes)(void)) {
        GADetailViewController *controller = weakSelf;
        NSScrollView *scrollView = controller.viewMode == GAViewModeMultiCharacter
            ? controller.multiScrollView : nil;
        GAPreserveScrollPosition(scrollView, ^{
            changes();
            [controller updateMultiLayout];
        });
    };
    self.allGlyphsView.onPrimaryClick = self.multiView.onPrimaryClick = ^(NSView *view) {
        if (weakSelf.onPrimaryClick) weakSelf.onPrimaryClick(view);
    };
    self.allGlyphsView.onDismissGlyphPopover = self.multiView.onDismissGlyphPopover = ^{
        if (weakSelf.onDismissGlyphPopover) weakSelf.onDismissGlyphPopover();
    };
    self.allGlyphsView.onGlyphPressed = ^(GAAllGlyphEntry *entry, NSRect rect, NSView *view) {
        if (weakSelf.onAllGlyphPressed) weakSelf.onAllGlyphPressed(entry, rect, view);
    };
    self.multiView.onGlyphPressed = ^(GAGlyphLayoutRun *hit, NSRect rect, NSView *view) {
        if (weakSelf.onMultiGlyphPressed) weakSelf.onMultiGlyphPressed(hit, rect, view);
    };
    self.allGlyphsView.onGlyphDoubleClick = ^(GAAllGlyphEntry *entry) {
        if (weakSelf.onAllGlyphDoubleClick != nil) {
            weakSelf.onAllGlyphDoubleClick(entry);
        }
    };
    self.multiView.onGlyphSelected = ^(GAGlyphLayoutRun *hit, BOOL doubleClick) {
        if (weakSelf.onGlyphSelected) weakSelf.onGlyphSelected(hit, doubleClick);
    };
    self.multiView.onContentSizeChanged = ^{
        [weakSelf updateMultiLayout];
    };

    NSMenu *contextMenu = [(GAAppDelegate *)NSApp.delegate viewMenuForContextInView:self.view];
    self.view.menu = contextMenu;
    self.boundingBoxView.menu = contextMenu;
    self.multiView.menu = contextMenu;
    self.allGlyphsView.menu = contextMenu;

    [self updateVisibleView];
}

#pragma mark - Layout

- (void)scrollGeometryDidChange:(NSNotification *)notification {
    [self updateToolbarAppearance];
}

- (nullable NSScrollView *)activePreviewScrollView {
    if (self.viewMode == GAViewModeAllGlyphs) return self.allGlyphsView.scrollView;
    if (self.viewMode == GAViewModeMultiCharacter) return self.multiScrollView;
    return nil;
}

- (NSPoint)previewScrollOrigin {
    NSScrollView *scroll = self.activePreviewScrollView;
    return scroll ? scroll.contentView.bounds.origin : NSZeroPoint;
}

- (void)setPreviewScrollOrigin:(NSPoint)origin {
    NSScrollView *scroll = self.activePreviewScrollView;
    if (!scroll) return;
    [self.view layoutSubtreeIfNeeded];
    NSRect bounds = scroll.contentView.bounds;
    bounds.origin = origin;
    GAScrollToProposedBounds(scroll, bounds);
}

- (BOOL)performPreviewScrollCommand:(SEL)command {
    NSScrollView *scrollView = [self activePreviewScrollView];
    if (!scrollView) return NO;

    NSWindow *window = self.view.window;
    BOOL previewFocused = window.firstResponder == window || window.firstResponder == scrollView;
    if (!previewFocused) return NO;

    BOOL beginning = command == @selector(moveToBeginningOfDocument:);
    BOOL end = command == @selector(moveToEndOfDocument:);
    BOOL pageUp = command == @selector(pageUp:);
    BOOL pageDown = command == @selector(pageDown:);
    BOOL page = pageUp || pageDown;
    BOOL up = command == @selector(moveUp:);
    BOOL down = command == @selector(moveDown:);
    BOOL grid = self.viewMode == GAViewModeAllGlyphs;
    BOOL right = command == @selector(moveRight:);
    BOOL sideways = !grid && (command == @selector(moveLeft:) || right);
    if (!(beginning || end || page || up || down || sideways)) return NO;

    [scrollView layoutSubtreeIfNeeded];
    if (beginning || end) {
        GAScrollToVerticalEdge(scrollView, end);
        return YES;
    }

    NSClipView *clip = scrollView.contentView;
    NSRect bounds = clip.bounds;
    BOOL horizontal = sideways || (page && !grid && self.multiView.vertical);
    CGFloat line = grid ? self.allGlyphsView.rowStride :
        (horizontal && !self.multiView.vertical ? 0 : self.multiView.lineStride);
    if (line <= 0) line = horizontal ? scrollView.horizontalLineScroll : scrollView.verticalLineScroll;
    if (page) {
        NSUInteger count = grid ? self.allGlyphsView.fullyVisibleRowCount : self.multiView.fullyVisibleLineCount;
        line *= MAX(1, count);
    }
    if (horizontal) bounds.origin.x += line * (right || pageUp ? 1 : -1);
    else bounds.origin.y += line * (clip.flipped == (down || pageDown) ? 1 : -1);
    GAScrollToProposedBounds(scrollView, bounds);
    return YES;
}

- (void)updateToolbarAppearance {
    NSScrollView *scrollView = [self activePreviewScrollView];
    BOOL overlapsToolbar = NO;
    if (scrollView.automaticallyAdjustsContentInsets) {
        NSClipView *clip = scrollView.contentView;
        NSRect limits = GAScrollPositionLimits(scrollView);
        BOOL scrollsVertically = scrollView.hasVerticalScroller && NSHeight(limits) > 0.5;
        if (scrollsVertically) {
            CGFloat currentY = NSMinY([clip constrainBoundsRect:clip.bounds]);
            CGFloat distance = clip.isFlipped ? currentY - NSMinY(limits) : NSMaxY(limits) - currentY;
            if (scrollView == self.multiScrollView) {
                CGFloat visibleHeight = self.multiView.viewportSize.height - self.multiView.toolbarTopInset;
                distance = NSMaxY(self.multiView.pageRect) - currentY - visibleHeight;
            }
            overlapsToolbar = distance > 0.5;
        }
    }
    GASetToolbarSeparatorStyle(self.view.window, overlapsToolbar
        ? NSTitlebarSeparatorStyleAutomatic : NSTitlebarSeparatorStyleNone);
}

- (void)setUsesToolbarSafeArea:(BOOL)enabled {
    [self.multiView setAllowsGlyphInspection:enabled];
    self.boundingBoxView.constrainsPageAtToolbar = enabled;
    [self.allGlyphsView setScrollsUnderToolbar:enabled];
    GAPreserveScrollPosition(self.multiScrollView, ^{
        self.multiScrollView.automaticallyAdjustsContentInsets = enabled;
        if (!enabled) self.multiScrollView.contentInsets = NSEdgeInsetsZero;
        [self.multiScrollView tile];
        [self updateMultiLayout];
    });
    [self updateToolbarAppearance];
}

- (void)viewDidLayout {
    [super viewDidLayout];
    [self updateMultiLayout];
    [self updateToolbarAppearance];
}

- (void)updateMultiLayout {
    [self updateMultiLayoutIncludingHidden:NO];
}

- (void)updateMultiLayoutIncludingHidden:(BOOL)includeHidden {
    if (self.updatingMultiLayout || !self.isViewLoaded || (!includeHidden && self.multiScrollView.hidden)) {
        return;
    }
    NSSize viewport = self.multiScrollView.contentSize;
    NSEdgeInsets insets = self.multiScrollView.contentInsets;
    viewport.width -= insets.left + insets.right;
    viewport.height -= insets.bottom;
    if (viewport.width < 1 || viewport.height < 1) {
        return;
    }
    self.updatingMultiLayout = YES;
    [self.multiView setViewportSize:viewport toolbarTopInset:insets.top];
    NSSize size = self.multiView.documentSize;
    if (fabs(NSWidth(self.multiView.frame) - size.width) > 0.5 ||
        fabs(NSHeight(self.multiView.frame) - size.height) > 0.5) {
        self.multiView.frame = NSMakeRect(0, 0, size.width, size.height);
    }
    self.updatingMultiLayout = NO;
}

- (void)setViewMode:(GAViewMode)viewMode {
    _viewMode = viewMode;
    [self updateVisibleView];
}

- (void)updateVisibleView {
    if (!self.isViewLoaded) {
        return;
    }
    self.boundingBoxView.hidden = self.viewMode != GAViewModeSingleGlyph;
    self.allGlyphsView.hidden = self.viewMode != GAViewModeAllGlyphs;
    BOOL showsMulti = self.viewMode == GAViewModeMultiCharacter;
    self.multiScrollView.hidden = !showsMulti;
    [self updateGalleryLayoutAnimated:NO];
    if (showsMulti) [self updateMultiLayout];
    self.multiView.layoutActive = showsMulti;
    [self updateToolbarAppearance];
}

- (void)setGlyphGalleryView:(NSScrollView *)glyphGalleryView {
    if (_glyphGalleryView == glyphGalleryView) return;
    [_glyphGalleryView removeFromSuperview];
    _glyphGalleryView = glyphGalleryView;
    if (!glyphGalleryView) return;
    [self view];
    glyphGalleryView.wantsLayer = YES;
    glyphGalleryView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:glyphGalleryView];
    self.galleryBottomConstraint = [glyphGalleryView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor];
    [NSLayoutConstraint activateConstraints:@[
        [glyphGalleryView.leadingAnchor constraintEqualToAnchor:self.boundingBoxView.leadingAnchor],
        [glyphGalleryView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        self.galleryBottomConstraint,
    ]];
    self.galleryHeightConstraint = [glyphGalleryView.heightAnchor constraintEqualToConstant:GAGlyphGalleryHeightForScrollView(glyphGalleryView)];
    self.galleryHeightConstraint.active = YES;
    GAGlyphGalleryView *gallery = (GAGlyphGalleryView *)glyphGalleryView.documentView;
    gallery.previewColors = self.previewColors;
    [self updateGalleryScrollHandler];
    [self updateGalleryLayoutAnimated:NO];
}

- (void)setOnGalleryScroll:(BOOL (^)(NSEvent *))onGalleryScroll {
    _onGalleryScroll = [onGalleryScroll copy];
    [self updateGalleryScrollHandler];
}

- (void)updateGalleryScrollHandler {
    self.boundingBoxView.onScrollWheel = self.onGalleryScroll;
    ((GAGlyphGalleryScrollView *)self.glyphGalleryView).onScrollWheel = self.onGalleryScroll;
}

- (void)setShowsGlyphGallery:(BOOL)showsGlyphGallery animated:(BOOL)animated {
    _showsGlyphGallery = showsGlyphGallery;
    if (self.isViewLoaded) [self updateGalleryLayoutAnimated:animated];
}

- (CGFloat)glyphGalleryHeight {
    return GAGlyphGalleryHeightForScrollView(self.glyphGalleryView);
}

- (CGFloat)glyphGalleryReveal {
    return self.boundingBoxView.bottomContentInset;
}

- (void)setGlyphGalleryReveal:(CGFloat)reveal {
    ++self.galleryTransition;
    CGFloat height = self.glyphGalleryHeight;
    self.galleryHeightConstraint.constant = height;
    self.glyphGalleryView.hidden = NO;
    [(GAGlyphGalleryView *)self.glyphGalleryView.documentView closeNamePopover];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration = 0;
        self.boundingBoxView.bottomContentInset = reveal;
    } completionHandler:nil];
}

- (void)updateGalleryLayoutAnimated:(BOOL)animated {
    BOOL visible = self.showsGlyphGallery;
    CGFloat height = self.glyphGalleryHeight;
    [self.view layoutSubtreeIfNeeded];
    NSUInteger transition = ++self.galleryTransition;
    self.galleryHeightConstraint.constant = height;
    BOOL animate = animated && self.view.window.isVisible &&
        !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    self.glyphGalleryView.hidden = !visible && !animate;
    if (!visible) [(GAGlyphGalleryView *)self.glyphGalleryView.documentView closeNamePopover];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        if (!animate) context.duration = 0;
        GABoundingBoxView *canvas = animate ? self.boundingBoxView.animator : self.boundingBoxView;
        canvas.bottomContentInset = visible ? height : 0;
    } completionHandler:^{
        if (self.galleryTransition == transition) self.glyphGalleryView.hidden = !self.showsGlyphGallery;
    }];
}

#pragma mark - Shared display state

- (void)applyPreviewColorRepresentation:(NSDictionary<NSString *, NSData *> *)representation {
    self.previewColors = [[GAPreviewColors alloc] initWithRepresentation:representation];
    [self refreshPreviewColors];
}

- (void)refreshPreviewColors {
    ((GADetailContainerView *)self.view).previewColors = self.previewColors;
    self.boundingBoxView.previewColors = self.previewColors;
    self.multiView.previewColors = self.previewColors;
    self.view.needsDisplay = YES;
    self.multiScrollView.backgroundColor =
        [self.previewColors colorForRole:GAPreviewColorBackground];
    [self.boundingBoxView setNeedsDisplay:YES];
    [self.allGlyphsView applyPreviewColors:self.previewColors];
    [self.multiView refreshPreviewColors];
    GAGlyphGalleryView *gallery = (GAGlyphGalleryView *)self.glyphGalleryView.documentView;
    gallery.previewColors = self.previewColors;
    [gallery refreshAppearance];
}

- (void)adjustLineHeight:(NSInteger)steps {
    self.multiView.lineHeightMultiple *= pow(GAGlyphZoomStep, steps * 0.5);
}

- (void)setVariant:(GAGlyphVariant *)variant {
    self.boundingBoxView.variant = variant;
}

- (void)setFontDocument:(GAFontDocument *)document {
    self.allGlyphsView.document = document;
    self.multiView.document = document;
}

- (void)setAllGlyphVisibleIDs:(NSIndexSet *)glyphIDs {
    [self.allGlyphsView setVisibleGlyphIDs:glyphIDs];
}

- (GAGlyphLayoutRun *)neighborOfMultiGlyphHit:(GAGlyphLayoutRun *)hit rect:(NSRect)rect
                                     forward:(BOOL)forward neighborRect:(NSRect *)neighborRect {
    return [self.multiView neighborOfGlyphHit:hit rect:rect forward:forward neighborRect:neighborRect];
}

- (GAAllGlyphEntry *)neighborOfAllGlyphEntry:(GAAllGlyphEntry *)entry keyCode:(unsigned short)keyCode
                                       rect:(NSRect *)rect inView:(NSView **)view {
    return [self.allGlyphsView neighborOfEntry:entry keyCode:keyCode rect:rect inView:view];
}

- (GAGlyphLayoutRun *)multiGlyphHitInTextRange:(NSRange)range {
    return [self.multiView glyphHitInTextRange:range];
}

- (BOOL)showsMetrics {
    return self.viewMode == GAViewModeMultiCharacter ? self.multiView.showsMetrics : self.boundingBoxView.showsMetrics;
}

- (void)setShowsMetrics:(BOOL)showsMetrics {
    if (self.viewMode == GAViewModeMultiCharacter) self.multiView.showsMetrics = showsMetrics;
    else self.boundingBoxView.showsMetrics = showsMetrics;
}

#pragma mark - Page zoom

- (void)scaleBoundingBoxBy:(CGFloat)factor {
    if (self.viewMode == GAViewModeMultiCharacter)
        self.multiView.sideInsetFraction = GAScaledSideInsetFraction(self.multiView.sideInsetFraction, factor);
    else
        self.boundingBoxView.sideInsetFraction = GAScaledSideInsetFraction(self.boundingBoxView.sideInsetFraction, factor);
}

- (void)zoomBoundingBoxIn {
    [self scaleBoundingBoxBy:GAGlyphZoomStep];
}

- (void)zoomBoundingBoxOut {
    [self scaleBoundingBoxBy:1.0 / GAGlyphZoomStep];
}

#pragma mark - Active view zoom

- (BOOL)canZoom:(GAZoomTarget)target by:(CGFloat)factor {
    if (target != GAZoomPreview && !GAViewModeSupportsTextLayout(self.viewMode)) return NO;
    CGFloat current, next;
    if (target == GAZoomLeading) {
        current = self.multiView.lineHeightMultiple;
        next = GAClampTenStepZoom(current * sqrt(factor));
    } else if (target == GAZoomBoundingBox || self.viewMode == GAViewModeSingleGlyph) {
        current = self.viewMode == GAViewModeSingleGlyph ? self.boundingBoxView.sideInsetFraction
                                                         : self.multiView.sideInsetFraction;
        next = GAClampSideInsetFraction(GAScaledSideInsetFraction(current, factor));
    } else if (self.viewMode == GAViewModeAllGlyphs) {
        current = self.allGlyphsView.cellScale;
        next = GAClampTenStepZoom(current * factor);
    } else {
        current = self.multiView.textScale;
        next = GAClampTextZoom(current * factor, 1);
    }
    return fabs(next - current) >= 1e-9;
}

- (void)zoomIn {
    switch (self.viewMode) {
        case GAViewModeAllGlyphs: [self.allGlyphsView zoomIn]; break;
        case GAViewModeSingleGlyph: [self zoomBoundingBoxIn]; break;
        case GAViewModeMultiCharacter: [self.multiView zoomTextIn]; break;
    }
}

- (void)zoomOut {
    switch (self.viewMode) {
        case GAViewModeAllGlyphs: [self.allGlyphsView zoomOut]; break;
        case GAViewModeSingleGlyph: [self zoomBoundingBoxOut]; break;
        case GAViewModeMultiCharacter: [self.multiView zoomTextOut]; break;
    }
}

- (void)resetZoom {
    switch (self.viewMode) {
        case GAViewModeAllGlyphs:
            [self.allGlyphsView resetZoom];
            break;
        case GAViewModeSingleGlyph:
            self.boundingBoxView.sideInsetFraction = GABoundingBoxDefaultSideInsetFraction;
            break;
        case GAViewModeMultiCharacter:
            [self.multiView resetLayoutScale];
            break;
    }
}

#pragma mark - All glyphs

- (void)revealAllGlyphID:(NSNumber *)glyphID quick:(BOOL)quick {
    [self.allGlyphsView revealGlyphID:glyphID quick:quick];
}

- (BOOL)containsAllGlyphAtWindowPoint:(NSPoint)point {
    return self.viewMode == GAViewModeAllGlyphs &&
           [self.allGlyphsView containsGlyphAtWindowPoint:point];
}

#pragma mark - Multi-character view

/// Relayout can move the clip view; keep the reader at the same scroll origin.
- (void)restoreMultiScrollOrigin:(NSPoint)origin {
    NSRect bounds = self.multiScrollView.contentView.bounds;
    bounds.origin = origin;
    GAScrollToProposedBounds(self.multiScrollView, bounds);
}

- (void)setMultiText:(NSString *)text groups:(NSArray<GACharacterGroup *> *)groups {
    NSPoint origin = self.multiScrollView.contentView.bounds.origin;
    [self.multiView setText:text groups:groups];
    [self restoreMultiScrollOrigin:origin];
}

- (GAGlyphLayoutRun *)singleMultiGlyphForSuffixOfRange:(NSRange)range {
    NSPoint origin = self.multiScrollView.contentView.bounds.origin;
    [self updateMultiLayoutIncludingHidden:YES];
    GAGlyphLayoutRun *hit = [self.multiView singleGlyphForSuffixOfRange:range];
    [self restoreMultiScrollOrigin:origin];
    return hit;
}

- (void)setTextAlignment:(NSTextAlignment)alignment {
    self.multiView.textAlignment = alignment;
}

- (void)setWritingDirectionVertical:(BOOL)vertical {
    ((GAGlyphPreviewScrollView *)self.multiScrollView).scrollsHorizontally = vertical;
    self.multiView.vertical = vertical;
    [self updateMultiLayout];
}

- (void)setFeatureSettings:(NSArray<NSDictionary *> *)settings {
    self.multiView.featureSettings = settings;
}

- (void)setUnderlined:(BOOL)enabled { self.multiView.underlined = enabled; }
- (void)setStruckThrough:(BOOL)enabled { self.multiView.struckThrough = enabled; }
- (void)setOutlined:(BOOL)enabled { self.multiView.outlined = enabled; }
- (void)setBaseWritingDirection:(NSWritingDirection)direction { self.multiView.baseWritingDirection = direction; }
- (void)setTypesettingLanguage:(NSString *)language { self.multiView.typesettingLanguage = language; }

- (NSDictionary *)currentPreviewSettings {
    return @{@"colors":self.previewColors.representation,
        @"showsMetrics":@(self.boundingBoxView.showsMetrics),
        @"boxInset":@(self.boundingBoxView.sideInsetFraction),
        @"showsPage":@(self.multiView.showsMetrics),
        @"pageInset":@(self.multiView.sideInsetFraction),
        @"textScale":@(self.multiView.textScale),
        @"lineHeightMultiple":@(self.multiView.lineHeightMultiple),
        @"cellScale":@(self.allGlyphsView.cellScale)};
}

- (void)applyOpeningSettings:(NSDictionary *)settings {
    [self view];
    if ([settings[@"colors"] count]) [self applyPreviewColorRepresentation:settings[@"colors"]];
    if (settings[@"showsMetrics"]) self.boundingBoxView.showsMetrics = [settings[@"showsMetrics"] boolValue];
    if (settings[@"boxInset"]) self.boundingBoxView.sideInsetFraction = [settings[@"boxInset"] doubleValue];
    if (settings[@"showsPage"]) self.multiView.showsMetrics = [settings[@"showsPage"] boolValue];
    if (settings[@"pageInset"]) self.multiView.sideInsetFraction = [settings[@"pageInset"] doubleValue];
    if (settings[@"textScale"]) self.multiView.textScale = [settings[@"textScale"] doubleValue];
    if (settings[@"lineHeightMultiple"]) self.multiView.lineHeightMultiple = [settings[@"lineHeightMultiple"] doubleValue];
    if (settings[@"cellScale"]) self.allGlyphsView.cellScale = [settings[@"cellScale"] doubleValue];
}

@end
