#import "GAComparisonWindowController.h"
#import "GAFontDropWindow.h"
#import "Views/GAComparisonPreview.h"
#import "Views/GAAppKit.h"
#import "Views/GABoundingBoxView.h"
#import "Views/GAGlyphInteraction.h"
#import "Views/GAScrollSupport.h"

static NSString *const GAComparisonDragType = @"com.zonz.GlyphAtlas.comparison-row";
static NSString *const GAComparisonAdd = @"GAComparisonAdd";
static NSString *const GAComparisonInput = @"GAComparisonInput";
static const CGFloat GADefaultPreviewDepth = 120;

// Toolbar ancestors can consume a context click before it reaches the segment.
@interface GAComparisonWindow : GAFontDropWindow
@end

@implementation GAComparisonWindow
- (void)sendEvent:(NSEvent *)event {
    if (GAEventIsContextClick(event)) {
        NSToolbarItem *first = self.toolbar.items.firstObject;
        NSView *add = [first.itemIdentifier isEqual:GAComparisonAdd] ? first.view : nil;
        if (add.window == self && NSPointInRect([add convertPoint:event.locationInWindow fromView:nil], add.visibleRect)) {
            [NSMenu popUpContextMenu:add.menu withEvent:event forView:add];
            return;
        }
    }
    [super sendEvent:event];
}
@end

@interface GAComparisonList : NSCollectionView
@property (nonatomic, weak) GAComparisonWindowController *owner;
@end

@interface GAComparisonWindowController () <NSWindowDelegate, NSToolbarDelegate,
    NSTextFieldDelegate, NSCollectionViewDelegate, NSCollectionViewDataSource>
@property (nonatomic, strong) NSMutableArray<GAComparisonSample *> *samples;
@property (nonatomic, strong) GAComparisonList *list;
@property (nonatomic, strong) NSScrollView *scroll;
@property (nonatomic, strong) NSCollectionViewFlowLayout *flow;
@property (nonatomic, strong) NSTextField *input;
@property (nonatomic, strong) NSMenu *listsMenu;
@property (nonatomic, strong) GAComparisonTextView *measure;
@property (nonatomic, copy) NSString *text;
@property (nonatomic) CGFloat depth;
@property (nonatomic) CGFloat pointSize;
@property (nonatomic) BOOL vertical;
@property (nonatomic) NSUInteger generation;
- (void)openSelection;
- (void)removeSelection;
- (void)pasteText;
@end

@implementation GAComparisonList
- (BOOL)acceptsFirstResponder { return YES; }
- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:self];
    if (event.clickCount == 2) {
        NSIndexPath *path = [self indexPathForItemAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
        if (path) {
            if (![self.selectionIndexPaths containsObject:path]) self.selectionIndexPaths = [NSSet setWithObject:path];
            [self.owner openSelection];
            return;
        }
    }
    [super mouseDown:event];
}

- (void)keyDown:(NSEvent *)event {
    switch (event.keyCode) {
        case 51: case 117: [self.owner removeSelection]; return;
        case 36: case 76: [self.owner openSelection]; return;
        default: [super keyDown:event]; break;
    }
}

- (void)delete:(id)sender { [self.owner removeSelection]; }
- (void)paste:(id)sender { [self.owner pasteText]; }

- (void)scrollWheel:(NSEvent *)event {
    if (self.owner.vertical && fabs(event.scrollingDeltaY) > fabs(event.scrollingDeltaX)) {
        NSClipView *clip = self.enclosingScrollView.contentView;
        NSPoint origin = clip.bounds.origin;
        origin.x -= event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 24);
        [self scrollPoint:origin];
        return;
    }
    [super scrollWheel:event];
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSIndexPath *path = [self indexPathForItemAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    if (path && ![self.selectionIndexPaths containsObject:path]) self.selectionIndexPaths = [NSSet setWithObject:path];
    NSMenu *menu = [NSMenu new];
    if (path) {
        [menu addItemWithTitle:NSLocalizedString(@"Open", @"Open") action:@selector(openRows:) keyEquivalent:@""].target = self;
        [menu addItemWithTitle:NSLocalizedString(@"Delete", @"Remove from list") action:@selector(delete:) keyEquivalent:@""].target = self;
        [menu addItem:NSMenuItem.separatorItem];
    }
    NSMenuItem *vertical = [menu addItemWithTitle:NSLocalizedString(@"Vertical Layout", @"Vertical layout")
        action:@selector(toggleVertical:) keyEquivalent:@"5"];
    vertical.target = self.owner;
    vertical.state = self.owner.vertical ? NSControlStateValueOn : NSControlStateValueOff;
    return menu;
}
- (void)openRows:(id)sender { [self.owner openSelection]; }
@end

@implementation GAComparisonWindowController
- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices settings:(NSDictionary *)settings menu:(NSMenu *)menu {
    GAComparisonWindow *window = [[GAComparisonWindow alloc] initWithContentRect:NSMakeRect(0, 0, 780, 575)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                  NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
    if (!(self = [super initWithWindow:window])) return nil;
    __weak typeof(self) weakSelf = self;
    window.onFontDrop = ^(NSArray<NSURL *> *urls) { [weakSelf addURLs:urls]; };
    window.releasedWhenClosed = NO;
    window.contentMinSize = NSMakeSize(350, 220);
    window.title = settings[@"name"] ?: NSLocalizedString(@"Font Comparison", @"Comparison window");
    window.titleVisibility = NSWindowTitleHidden;
    window.toolbarStyle = NSWindowToolbarStyleUnified;
    window.tabbingMode = NSWindowTabbingModeDisallowed;
    _listsMenu = menu;
    _samples = [NSMutableArray array];
    _depth = [settings[@"depth"] doubleValue] ?: GADefaultPreviewDepth;
    _vertical = [settings[@"vertical"] boolValue];
    _text = settings[@"text"] ?: @"";
    _pointSize = 36;
    _measure = [[GAComparisonTextView alloc] initWithTextKit2];

    _input = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 420, 28)];
    _input.translatesAutoresizingMaskIntoConstraints = NO;
    _input.bezelStyle = NSTextFieldRoundedBezel;
    _input.controlSize = NSControlSizeLarge;
    _input.font = [NSFont systemFontOfSize:0];
    _input.usesSingleLineMode = YES;
    _input.allowsEditingTextAttributes = NO;
    _input.placeholderString = NSLocalizedString(@"Enter text", @"Comparison text");
    _input.accessibilityLabel = _input.placeholderString;
    _input.stringValue = _text;
    _input.delegate = self;
    [_input setContentHuggingPriority:NSLayoutPriorityFittingSizeCompression forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_input.widthAnchor constraintGreaterThanOrEqualToConstant:120].active = YES;
    [_input setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_input.widthAnchor constraintLessThanOrEqualToConstant:10000].active = YES;
    NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:NSUUID.UUID.UUIDString];
    toolbar.delegate = self;
    toolbar.displayMode = NSToolbarDisplayModeIconOnly;
    window.toolbar = toolbar;

    _scroll = [[NSScrollView alloc] initWithFrame:window.contentView.bounds];
    _scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _scroll.automaticallyAdjustsContentInsets = NO;
    _scroll.drawsBackground = NO;
    _flow = [NSCollectionViewFlowLayout new];
    _flow.minimumLineSpacing = 0;
    _flow.minimumInteritemSpacing = 0;
    _list = [[GAComparisonList alloc] initWithFrame:_scroll.contentView.bounds];
    _list.owner = self;
    _list.collectionViewLayout = _flow;
    _list.backgroundColors = @[NSColor.textBackgroundColor];
    _list.selectable = YES;
    _list.allowsEmptySelection = YES;
    _list.allowsMultipleSelection = YES;
    [_list registerClass:GAComparisonItem.class forItemWithIdentifier:@"Sample"];
    [_list registerForDraggedTypes:@[GAComparisonDragType]];
    [_list setDraggingSourceOperationMask:NSDragOperationMove forLocal:YES];
    _list.dataSource = self;
    _list.delegate = self;
    _scroll.documentView = _list;
    GAMagnificationGestureRecognizer *pinch = [[GAMagnificationGestureRecognizer alloc]
        initWithTarget:self action:@selector(magnify:)];
    pinch.allowedTouchTypes = NSTouchTypeMaskDirect;
    [_scroll addGestureRecognizer:pinch];
    [window.contentView addSubview:_scroll];
    window.delegate = self;
    [self updateDirection];
    [self appendChoices:choices];
    window.initialFirstResponder = _input;
    [window center];
    return self;
}

- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar { return @[GAComparisonAdd, GAComparisonInput]; }
- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar { return [self toolbarDefaultItemIdentifiers:toolbar]; }

- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSString *)identifier
    willBeInsertedIntoToolbar:(BOOL)insert {
    NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:identifier];
    if ([identifier isEqual:GAComparisonAdd]) {
        item.label = NSLocalizedString(@"Add Fonts…", @"Add fonts to comparison");
        NSImage *image = [NSImage imageWithSystemSymbolName:@"plus" accessibilityDescription:item.label];
        NSSegmentedControl *add = [NSSegmentedControl segmentedControlWithImages:@[image]
            trackingMode:NSSegmentSwitchTrackingMomentary target:self action:@selector(chooseFonts:)];
        [add setMenu:self.listsMenu forSegment:0];
        [add setShowsMenuIndicator:NO forSegment:0];
        add.menu = self.listsMenu;
        add.toolTip = item.label;
        add.accessibilityLabel = item.label;
        item.view = add;
    } else if ([identifier isEqual:GAComparisonInput]) {
        item.label = self.input.placeholderString;
        item.view = self.input;
        item.bordered = YES;
    } else return nil;
    return item;
}

- (void)chooseFonts:(id)sender { [self addURLs:nil]; }
- (void)addURLs:(NSArray<NSURL *> *)urls { if (self.addFonts) self.addFonts(urls); }

- (BOOL)hasFonts { return self.samples.count > 0; }

- (NSDictionary *)snapshot {
    NSMutableArray *refs = [NSMutableArray array];
    for (GAComparisonSample *sample in self.samples) [refs addObject:sample.choice.reference];
    return @{@"fonts":refs, @"vertical":@(self.vertical), @"depth":@(self.depth), @"text":self.text};
}

- (void)appendChoices:(NSArray<GAFontChoice *> *)choices {
    NSMutableSet *known = [NSMutableSet set];
    for (GAComparisonSample *sample in self.samples) [known addObject:sample.choice.reference];
    NSUInteger start = self.samples.count;
    for (GAFontChoice *choice in choices) {
        if ([known containsObject:choice.reference]) continue;
        [known addObject:choice.reference];
        [self.samples addObject:[[GAComparisonSample alloc] initWithChoice:choice]];
    }
    if (start == self.samples.count) return;
    [self.list reloadData];
    self.list.selectionIndexes = [NSIndexSet indexSetWithIndex:start];
    [self revealSelection];
    [self fitText];
}

- (void)openSelection {
    for (GAComparisonSample *sample in [self.samples objectsAtIndexes:self.list.selectionIndexes])
        self.openChoice(sample.choice, self.text, self.vertical);
}

- (void)removeSelection {
    NSIndexSet *indexes = self.list.selectionIndexes;
    if (!indexes.count) return;
    self.list.selectionIndexes = NSIndexSet.indexSet;
    [self.samples removeObjectsAtIndexes:indexes];
    [self.list reloadData];
    if (self.samples.count) {
        self.list.selectionIndexes = [NSIndexSet indexSetWithIndex:MIN(indexes.firstIndex, self.samples.count - 1)];
        [self revealSelection];
    }
    [self fitText];
}

- (void)revealSelection {
    if (!self.list.selectionIndexPaths.count) return;
    [self.list scrollToItemsAtIndexPaths:self.list.selectionIndexPaths scrollPosition:self.vertical
        ? NSCollectionViewScrollPositionNearestVerticalEdge : NSCollectionViewScrollPositionNearestHorizontalEdge];
}

- (void)controlTextDidChange:(NSNotification *)notification {
    self.text = GANormalizeInputLineBreaks(self.input.stringValue);
    [self fitText];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command {
    if (command != @selector(insertNewline:) && command != @selector(moveDown:)) return NO;
    [self.window makeFirstResponder:self.list];
    if (!self.list.selectionIndexes.count && self.samples.count) self.list.selectionIndexes = [NSIndexSet indexSetWithIndex:0];
    [self revealSelection];
    return YES;
}

- (void)pasteText {
    NSString *text = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
    if (!text.length) return;
    self.text = [self.text stringByAppendingString:GANormalizeInputLineBreaks(text)];
    self.input.stringValue = self.text;
    [self fitText];
}

- (void)windowWillClose:(NSNotification *)notification { self.generation++; }
- (void)windowDidResize:(NSNotification *)notification { [self updateItemSize]; }
- (void)zoomIn { [self resizeBy:GAGlyphZoomStep]; }
- (void)zoomOut { [self resizeBy:1 / GAGlyphZoomStep]; }
- (void)resetZoom { [self resizeBy:GADefaultPreviewDepth / self.depth]; }
- (void)magnify:(GAMagnificationGestureRecognizer *)pinch {
    if (pinch.state != NSGestureRecognizerStateBegan && pinch.state != NSGestureRecognizerStateChanged) return;
    [self resizeBy:[pinch consumeScaleWithTrackpadSensitivity:0.8] around:[pinch locationInView:self.list]];
}

- (void)resizeBy:(CGFloat)factor {
    NSRect visible = self.list.visibleRect;
    [self resizeBy:factor around:NSMakePoint(NSMidX(visible), NSMidY(visible))];
}

- (void)resizeBy:(CGFloat)factor around:(NSPoint)anchor {
    NSRect bounds = self.scroll.contentView.bounds;
    NSSize old = self.flow.itemSize;
    self.depth = MIN(720, MAX(60, self.depth * factor));
    [self updateItemSize];
    NSSize size = self.flow.itemSize;
    if (NSEqualSizes(size, old) || !self.samples.count) return;
    [self.list layoutSubtreeIfNeeded];
    if (self.vertical) bounds.origin.x += anchor.x * (size.width / old.width - 1);
    else bounds.origin.y += anchor.y * (size.height / old.height - 1);
    GAScrollToProposedBounds(self.scroll, bounds);
}

- (void)toggleVertical:(id)sender {
    self.vertical = !self.vertical;
    [self updateDirection];
    [self revealSelection];
}

- (void)updateDirection {
    self.scroll.hasHorizontalScroller = self.vertical;
    self.scroll.hasVerticalScroller = !self.vertical;
    self.flow.scrollDirection = self.vertical ? NSCollectionViewScrollDirectionHorizontal : NSCollectionViewScrollDirectionVertical;
    [self.scroll tile];
    [self updateItemSize];
}

- (void)updateItemSize {
    NSSize viewport = self.scroll.contentSize;
    CGFloat depth = round(self.depth);
    NSSize size = self.vertical ? NSMakeSize(depth + 32, floor(viewport.height))
                                : NSMakeSize(floor(viewport.width), depth + 40);
    if (size.width < 1 || size.height < 1 || NSEqualSizes(self.flow.itemSize, size)) return;
    self.flow.itemSize = size;
    [self.flow invalidateLayout];
    [self fitText];
}

- (void)fitText {
    NSUInteger generation = ++self.generation;
    if (!self.samples.count) return;
    [self measureFrom:0 limit:round(self.depth * 0.6) generation:generation];
}

// Give large folders a bounded slice of the main loop. Commit one common size
// only after measuring every entry, including rows outside the viewport.
- (void)measureFrom:(NSUInteger)start limit:(CGFloat)limit generation:(NSUInteger)generation {
    if (self.generation != generation) return;
    CFTimeInterval deadline = CACurrentMediaTime() + 0.006;
    NSSize area = [GAComparisonItem previewAreaForSize:self.flow.itemSize];
    for (NSUInteger i=start; i<self.samples.count && limit>9; i++) {
        @autoreleasepool {
            limit = [self.measure fittingSizeForSample:self.samples[i] text:self.text vertical:self.vertical
                area:area maximum:round(self.depth * 0.6) limit:limit];
        }
        if (CACurrentMediaTime() >= deadline && i+1<self.samples.count) {
            // Keep typing and changes of orientation responsive while the remaining
            // fonts are measured. Do not resize the rows on every slice.
            if (start == 0) [self updateVisibleItems];
            __weak typeof(self) weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf measureFrom:i+1 limit:limit generation:generation];
            });
            return;
        }
    }
    if (start > 0 && self.pointSize == limit) return;
    self.pointSize = limit;
    [self updateVisibleItems];
}

- (void)updateVisibleItems {
    for (GAComparisonItem *item in self.list.visibleItems) {
        NSIndexPath *path = [self.list indexPathForItem:item];
        if (path && (NSUInteger)path.item < self.samples.count) [self configureItem:item index:path.item];
    }
}

- (void)configureItem:(GAComparisonItem *)item index:(NSUInteger)index {
    [item showSample:self.samples[index] text:self.text vertical:self.vertical pointSize:self.pointSize size:self.flow.itemSize];
}

- (NSInteger)collectionView:(NSCollectionView *)view numberOfItemsInSection:(NSInteger)section {
    return self.samples.count;
}

- (NSCollectionViewItem *)collectionView:(NSCollectionView *)view itemForRepresentedObjectAtIndexPath:(NSIndexPath *)path {
    GAComparisonItem *item = [view makeItemWithIdentifier:@"Sample" forIndexPath:path];
    [self configureItem:item index:path.item];
    return item;
}

- (id<NSPasteboardWriting>)collectionView:(NSCollectionView *)view pasteboardWriterForItemAtIndexPath:(NSIndexPath *)path {
    NSPasteboardItem *writer = [NSPasteboardItem new];
    [writer setString:@(path.item).stringValue forType:GAComparisonDragType];
    return writer;
}

- (NSDragOperation)collectionView:(NSCollectionView *)view validateDrop:(id<NSDraggingInfo>)info
                proposedIndexPath:(NSIndexPath **)path dropOperation:(NSCollectionViewDropOperation *)operation {
    if (info.draggingSource != view) return NSDragOperationNone;
    NSPoint point = [view convertPoint:info.draggingLocation fromView:nil];
    CGFloat position = self.vertical ? point.x / self.flow.itemSize.width : point.y / self.flow.itemSize.height;
    NSInteger insertion = MIN((NSInteger)self.samples.count, MAX(0, lround(position)));
    *path = [NSIndexPath indexPathForItem:insertion inSection:0];
    *operation = NSCollectionViewDropBefore;
    return NSDragOperationMove;
}

- (BOOL)collectionView:(NSCollectionView *)view acceptDrop:(id<NSDraggingInfo>)info
             indexPath:(NSIndexPath *)path dropOperation:(NSCollectionViewDropOperation)operation {
    NSPasteboard *board = info.draggingPasteboard;
    NSMutableIndexSet *indexes = [NSMutableIndexSet indexSet];
    for (NSPasteboardItem *item in board.pasteboardItems) {
        NSString *value = [item stringForType:GAComparisonDragType];
        if (value && (NSUInteger)value.integerValue < self.samples.count) [indexes addIndex:value.integerValue];
    }
    if (!indexes.count) return NO;
    NSArray *moving = [self.samples objectsAtIndexes:indexes];
    NSUInteger insertion = MIN((NSUInteger)path.item, self.samples.count);
    insertion -= [indexes countOfIndexesInRange:NSMakeRange(0, insertion)];
    [self.samples removeObjectsAtIndexes:indexes];
    NSIndexSet *destination = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(insertion, moving.count)];
    [self.samples insertObjects:moving atIndexes:destination];
    [view reloadData];
    view.selectionIndexes = destination;
    [self fitText];
    return YES;
}
@end
