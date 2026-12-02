#import "GADetailViewController.h"
#import "GAScrollSupport.h"
#import "GABoundingBoxView.h"
#import "GAAllGlyphsView.h"
#import "GAMultiGlyphView.h"
#import "GAGlyphGalleryView.h"
#import "App/GAAppDelegate.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>

@interface GADetailContainerView : NSView
@property (nonatomic, copy, nullable) void (^resizeHandler)(void (^changes)(void));
@property (nonatomic, strong) GAPreviewColors *previewColors;
@end

@implementation GADetailContainerView

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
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

@interface GAGlyphGalleryDrawerDocumentView : NSView
@end

@implementation GAGlyphGalleryDrawerDocumentView
- (BOOL)isFlipped { return YES; }
@end

/// A transparent native vertical viewport over the canvas. Only the actual
/// horizontal gallery receives hits; canvas dragging and magnification stay put.
@interface GAGlyphGalleryDrawerView : NSScrollView
@property (nonatomic, copy, nullable) BOOL (^onScrollWheel)(NSEvent *event);
@property (nonatomic) CGFloat reveal;
@property (nonatomic) BOOL programmaticOwnsPosition;
@property (nonatomic) BOOL updatingReveal;
- (void)setReveal:(CGFloat)reveal animated:(BOOL)animated completionHandler:(void (^ _Nullable)(void))completion;
- (void)scrollGalleryWithEvent:(NSEvent *)event startingGesture:(BOOL)startingGesture;
@end

@implementation GAGlyphGalleryDrawerView

- (CGFloat)reveal {
    return self.contentView.bounds.origin.y;
}

- (void)setReveal:(CGFloat)reveal {
    NSRect bounds = self.contentView.bounds;
    bounds.origin.y = reveal;
    // Use the shared scroll entry point. Animating boundsOrigin directly makes
    // NSClipView alternate fractional animation values and pixel-aligned ones.
    self.updatingReveal = YES;
    GAScrollToProposedBounds(self, bounds);
    self.updatingReveal = NO;
}

+ (id)defaultAnimationForKey:(NSAnimatablePropertyKey)key {
    if ([key isEqualToString:@"reveal"]) return [CABasicAnimation animation];
    return [super defaultAnimationForKey:key];
}

- (void)setReveal:(CGFloat)reveal animated:(BOOL)animated completionHandler:(void (^)(void))completion {
    self.programmaticOwnsPosition = YES;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        if (!animated) context.duration = 0;
        GAGlyphGalleryDrawerView *drawer = animated ? self.animator : self;
        drawer.reveal = reveal;
    } completionHandler:completion];
}

- (void)scrollClipView:(NSClipView *)clipView toPoint:(NSPoint)point {
    // Native scrolling can still have scheduled movement after finger release.
    // Once a snap takes over, only its reveal setter may move our viewport.
    if (clipView == self.contentView && self.programmaticOwnsPosition && !self.updatingReveal) return;
    [super scrollClipView:clipView toPoint:point];
}

- (NSView *)hitTest:(NSPoint)point {
    NSView *hit = [super hitTest:point];
    return hit == self || hit == self.contentView || hit == self.documentView ? nil : hit;
}

- (void)scrollGalleryWithEvent:(NSEvent *)event startingGesture:(BOOL)startingGesture {
    // Main accepts new gestures, including those first received as Changed.
    if (startingGesture) {
        CGFloat reveal = self.reveal;
        CGFloat height = NSHeight(self.documentView.frame) - NSHeight(self.contentView.bounds);
        // Replace a programmatic animation without clamping a live overscroll.
        if (reveal >= 0 && reveal <= height)
            [self setReveal:reveal animated:NO completionHandler:nil];
        // A new gesture owns native movement, including its elastic rebound.
        self.programmaticOwnsPosition = NO;
    }
    [super scrollWheel:event];
}

- (void)scrollWheel:(NSEvent *)event {
    // Direct events and a horizontal child's phase completion share Main's
    // axis routing; accepted vertical events use the separate native entry.
    if (!self.onScrollWheel || !self.onScrollWheel(event))
        [self.nextResponder scrollWheel:event];
}

@end

@interface GADetailViewController ()
@property(nonatomic, strong) GAPreviewColors *previewColors;
@property (nonatomic, strong) GABoundingBoxView *boundingBoxView;
@property (nonatomic, strong) GAAllGlyphsView *allGlyphsView;
@property (nonatomic, strong) GAMultiGlyphView *multiView;
@property (nonatomic, strong) NSScrollView *multiScrollView;
@property (nonatomic) BOOL updatingMultiLayout;
@property (nonatomic) CGFloat boundingBoxInsetFraction;
@property (nonatomic, strong) GAGlyphGalleryDrawerView *galleryDrawer;
@property (nonatomic) BOOL updatingGalleryGeometry;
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

    self.multiScrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    self.multiScrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.multiScrollView.hasVerticalScroller = YES;
    self.multiScrollView.hasHorizontalScroller = YES;
    self.multiScrollView.autohidesScrollers = YES;
    self.multiScrollView.backgroundColor = GABoundingBoxBackgroundColor();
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
        [self.view.trailingAnchor constraintGreaterThanOrEqualToAnchor:contentLeading constant:300],
        [self.view.heightAnchor constraintGreaterThanOrEqualToConstant:300],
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
    self.allGlyphsView.onGlyphDoubleClick = ^(GAAllGlyphEntry *entry) {
        if (weakSelf.onAllGlyphDoubleClick != nil) {
            weakSelf.onAllGlyphDoubleClick(entry);
        }
    };
    self.multiView.onGlyphSelected = ^BOOL(NSArray<NSNumber *> *glyphIDs, NSRange range,
                                      NSArray<NSNumber *> *leadingGlyphIDs, NSRange leadingRange,
                                      BOOL doubleClick) {
        return weakSelf.onGlyphSelected
            ? weakSelf.onGlyphSelected(glyphIDs, range, leadingGlyphIDs, leadingRange, doubleClick) : NO;
    };
    self.multiView.onContentSizeChanged = ^{
        [weakSelf updateMultiLayout];
    };
    // Single- and multi-character views share one bounding-box zoom.
    self.boundingBoxView.onSideInsetFractionChanged = ^(CGFloat fraction) {
        weakSelf.multiView.sideInsetFraction = fraction;
    };
    self.multiView.onSideInsetFractionChanged = ^(CGFloat fraction) {
        weakSelf.boundingBoxView.sideInsetFraction = fraction;
    };

    NSMenu *contextMenu = [NSApp.delegate respondsToSelector:@selector(viewMenuForContextInView:)]
        ? [(GAAppDelegate *)NSApp.delegate viewMenuForContextInView:self.view] : nil;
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

- (BOOL)performPreviewScrollCommand:(SEL)command {
    NSScrollView *scrollView = [self activePreviewScrollView];
    if (!scrollView) return NO;

    NSWindow *window = self.view.window;
    BOOL left = command == @selector(moveLeft:) || command == @selector(moveBackward:);
    BOOL right = command == @selector(moveRight:) || command == @selector(moveForward:);
    BOOL gridPage = self.viewMode == GAViewModeAllGlyphs && (left || right);
    if (window.firstResponder != window && window.firstResponder != scrollView) return NO;
    [scrollView layoutSubtreeIfNeeded];
    if (command == @selector(moveToBeginningOfDocument:) || command == @selector(scrollToBeginningOfDocument:))
        GAScrollToVerticalEdge(scrollView, NO);
    else if (command == @selector(moveToEndOfDocument:) || command == @selector(scrollToEndOfDocument:))
        GAScrollToVerticalEdge(scrollView, YES);
    else if (command == @selector(pageUp:) || command == @selector(scrollPageUp:))
        [scrollView pageUp:nil];
    else if (command == @selector(pageDown:) || command == @selector(scrollPageDown:))
        [scrollView pageDown:nil];
    else {
        NSRect bounds = scrollView.contentView.bounds;
        if (command == @selector(moveUp:) || command == @selector(scrollLineUp:) ||
            command == @selector(moveDown:) || command == @selector(scrollLineDown:)) {
            CGFloat line = self.viewMode == GAViewModeAllGlyphs
                ? self.allGlyphsView.rowStride : self.multiView.lineStride;
            if (line <= 0) line = scrollView.verticalLineScroll;
            CGFloat vertical = line * (scrollView.contentView.flipped ? 1 : -1);
            if (command == @selector(moveUp:) || command == @selector(scrollLineUp:)) bounds.origin.y -= vertical;
            else bounds.origin.y += vertical;
        } else if (gridPage) {
            CGFloat page = NSHeight(scrollView.contentView.safeAreaRect);
            bounds.origin.y += page * (scrollView.contentView.flipped == right ? 1 : -1);
        } else if (left || right) bounds.origin.x += scrollView.horizontalLineScroll * (right ? 1 : -1);
        else return NO;
        GAScrollToProposedBounds(scrollView, bounds);
    }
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
    NSWindow *window = self.view.window;
    BOOL transparent = !overlapsToolbar;
    NSTitlebarSeparatorStyle style = overlapsToolbar
        ? NSTitlebarSeparatorStyleAutomatic : NSTitlebarSeparatorStyleNone;
    if (window.titlebarAppearsTransparent != transparent) window.titlebarAppearsTransparent = transparent;
    if (window.titlebarSeparatorStyle != style) window.titlebarSeparatorStyle = style;
}

- (void)setUsesToolbarSafeArea:(BOOL)enabled {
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
    self.multiView.toolbarTopInset = insets.top;
    self.multiView.viewportSize = viewport;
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
    [self updateGalleryLayout];
    if (showsMulti) [self updateMultiLayout];
    self.multiView.layoutActive = showsMulti;
    [self updateToolbarAppearance];
}

- (void)setGlyphGalleryView:(NSScrollView *)glyphGalleryView {
    if (_glyphGalleryView == glyphGalleryView) return;
    NSNotificationCenter *notifications = NSNotificationCenter.defaultCenter;
    if (_glyphGalleryView) {
        [notifications removeObserver:self name:NSViewFrameDidChangeNotification object:_glyphGalleryView.contentView];
        [notifications removeObserver:self name:nil object:self.galleryDrawer.contentView];
        [notifications removeObserver:self name:nil object:self.galleryDrawer];
    }
    [_glyphGalleryView removeFromSuperview];
    [self.galleryDrawer removeFromSuperview];
    self.galleryDrawer = nil;
    _glyphGalleryView = glyphGalleryView;
    if (!glyphGalleryView) return;
    [self view];

    GAGlyphGalleryDrawerView *drawer = [[GAGlyphGalleryDrawerView alloc] initWithFrame:self.boundingBoxView.frame];
    self.galleryDrawer = drawer;
    drawer.drawsBackground = NO;
    drawer.contentView.drawsBackground = NO;
    drawer.automaticallyAdjustsContentInsets = NO;
    drawer.verticalScrollElasticity = NSScrollElasticityAllowed;
    drawer.horizontalScrollElasticity = NSScrollElasticityNone;
    drawer.wantsLayer = YES;
    drawer.translatesAutoresizingMaskIntoConstraints = NO;
    drawer.documentView = [[GAGlyphGalleryDrawerDocumentView alloc] initWithFrame:NSZeroRect];
    [self.view addSubview:drawer];
    glyphGalleryView.wantsLayer = YES;
    [drawer.documentView addSubview:glyphGalleryView];
    [NSLayoutConstraint activateConstraints:@[
        [drawer.leadingAnchor constraintEqualToAnchor:self.boundingBoxView.leadingAnchor],
        [drawer.trailingAnchor constraintEqualToAnchor:self.boundingBoxView.trailingAnchor],
        [drawer.topAnchor constraintEqualToAnchor:self.boundingBoxView.topAnchor],
        [drawer.bottomAnchor constraintEqualToAnchor:self.boundingBoxView.bottomAnchor],
    ]];
    drawer.contentView.postsFrameChangedNotifications = YES;
    drawer.contentView.postsBoundsChangedNotifications = YES;
    glyphGalleryView.contentView.postsFrameChangedNotifications = YES;
    [notifications addObserver:self selector:@selector(galleryGeometryDidChange:)
                         name:NSViewFrameDidChangeNotification object:drawer.contentView];
    [notifications addObserver:self selector:@selector(galleryGeometryDidChange:)
                         name:NSViewFrameDidChangeNotification object:glyphGalleryView.contentView];
    [notifications addObserver:self selector:@selector(galleryPositionDidChange:)
                         name:NSViewBoundsDidChangeNotification object:drawer.contentView];
    for (NSNotificationName name in @[NSScrollViewWillStartLiveScrollNotification,
                                      NSScrollViewDidEndLiveScrollNotification])
        [notifications addObserver:self selector:@selector(galleryNativeScrollStateDidChange:)
                             name:name object:drawer];
    GAGlyphGalleryView *gallery = (GAGlyphGalleryView *)glyphGalleryView.documentView;
    gallery.previewColors = self.previewColors;
    [self updateGalleryScrollHandler];
    [self updateGalleryLayout];
}

- (void)setOnGalleryScroll:(BOOL (^)(NSEvent *))onGalleryScroll {
    _onGalleryScroll = [onGalleryScroll copy];
    [self updateGalleryScrollHandler];
}

- (void)updateGalleryScrollHandler {
    self.boundingBoxView.onScrollWheel = self.onGalleryScroll;
    ((GAGlyphGalleryScrollView *)self.glyphGalleryView).onScrollWheel = self.onGalleryScroll;
    self.galleryDrawer.onScrollWheel = self.onGalleryScroll;
}

- (void)setShowsGlyphGallery:(BOOL)showsGlyphGallery animated:(BOOL)animated preservingElasticity:(BOOL)preservingElasticity {
    _showsGlyphGallery = showsGlyphGallery;
    if (self.isViewLoaded) [self updateGalleryLayoutAnimated:animated preservingElasticity:preservingElasticity];
}

- (void)updateGalleryLayout {
    [self updateGalleryLayoutAnimated:NO preservingElasticity:NO];
}

- (CGFloat)glyphGalleryHeight {
    return GAGlyphGalleryHeightForScrollView(self.glyphGalleryView);
}

- (CGFloat)glyphGalleryReveal {
    return self.galleryDrawer.reveal;
}

- (void)scrollGlyphGalleryWithEvent:(NSEvent *)event startingGesture:(BOOL)startingGesture {
    ++self.galleryTransition;
    if (event.momentumPhase == NSEventPhaseNone) self.glyphGalleryView.hidden = NO;
    [(GAGlyphGalleryView *)self.glyphGalleryView.documentView closeNamePopover];
    [self.galleryDrawer scrollGalleryWithEvent:event startingGesture:startingGesture];
}

- (void)galleryGeometryDidChange:(NSNotification *)notification {
    if (self.updatingGalleryGeometry) return;
    if (notification.object == self.galleryDrawer.contentView) {
        [self layoutGalleryDocument];
    } else {
        // The horizontal scroll view must finish tiling before its visible
        // legacy scroller can determine the shared row height.
        dispatch_async(dispatch_get_main_queue(), ^{ [self layoutGalleryDocument]; });
    }
}

- (void)layoutGalleryDocument {
    if (!self.galleryDrawer || self.updatingGalleryGeometry) return;
    NSClipView *clip = self.galleryDrawer.contentView;
    CGFloat height = self.glyphGalleryHeight;
    NSSize viewport = clip.bounds.size;
    NSRect documentFrame = NSMakeRect(0, 0, viewport.width, viewport.height + height);
    NSRect galleryFrame = NSMakeRect(0, viewport.height, viewport.width, height);
    if (NSEqualRects(self.galleryDrawer.documentView.frame, documentFrame) &&
        NSEqualRects(self.glyphGalleryView.frame, galleryFrame)) return;
    self.updatingGalleryGeometry = YES;
    CGFloat reveal = self.glyphGalleryReveal;
    CGFloat previousHeight = NSHeight(self.glyphGalleryView.frame);
    if (previousHeight > 0 && reveal >= previousHeight)
        reveal += height - previousHeight;
    self.galleryDrawer.documentView.frame = documentFrame;
    self.glyphGalleryView.frame = galleryFrame;
    [clip scrollToPoint:NSMakePoint(0, reveal)];
    self.updatingGalleryGeometry = NO;
    [self galleryPositionDidChange:nil];
}

- (void)galleryPositionDidChange:(NSNotification *)notification {
    (void)notification;
    self.boundingBoxView.bottomContentInset = MAX(0, self.glyphGalleryReveal);
    // Request a commit at the enclosing update group's end; AppKit handles drawing.
    // Native dragging and rebound use their normal schedule.
    if (self.galleryDrawer.updatingReveal) [CATransaction flush];
}

- (void)galleryNativeScrollStateDidChange:(NSNotification *)notification {
    if (self.onGalleryScrollStateChanged)
        self.onGalleryScrollStateChanged([notification.name isEqualToString:NSScrollViewWillStartLiveScrollNotification]);
}

- (void)updateGalleryLayoutAnimated:(BOOL)animated preservingElasticity:(BOOL)preservingElasticity {
    BOOL visible = self.showsGlyphGallery;
    CGFloat height = self.glyphGalleryHeight;
    [self.view layoutSubtreeIfNeeded];
    [self layoutGalleryDocument];
    NSUInteger transition = ++self.galleryTransition;
    // Beyond either endpoint AppKit is already returning the native clip view
    // to that endpoint. A second animation here would replace its rebound.
    if (preservingElasticity) {
        self.glyphGalleryView.hidden = !visible;
        return;
    }
    BOOL animate = animated && self.view.window.isVisible &&
        !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    // An elastic close may already have hidden the row. Correcting its final
    // position must not reveal it again while the canvas finishes expanding.
    if (visible || !animate) self.glyphGalleryView.hidden = !visible;
    if (!visible) [(GAGlyphGalleryView *)self.glyphGalleryView.documentView closeNamePopover];
    __weak typeof(self) weakSelf = self;
    [self.galleryDrawer setReveal:visible ? height : 0 animated:animate completionHandler:^{
        GADetailViewController *controller = weakSelf;
        if (controller.galleryTransition == transition)
            controller.glyphGalleryView.hidden = !controller.showsGlyphGallery;
    }];
}

#pragma mark - Shared display state

- (void)applyPreviewColorRepresentation:(NSDictionary<NSString *, NSData *> *)representation {
    self.previewColors = [[GAPreviewColors alloc] initWithRepresentation:representation];
    self.boundingBoxView.previewColors = self.previewColors;
    self.multiView.previewColors = self.previewColors;
    [self refreshPreviewColors];
}

- (void)refreshPreviewColors {
    ((GADetailContainerView *)self.view).previewColors = self.previewColors;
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

- (void)activateMultiGlyphInTextRange:(NSRange)range {
    [self.multiView selectGlyphInTextRange:range doubleClick:YES];
}

- (void)setShowsMetrics:(BOOL)showsMetrics {
    self.boundingBoxView.showsMetrics = showsMetrics;
    self.multiView.showsMetrics = showsMetrics;
}

- (CGFloat)boundingBoxInsetFraction {
    return self.boundingBoxView.sideInsetFraction;
}

- (void)setBoundingBoxInsetFraction:(CGFloat)fraction {
    self.boundingBoxView.sideInsetFraction = fraction;
    self.multiView.sideInsetFraction = fraction;
}

#pragma mark - Page zoom

/// The page occupies (1 - 2 * inset) of the viewport. Keyboard zoom scales that
/// fraction instead of the inset so the visual step stays constant.
- (void)scaleBoundingBoxBy:(CGFloat)factor {
    CGFloat page = GABoundingBoxPageFractionForScale(
        1.0 - 2.0 * self.boundingBoxInsetFraction, factor);
    self.boundingBoxInsetFraction = (1.0 - page) * 0.5;
}

- (void)zoomBoundingBoxIn {
    [self scaleBoundingBoxBy:GAGlyphZoomStep];
}

- (void)zoomBoundingBoxOut {
    [self scaleBoundingBoxBy:1.0 / GAGlyphZoomStep];
}

#pragma mark - Active view zoom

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
            self.boundingBoxInsetFraction = GABoundingBoxDefaultSideInsetFraction;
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

- (void)setMultiText:(NSString *)text groups:(NSArray<GACharacterGroup *> *)groups {
    NSPoint origin = self.multiScrollView.contentView.bounds.origin;
    [self.multiView setText:text groups:groups];
    NSRect bounds = self.multiScrollView.contentView.bounds;
    bounds.origin = origin;
    GAScrollToProposedBounds(self.multiScrollView, bounds);
}

- (NSDictionary<NSValue *, NSNumber *> *)singleMultiGlyphsForSourceRanges:(NSSet<NSValue *> *)ranges {
    NSPoint origin = self.multiScrollView.contentView.bounds.origin;
    [self updateMultiLayoutIncludingHidden:YES];
    NSDictionary *glyphs = [self.multiView singleGlyphsForSourceRanges:ranges];
    NSRect bounds = self.multiScrollView.contentView.bounds;
    bounds.origin = origin;
    GAScrollToProposedBounds(self.multiScrollView, bounds);
    return glyphs;
}

- (void)setTextAlignment:(NSTextAlignment)alignment {
    self.multiView.textAlignment = alignment;
}

- (void)setWritingDirectionVertical:(BOOL)vertical {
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
        @"boxInset":@(self.boundingBoxInsetFraction),
        @"textScale":@(self.multiView.textScale),
        @"lineHeightMultiple":@(self.multiView.lineHeightMultiple),
        @"cellScale":@(self.allGlyphsView.cellScale)};
}

- (void)applyOpeningSettings:(NSDictionary *)settings {
    [self view];
    if ([settings[@"colors"] count]) [self applyPreviewColorRepresentation:settings[@"colors"]];
    if (settings[@"boxInset"]) self.boundingBoxInsetFraction = [settings[@"boxInset"] doubleValue];
    if (settings[@"textScale"]) self.multiView.textScale = [settings[@"textScale"] doubleValue];
    if (settings[@"lineHeightMultiple"]) self.multiView.lineHeightMultiple = [settings[@"lineHeightMultiple"] doubleValue];
    if (settings[@"cellScale"]) self.allGlyphsView.cellScale = [settings[@"cellScale"] doubleValue];
}

@end
