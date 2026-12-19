#import "GAComparisonWindowController.h"
#import "GAFontDropWindow.h"
#import "GAAppDelegate.h"
#import "Views/GAComparisonPreview.h"
#import "Views/GAAppKit.h"
#import "Views/GABoundingBoxView.h"
#import "Views/GAGlyphInteraction.h"
#import "Views/GAScrollSupport.h"
#import <QuartzCore/QuartzCore.h>

static NSString *const GAComparisonDragType = @"com.zonz.GlyphAtlas.comparison-row";
static NSString *const GAComparisonAdd = @"GAComparisonAdd";
static NSString *const GAComparisonInput = @"GAComparisonInput";
static NSString *const GAComparisonDefaults = @"GAComparisonDefaults";
static const CGFloat GADefaultPreviewDepth = 72;

static CGFloat GAComparisonDepth(CGFloat depth) {
    return GAClampTextZoom(depth ?: GADefaultPreviewDepth, GADefaultPreviewDepth);
}

@interface GAComparisonList : NSCollectionView
@property (nonatomic, weak) GAComparisonWindowController *owner;
@end

@interface GAComparisonWindowController () <NSWindowDelegate, NSToolbarDelegate,
    NSTextFieldDelegate, NSCollectionViewDelegate, NSCollectionViewDataSource>
@property (nonatomic, strong) NSMutableArray<GAComparisonSample *> *samples;
@property (nonatomic, strong) GAComparisonList *list;
@property (nonatomic, strong) GAPreviewColors *previewColors;
@property (nonatomic, strong) NSScrollView *scroll;
@property (nonatomic, strong) NSCollectionViewFlowLayout *flow;
@property (nonatomic, strong) GAGlyphInputField *input;
@property (nonatomic, strong) GAGlyphInputEditor *inputEditor;
@property (nonatomic, strong) NSLayoutConstraint *inputWidthLimit;
@property (nonatomic, strong) NSMenu *listsMenu;
@property (nonatomic, strong) GAComparisonTextView *measure;
@property (nonatomic, copy) NSString *inputText;
@property (nonatomic) CGFloat depth;
@property (nonatomic) NSSize maximumItemSize;
@property (nonatomic) CGFloat pointSize;
@property (nonatomic) BOOL vertical;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, GAComparisonFit *> *fits;
@property (nonatomic, strong) GAComparisonFit *currentFit;
@property (nonatomic, strong) GAComparisonFit *otherDirectionFit;
@property (nonatomic, copy) NSIndexSet *dragSources;
@property (nonatomic, copy) NSIndexSet *dragSlots;
@property (nonatomic, strong) NSMutableArray<GAComparisonSample *> *dragPreview;
@property (nonatomic) NSPoint dragLocation;
@property (nonatomic) NSRect insertionLine;
@property (nonatomic, strong) GAComparisonSample *dropBefore;
@property (nonatomic, strong) NSMapTable<CALayer *, CABasicAnimation *> *pendingLandings;
- (void)restoreDragPreview;
- (void)updateFileDrop:(id<NSDraggingInfo>)info;
- (void)prepareLanding:(id<NSDraggingInfo>)info;
- (void)updateItemSizeForViewport:(NSSize)viewport;
- (void)openSelection;
- (void)removeSelection;
- (void)removeSample:(GAComparisonSample *)sample;
- (NSUInteger)oppositeIndex:(NSUInteger)index;
- (void)pasteText;
@end

@interface GAComparisonClipView : NSClipView
@end

@implementation GAComparisonClipView
- (void)setFrameSize:(NSSize)size {
    GAComparisonList *list = self.documentView;
    if (!list || NSEqualSizes(size, self.frame.size)) { [super setFrameSize:size]; return; }
    // Fit the cross axis before AppKit validates it. Reflow only after the new
    // clip bounds are available for preserving the scroll position.
    NSCollectionViewFlowLayout *flow = (id)list.collectionViewLayout;
    NSSize item = flow.itemSize;
    NSEdgeInsets insets = self.contentInsets;
    if (list.owner.vertical) item.height = MAX(1, floor(size.height - insets.top - insets.bottom));
    else item.width = MAX(1, floor(size.width - insets.left - insets.right));
    if (!NSEqualSizes(item, flow.itemSize)) flow.itemSize = item;
    CGFloat right = NSMaxX(self.bounds);
    CGFloat oldWidth = NSWidth(list.frame);
    [super setFrameSize:size];
    [list.owner updateItemSizeForViewport:size];
    if (list.owner.vertical && oldWidth > 0) {
        [list layoutSubtreeIfNeeded];
        CGFloat x = right * NSWidth(list.frame) / oldWidth - NSWidth(self.bounds);
        [self scrollToPoint:[self constrainBoundsRect:NSMakeRect(x, NSMinY(self.bounds),
            NSWidth(self.bounds), NSHeight(self.bounds))].origin];
    }
}
@end

@interface GAComparisonWindow : GAFontDropWindow
@property (nonatomic) BOOL receivingFiles;
@end

@implementation GAComparisonWindow
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    self.receivingFiles = [super draggingEntered:sender] == NSDragOperationCopy;
    return [self draggingUpdated:sender];
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    if (!self.receivingFiles) return NSDragOperationNone;
    [(GAComparisonWindowController *)self.windowController updateFileDrop:sender];
    return NSDragOperationCopy;
}

- (void)draggingExited:(id<NSDraggingInfo>)sender {
    self.receivingFiles = NO;
    [(GAComparisonWindowController *)self.windowController updateFileDrop:nil];
}

- (void)draggingEnded:(id<NSDraggingInfo>)sender {
    if (self.receivingFiles) [self draggingExited:sender];
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    [self draggingUpdated:sender];
    BOOL accepted = [super performDragOperation:sender];
    [self draggingExited:sender];
    return accepted;
}

- (void)sendEvent:(NSEvent *)event {
    GAComparisonWindowController *owner = (id)self.windowController;
    if (GAEventIsContextClick(event)) {
        // Toolbar ancestors can consume a context click before it reaches the segment.
        NSToolbarItem *first = self.toolbar.items.firstObject;
        NSView *add = [first.itemIdentifier isEqual:GAComparisonAdd] ? first.view : nil;
        if (add.window == self && [add hitTest:[add.superview convertPoint:event.locationInWindow fromView:nil]]) {
            [NSMenu popUpContextMenu:owner.listsMenu withEvent:event forView:add];
            return;
        }
        GAComparisonList *list = owner.list;
        NSPoint point = [list convertPoint:event.locationInWindow fromView:nil];
        if (NSPointInRect(event.locationInWindow, self.contentLayoutRect) && NSPointInRect(point, list.visibleRect)) {
            [NSMenu popUpContextMenu:[list menuForEvent:event] withEvent:event forView:list];
            return;
        }
    } else if (event.type == NSEventTypeLeftMouseDown && event.clickCount == 2) {
        // Resolve the clicked row before collection selection or drag tracking consumes the event.
        GAComparisonList *list = owner.list;
        NSPoint point = [list convertPoint:event.locationInWindow fromView:nil];
        NSIndexPath *path = NSPointInRect(event.locationInWindow, self.contentLayoutRect)
            ? [list indexPathForItemAtPoint:point] : nil;
        if (path) {
            [self makeFirstResponder:list];
            list.selectionIndexPaths = [NSSet setWithObject:path];
            [owner openSelection];
            return;
        }
    }
    [super sendEvent:event];
}
@end

// Draw separators behind the rows so they stay put during reordering.
@interface GAComparisonSeparators : NSView
@property (nonatomic, weak) GAComparisonWindowController *owner;
@end

@implementation GAComparisonSeparators
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    BOOL vertical = self.owner.vertical;
    CGFloat pixel = 1.0 / MAX(1, self.window.backingScaleFactor);
    [NSColor.separatorColor setFill];
    for (NSCollectionViewLayoutAttributes *item in [self.owner.flow layoutAttributesForElementsInRect:dirtyRect]) {
        NSRect line = item.frame;
        if (vertical) line.size.width = pixel;
        else { line.origin.y = NSMaxY(line) - pixel; line.size.height = pixel; }
        NSRectFillUsingOperation(line, NSCompositingOperationSourceOver);
    }
    if (!NSIsEmptyRect(self.owner.insertionLine)) {
        [NSColor.controlAccentColor setFill];
        NSRectFill(self.owner.insertionLine);
    }
}
@end

@implementation GAComparisonList
- (BOOL)acceptsFirstResponder { return YES; }
- (void)mouseDown:(NSEvent *)event {
    if (!GAEndInputEditingOutsideWindow(self.window)) return;
    [self.window makeFirstResponder:self];
    [super mouseDown:event];
}

- (void)draggingExited:(id<NSDraggingInfo>)sender {
    [super draggingExited:sender];
    [self.owner restoreDragPreview];
}

- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender {
    if (sender.draggingSource != self) return [super prepareForDragOperation:sender];
    [self.owner prepareLanding:sender];
    if ([super prepareForDragOperation:sender]) return YES;
    [self.owner restoreDragPreview];
    return NO;
}

- (void)keyDown:(NSEvent *)event {
    switch (event.keyCode) {
        case 51: case 117: [self.owner removeSelection]; return;
        case 36: case 76: [self.owner openSelection]; return;
        default: [super keyDown:event]; break;
    }
}

- (void)delete:(id)sender { [self.owner removeSelection]; }
- (void)removeClickedSample:(NSMenuItem *)item { [self.owner removeSample:item.representedObject]; }
- (void)paste:(id)sender { [self.owner pasteText]; }

- (void)scrollWheel:(NSEvent *)event {
    if (self.owner.vertical && fabs(event.scrollingDeltaY) > fabs(event.scrollingDeltaX)) {
        NSClipView *clip = self.enclosingScrollView.contentView;
        NSPoint origin = clip.bounds.origin;
        origin.x += event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 24);
        [self scrollPoint:origin];
        return;
    }
    [super scrollWheel:event];
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    NSIndexPath *path = [self indexPathForItemAtPoint:point];
    if (!path) {
        for (NSCollectionViewItem *item in self.visibleItems) {
            if (NSPointInRect(point, item.view.frame)) { path = [self indexPathForItem:item]; break; }
        }
    }
    GAComparisonSample *sample = path ? self.owner.samples[[self.owner oppositeIndex:path.item]] : nil;
    NSMenu *menu = [NSMenu new];
    if (path) {
        NSMenuItem *remove = [menu addItemWithTitle:NSLocalizedString(@"Delete", @"Remove from list")
            action:@selector(removeClickedSample:) keyEquivalent:@""];
        remove.target = self;
        remove.representedObject = sample;
        remove.identifier = @"RemoveComparisonFont";
        [menu addItem:NSMenuItem.separatorItem];
    }
    NSMenuItem *vertical = GAAddVerticalLayoutItem(menu, self.owner);
    vertical.representedObject = sample;
    vertical.state = self.owner.vertical ? NSControlStateValueOn : NSControlStateValueOff;
    GAApplyMenuItemImages(menu);
    return menu;
}
@end

@implementation GAComparisonWindowController
- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices settings:(NSDictionary *)settings menu:(NSMenu *)menu {
    GAComparisonWindow *window = [[GAComparisonWindow alloc] initWithContentRect:NSMakeRect(0, 0, 780, 575)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                  NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
        backing:NSBackingStoreBuffered defer:NO];
    if (!(self = [super initWithWindow:window])) return nil;
    __weak typeof(self) weakSelf = self;
    window.onFontDrop = ^(NSArray<NSURL *> *urls) { [weakSelf addURLs:urls]; };
    window.releasedWhenClosed = NO;
    window.autorecalculatesKeyViewLoop = YES;
    window.contentMinSize = NSMakeSize(GAMinimumPreviewDimension, GAMinimumPreviewDimension);
    window.title = settings[@"name"] ?: NSLocalizedString(@"Font Comparison", @"Comparison window");
    window.titleVisibility = NSWindowTitleHidden;
    window.toolbarStyle = NSWindowToolbarStyleUnified;
    if (!@available(macOS 26.0, *)) GASetToolbarContentOverlap(window, NO);
    window.tabbingMode = NSWindowTabbingModeDisallowed;
    _listsMenu = menu;
    _samples = [NSMutableArray array];
    NSDictionary *defaults = [NSUserDefaults.standardUserDefaults dictionaryForKey:GAComparisonDefaults];
    _depth = GAComparisonDepth([(settings[@"depth"] ?: defaults[@"depth"]) doubleValue]);
    _vertical = [(settings[@"vertical"] ?: defaults[@"vertical"]) boolValue];
    _previewColors = [[GAPreviewColors alloc] initWithRepresentation:settings[@"colors"]];
    _inputText = settings[@"text"] ?: @"";
    _pointSize = 36;
    _measure = [[GAComparisonTextView alloc] initWithTextKit2];
    _fits = [NSMutableDictionary dictionary];

    _input = [GAGlyphInputField toolbarInputWithDelegate:self];
    _input.placeholderString = GAInputPlaceholder();
    _inputWidthLimit = [_input.widthAnchor constraintLessThanOrEqualToConstant:NSWidth(window.frame)];
    _inputWidthLimit.active = YES;
    _inputEditor = [[GAGlyphInputEditor alloc] initWithTextKit2];
    _inputEditor.fieldEditor = YES;
    _inputEditor.allowsUndo = YES;
    _inputEditor.inputUndoManager = window.undoManager;
    _input.attributedStringValue = GAFieldTextFromModelText([[NSAttributedString alloc] initWithString:_inputText],
        _input.font, NSColor.controlTextColor);
    _inputEditor.textStorage.attributedString = _input.attributedStringValue;
    for (NSNotificationName name in @[NSUndoManagerDidUndoChangeNotification, NSUndoManagerDidRedoChangeNotification])
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(inputUndoDidChange:)
            name:name object:window.undoManager];
    window.delegate = self;
    NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:NSUUID.UUID.UUIDString];
    toolbar.delegate = self;
    toolbar.displayMode = NSToolbarDisplayModeIconOnly;
    if (@available(macOS 15.0, *)) toolbar.allowsDisplayModeCustomization = NO;
    window.toolbar = toolbar;

    _scroll = [[NSScrollView alloc] initWithFrame:window.contentView.bounds];
    _scroll.contentView = [[GAComparisonClipView alloc] initWithFrame:_scroll.bounds];
    _scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _scroll.automaticallyAdjustsContentInsets = YES;
    _scroll.drawsBackground = NO;
    _flow = [NSCollectionViewFlowLayout new];
    _flow.minimumLineSpacing = 0;
    _flow.minimumInteritemSpacing = 0;
    _list = [[GAComparisonList alloc] initWithFrame:_scroll.contentView.bounds];
    _list.owner = self;
    _list.collectionViewLayout = _flow;
    _list.backgroundColors = @[[self.previewColors colorForRole:GAPreviewColorBackground]];
    GAComparisonSeparators *separators = [GAComparisonSeparators new];
    separators.owner = self;
    _list.backgroundViewScrollsWithContent = YES;
    _list.backgroundView = separators;
    _list.selectable = YES;
    _list.allowsEmptySelection = YES;
    _list.allowsMultipleSelection = NO;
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
    // Resolve the native toolbar inset before laying out a restored vertical list.
    [window.contentView.superview layoutSubtreeIfNeeded];
    _scroll.contentView.postsBoundsChangedNotifications = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(clipBoundsDidChange:)
        name:NSViewBoundsDidChangeNotification object:_scroll.contentView];
    [self updateDirection];
    [self loadSamples:[self samplesForChoices:choices] selection:0];
    window.initialFirstResponder = _input;
    [window center];
    return self;
}

- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar {
    return @[GAComparisonAdd, GAComparisonInput, NSToolbarFlexibleSpaceItemIdentifier];
}
- (NSSet *)toolbarImmovableItemIdentifiers:(NSToolbar *)toolbar {
    return [NSSet setWithArray:[self toolbarAllowedItemIdentifiers:toolbar]];
}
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
        add.toolTip = item.label;
        add.accessibilityLabel = item.label;
        item.view = add;
    } else if ([identifier isEqual:GAComparisonInput]) {
        item.label = self.input.placeholderString;
        item.view = self.input;
        if (@available(macOS 26.0, *)) item.bordered = YES;
        item.visibilityPriority = NSToolbarItemVisibilityPriorityHigh;
    } else return nil;
    return item;
}

- (void)chooseFonts:(id)sender { [self addURLs:nil]; }
- (void)addURLs:(NSArray<NSURL *> *)urls { if (self.addFonts) self.addFonts(urls, urls ? self.dropBefore : nil); }

- (BOOL)hasFonts { return self.samples.count > 0; }

- (NSDictionary *)snapshot {
    NSMutableArray *refs = [NSMutableArray array];
    for (GAComparisonSample *sample in self.samples) [refs addObject:sample.choice.reference];
    return @{@"fonts":refs, @"vertical":@(self.vertical), @"depth":@(self.depth), @"text":self.inputText};
}

- (void)setMatchingName:(NSString *)name {
    NSString *placeholder = name ?: GAInputPlaceholder();
    if (![self.input.placeholderString isEqualToString:placeholder]) self.input.placeholderString = placeholder;
}

- (void)saveOpeningSettings {
    [NSUserDefaults.standardUserDefaults setObject:@{@"depth":@(self.depth), @"vertical":@(self.vertical)}
                                            forKey:GAComparisonDefaults];
}

+ (void)restoreOpeningSettings {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:GAComparisonDefaults];
}

- (void)refreshColors {
    self.list.backgroundColors = @[[self.previewColors colorForRole:GAPreviewColorBackground]];
    [self updateVisibleItemsRefreshingText:YES];
}

- (void)applyPreviewColorRepresentation:(NSDictionary *)representation {
    self.previewColors = [[GAPreviewColors alloc] initWithRepresentation:representation];
    [self refreshColors];
}

- (void)setPreviewColor:(NSColor *)color forRole:(GAPreviewColorRole)role {
    [self.previewColors setColor:color forRole:role];
    [self refreshColors];
}

- (void)followSystemColors {
    [self.previewColors followSystem];
    [self refreshColors];
}

// Model order is stable across orientations. Only the physical columns reverse.
- (NSUInteger)oppositeIndex:(NSUInteger)index {
    return self.vertical && index < self.samples.count ? self.samples.count - 1 - index : index;
}

- (NSUInteger)selectedSample {
    return [self oppositeIndex:self.list.selectionIndexes.firstIndex];
}

- (NSArray *)samplesForChoices:(NSArray<GAFontChoice *> *)choices {
    NSMutableArray *samples = [NSMutableArray arrayWithCapacity:choices.count];
    for (GAFontChoice *choice in choices)
        [samples addObject:[[GAComparisonSample alloc] initWithChoice:choice]];
    return samples;
}

- (void)loadSamples:(NSArray *)samples selection:(NSUInteger)index {
    // Undoing a move restores the same sample objects, including distinct duplicates.
    BOOL reordered = self.samples.count == samples.count &&
        [[NSSet setWithArray:self.samples] isEqualToSet:[NSSet setWithArray:samples]];
    self.list.selectionIndexes = NSIndexSet.indexSet;
    self.samples = [samples mutableCopy];
    if (!reordered) [GAComparisonSample updateSourceLabels:self.samples];
    [self updateColumnInset:self.scroll.contentSize.width];
    [self.list reloadData];
    self.list.backgroundView.needsDisplay = YES;
    if (index < samples.count) {
        self.list.selectionIndexes = [NSIndexSet indexSetWithIndex:[self oppositeIndex:index]];
        [self revealSelection];
    }
    if (!reordered) [self fitText];
    if (self.listChanged) self.listChanged();
}

// Keep the existing samples alive for undo, including duplicate rows and missing files.
// Only switching lists replaces the input and layout preferences.
- (void)recordListChange:(BOOL)switching {
    NSArray *samples = self.samples.copy;
    NSUInteger selection = self.selectedSample;
    NSDictionary *settings = switching ? self.snapshot : nil;
    NSString *title = switching ? self.window.title : nil;
    [self.inputEditor breakUndoCoalescing];
    [self.window.undoManager registerUndoWithTarget:self handler:^(GAComparisonWindowController *target) {
        [target recordListChange:switching];
        if (settings) [target applySettings:settings];
        if (title) target.window.title = title;
        [target loadSamples:samples selection:selection];
    }];
}

- (void)applySettings:(NSDictionary *)settings {
    self.inputText = settings[@"text"] ?: @"";
    NSAttributedString *text = GAFieldTextFromModelText([[NSAttributedString alloc] initWithString:self.inputText],
        self.input.font, NSColor.controlTextColor);
    if (!self.input.currentEditor) self.input.attributedStringValue = text;
    self.inputEditor.textStorage.attributedString = text;
    self.inputEditor.selectedRange = NSMakeRange(text.length, 0);
    self.currentFit = nil;
    self.vertical = [settings[@"vertical"] boolValue];
    self.depth = GAComparisonDepth([settings[@"depth"] doubleValue]);
    [self updateDirection];
    [self updateToolbarAppearance];
}

- (void)replaceChoices:(NSArray<GAFontChoice *> *)choices settings:(NSDictionary *)settings {
    if (self.dragSources) [self finishReordering:NO];
    [self recordListChange:YES];
    self.window.title = settings[@"name"];
    [self applySettings:settings];
    [self loadSamples:[self samplesForChoices:choices] selection:0];
}

- (void)insertChoices:(NSArray<GAFontChoice *> *)choices before:(GAComparisonSample *)sample {
    if (!choices.count) return;
    if (self.dragSources) [self finishReordering:NO];
    [self recordListChange:NO];
    // A background read can finish after a reorder. Keep the intended neighbor,
    // including its identity among duplicates, or append if it was removed.
    NSUInteger index = sample ? [self.samples indexOfObjectIdenticalTo:sample] : NSNotFound;
    if (index == NSNotFound) index = self.samples.count;
    NSMutableArray *samples = self.samples.mutableCopy;
    [samples insertObjects:[self samplesForChoices:choices]
                 atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(index, choices.count)]];
    [self loadSamples:samples selection:index];
}

- (void)openSelection {
    NSUInteger index = self.selectedSample;
    if (index < self.samples.count) self.openChoice(self.samples[index].choice, self.inputText);
}

- (void)removeSelection {
    NSUInteger index = self.selectedSample;
    if (index < self.samples.count) [self removeSample:self.samples[index]];
}

- (void)removeSample:(GAComparisonSample *)sample {
    if (self.dragSources) [self finishReordering:NO];
    NSUInteger index = [self.samples indexOfObjectIdenticalTo:sample];
    if (index >= self.samples.count) return;
    [self recordListChange:NO];
    NSMutableArray *samples = self.samples.mutableCopy;
    [samples removeObjectAtIndex:index];
    [self loadSamples:samples selection:samples.count ? MIN(index, samples.count - 1) : NSNotFound];
}

- (void)revealSelection {
    if (!self.list.selectionIndexPaths.count) return;
    [self.list layoutSubtreeIfNeeded];
    [self.list scrollToItemsAtIndexPaths:self.list.selectionIndexPaths scrollPosition:self.vertical
        ? NSCollectionViewScrollPositionNearestVerticalEdge : NSCollectionViewScrollPositionNearestHorizontalEdge];
}

// Exclude the part of the collection that scrolls under the toolbar.
- (NSRect)viewport {
    return NSIntersectionRect(self.list.visibleRect, [self.list convertRect:self.window.contentLayoutRect fromView:nil]);
}

- (NSUInteger)centralSample {
    NSRect rect = self.viewport;
    if (!self.samples.count || NSIsEmptyRect(rect)) return NSNotFound;
    NSPoint center = NSMakePoint(NSMidX(rect), NSMidY(rect));
    // A short list can put the center in blank space below or to the left.
    CGFloat position = [self positionInList:center];
    return [self oppositeIndex:MIN(self.samples.count - 1, (NSUInteger)MAX(0, position))];
}

- (void)selectVisibleSample {
    NSRect rect = self.viewport;
    NSUInteger first = NSNotFound;
    for (NSCollectionViewLayoutAttributes *item in [self.flow layoutAttributesForElementsInRect:rect]) {
        if (!NSContainsRect(rect, item.frame)) continue;
        if ([self.list.selectionIndexes containsIndex:item.indexPath.item]) return;
        first = MIN(first, [self oppositeIndex:item.indexPath.item]);
    }
    if (first == NSNotFound) first = self.centralSample;
    if (first != NSNotFound) self.list.selectionIndexes = [NSIndexSet indexSetWithIndex:[self oppositeIndex:first]];
}

#pragma mark - Input

- (NSText *)windowWillReturnFieldEditor:(NSWindow *)sender toObject:(id)client {
    return client == self.input ? self.inputEditor : nil;
}

- (BOOL)canUseSavedText { return YES; }

- (void)insertText:(NSString *)text range:(NSRange)range {
    if (!GAEndInputEditingOutsideWindow(self.window)) return;
    if (!self.window.isKeyWindow) [self.window makeKeyAndOrderFront:nil];
    if (!self.input.currentEditor && ![self.window makeFirstResponder:self.input]) return;
    [self prepareInputEditor];
    [self.inputEditor insertText:text replacementRange:range];
}

- (void)replaceInputText:(NSString *)text {
    [self insertText:text range:NSMakeRange(0, self.inputText.length)];
}

- (void)pasteText {
    NSString *text = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
    if (text.length) [self insertText:GANormalizeInputLineBreaks(text) range:NSMakeRange(self.inputText.length, 0)];
}

- (void)prepareInputEditor {
    self.inputEditor.richText = NO;
    self.inputEditor.usesFontPanel = NO;
    self.inputEditor.typingAttributes = GAInputTextAttributes(self.input.font, NSColor.controlTextColor);
}

- (void)controlTextDidBeginEditing:(NSNotification *)notification {
    [self prepareInputEditor];
}

- (void)inputUndoDidChange:(NSNotification *)notification {
    if (!self.input.currentEditor) self.input.attributedStringValue = self.inputEditor.textStorage;
    [self updateInputText];
}

- (void)updateInputText {
    NSString *text = GAModelStringFromFieldText(self.inputEditor.textStorage);
    if ([self.inputText isEqual:text]) return;
    self.inputText = text;
    [self fitText];
}

- (void)controlTextDidChange:(NSNotification *)notification {
    if (self.inputEditor.hasMarkedText) return;
    [self updateInputText];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command {
    if (textView.hasMarkedText) return NO;
    if (command == @selector(insertTab:) || command == @selector(insertBacktab:)) {
        NSString *next = GANextSavedText(self.inputText, command == @selector(insertBacktab:));
        if (next) [self replaceInputText:next];
        return YES;
    }
    if (command == @selector(insertNewlineIgnoringFieldEditor:)) {
        [textView insertText:@"\n" replacementRange:textView.selectedRange];
        return YES;
    }
    if (command != @selector(insertNewline:) && command != @selector(moveDown:) &&
        command != @selector(cancelOperation:)) return NO;
    [self.window makeFirstResponder:self.list];
    if (command != @selector(cancelOperation:)) [self selectVisibleSample];
    return YES;
}

#pragma mark - Preview layout

- (void)windowWillClose:(NSNotification *)notification { self.currentFit = nil; }
- (void)clipBoundsDidChange:(NSNotification *)notification {
    if (self.vertical) [self updateItemSizeForViewport:self.scroll.contentSize];
    // Edge scrolling can move rows beneath a stationary pointer.
    if (self.dragPreview && !self.pendingLandings) [self updateDragSlots];
    [self updateToolbarAppearance];
}

- (void)updateToolbarAppearance {
    if (@available(macOS 26.0, *)) return;
    NSClipView *clip = self.scroll.contentView;
    BOOL overlap = !self.vertical && NSMinY([clip constrainBoundsRect:clip.bounds]) + clip.contentInsets.top > 0.5;
    GASetToolbarContentOverlap(self.window, overlap);
}

- (void)windowDidResize:(NSNotification *)notification {
    self.inputWidthLimit.constant = NSWidth(self.window.frame);
    [self updateItemSizeForViewport:self.scroll.contentSize];
}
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
    CGFloat oldInset = self.flow.sectionInset.left;
    CGFloat previous = self.depth;
    CGFloat depth = GAClampTextZoom(previous * factor, GADefaultPreviewDepth);
    if (fabs(depth - previous) < 1e-9) return;
    self.depth = depth;
    if (round(previous) == round(self.depth)) {
        // The point-size cap can change before the available area rounds up.
        if (self.fits[@(round(self.depth))]) [self fitDepth];
    } else [self updateItemSizeForViewport:self.scroll.contentSize];
    NSSize size = self.flow.itemSize;
    if (!self.samples.count) return;
    if (NSEqualSizes(size, old)) return;
    [self.list layoutSubtreeIfNeeded];
    if (self.vertical) bounds.origin.x += self.flow.sectionInset.left - oldInset +
        (anchor.x - oldInset) * (size.width / old.width - 1);
    else bounds.origin.y += anchor.y * (size.height / old.height - 1);
    GAScrollToProposedBounds(self.scroll, bounds);
}

- (void)toggleWritingDirection:(id)sender {
    id clicked = [sender isKindOfClass:NSMenuItem.class] ? [sender representedObject] : nil;
    NSUInteger anchor = clicked ? [self.samples indexOfObjectIdenticalTo:clicked] : NSNotFound;
    if (anchor == NSNotFound) anchor = self.centralSample;
    NSUInteger selected = self.selectedSample;
    GAComparisonFit *previous = self.fits[@(round(self.depth))];
    self.vertical = !self.vertical;
    self.currentFit = nil;
    [self updateDirection];
    self.otherDirectionFit = previous;
    [self.list reloadData];
    if (selected < self.samples.count) self.list.selectionIndexes = [NSIndexSet indexSetWithIndex:[self oppositeIndex:selected]];
    if (anchor < self.samples.count) {
        [self.list layoutSubtreeIfNeeded];
        NSIndexPath *path = [NSIndexPath indexPathForItem:[self oppositeIndex:anchor] inSection:0];
        NSRect row = [self.flow layoutAttributesForItemAtIndexPath:path].frame;
        NSRect bounds = self.scroll.contentView.bounds;
        if (self.vertical) bounds.origin.x += NSMidX(row) - NSMidX(self.viewport);
        else bounds.origin.y += NSMidY(row) - NSMidY(self.viewport);
        GAScrollToProposedBounds(self.scroll, bounds);
    }
    [self updateToolbarAppearance];
}

- (void)updateDirection {
    self.scroll.hasHorizontalScroller = self.vertical;
    self.scroll.hasVerticalScroller = !self.vertical;
    self.flow.scrollDirection = self.vertical ? NSCollectionViewScrollDirectionHorizontal : NSCollectionViewScrollDirectionVertical;
    [self.scroll tile];
    [self updateItemSizeForViewport:self.scroll.contentSize];
}

- (void)updateColumnInset:(CGFloat)width {
    CGFloat gap = self.vertical ? MAX(0, floor(width) - self.flow.itemSize.width * self.samples.count) : 0;
    if (gap != self.flow.sectionInset.left) {
        self.flow.sectionInset = NSEdgeInsetsMake(0, gap, 0, 0);
        self.list.backgroundView.needsDisplay = YES;
    }
}

- (void)updateItemSizeForViewport:(NSSize)viewport {
    NSEdgeInsets insets = self.scroll.contentInsets;
    viewport.height -= insets.top + insets.bottom;
    viewport.width -= insets.left + insets.right;
    CGFloat length = floor(self.vertical ? viewport.height : viewport.width);
    if (length < 1) return;
    NSSize size = [GAComparisonItem itemSizeForLength:length depth:round(self.depth) vertical:self.vertical];
    NSSize old = self.maximumItemSize;
    if (NSEqualSizes(old, size) && (self.currentFit || !self.samples.count)) {
        [self updateColumnInset:viewport.width];
        return;
    }
    // The space used for fitting must not shrink with the displayed rows.
    self.maximumItemSize = size;
    if (self.currentFit) {
        if (self.vertical) size.width = self.flow.itemSize.width;
        else size.height = self.flow.itemSize.height;
    }
    self.flow.itemSize = size;
    [self updateColumnInset:viewport.width];
    [self.flow invalidateLayout];
    self.list.backgroundView.needsDisplay = YES;
    BOOL sameLength = self.vertical ? old.height == size.height : old.width == size.width;
    // Recheck the previous limiting fonts first even when line length changes.
    // Otherwise the first batch can make text grow while the window shrinks.
    if (!self.currentFit || !sameLength) [self.fits removeAllObjects];
    [self fitDepth];
}

- (void)fitText {
    [self.fits removeAllObjects];
    self.otherDirectionFit = nil;
    self.currentFit = nil;
    [self fitDepth];
}

// Width variants may be grouped at the end of a large VF. Measure the widest
// styles early, without changing display order or omitting any later checks.
- (NSArray<GAComparisonSample *> *)initialSamples {
    NSMutableArray<GAComparisonSample *> *wide = [NSMutableArray array];
    CGFloat maxWidth = 0;
    for (GAComparisonSample *sample in self.samples) {
        CGFloat width = [sample.choice.instance.coordinates[@((uint32_t)'wdth')] doubleValue];
        if (width <= 0 || width < maxWidth) continue;
        if (width > maxWidth) {
            maxWidth = width;
            [wide removeAllObjects];
        }
        [wide addObject:sample];
    }
    if (!wide.count) return @[];
    GAComparisonSample *largest = wide.firstObject;
    CGFloat maximum = 0;
    NSDictionary *attributes = @{NSFontAttributeName:[NSFont systemFontOfSize:self.depth * 0.6]};
    for (GAComparisonSample *sample in wide) {
        CGFloat value = self.inputText.length
            ? [sample.choice.instance.coordinates[@((uint32_t)'wght')] doubleValue]
            : [sample.choice.title sizeWithAttributes:attributes].width;
        if (value > maximum) {
            maximum = value;
            largest = sample;
        }
    }
    return [NSOrderedSet orderedSetWithArray:@[largest, wide.firstObject, wide.lastObject]].array;
}

// Only depth changes while zooming. Reuse completed measurements, or start
// with the fonts that constrained the last size before checking the whole list.
- (void)fitDepth {
    if (!self.samples.count) return;
    NSSize area = [GAComparisonItem previewAreaForSize:self.maximumItemSize vertical:self.vertical];
    NSNumber *depth = @(self.vertical ? area.width : area.height);
    if ([self.otherDirectionFit matchesArea:area vertical:self.vertical])
        self.fits[depth] = self.otherDirectionFit;
    GAComparisonFit *cached = self.fits[depth];
    if (cached) {
        self.currentFit = cached;
        if (cached.measuredPointSize == MIN(self.depth * 0.6, cached.pointSize)) {
            [self showCurrentFitRefreshingLayout:YES];
        } else {
            [self.fits removeObjectForKey:depth];
            [self measureSamples:self.samples.copy from:0 skipping:nil fit:cached depth:depth];
        }
        return;
    }
    NSArray *first = self.currentFit.limitingSamples ?: self.initialSamples;
    GAComparisonFit *fit = [[GAComparisonFit alloc] initWithArea:area vertical:self.vertical];
    self.currentFit = fit;
    for (GAComparisonSample *sample in first) [fit includeSample:sample text:self.inputText usingView:self.measure];
    // The snapshot also keeps a reorder during a measurement from skipping a font.
    [self measureSamples:[self.samples copy] from:0 skipping:first fit:fit depth:depth];
}

- (void)measureSamples:(NSArray<GAComparisonSample *> *)samples from:(NSUInteger)start
              skipping:(NSArray *)first fit:(GAComparisonFit *)fit depth:(NSNumber *)depth {
    if (self.currentFit != fit) return;
    // On the second pass no fonts are skipped. A font that didn't limit the
    // type size may still take the most lines at the final shared size.
    BOOL fitting = first != nil;
    BOOL needsPreview = start == 0 && fit.measuredPointSize == 0;
    CGFloat size = MIN(self.depth * 0.6, fit.pointSize);
    if (!fitting && fit.measuredPointSize != size) start = 0;
    CFTimeInterval deadline = CACurrentMediaTime() + 0.006;
    for (NSUInteger i = start; i < samples.count; i++) {
        GAComparisonSample *sample = samples[i];
        @autoreleasepool {
            if (fitting) {
                if ([first containsObject:sample]) continue;
                [fit includeSample:sample text:self.inputText usingView:self.measure];
            } else {
                [fit measureDepthOfSample:sample text:self.inputText pointSize:size usingView:self.measure];
                if (fit.usedDepth >= depth.doubleValue) break;
            }
        }
        if (CACurrentMediaTime() >= deadline && i+1 < samples.count) {
            // Publish once on the first yield. The second pass can begin with
            // much shorter lines than the ones that determined the shared size.
            if (needsPreview) {
                CGFloat previewSize = MIN(self.depth * 0.6, fit.pointSize);
                for (GAComparisonSample *candidate in [fit.limitingSamples arrayByAddingObject:sample])
                    [fit measureDepthOfSample:candidate text:self.inputText pointSize:previewSize usingView:self.measure];
                [self showCurrentFitRefreshingLayout:YES];
            }
            __weak typeof(self) weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf measureSamples:samples from:i+1 skipping:first fit:fit depth:depth];
            });
            return;
        }
    }
    if (fitting) {
        [self measureSamples:samples from:0 skipping:nil fit:fit depth:depth];
        return;
    }
    self.fits[depth] = fit;
    [self showCurrentFitRefreshingLayout:needsPreview];
}

- (void)showCurrentFitRefreshingLayout:(BOOL)refresh {
    GAComparisonFit *fit = self.currentFit;
    CGFloat length = self.vertical ? self.maximumItemSize.height : self.maximumItemSize.width;
    CGFloat depth = MAX(1, MIN(round(self.depth), fit.usedDepth));
    NSSize size = [GAComparisonItem itemSizeForLength:length depth:depth vertical:self.vertical];
    BOOL resized = !NSEqualSizes(size, self.flow.itemSize);
    if (!refresh && !resized && self.pointSize == fit.measuredPointSize) return;
    self.pointSize = fit.measuredPointSize;
    if (resized) {
        GAPreserveScrollPosition(self.scroll, ^{
            self.flow.itemSize = size;
            [self updateColumnInset:self.scroll.contentSize.width];
            [self.flow invalidateLayout];
            self.list.backgroundView.needsDisplay = YES;
        });
    }
    [self updateVisibleItemsRefreshingText:YES];
}

- (void)updateVisibleItemsRefreshingText:(BOOL)refresh {
    for (NSIndexPath *path in self.list.indexPathsForVisibleItems) {
        if ((NSUInteger)path.item >= self.samples.count) continue;
        GAComparisonItem *item = (id)[self.list itemAtIndexPath:path];
        [self configureItem:item index:path.item refresh:refresh];
    }
}

- (void)configureItem:(GAComparisonItem *)item index:(NSUInteger)index refresh:(BOOL)refresh {
    GAComparisonSample *sample = (self.dragPreview ?: self.samples)[[self oppositeIndex:index]];
    // AppKit can retain a row at its old index after a move across the viewport.
    if (refresh || item.representedObject != sample) {
        item.representedObject = sample;
        [item showSample:sample text:self.inputText vertical:self.vertical pointSize:self.pointSize
                    size:self.flow.itemSize color:[self.previewColors colorForRole:GAPreviewColorGlyph]];
    }
    item.view.hidden = !self.pendingLandings && [self.dragSlots containsIndex:index];
}

- (NSInteger)collectionView:(NSCollectionView *)view numberOfItemsInSection:(NSInteger)section {
    return self.samples.count;
}

- (NSCollectionViewItem *)collectionView:(NSCollectionView *)view itemForRepresentedObjectAtIndexPath:(NSIndexPath *)path {
    GAComparisonItem *item = [view makeItemWithIdentifier:@"Sample" forIndexPath:path];
    [self configureItem:item index:path.item refresh:YES];
    return item;
}

#pragma mark - Reordering

- (id<NSPasteboardWriting>)collectionView:(NSCollectionView *)view pasteboardWriterForItemAtIndexPath:(NSIndexPath *)path {
    NSPasteboardItem *writer = [NSPasteboardItem new];
    [writer setString:@(path.item).stringValue forType:GAComparisonDragType];
    return writer;
}

- (void)collectionView:(NSCollectionView *)view draggingSession:(NSDraggingSession *)session
      willBeginAtPoint:(NSPoint)point forItemsAtIndexPaths:(NSSet<NSIndexPath *> *)paths {
    NSMutableIndexSet *sources = [NSMutableIndexSet indexSet];
    for (NSIndexPath *path in paths) [sources addIndex:path.item];
    self.dragSources = sources;
}

// Move empty slots, never a second copy of the glyphs riding under the pointer.
// The saved order stays unchanged until the drop is accepted.
- (void)moveDragSlotsTo:(NSIndexSet *)slots {
    NSIndexSet *old = self.dragSlots;
    if ([old isEqualToIndexSet:slots]) return;
    NSCollectionView *view = self.list;
    [view.animator performBatchUpdates:^{
        NSUInteger from = [self oppositeIndex:old.firstIndex];
        NSUInteger to = [self oppositeIndex:slots.firstIndex];
        GAComparisonSample *moving = self.dragPreview[from];
        [self.dragPreview removeObjectAtIndex:from];
        [self.dragPreview insertObject:moving atIndex:to];
        self.dragSlots = slots;
        [view moveItemAtIndexPath:[NSIndexPath indexPathForItem:old.firstIndex inSection:0]
                      toIndexPath:[NSIndexPath indexPathForItem:slots.firstIndex inSection:0]];
    } completionHandler:nil];
    [self updateVisibleItemsRefreshingText:NO];
}

- (CGFloat)positionInList:(NSPoint)point {
    return self.vertical ? (point.x - self.flow.sectionInset.left) / self.flow.itemSize.width
                         : point.y / self.flow.itemSize.height;
}

- (void)updateFileDrop:(id<NSDraggingInfo>)info {
    NSRect line = NSZeroRect;
    self.dropBefore = nil;
    if (info && self.samples.count && NSPointInRect(info.draggingLocation, self.window.contentLayoutRect)) {
        NSPoint point = [self.list convertPoint:info.draggingLocation fromView:nil];
        CGFloat position = [self positionInList:point];
        if (NSPointInRect(point, self.list.visibleRect) && position >= 0 && position <= self.samples.count) {
            NSUInteger slot = lround(position);
            NSUInteger index = self.vertical ? self.samples.count - slot : slot;
            if (index < self.samples.count) self.dropBefore = self.samples[index];
            NSSize size = self.flow.itemSize;
            // Draw the first and last boundary inside the list as well.
            CGFloat edge = slot == 0 ? 0 : slot == self.samples.count ? 2 : 1;
            line = self.vertical
                ? NSMakeRect(self.flow.sectionInset.left + slot * size.width - edge, 0, 2, size.height)
                : NSMakeRect(0, slot * size.height - edge, size.width, 2);
        }
    }
    if (NSEqualRects(line, self.insertionLine)) return;
    [self.list.backgroundView setNeedsDisplayInRect:self.insertionLine];
    self.insertionLine = line;
    [self.list.backgroundView setNeedsDisplayInRect:line];
}

- (void)updateDragSlots {
    NSPoint point = [self.list convertPoint:self.dragLocation fromView:nil];
    // Always hit-test against the original slots, even while neighbors are moving.
    NSUInteger insertion = MIN((NSInteger)self.samples.count, MAX(0, lround([self positionInList:point])));
    if (insertion > self.dragSources.firstIndex) insertion--;
    [self moveDragSlotsTo:[NSIndexSet indexSetWithIndex:insertion]];
}

- (void)restoreDragPreview {
    if (!self.dragPreview) return;
    [self finishLanding:NO];
    [self moveDragSlotsTo:self.dragSources];
    self.dragPreview = nil;
}

- (NSDragOperation)collectionView:(NSCollectionView *)view validateDrop:(id<NSDraggingInfo>)info
                proposedIndexPath:(NSIndexPath **)path dropOperation:(NSCollectionViewDropOperation *)operation {
    if (info.draggingSource != view || !self.dragSources) return NSDragOperationNone;
    if (!self.dragPreview) self.dragPreview = [self.samples mutableCopy];
    if (!self.dragSlots) {
        self.dragSlots = self.dragSources;
        // Keep the source painted for one refresh as AppKit picks up the drag.
        CABasicAnimation *hold = [CABasicAnimation animationWithKeyPath:@"hidden"];
        hold.fromValue = hold.toValue = @NO;
        hold.duration = 1.0 / MAX(60, view.window.screen.maximumFramesPerSecond);
        for (NSIndexPath *source in view.indexPathsForVisibleItems) {
            if (![self.dragSources containsIndex:source.item]) continue;
            NSView *row = [view itemAtIndexPath:source].view;
            row.hidden = YES;
            [row.layer addAnimation:hold forKey:@"lift"];
        }
    }
    self.dragLocation = info.draggingLocation;
    [self updateDragSlots];
    *path = [NSIndexPath indexPathForItem:self.dragSlots.firstIndex inSection:0];
    *operation = NSCollectionViewDropOn;
    info.draggingFormation = NSDraggingFormationNone;
    // Only the actual row animates after release.
    info.animatesToDestination = NO;
    return NSDragOperationMove;
}

// Pin the actual row under its drag image before AppKit removes the image.
// The position animation replaces any unfinished slot move, leaving layout intact.
- (void)prepareRow:(NSView *)row atReleasePoint:(NSPoint)release {
    CALayer *layer = row.layer;
    [layer removeAnimationForKey:@"lift"];
    NSPoint destination = row.frame.origin;
    if (!layer || NSEqualPoints(release, destination)) {
        [layer removeAnimationForKey:@"position"];
    } else {
        NSPoint start = layer.position;
        start.x += release.x - destination.x;
        start.y += release.y - destination.y;
        CABasicAnimation *landing = [CABasicAnimation animationWithKeyPath:@"position"];
        landing.fromValue = [NSValue valueWithPoint:start];
        landing.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionDefault];
        // CALayer copies the paused animation. Keep the original for acceptance.
        landing.speed = 0;
        [layer addAnimation:landing forKey:landing.keyPath];
        landing.speed = 1;
        [self.pendingLandings setObject:landing forKey:layer];
    }
    row.hidden = NO;
}

- (void)prepareLanding:(id<NSDraggingInfo>)info {
    if (!self.dragPreview || self.pendingLandings) return;
    self.pendingLandings = [NSMapTable strongToStrongObjectsMapTable];
    NSCollectionView *view = self.list;
    NSIndexPath *target = [NSIndexPath indexPathForItem:self.dragSlots.firstIndex inSection:0];
    NSView *row = [view itemAtIndexPath:target].view;
    [info enumerateDraggingItemsWithOptions:0 forView:view classes:@[NSPasteboardItem.class] searchOptions:@{}
        usingBlock:^(NSDraggingItem *item, __unused NSInteger idx, BOOL *stop) {
            if (row) [self prepareRow:row atReleasePoint:item.draggingFrame.origin];
            *stop = YES;
        }];
    // Waiting for the next run loop can leave one blank frame at handoff.
    [view displayIfNeeded];
    [CATransaction flush];
}

- (BOOL)collectionView:(NSCollectionView *)view acceptDrop:(id<NSDraggingInfo>)info
             indexPath:(NSIndexPath *)path dropOperation:(NSCollectionViewDropOperation)operation {
    if (info.draggingSource != view || !self.dragPreview) return NO;
    NSIndexSet *slots = self.dragSlots;
    BOOL moved = ![slots isEqualToIndexSet:self.dragSources];
    if (moved) {
        [self recordListChange:NO];
        self.samples = self.dragPreview;
        if (self.listChanged) self.listChanged();
    }
    [self finishReordering:YES];
    if (![view.selectionIndexes isEqualToIndexSet:slots]) view.selectionIndexes = slots;
    return YES;
}

- (void)collectionView:(NSCollectionView *)view draggingSession:(NSDraggingSession *)session
          endedAtPoint:(NSPoint)point dragOperation:(NSDragOperation)operation {
    if (operation == NSDragOperationNone && self.dragSources) {
        [self restoreDragPreview];
        view.selectionIndexes = self.dragSources;
        [self finishReordering:NO];
    }
}

- (void)finishLanding:(BOOL)accepted {
    for (CALayer *layer in self.pendingLandings) {
        if (accepted && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion)
            [layer addAnimation:[self.pendingLandings objectForKey:layer] forKey:@"position"];
        else
            [layer removeAnimationForKey:@"position"];
    }
    self.pendingLandings = nil;
}

- (void)finishReordering:(BOOL)accepted {
    [self finishLanding:accepted];
    self.dragPreview = nil;
    self.dragSlots = nil;
    self.dragSources = nil;
    [self updateVisibleItemsRefreshingText:NO];
}
@end
