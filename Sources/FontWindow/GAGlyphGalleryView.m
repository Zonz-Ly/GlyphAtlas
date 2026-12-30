#import "GAGlyphGalleryView.h"
#import "Font/GAFontEngine.h"
#import "SharedUI/GAGlyphInteraction.h"
#import "SharedUI/GAListSupport.h"
#import "SharedUI/GAPreviewColors.h"
#import "SharedUI/GAScrollSupport.h"

// The glyph em and outer insets are product choices; the 54 pt selection
// follows the user's Finder measurement and remains independent of glyph size.
// The requested 0.5 em is the gap BETWEEN advance boxes, independent of
// the gallery's outer inset and the information popover's content margins.
static const CGFloat GAGlyphGalleryEmSize = 44.0;
static const CGFloat GAGlyphGallerySpacingEm = 0.5;
static const CGFloat GAGlyphGallerySelectionSide = 54.0; // User-measured visible Finder highlight.
static const NSTimeInterval GAGlyphGalleryHoverDelay = 0.8; // Finder 14 gallery's initial title delay.
static NSEdgeInsets GAGlyphGalleryInsets(BOOL showsScroller) {
    CGFloat outer, scrollerBottom;
    if (@available(macOS 26.0, *)) {
        outer = 12;
        scrollerBottom = 17;
    } else {
        outer = 11;
        scrollerBottom = 18;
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
        CGFloat advance = [GAFontDocument advanceWidthForVariant:variant];
        CGFloat units = MAX(1, CTFontGetUnitsPerEm(variant.fontBox.font));
        CGFloat width = advance * GAGlyphGalleryEmSize / units + GAGlyphGalleryEmSize * GAGlyphGallerySpacingEm;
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
    // Advance-sized regions are contiguous and ordered along the x axis.
    NSUInteger low = 0, high = _items.count;
    while (low < high) {
        NSUInteger middle = low + (high - low) / 2;
        if (NSMaxX(_items[middle].frame) <= NSMinX(rect)) low = middle + 1;
        else high = middle;
    }
    for (NSUInteger index = low; index < _items.count; index++) {
        NSCollectionViewLayoutAttributes *item = _items[index];
        if (NSMinX(item.frame) >= NSMaxX(rect)) break;
        if (NSIntersectsRect(rect, item.frame)) [visible addObject:[item copy]];
    }
    return visible;
}

@end

@interface GAGlyphGallerySelectionView : NSView
@property (nonatomic, weak) GAGlyphGalleryView *gallery;
@end

@implementation GAGlyphGallerySelectionView
- (void)drawRect:(NSRect)dirtyRect {
    GAGlyphGalleryView *gallery = self.gallery;
    CGFloat radius;
    if (@available(macOS 26.0, *)) radius = 8;
    else radius = 4;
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

@interface GAGlyphGalleryView () <NSPopoverDelegate, NSGestureRecognizerDelegate>
@property (nonatomic, readonly) BOOL showsTouchNamePopover;
@end

@implementation GAGlyphGalleryView {
    NSTrackingArea *_nameTrackingArea;
    NSIndexPath *_hoveredIndexPath;
    NSPopover *_namePopover;
    BOOL _namePopoverClosing;
    GAGlyphInformationController *_informationController;
    NSArray<id> *_nameObservers;
    NSSize _layoutViewportSize;
    NSClickGestureRecognizer *_touchClick;
    NSClickGestureRecognizer *_touchDoubleClick;
    NSPressGestureRecognizer *_touchPress;
    GAGlyphGallerySelection _touchSelection;
    GAGlyphGallerySelection _clickedSelection;
    BOOL _touchInput;
    BOOL _touchNamePopover;
    BOOL _keyboardInformation;
    BOOL _changingKeyboardSelection;
    NSPoint _keyboardMouseLocation;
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
        if (@available(macOS 27.0, *)) {
            _touchClick = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(touchClicked:)];
            _touchDoubleClick = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(touchDoubleClicked:)];
            _touchDoubleClick.numberOfClicksRequired = 2;
            _touchPress = [[NSPressGestureRecognizer alloc] initWithTarget:self action:@selector(touchPressed:)];
            _touchClick.buttonMask = _touchDoubleClick.buttonMask = _touchPress.buttonMask = 0;
            for (NSGestureRecognizer *gesture in @[_touchClick, _touchDoubleClick, _touchPress]) {
                gesture.delegate = self;
                [self addGestureRecognizer:gesture];
            }
        }
    }
    return self;
}

- (void)keyDown:(NSEvent *)event {
    if (GAIsListActivationKey(event)) [self prepareKeyboardSelection];
    else if (!GAIsListNavigationKey(event, YES)) [self closeNamePopover];
    if (![self.commandTarget performGlyphListKeyEvent:event horizontal:YES])
        [super keyDown:event];
}

- (void)resumeMouseHover {
    _keyboardInformation = NO;
    _touchInput = _touchNamePopover = NO;
}

- (BOOL)preparePrimaryClick:(NSEvent *)event {
    // AppKit may replay the activation click at the second click's position.
    if (event.clickCount == 2) {
        [self resumeMouseHover];
        [self.window makeFirstResponder:self];
        [self activateClickedSelection:event.modifierFlags];
        return YES;
    }
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    _clickedSelection = [self selectionAtPoint:point];
    return NO;
}

- (void)mouseDown:(NSEvent *)event {
    [self resumeMouseHover];
    [self.window makeFirstResponder:self];
    if (_clickedSelection) _clickedSelection();
    [self updateHoveredNameAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
}

- (void)activateClickedSelection:(NSEventModifierFlags)modifiers {
    GAGlyphGallerySelection selection = _clickedSelection;
    _clickedSelection = nil;
    if (selection && selection())
        [self.commandTarget activateSelectedVariantWithModifiers:modifiers];
}

- (void)mouseDragged:(NSEvent *)event {
    _keyboardInformation = NO;
    [self autoscroll:event];
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    NSIndexPath *previous = self.selectionIndexPaths.anyObject;
    NSIndexPath *path = [self selectGlyphAtPoint:point];
    if (![previous isEqual:path]) _clickedSelection = nil;
    [self updateHoveredNameAtPoint:point];
}

- (NSIndexPath *)visiblePathAtPoint:(NSPoint)point {
    return NSPointInRect(point, self.visibleRect) ? [self indexPathForItemAtPoint:point] : nil;
}

- (GAGlyphGallerySelection)selectionAtPoint:(NSPoint)point {
    NSIndexPath *path = [self visiblePathAtPoint:point];
    return path ? [self.commandTarget selectionForGalleryItemAtIndex:path.item] : nil;
}

- (NSIndexPath *)selectGlyphAtPoint:(NSPoint)point {
    NSIndexPath *path = [self visiblePathAtPoint:point];
    if (path && ![self.selectionIndexPaths containsObject:path])
        [self.commandTarget selectGlyphGalleryItemAtIndex:(NSUInteger)path.item];
    return path;
}

- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldReceiveTouch:(NSTouch *)touch {
    if (touch.type != NSTouchTypeDirect) return NO;
    if (gesture == _touchClick && touch.phase == NSTouchPhaseBegan)
        _touchSelection = [self selectionAtPoint:[touch locationInView:self]];
    _keyboardInformation = NO;
    _touchInput = YES;
    [self cancelDelayedName];
    return YES;
}

- (BOOL)gestureRecognizerShouldBegin:(NSGestureRecognizer *)gesture {
    return gesture != _touchPress || _touchSelection != nil;
}

- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture
    shouldBeRequiredToFailByGestureRecognizer:(NSGestureRecognizer *)other {
    // Keep automatic medium-press mouse tracking from taking a touch away
    // from scrolling. Our native press keeps the system's long-press timing.
    return other.view == self && other != _touchClick && other != _touchDoubleClick &&
        other != _touchPress && ([other isKindOfClass:NSClickGestureRecognizer.class] ||
                                [other isKindOfClass:NSPressGestureRecognizer.class]);
}

- (void)touchClicked:(NSClickGestureRecognizer *)gesture {
    NSIndexPath *previous = _hoveredIndexPath;
    BOOL showing = self.showsTouchNamePopover;
    _clickedSelection = _touchSelection;
    NSIndexPath *path = _clickedSelection ? _clickedSelection() : nil;
    if (path) [self.window makeFirstResponder:self];
    if (!showing || !path || [previous isEqual:path]) {
        [self closeNamePopover];
    } else {
        _hoveredIndexPath = path;
        [self showHoveredName];
    }
}

- (void)touchDoubleClicked:(NSClickGestureRecognizer *)gesture API_AVAILABLE(macos(27.0)) {
    [self activateClickedSelection:gesture.modifierFlags];
}

- (void)touchPressed:(NSPressGestureRecognizer *)gesture {
    if (gesture.state == NSGestureRecognizerStateCancelled) {
        [self closeNamePopover];
        return;
    }
    if (!GAGestureIsUpdating(gesture) || !_touchSelection) return;
    // Once the hold has succeeded, sliding intentionally changes the glyph.
    NSIndexPath *path = gesture.state == NSGestureRecognizerStateBegan
        ? _touchSelection() : [self selectGlyphAtPoint:[gesture locationInView:self]];
    if (!path && gesture.state == NSGestureRecognizerStateBegan) _touchSelection = nil;
    if (!path || (_touchNamePopover && [_hoveredIndexPath isEqual:path])) return;
    [self.window makeFirstResponder:self];
    _touchNamePopover = YES;
    _hoveredIndexPath = path;
    [self showHoveredName];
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
        @[NSScrollViewWillStartLiveScrollNotification, self.enclosingScrollView],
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
    _clickedSelection = _touchSelection = nil;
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
        if (!_touchInput) [self updateHoveredName];
    }
    else if ([notification.name isEqualToString:NSScrollViewWillStartLiveScrollNotification]) {
        if (_touchInput) [self closeNamePopover];
    }
    else {
        [self closeNamePopover];
        if ([notification.name isEqualToString:NSWindowDidBecomeKeyNotification] ||
            [notification.name isEqualToString:NSWindowDidResignKeyNotification]) [self refreshAppearance];
    }
}

- (void)mouseEntered:(NSEvent *)event {
    [self resumeHoverIfPointerMoved];
    if (!_touchInput) [self updateHoveredName];
}

- (void)mouseMoved:(NSEvent *)event {
    [self resumeMouseHover];
    [self updateHoveredName];
}

- (void)mouseExited:(NSEvent *)event {
    [self resumeHoverIfPointerMoved];
    // Let the pointer enter a scrollable popover. A click outside dismisses it.
    if (_informationController.isScrollable && self.informationPopoverShown) return;
    if (!_touchInput && !_keyboardInformation) [self closeNamePopover];
}

- (void)resumeHoverIfPointerMoved {
    // Reflow can emit tracking entry/exit without moving the pointer.
    if (_keyboardInformation && !NSEqualPoints(NSEvent.mouseLocation, _keyboardMouseLocation)) {
        [self resumeMouseHover];
    }
}

- (void)updateHoveredName {
    NSPoint point = [self convertPoint:[self.window convertPointFromScreen:NSEvent.mouseLocation] fromView:nil];
    [self updateHoveredNameAtPoint:point];
}

- (void)updateHoveredNameAtPoint:(NSPoint)point {
    if (_keyboardInformation) return;
    if (self.hiddenOrHasHiddenAncestor || !self.window.isKeyWindow) return;
    if (!NSPointInRect(point, self.visibleRect)) { [self closeNamePopover]; return; }
    NSIndexPath *path = [self indexPathForItemAtPoint:point];
    if (!path) return;
    if ([_hoveredIndexPath isEqual:path]) return;
    [self cancelDelayedName];
    _hoveredIndexPath = path;
    if (_namePopover.isShown) [self showHoveredName];
    else [self performSelector:@selector(showHoveredName) withObject:nil afterDelay:GAGlyphGalleryHoverDelay
                      inModes:@[NSRunLoopCommonModes]];
}

- (void)cancelDelayedName {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showHoveredName) object:nil];
}

- (void)showHoveredName {
    if (_namePopoverClosing || !_hoveredIndexPath || self.hiddenOrHasHiddenAncestor || !self.window.isKeyWindow) return;
    [self showInformationAtIndexPath:_hoveredIndexPath];
}

- (void)showInformationAtIndexPath:(NSIndexPath *)path {
    GAGlyphGalleryItem *item = (GAGlyphGalleryItem *)[self itemAtIndexPath:path];
    GAGlyphVariant *variant = item.representedObject;
    if (!variant) return;
    NSPopover *popover = [self informationPopoverForVariant:variant];
    popover.animates = _touchNamePopover && !_keyboardInformation;
    // Keep the item's original MaxY side across the collection's flipped Y axis.
    NSRectEdge edge = self.flipped == item.view.flipped ? NSRectEdgeMaxY : NSRectEdgeMinY;
    [popover showRelativeToRect:[self convertRect:item.view.bounds fromView:item.view]
                        ofView:self preferredEdge:edge];
}

- (BOOL)informationPopoverShown {
    return _namePopover.isShown && !_namePopoverClosing;
}

- (void)prepareKeyboardSelection {
    if (self.hiddenOrHasHiddenAncestor) return;
    if (!self.informationPopoverShown) _hoveredIndexPath = nil;
    _keyboardInformation = YES;
    _keyboardMouseLocation = NSEvent.mouseLocation;
    [self cancelDelayedName];
}

- (void)performSelectionChange:(void (^)(void))changes {
    BOOL update = _keyboardInformation && self.informationPopoverShown;
    // A selection callback may reload the collection's current source group.
    _changingKeyboardSelection = _keyboardInformation;
    changes();
    _changingKeyboardSelection = NO;
    if (!update) return;
    _hoveredIndexPath = self.selectionIndexPaths.anyObject;
    if (!_hoveredIndexPath || self.hiddenOrHasHiddenAncestor) {
        [self closeNamePopover];
        return;
    }
    [self layoutSubtreeIfNeeded];
    // Shift-Return can restore a scroll anchor far from the selected glyph.
    if (![self itemAtIndexPath:_hoveredIndexPath]) {
        [self.commandTarget revealGlyphListSelection];
        [self layoutSubtreeIfNeeded];
    }
    [self showInformationAtIndexPath:_hoveredIndexPath];
}

- (NSPopover *)informationPopoverForVariant:(GAGlyphVariant *)variant {
    if (!_namePopover) {
        _informationController = [GAGlyphInformationController new];
        _namePopover = [NSPopover new];
        _namePopover.contentViewController = _informationController;
        _namePopover.delegate = self;
    }
    [_informationController setVariant:variant inWindow:self.window];
    _namePopover.behavior = _informationController.isScrollable
        ? NSPopoverBehaviorTransient : NSPopoverBehaviorApplicationDefined;
    _namePopover.contentSize = _informationController.preferredContentSize;
    return _namePopover;
}

- (BOOL)showsTouchNamePopover {
    return _touchNamePopover && self.informationPopoverShown;
}

- (void)closeNamePopover {
    if (_changingKeyboardSelection) return;
    _keyboardInformation = NO;
    _touchNamePopover = NO;
    if (!_hoveredIndexPath && !_namePopover.isShown) return;
    [self cancelDelayedName];
    _hoveredIndexPath = nil;
    if (_namePopoverClosing || !_namePopover.isShown) return;
    _namePopoverClosing = YES;
    // Hover and keyboard updates disable animation only for showing the popover.
    _namePopover.animates = YES;
    [_namePopover close];
}

- (void)popoverDidClose:(NSNotification *)notification {
    if (!_namePopoverClosing && _informationController.isScrollable) {
        _hoveredIndexPath = nil;
        _keyboardInformation = _touchNamePopover = NO;
    }
    _namePopoverClosing = NO;
    // Only a new pointer or touch request during closing can reopen it.
    // Recheck the live pointer only for pointer input, never queue a native show.
    if (!_hoveredIndexPath) return;
    if (!_touchInput) [self updateHoveredName];
    [self cancelDelayedName];
    [self showHoveredName];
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
    if (GAScrollHorizontallyForWheel(self, event, NO)) return;
    BOOL handled = self.onScrollWheel && self.onScrollWheel(event);
    // A zero-delta begin may already have reached NSScrollView. Finish its
    // native gesture even when the drawer consumed the vertical motion.
    if (!handled || (event.phase & (NSEventPhaseEnded | NSEventPhaseCancelled)))
        [super scrollWheel:event];
}

@end
