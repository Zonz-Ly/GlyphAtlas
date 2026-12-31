#import "GACollectionWindowController.h"
#import "GACollectionLoad.h"
#import "GACollectionWindow.h"
#import "App/GAAppDelegate.h"
#import "App/GAFontBookCopy.h"
#import "SharedUI/GAAppKit.h"
#import "SharedUI/GAFontPasteboard.h"
#import "SharedUI/GAGlyphInteraction.h"
#import "SharedUI/GAScrollSupport.h"
#import <QuartzCore/QuartzCore.h>

static NSToolbarItemIdentifier const GACollectionAddItem = @"GACollectionAdd";
static NSToolbarItemIdentifier const GACollectionInputItem = @"GACollectionInput";
static NSString *const GACollectionDefaultsKey = @"GAComparisonDefaults";
static const CGFloat GADefaultPreviewDepth = 72;
static const CGFloat GAOpeningStackLimit = 1000;
// Preserve the opening budget of one synchronous fit per 59 pt of available
// stack space, independent of zoom and the preview's margins.
static const CGFloat GAOpeningFitPointsPerSample = 59;
static const CFTimeInterval GACollectionFitSlice = 0.006;
static const CFTimeInterval GACollectionSwitchFitBudget = 0.050;

typedef struct {
    CGFloat position; // Fractional row in reading order.
    CGFloat fraction; // Leading edge, center or trailing edge of the scrolling area.
} GACollectionAnchor;

static CGFloat GACollectionDepth(CGFloat depth) {
    return GAClampTextZoom(depth, GADefaultPreviewDepth);
}

// Keep the order fixed across batches, even if the user reorders the list.
@interface GACollectionMeasurement : NSObject
@property (nonatomic, copy) NSArray<GACollectionSample *> *samples, *first;
@property (nonatomic, copy) NSString *text;
@property (nonatomic) GACollectionFit *fit;
@property (nonatomic, readonly) BOOL complete;
- (BOOL)matchesText:(NSString *)text area:(NSSize)area vertical:(BOOL)vertical;
- (void)measureUsingView:(GACollectionTextView *)view until:(CFTimeInterval)deadline;
@end

@implementation GACollectionMeasurement {
    NSUInteger _next;
}

- (BOOL)complete { return _next == _samples.count; }

- (BOOL)matchesText:(NSString *)text area:(NSSize)area vertical:(BOOL)vertical {
    return [_text isEqualToString:text] && [_fit matchesArea:area vertical:vertical];
}

- (void)measureUsingView:(GACollectionTextView *)view until:(CFTimeInterval)deadline {
    while (_next < _samples.count) {
        GACollectionSample *sample = _samples[_next++];
        if ([_first containsObject:sample]) continue;
        @autoreleasepool {
            [_fit includeSample:sample text:_text usingView:view];
        }
        if (CACurrentMediaTime() >= deadline) break;
    }
}
@end

// Keep the incoming rows separate until navigation commits.
@interface GACollectionSwitchFit : NSObject
@property (nonatomic, weak) GACollectionLoad *load;
@property (nonatomic, copy) NSArray *rows;
@property (nonatomic) GACollectionMeasurement *measurement;
@property (nonatomic) CFTimeInterval deadline;
@property (nonatomic) BOOL scheduled;
@end

@implementation GACollectionSwitchFit
@end

#pragma mark - Collection window state

// Owned by the corresponding deletion action. The window only indexes active
// departures, so invalidating a redo also releases its private member history.
@interface GACollectionDeparture : NSObject
@property (nonatomic) GAFontCollection *temporary;
@property (nonatomic, copy) dispatch_block_t returnToList;
@end
@implementation GACollectionDeparture
@end

@interface GACollectionWindowController () <GACollectionSidebarDelegate, NSCollectionViewDelegate,
    NSCollectionViewDataSource>
// Committed orders are immutable. Undo and in-flight layout can hold the
// same array while a drag changes only its private preview.
@property (nonatomic, copy) NSArray<GACollectionSample *> *samples;
@property (nonatomic) NSNumber *positionBeforePin;
@property (nonatomic, copy) NSString *sourceName;
@property (nonatomic, copy) NSString *duplicateTitle;
@property (nonatomic) GACollectionHistory *history;
@property (nonatomic) NSHashTable<GACollectionDeparture *> *departures;
@property (nonatomic) GAFontCollection *collection;
@property (nonatomic) BOOL needsMemberRefresh;
@property (nonatomic) BOOL adoptIncomingPin;
@property (nonatomic) BOOL needsSavedPreview;
@property (nonatomic) NSUInteger comparisonIndex;

@property (nonatomic) GAPreviewBackgroundView *previewContainer;
@property (nonatomic) GAGlyphPreviewScrollView *scroll;
@property (nonatomic) GACollectionToolbarLine *toolbarLine;
@property (nonatomic) NSLayoutConstraint *scrollAtTop, *scrollBelowToolbar;
@property (nonatomic) NSSplitViewController *split;
@property (nonatomic) GACollectionSidebar *sidebar;
@property (nonatomic, copy) void (^pendingNaming)(BOOL proceed);

@property (nonatomic) GAGlyphInputEditor *inputEditor;

@property (nonatomic) GACollectionTextView *measure;
@property (nonatomic, copy) NSDictionary<NSAttributedStringKey, id> *sampleStyle;
@property (nonatomic) BOOL fitBeforeShowing;
@property (nonatomic) CGFloat depth;
@property (nonatomic) NSSize previewArea;
@property (nonatomic) CGFloat centerOffset;
@property (nonatomic) CGFloat pointSize;
@property (nonatomic) NSMutableDictionary<NSNumber *, GACollectionFit *> *fits;
@property (nonatomic) GACollectionFit *currentFit;
@property (nonatomic) GACollectionFit *otherDirectionFit;
@property (nonatomic) GACollectionSwitchFit *switchFit;

@property (nonatomic) NSMutableArray<GACollectionLoad *> *loads;
@property (nonatomic) NSObject *viewSession;

@property (nonatomic, copy) NSIndexPath *dragSourcePath;
@property (nonatomic, copy) NSIndexPath *dragSlot;
@property (nonatomic) NSMutableArray<GACollectionSample *> *dragPreview;
@property (nonatomic) NSPoint dragLocation;
@property (nonatomic) CGFloat dragStartPosition;
@property (nonatomic) CFTimeInterval lastPinScroll;
@property (nonatomic) GACollectionSample *dropBefore;
@property (nonatomic) CABasicAnimation *landingAnimation;
@property (nonatomic) CALayer *landingLayer;
@end

@implementation GACollectionWindowController
@synthesize sidebarHidden = _sidebarHidden;
@synthesize vertical = _vertical;

#pragma mark - Window setup

- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices settings:(NSDictionary *)settings
                         colors:(GAPreviewColorRepresentation *)colors menu:(NSMenu *)menu onScreen:(NSScreen *)screen {
    return [self initWithChoices:choices settings:settings colors:colors menu:menu onScreen:screen duplicating:nil];
}

// Only advance a number we assigned. A font or collection name can itself end in digits.
- (BOOL)hasNumberedTitle {
    return self.savedCollection ? [self.savedCollection.snapshot[@"numberedTitle"] boolValue] : self.duplicateTitle != nil;
}

- (NSString *)nextTitleAvoidingNames:(NSSet<NSString *> *)names {
    return [self.class nextTitle:self.window.title numbered:self.hasNumberedTitle avoidingNames:names];
}

+ (NSString *)nextTitle:(NSString *)base numbered:(BOOL)numbered avoidingNames:(NSSet<NSString *> *)names {
    NSUInteger number = 2;
    if (numbered) {
        NSRange suffix = [base rangeOfString:@" [0-9]+$" options:NSRegularExpressionSearch];
        if (suffix.location != NSNotFound) {
            number = (NSUInteger)[[base substringFromIndex:suffix.location + 1] integerValue] + 1;
            base = [base substringToIndex:suffix.location];
        }
    }
    for (;; number++) {
        NSString *title = [NSString stringWithFormat:@"%@ %lu", base, (unsigned long)number];
        if (![names containsObject:title]) return title;
    }
}

- (instancetype)initDuplicating:(GACollectionWindowController *)source menu:(NSMenu *)menu
                 avoidingNames:(NSSet<NSString *> *)names {
    NSMutableDictionary *settings = [source previewSettings];
    settings[@"duplicateTitle"] = [source nextTitleAvoidingNames:names];
    return [self initWithChoices:nil settings:settings colors:source.previewColors.representation
                            menu:menu onScreen:source.window.screen duplicating:source];
}

- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices settings:(NSDictionary *)settings
                         colors:(GAPreviewColorRepresentation *)colors menu:(NSMenu *)menu
                       onScreen:(NSScreen *)display duplicating:(GACollectionWindowController *)source {
    NSDictionary *defaults = [NSUserDefaults.standardUserDefaults dictionaryForKey:GACollectionDefaultsKey];
    GAFontCollection *collection = settings[@"savedCollection"];
    NSDictionary *preview = collection.snapshot ?: settings;
    BOOL vertical = GAPreviewVertical(preview, defaults);
    // Open saved collections and blank windows with the sidebar. A file batch
    // may resolve to just one face, so its count cannot identify Current Font.
    BOOL hidden = source ? source.sidebarHidden : choices.count && !collection && ![settings[@"fromPanelButton"] boolValue];
    BOOL sizeWindowToFonts = choices.count && ![settings[@"fromCurrentFont"] boolValue];
    CGFloat sidebarWidth = source ? source.sidebar.expandedWidth : [defaults[@"sidebarWidth"] doubleValue];
    sidebarWidth = GAClampedSidebarWidth(sidebarWidth);
    NSSize size;
    if (source) size = source.window.frame.size;
    else if (defaults[@"windowSize"]) size = NSSizeFromString(defaults[@"windowSize"]);
    else size = vertical ? NSMakeSize(600, 750) : NSMakeSize(750, 500);
    // Start at the preview limit. AppKit resolves the sidebar during layout.
    if (sizeWindowToFonts) {
        if (vertical) size.width = GAOpeningStackLimit + (hidden ? 0 : sidebarWidth);
        else size.height = GAOpeningStackLimit;
    }
    display = display ?: NSScreen.mainScreen;
    NSRect screen = display.visibleFrame;
    if (!NSIsEmptyRect(screen)) {
        size.width = MIN(size.width, NSWidth(screen));
        size.height = MIN(size.height, NSHeight(screen));
    }
    NSRect frame = {NSZeroPoint, size};
    GACollectionWindow *window = [[GACollectionWindow alloc] initWithContentSize:size
        draggedTypes:@[NSPasteboardTypeFileURL, GACollectionDragType, NSPasteboardTypeString]];
    if (!(self = [super initWithWindow:window colors:colors])) return nil;
    __weak typeof(self) weakSelf = self;
    window.onFontDrop = ^(NSArray<NSURL *> *urls) { [weakSelf addURLs:urls]; };
    window.contentMinSize = NSMakeSize(GAMinimumPreviewDimension, GAMinimumPreviewDimension);
    _sidebarHidden = hidden;
    window.toolbarStyle = GAInputToolbarStyle(hidden);
    _loads = [NSMutableArray array];
    _collectionsMenu = menu;
    _displaySamples = @[];
    _sourceName = [settings[@"sourceName"] copy];
    _duplicateTitle = [settings[@"duplicateTitle"] copy];
    _depth = GACollectionDepth([(preview[@"depth"] ?: defaults[@"depth"]) doubleValue] ?: GADefaultPreviewDepth);
    _vertical = vertical;
    [self updateToolbarAppearance];
    _inputText = preview[@"text"] ?: @"";
    _pointSize = 36;
    _measure = [[GACollectionTextView alloc] initWithTextKit2];
    [self loadTextStyle:preview defaults:defaults];
    [self updateTextStyle];
    _fits = [NSMutableDictionary dictionary];

    _sidebar = [GACollectionSidebar new];
    _sidebar.delegate = self;
    NSViewController *detail = [NSViewController new];
    _previewContainer = [[GAPreviewBackgroundView alloc] initWithFrame:window.contentView.bounds];
    detail.view = _previewContainer;
    _split = GAInputSidebarSplit(_sidebar, detail, hidden, sidebarWidth);
    _split.splitViewItems.lastObject.minimumThickness = GAMinimumPreviewDimension;
    window.contentViewController = _split;
    [window setFrame:frame display:NO];
    [_sidebar useInputInToolbar:hidden windowWidth:NSWidth(window.frame)];
    NSTextField *input = _sidebar.inputField;
    _inputEditor = [[GACollectionInputEditor alloc] initWithTextKit2];
    _history = [GACollectionHistory new];
    _history.owner = self;
    window.delegate = self;
    _inputEditor.inputUndoManager = _history;
    input.attributedStringValue = GAFieldTextFromString(_inputText, GAInputTextAttributes(input.font));
    _inputEditor.textStorage.attributedString = input.attributedStringValue;
    for (NSNotificationName name in @[NSUndoManagerDidUndoChangeNotification, NSUndoManagerDidRedoChangeNotification])
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(undoDidChange:)
            name:name object:window.undoManager];
    window.toolbar = GAInputToolbar(self);
    [_sidebar prepareForOpeningInSplitView:_split hidden:hidden];
    GALayoutOpeningSidebar(_split);

    _scroll = [[GAGlyphPreviewScrollView alloc] initWithFrame:window.contentView.bounds];
    _scroll.contentView = [[GACollectionClipView alloc] initWithFrame:_scroll.bounds];
    _scroll.translatesAutoresizingMaskIntoConstraints = NO;
    _scroll.automaticallyAdjustsContentInsets = hidden;
    GACollectionFlow *flow = [GACollectionFlow new];
    flow.owner = self;
    _flow = flow;
    _flow.minimumLineSpacing = 0;
    _flow.minimumInteritemSpacing = 0;
    _list = [[GACollectionPreviewList alloc] initWithFrame:_scroll.contentView.bounds];
    // oppositeIndex: already orders vertical columns from the right in every language.
    _list.userInterfaceLayoutDirection = NSUserInterfaceLayoutDirectionLeftToRight;
    _list.owner = self;
    _list.collectionViewLayout = _flow;
    [self updatePreviewBackground];
    GACollectionSeparators *separators = [GACollectionSeparators new];
    separators.owner = self;
    _list.backgroundViewScrollsWithContent = YES;
    _list.backgroundView = separators;
    _list.selectable = YES;
    [_list registerClass:GACollectionPreviewItem.class forItemWithIdentifier:@"Sample"];
    [_list registerForDraggedTypes:@[GACollectionDragType]];
    [_list setDraggingSourceOperationMask:NSDragOperationMove | NSDragOperationCopy forLocal:YES];
    [_list setDraggingSourceOperationMask:NSDragOperationCopy forLocal:NO];
    _list.dataSource = self;
    _list.delegate = self;
    _scroll.documentView = _list;
    [_list installListGestures];
    GAMagnificationGestureRecognizer *pinch = [[GAMagnificationGestureRecognizer alloc]
        initWithTarget:self action:@selector(magnify:)];
    pinch.allowedTouchTypes = NSTouchTypeMaskDirect;
    [_scroll addGestureRecognizer:pinch];
    [_previewContainer addSubview:_scroll];
    _scrollAtTop = [_scroll.topAnchor constraintEqualToAnchor:_previewContainer.topAnchor];
    _scrollBelowToolbar = [_scroll.topAnchor constraintEqualToAnchor:[window.contentLayoutGuide topAnchor]];
    [NSLayoutConstraint activateConstraints:@[
        _scrollAtTop, [_scroll.leadingAnchor constraintEqualToAnchor:GAPreviewLeadingAnchor(_previewContainer)],
        [_scroll.trailingAnchor constraintEqualToAnchor:_previewContainer.trailingAnchor],
        [_scroll.bottomAnchor constraintEqualToAnchor:_previewContainer.bottomAnchor]
    ]];
    if (!@available(macOS 26.0, *)) {
        _toolbarLine = [GACollectionToolbarLine new];
        _toolbarLine.owner = self;
        _toolbarLine.translatesAutoresizingMaskIntoConstraints = NO;
        [_previewContainer addSubview:_toolbarLine];
        [NSLayoutConstraint activateConstraints:@[
            [_toolbarLine.topAnchor constraintEqualToAnchor:[window.contentLayoutGuide topAnchor]],
            [_toolbarLine.leadingAnchor constraintEqualToAnchor:_scroll.leadingAnchor],
            [_toolbarLine.trailingAnchor constraintEqualToAnchor:_scroll.trailingAnchor],
            [_toolbarLine.heightAnchor constraintEqualToConstant:1]
        ]];
    }
    // Resolve the native toolbar inset before laying out a restored vertical preview.
    [window.contentView.superview layoutSubtreeIfNeeded];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(clipBoundsDidChange:)
        name:NSViewBoundsDidChangeNotification object:_scroll.contentView];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(didLiveScroll:)
        name:NSScrollViewDidLiveScrollNotification object:_scroll];
    [self updateDirection];
    // A narrow preset saved with the sidebar hidden may not fit both panes.
    frame.size.width = NSWidth(_split.view.frame);
    if (choices.count) {
        // A divider can overlap the panes. Count only space outside the laid-out preview.
        CGFloat sidebarSpace = vertical && !hidden ? NSWidth(frame) - NSWidth(_scroll.frame) : 0;
        CGFloat limit = GAOpeningStackLimit;
        if (!NSIsEmptyRect(screen)) limit = MIN(limit, vertical ? NSWidth(screen) - sidebarSpace : NSHeight(screen));
        // Balance the toolbar with equal space below the rows at opening only.
        CGFloat margins = !vertical && hidden ? 2 * (NSHeight(window.frame) - NSHeight(window.contentLayoutRect)) : 0;
        // Current Font keeps its preset window size but can include several pasted rows.
        _fitBeforeShowing = GAOpeningFitPointsPerSample * choices.count + margins < limit;
        if (sizeWindowToFonts) {
            CGFloat stack = MIN(limit, MAX(GAMinimumPreviewDimension, self.rowStep * choices.count + margins));
            if (vertical) frame.size.width = stack + sidebarSpace;
            else frame.size.height = stack;
        }
    }
    if (!NSEqualSizes(frame.size, size)) {
        [window setFrame:frame display:NO];
        [window.contentView.superview layoutSubtreeIfNeeded];
    }
    if (source) [self duplicateRowsFrom:source];
    else [self openSamples:[GACollectionSample samplesForChoices:choices] savedCollection:collection restorePin:YES];
    _fitBeforeShowing = NO;
    [self updateToolbarAppearance];
    window.initialFirstResponder = input;
    [window placeOnScreen:display duplicating:source.window];
    return self;
}

#pragma mark - Window lifecycle

- (void)windowDidBecomeKey:(NSNotification *)notification {
    [self refreshFileLocations];
}
- (void)windowDidResignKey:(NSNotification *)notification {
    self.list.repeatDeleteTarget = nil;
    [self endComparison];
}
- (void)windowWillClose:(NSNotification *)notification {
    [super windowWillClose:notification];
    [self.collection removeWindow:self];
    for (GACollectionLoad *load in self.loads) [load cancel];
    [self.loads removeAllObjects];
    [self finishPendingNaming:NO];
    self.switchFit = nil;
    [self endComparison];
    self.currentFit = nil;
}

- (void)windowDidResize:(NSNotification *)notification {
    [self.sidebar updateToolbarInputWidthForWindow:self.window];
    [self updateItemSizeForViewport:self.scroll.contentSize];
}

#pragma mark - Sidebar

- (void)reloadCollectionNames:(NSArray<NSString *> *)names counts:(NSArray<NSNumber *> *)counts {
    [self.sidebar reloadNames:names counts:counts];
    [self discardDeletedLoads];
    [self rejoinRestoredCollection];
    if (self.savedCollection && ![self.window.title isEqual:self.savedCollection.name])
        [self useSavedCollection:self.savedCollection rows:self.samples];
    [self syncSidebarSelection];
}

- (GAFontCollection *)sidebarCollection {
    NSUInteger pending = self.latestSwitchIndex;
    GAFontCollection *collection = pending == NSNotFound ? self.savedCollection : self.loads[pending].savedCollection;
    return collection.deleted ? nil : collection;
}

- (void)syncSidebarSelection {
    GAFontCollection *collection = self.sidebarCollection;
    [self.sidebar selectName:collection.name];
    if (!self.sidebarHidden) [self updateSidebarAddItem:self.addToolbarItem collection:collection];
}

- (NSView *)activeList {
    return self.sidebarHidden ? self.list : self.sidebar.tableView;
}

- (BOOL)focusList {
    return [self.window makeFirstResponder:self.activeList];
}

- (void)toggleSidebar {
    if (self.sidebarTransition || self.draggedSample) return;
    NSWindow *window = self.window;
    BOOL hidden = !self.sidebarHidden;
    BOOL editing = self.sidebar.inputField.currentEditor != nil;
    NSRange range = editing ? self.inputEditor.selectedRange : NSMakeRange(NSNotFound, 0);
    NSView *oldList = self.activeList;
    BOOL leavingList = window.firstResponder == oldList ||
        (hidden && !editing && [window.firstResponder isKindOfClass:NSText.class]);
    if ((editing || leavingList) && ![window makeFirstResponder:nil]) return;
    [self endComparison];
    if (hidden) [self.sidebar setSidebarContentTopPinned:YES];
    [self beginSidebarTransition];
    _sidebarHidden = hidden;
    [self.sidebar useInputInToolbar:hidden windowWidth:NSWidth(window.frame)];
    [self syncDetachedInput];
    window.toolbarStyle = GAInputToolbarStyle(hidden);
    GAUpdateSidebarInsets(self.split, hidden);
    if (!hidden) [self.sidebar setSidebarContentTopPinned:NO];
    NSToolbar *toolbar = window.toolbar;
    GAReplaceToolbarItems(toolbar, [self toolbarDefaultItemIdentifiers:toolbar]);
    window.initialFirstResponder = self.sidebar.inputField;

    GAPreserveScrollPosition(self.scroll, ^{
        [self updateToolbarClearance];
        if (hidden && self.vertical) {
            // AppKit validates column height as soon as the toolbar inset returns.
            [window.contentView.superview layoutSubtreeIfNeeded];
            NSRect content = [self.scroll convertRect:window.contentLayoutRect fromView:nil];
            CGFloat height = NSHeight(NSIntersectionRect(self.scroll.contentView.frame, content));
            self.flow.itemSize = NSMakeSize(self.flow.itemSize.width, MAX(1, floor(height)));
        }
        GASetAutomaticScrollInsets(self.scroll, hidden);
        [window.contentView.superview layoutSubtreeIfNeeded];
    });
    [self updateToolbarAppearance];
    void (^finish)(void) = ^{
        if (!self.sidebarTransition) return;
        if (!hidden) {
            [self.sidebar prepareInputLayout];
            NSInteger row = self.sidebar.tableView.selectedRow;
            if (row >= 0) [self.sidebar.tableView scrollRowToVisible:row];
        }
        [self finishSidebarTransition:^{
            [window.contentView.superview layoutSubtreeIfNeeded];
            [self finishPendingNaming:![window.firstResponder isKindOfClass:NSText.class]];
            if (self.sidebarTransition) return;
            // A click or keyboard command during the transition owns the new focus and selection.
            if (window.firstResponder != window && window.firstResponder != oldList) return;
            if (editing && [window makeFirstResponder:self.sidebar.inputField]) {
                self.inputEditor.selectedRange = GAClampedInputSelection(range, self.inputEditor.string.length);
            } else if (!hidden || leavingList || window.firstResponder == oldList) [self focusList];
        }];
    };
    GASetSidebarCollapsed(window, self.sidebar.splitItem, hidden, finish);
}

#pragma mark - Toolbar

- (GACollectionCommand)addFontsCommand {
    return (GACollectionCommand){NSLocalizedString(@"Add Fonts…", @"Add fonts to a collection"),
                                 @selector(chooseFonts:), self};
}

- (GACollectionCommand)createCollectionCommand {
    return (GACollectionCommand){NSLocalizedString(@"New Collection", @"Create an empty collection"),
                                 @selector(newCollection:), NSApp.delegate};
}

- (GACollectionCommand)saveCollectionCommand {
    NSString *title = self.savedCollection ? NSLocalizedString(@"Save Collection", @"Save this collection’s preview settings")
                                           : NSLocalizedString(@"Save Collection…", @"Name a temporary collection");
    return (GACollectionCommand){title, @selector(saveCurrentCollection:), NSApp.delegate};
}

- (NSToolbarItem *)addToolbarItem {
    NSToolbar *toolbar = self.window.toolbar;
    NSUInteger index = GAIndexOfToolbarItem(toolbar, GACollectionAddItem);
    return index == NSNotFound ? nil : toolbar.items[index];
}

- (NSArray<NSToolbarItemIdentifier> *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar {
    return self.sidebarHidden ? @[GACollectionAddItem, GACollectionInputItem, NSToolbarFlexibleSpaceItemIdentifier]
        : @[NSToolbarFlexibleSpaceItemIdentifier, GACollectionAddItem, NSToolbarSidebarTrackingSeparatorItemIdentifier];
}

- (NSArray<NSToolbarItemIdentifier> *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar {
    return @[GACollectionAddItem, GACollectionInputItem, NSToolbarFlexibleSpaceItemIdentifier,
             NSToolbarSidebarTrackingSeparatorItemIdentifier];
}

- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSString *)identifier
    willBeInsertedIntoToolbar:(BOOL)insert {
    NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:identifier];
    if ([identifier isEqual:GACollectionAddItem]) {
        if (!self.sidebarHidden) {
            NSImage *image = [NSImage imageWithSystemSymbolName:@"plus" accessibilityDescription:nil];
            NSButton *button = [NSButton buttonWithImage:image target:nil action:NULL];
            button.bordered = NO;
            button.menu = self.collectionsMenu;
            NSPressGestureRecognizer *press = [[NSPressGestureRecognizer alloc]
                initWithTarget:self action:@selector(showAddMenu:)];
            press.delaysPrimaryMouseButtonEvents = YES;
            [button addGestureRecognizer:press];
            item.view = button;
            [self updateSidebarAddItem:item collection:self.sidebarCollection];
            return item;
        }
        GACollectionCommand command = self.addFontsCommand;
        item.label = command.title;
        NSImage *image = [NSImage imageWithSystemSymbolName:@"plus" accessibilityDescription:item.label];
        NSSegmentedControl *add = GAToolbarMenuButton(image, self.collectionsMenu, command.target, command.action, self.sidebarHidden);
        add.toolTip = item.label;
        item.view = add;
    } else if ([identifier isEqual:GACollectionInputItem]) {
        GAConfigureInputItem(item, self.sidebar.toolbarInputField);
    } else return nil;
    return item;
}

- (void)updateSidebarAddItem:(NSToolbarItem *)item collection:(GAFontCollection *)collection {
    if (!item) return;
    NSButton *button = (NSButton *)item.view;
    GACollectionCommand command = !collection && self.samples.count
        ? self.saveCollectionCommand : self.createCollectionCommand;
    if (button.action == command.action) return;
    button.target = command.target;
    button.action = command.action;
    item.label = command.title;
    button.accessibilityLabel = item.label;
    button.image.accessibilityDescription = item.label;
    button.toolTip = item.label;
}

- (void)showAddMenu:(NSPressGestureRecognizer *)press {
    if (press.state != NSGestureRecognizerStateBegan) return;
    NSView *button = press.view;
    NSPoint point = NSMakePoint(NSMinX(button.bounds), button.isFlipped ? NSMaxY(button.bounds) : NSMinY(button.bounds));
    [button.menu popUpMenuPositioningItem:nil atLocation:point inView:button];
}

- (void)chooseFonts:(id)sender { [self addURLs:nil]; }
- (void)addURLs:(NSArray<NSURL *> *)urls { if (self.addFonts) self.addFonts(urls, urls ? self.dropInsertion : nil); }

// A pinned row shares the toolbar background. With the sidebar open,
// AppKit covers the top of the detail pane only in full screen.
- (void)updateToolbarClearance {
    self.toolbarLine.hidden = !self.sidebarHidden || !self.vertical;
    BOOL below = self.sidebarHidden ? self.pinnedSample && !self.vertical : self.fullScreenLayout;
    [self useScrollTop:below ? self.scrollBelowToolbar : self.scrollAtTop];
}

- (void)useScrollTop:(NSLayoutConstraint *)top {
    if (top.active) return;
    // Even an optional second top constraint can pull the entire split view down.
    (top == self.scrollAtTop ? self.scrollBelowToolbar : self.scrollAtTop).active = NO;
    top.active = YES;
    [self.window.contentView.superview layoutSubtreeIfNeeded];
    [self updateToolbarAppearance];
}

- (void)updateToolbarAppearance {
    BOOL overlap = self.sidebarHidden && !self.vertical && !self.pinnedSample &&
        self.scroll && GAScrolledPastTop(self.scroll);
    GASetToolbarOverlap(self.window, overlap);
}

#pragma mark - Input and focus

- (NSText *)windowWillReturnFieldEditor:(NSWindow *)sender toObject:(id)client {
    return client == self.sidebar.inputField ? self.inputEditor : nil;
}

- (BOOL)canAcceptInputText { return YES; }

- (BOOL)applyInputText:(NSString *)text append:(BOOL)append {
    return [self.inputEditor applyText:text toField:self.sidebar.inputField append:append];
}

- (void)syncDetachedInput {
    NSTextField *input = self.sidebar.inputField;
    if (!input.currentEditor) input.attributedStringValue = self.inputEditor.textStorage;
}

- (void)undoDidChange:(NSNotification *)notification {
    [self syncDetachedInput];
    [self updateInputText];
    [self applyReadyLoads];
}

- (void)updateInputText {
    // Collection edits can be undone while the field editor is still composing.
    if (self.inputEditor.hasMarkedText) return;
    NSString *text = GAModelStringFromFieldText(self.inputEditor.textStorage);
    if ([self.inputText isEqual:text]) return;
    [self endComparison];
    self.inputText = text;
    [self fitText];
}

- (void)controlTextDidChange:(NSNotification *)notification {
    [self updateInputText];
    [self rejoinRestoredCollection];
}

- (void)controlTextDidEndEditing:(NSNotification *)notification {
    [self rejoinRestoredCollection];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command {
    if (textView != self.inputEditor) return NO;
    return [self.inputEditor handleInputCommand:command finish:^(BOOL cancelled) {
        if ([self focusList] && self.sidebarHidden && !cancelled) [self selectVisibleSample];
    }];
}

#pragma mark - Keyboard and clipboard

- (void)selectAll:(id)sender {
    if ([self.inputEditor focusField:self.sidebar.inputField appending:NO])
        [self.inputEditor selectAll:sender];
}

- (BOOL)canPasteIncludingText:(BOOL)includeText {
    NSPasteboard *board = NSPasteboard.generalPasteboard;
    if (GAChoicesOnPasteboard(board)) return YES;
    if ([board.types containsObject:NSPasteboardTypeFileURL])
        return self.addFonts && GACanPasteFontURLs(board);
    return includeText && GACanPasteInputText(board, GAInputPasteNormal);
}

- (BOOL)pasteFontsFromPasteboard:(NSPasteboard *)board at:(GACollectionInsertion *)gap {
    NSArray<GAFontChoice *> *choices = GAChoicesOnPasteboard(board);
    if (choices) {
        [self insertChoices:choices at:gap];
        return YES;
    }
    if (!self.addFonts || ![board.types containsObject:NSPasteboardTypeFileURL]) return NO;
    NSArray *urls = GAFontURLsFromPasteboard(board);
    if (!urls.count) return NO;
    self.addFonts(urls, gap);
    return YES;
}

// Both views reach the same editing commands through the responder chain.
// A preview's implicit selection is never a fallback for an empty sidebar.
- (GACollectionSample *)keyboardSample {
    return self.sidebarHidden && self.window.firstResponder == self.list ? self.visibleSelection : nil;
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    if (item.action == @selector(copy:) || item.action == @selector(delete:) || item.action == @selector(cut:)) {
        if (self.sidebarHidden) return self.keyboardSample != nil;
        if (item.action == @selector(cut:) || !self.sidebar.selectedName) return NO;
        return item.action == @selector(delete:) || self.canCopyFonts;
    }
    return item.action != @selector(paste:) || [self canPasteIncludingText:YES];
}

- (void)copy:(id)sender {
    if (self.sidebarHidden) GACopyFontChoice(self.keyboardSample.choice);
    else if (self.sidebar.selectedName) [self copyFontsToPasteboard];
}

- (void)cut:(id)sender {
    GACollectionSample *sample = self.keyboardSample;
    if (GACopyFontChoice(sample.choice)) [self removeSample:sample forKeyEvent:nil];
}

- (void)delete:(id)sender {
    if (self.sidebarHidden) {
        GACollectionSample *sample = self.keyboardSample;
        if (sample) [self removeSample:sample forKeyEvent:nil];
    } else {
        NSString *name = self.sidebar.selectedName;
        if (name) self.sidebar.performAction(GACollectionDelete, name);
    }
}

- (void)paste:(id)sender {
    NSPasteboard *board = NSPasteboard.generalPasteboard;
    if ([self pasteFontsFromPasteboard:board at:nil]) return;
    // The preview should never append Finder's fallback file names as text.
    if ([board.types containsObject:NSPasteboardTypeFileURL]) {
        NSBeep();
        return;
    }
    GAPasteInputText(board, GAInputPasteNormal, self);
}

- (void)pasteInputText:(NSString *)text {
    if ([self applyInputText:text append:YES])
        [self.inputEditor.undoManager setActionName:NSLocalizedString(@"Paste", @"Paste")];
}

#pragma mark - Font transfer

- (BOOL)hasFonts { return self.displaySamples.count > 0; }
- (NSUInteger)loadedMemberCount { return self.samples.count; }
- (BOOL)canCopyFonts { return self.loadedMemberCount > 0 && !self.hasPendingLoads; }
- (BOOL)canCopyToFontBook { return self.canCopyFonts; }

- (void)copyFontsToPasteboard {
    if (!self.canCopyFonts) return;
    NSMutableArray *choices = [NSMutableArray arrayWithCapacity:self.samples.count];
    for (GACollectionSample *sample in self.samples) [choices addObject:sample.choice];
    GACopyFontChoices(choices);
}

- (void)addFilesToCopy:(GAFontBookCopy *)copy {
    for (GACollectionSample *sample in self.samples)
        [copy addFile:sample.choice.url reference:sample.choice.fileReference];
}

#pragma mark - Opening settings

- (void)saveOpeningSettings {
    [self saveOpeningLayoutForKey:GACollectionDefaultsKey snapshot:^(GACollectionWindowController *owner) {
        NSMutableDictionary *settings = [owner layoutSettings];
        settings[@"windowSize"] = NSStringFromSize(owner.windowedSize);
        settings[@"sidebarWidth"] = @(owner.sidebar.expandedWidth);
        return settings;
    }];
}

+ (void)restoreOpeningSettings {
    [self restoreOpeningLayoutForKey:GACollectionDefaultsKey];
}

#pragma mark - Zoom

- (BOOL)stepZoom:(GAZoomTarget)target increasing:(BOOL)increasing apply:(BOOL)apply {
    return target == GAZoomPreview && [self resizeToDepth:GASteppedZoom(self.depth, increasing) apply:apply];
}

- (void)resetZoom { [self resizeToDepth:GADefaultPreviewDepth apply:YES]; }

- (void)magnify:(GAMagnificationGestureRecognizer *)pinch {
    if (!GAGestureIsUpdating(pinch)) return;
    [self resizeToDepth:self.depth * [pinch consumeScaleWithTrackpadSensitivity:0.8] apply:YES];
}

- (BOOL)resizeToDepth:(CGFloat)depth apply:(BOOL)apply {
    depth = GACollectionDepth(depth);
    CGFloat previous = self.depth;
    if (fabs(depth - previous) < 1e-9) return NO;
    if (!apply) return YES;
    if (self.displaySamples.count) [self noteBrowsing];
    self.depth = depth;
    if (round(previous) == round(depth)) {
        // The point-size cap can change before the available area rounds up.
        if (self.fits[@(round(depth))]) [self showCurrentFitRefreshingText:NO];
    } else {
        GAPreserveScrollPosition(self.scroll, ^{
            [self updateItemSizeForViewport:self.scroll.contentSize];
        });
    }
    return YES;
}

#pragma mark - Preview appearance

- (void)updatePreviewBackground {
    self.previewContainer.previewColors = self.previewColors;
    [self.scroll applyPreviewColors:self.previewColors];
    self.list.backgroundColors = @[[self.previewColors colorForRole:GAPreviewColorBackground]];
    self.toolbarLine.needsDisplay = YES;
}

- (void)previewColorsDidChange {
    [self updatePreviewBackground];
    self.list.backgroundView.needsDisplay = YES;
    for (GACollectionPreviewItem *item in self.list.visibleItems) [item refreshColors:self.previewColors];
}

- (void)previewBackgroundDidChange {
    [self updatePreviewBackground];
    // Only the reference paints an opaque background over the scrolling rows.
    if (self.pinnedSample) {
        NSIndexPath *path = [NSIndexPath indexPathForItem:[self oppositeIndex:0] inSection:0];
        [self.list itemAtIndexPath:path].view.needsDisplay = YES;
    }
}

#pragma mark - Text layout

- (CGFloat)maximumPointSize {
    return self.depth * 0.6;
}

// Return whether the shared point size needs to be measured again.
- (BOOL)updateTextStyle {
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
    paragraph.alignment = self.textAlignment;
    NSDictionary *style = GAPreviewTextStyle(paragraph, self.textDecorations);
    if ([style isEqualToDictionary:self.sampleStyle]) return NO;
    self.sampleStyle = style;

    // Center and right alignment can shift the usage bounds without changing line breaks.
    // Justification can wrap differently. Legacy .notdef attachments also measure the stroke.
    NSMutableParagraphStyle *fitParagraph = [NSMutableParagraphStyle new];
    fitParagraph.alignment = self.textAlignment == NSTextAlignmentJustified ? NSTextAlignmentJustified : NSTextAlignmentLeft;
    GATextDecorations fitDecorations = 0;
    if (!@available(macOS 15.0, *)) fitDecorations = self.textDecorations & GATextDecorationOutline;
    NSDictionary *fitStyle = GAPreviewTextStyle(fitParagraph, fitDecorations);
    if ([fitStyle isEqualToDictionary:self.measure.sampleStyle]) return NO;
    self.measure.sampleStyle = fitStyle;
    self.switchFit.measurement = nil;
    return YES;
}

- (void)textStyleDidChange {
    if ([self updateTextStyle]) [self fitText];
    else [self updateVisibleItemsRefreshingText:YES];
}

- (BOOL)supportsTextLayout { return YES; }

- (void)toggleWritingDirection:(id)sender {
    if (self.displaySamples.count) [self noteBrowsing];
    [self endComparison];
    GACollectionAnchor anchor = self.readingAnchor;
    [self relayoutRowsRotating:YES countChanged:NO selected:self.selectedSample];
    [self restoreReadingPosition:anchor.position atFraction:anchor.fraction];
    [self updateToolbarAppearance];
}

#pragma mark - Collection identity

- (GAFontCollection *)savedCollection { return self.collection.name ? self.collection : nil; }

- (void)attachCollection:(GAFontCollection *)collection rows:(NSArray<GACollectionSample *> *)samples {
    if (!collection || collection.deleted) collection = [[GAFontCollection alloc] initWithSamples:samples];
    if (self.collection == collection) return;
    [self.collection removeWindow:self];
    // View-only unpins and scroll anchors belong to one visit to a collection.
    if (_viewSession) [self.history removeAllActionsWithTarget:_viewSession];
    self.viewSession = [NSObject new];
    self.importSequence++;
    self.collection = collection;
    [collection.windows addObject:self];
    self.needsSavedPreview = self.needsMemberRefresh = self.adoptIncomingPin = NO;
}

- (void)useSavedCollection:(GAFontCollection *)collection rows:(NSArray<GACollectionSample *> *)samples {
    [self attachCollection:collection rows:samples];
    // A family or folder is only a suggested name, never a save destination.
    NSString *title = self.collection.name ?: self.sourceName;
    self.sidebar.toolbarInputPlaceholder = title ?: GAInputPlaceholder();
    if (!title) title = self.duplicateTitle;
    if (!title && samples.count) {
        title = [NSString localizedStringWithFormat:
            NSLocalizedString(@"%@ (%lu)", @"First font and item count of an unnamed collection"),
            samples.firstObject.choice.title, (unsigned long)samples.count];
    }
    self.window.title = title ?: NSLocalizedString(@"Collections", @"Font collection window");
}

// Naming and rejoining both give this list a sidebar entry. Redoing its
// departure would just navigate between saved collections.
- (void)discardTemporaryDeparture {
    [self.history removeAllActionsWithTarget:self.collection];
}

- (GAFontCollection *)nameTemporaryCollection:(NSString *)name snapshot:(NSDictionary *)snapshot {
    [self.inputEditor breakUndoCoalescing];
    [self discardTemporaryDeparture];
    [self.collection nameTemporaryCollection:name snapshot:snapshot];
    [self useSavedCollection:self.collection rows:self.samples];
    [self syncSidebarSelection];
    return self.collection;
}

// Keep each row, its measurements, the pin and the reading position in place.
// A delayed rejoin may also pick up a recovered file or a more recent order.
- (void)adoptCollection:(GAFontCollection *)collection {
    BOOL needsRefresh = self.needsMemberRefresh || collection.name != nil;
    [collection rebindRows:self.samples];
    if (collection.name) [self useSavedCollection:collection rows:self.samples];
    else {
        [self attachCollection:collection rows:self.samples];
        self.sidebar.toolbarInputPlaceholder = GAInputPlaceholder();
    }
    if (needsRefresh) [self refreshCollectionMembersAdopting:NO];
    [self syncSidebarSelection];
}

- (void)rejoinRestoredCollection {
    GAFontCollection *source = self.collection.restoredSource;
    if (!source || self.hasPendingLoads || self.pendingNaming || self.loadDeferrals ||
        self.inputEditor.hasMarkedText) return;
    [self discardTemporaryDeparture];
    [self adoptCollection:source];
}

// Bind foreground additions before the old collection disappears. A pending
// switch and its followers still belong to their own prospective destination.
- (void)leaveDeletedCollectionFor:(GAFontCollection *)temporary {
    for (GACollectionLoad *load in self.loads) {
        if (load.destination) continue;
        if (load.savedCollection) break;
        load.destination = self.collection;
    }
    [self adoptCollection:temporary];
}

- (void)detachSavedCollection {
    GAFontCollection *temporary = [GAFontCollection new];
    [temporary detachFrom:self.collection inheritingEdits:YES];
    [self leaveDeletedCollectionFor:temporary];
}

- (GACollectionDeletionTransition)deletionTransitionForCollections:(NSArray<GAFontCollection *> *)targets {
    GAFontCollection *source = self.savedCollection;
    if (!source || ![targets containsObject:source]) return nil;
    GACollectionDeparture *departure = [GACollectionDeparture new];
    departure.temporary = [GAFontCollection new];
    if (!_departures) _departures = NSHashTable.weakObjectsHashTable;
    __weak typeof(self) weakSelf = self;
    return ^(BOOL removing) {
        GACollectionWindowController *window = weakSelf;
        GAFontCollection *temporary = departure.temporary;
        if (!window || temporary.name) return;
        if (removing) {
            if (temporary.undoStep || [window firstAdditionTo:temporary]) return;
            [temporary detachFrom:source inheritingEdits:NO];
            if (window.collection == source) [window leaveDeletedCollectionFor:temporary];
            else if (departure.returnToList) departure.returnToList();
            if (window.collection == temporary) [window.departures addObject:departure];
        } else if ([window.departures containsObject:departure]) {
            if (window.collection != temporary && departure.returnToList) departure.returnToList();
            // Keep the private redo stack for Redo Delete, even after switching away.
            departure.returnToList = [window viewRestorationReturningTo:temporary];
            [window.departures removeObject:departure];
            [temporary awaitRestorationOf:source];
            [window rejoinRestoredCollection];
        }
    };
}

#pragma mark - Naming and saving

- (BOOL)canSaveCollection {
    return (self.savedCollection || self.samples.count) && self.latestSwitchIndex == NSNotFound &&
        !self.pendingNaming && !self.draggedSample && !self.needsMemberRefresh && !self.inputEditor.hasMarkedText;
}

- (BOOL)busyWithCollection {
    return self.hasPendingLoads || self.loadDeferrals || self.sidebarTransition || self.sidebar.renamingName;
}

// A queued switch blocks saving. Undo and redo can replace the collection immediately.
- (BOOL)canNameCollectionInSession:(NSObject *)session {
    return self.viewSession == session && !self.savedCollection && self.canSaveCollection;
}

- (void)finishPendingNaming:(BOOL)proceed {
    void (^pending)(BOOL) = self.pendingNaming;
    if (!pending) return;
    self.pendingNaming = nil;
    pending(proceed);
}

- (void)beginSavingWithName:(NSString *)name completion:(void (^)(NSString *))save {
    __weak typeof(self) weakSelf = self;
    NSObject *session = self.viewSession;
    if (self.sidebarTransition) {
        if (self.sidebar.inputField.currentEditor && ![self.window makeFirstResponder:nil]) return;
        self.pendingNaming = ^(BOOL proceed) {
            if (proceed && [weakSelf canNameCollectionInSession:session])
                [weakSelf beginSavingWithName:name completion:save];
        };
        return;
    }
    if (![self focusList]) return;
    if (self.sidebarHidden) [self toggleSidebar];
    if (self.sidebarHidden) return;
    self.loadDeferrals++;
    void (^begin)(BOOL) = ^(BOOL proceed) {
        GACollectionWindowController *owner = weakSelf;
        if (!proceed || ![owner canNameCollectionInSession:session]) {
            [owner resumeFontLoads];
            return;
        }
        [owner.sidebar beginSavingWithName:name count:owner.samples.count completion:^(NSString *chosen) {
            if (chosen && [weakSelf canNameCollectionInSession:session]) save(chosen);
            [weakSelf syncSidebarSelection];
            [weakSelf resumeFontLoads];
        }];
    };
    if (self.sidebarTransition) self.pendingNaming = begin;
    else begin(YES);
}

- (void)savePreview {
    [self.inputEditor breakUndoCoalescing];
    [self refreshFileLocations];
    GAFontCollectionMember *pin = [self.samples containsObject:self.pinnedSample] ? self.pinnedSample.member : nil;
    [self.savedCollection savePreview:self.previewSettings pin:pin from:self];
}

- (void)receiveSavedPreview {
    if (self.loadDeferrals) {
        self.needsSavedPreview = YES;
        return;
    }
    GACollectionSample *pin = [self sampleForMember:self.savedCollection.savedPin inRows:self.samples];
    [self applySavedPreview:self.savedCollection.snapshot pin:pin];
}

- (NSMutableDictionary *)layoutSettings {
    NSMutableDictionary *settings = [self textSettingsForVertical:self.vertical];
    settings[@"depth"] = @(self.depth);
    return settings;
}

- (NSMutableDictionary *)previewSettings {
    NSMutableDictionary *settings = [self layoutSettings];
    settings[@"text"] = self.inputText;
    return settings;
}

- (NSMutableDictionary *)snapshotForName:(NSString *)name {
    NSMutableDictionary *snapshot = [self previewSettings];
    if (self.hasNumberedTitle && [name isEqualToString:self.window.title])
        snapshot[@"numberedTitle"] = @YES;
    [self refreshFileLocations];
    snapshot[@"fonts"] = self.collection.memberReferences;
    if (self.pinnedSample) {
        NSUInteger index = [self.collection.members indexOfObjectIdenticalTo:self.pinnedSample.member];
        if (index != NSNotFound) snapshot[@"pinnedIndex"] = @(index);
    }
    return snapshot;
}

#pragma mark - File locations and source labels

- (void)refreshSourceLabels {
    [GACollectionSample updateSourceLabels:self.displaySamples];
    [self updateVisibleItemsRefreshingText:YES];
}

// The resolved URL is shared, but each window formats its own source labels.
- (BOOL)refreshFileLocationsInRows:(NSArray *)rows {
    if (![GAFontCollection refreshFileLocations:rows]) return NO;
    for (GACollectionWindowController *window in self.collection.windows)
        if (window != self) [window refreshSourceLabels];
    return YES;
}

- (void)refreshFileLocations {
    if ([self refreshFileLocationsInRows:self.displaySamples]) [self refreshSourceLabels];
}

#pragma mark - Selection and pinning

// Model order is stable across orientations. Only the physical columns reverse.
- (NSUInteger)oppositeIndex:(NSUInteger)index {
    return self.vertical && index < self.displaySamples.count ? self.displaySamples.count - 1 - index : index;
}

- (NSUInteger)selectedSample {
    return [self oppositeIndex:self.list.selectionIndexes.firstIndex];
}

- (GACollectionSample *)selectedRow {
    NSUInteger index = self.selectedSample;
    return index < self.displaySamples.count ? self.displaySamples[index] : nil;
}

// A path may now hold a different file. Prefer the live file identity for
// in-memory matches, keeping the saved path format for reopening collections.
static BOOL GASameCollectionFile(GAFontChoice *a, GAFontChoice *b) {
    if (a.fileReference && b.fileReference) return [a.fileReference isEqual:b.fileReference];
    return [a.url.path isEqual:b.url.path];
}

static BOOL GASameCollectionChoice(GAFontChoice *a, GAFontChoice *b) {
    return GASameCollectionFile(a, b) &&
           [a.reference[@"face"] isEqual:b.reference[@"face"]] &&
           [a.reference[@"axes"] isEqual:b.reference[@"axes"]];
}

// Returning to a collection restores the original occurrence even when
// another copy precedes it.
static GACollectionSample *GAMatchingPin(GACollectionSample *pin, NSArray *incoming) {
    if (!pin) return nil;
    GACollectionSample *match;
    for (GACollectionSample *row in incoming) {
        if (row.member == pin.member) return row;
        if (!match && GASameCollectionChoice(row.choice, pin.choice)) match = row;
    }
    return match;
}

// Only an exact row belongs to the collection. A carried pin can coexist with
// an explicit Shift-copy of the same face and instance.
static NSArray *GARowsForDisplay(NSArray *samples, GACollectionSample *pin) {
    if (!pin) return samples;
    NSUInteger index = [samples indexOfObjectIdenticalTo:pin];
    if (index == 0) return samples;
    NSMutableArray *rows = samples.mutableCopy;
    if (index != NSNotFound) [rows removeObjectAtIndex:index];
    [rows insertObject:pin atIndex:0];
    return rows;
}

- (GACollectionPin)pinForSample:(GACollectionSample *)sample {
    if (sample != self.pinnedSample) return GACollectionPinNone;
    // Only a reference carried over from another collection adds a display row.
    return self.displaySamples.count > self.samples.count ? GACollectionPinTemporary : GACollectionPinMember;
}

- (void)reloadDisplayKeepingComparison:(BOOL)keep pathsChanged:(BOOL)pathsChanged {
    if (!keep) [self endComparison];
    self.list.selectionIndexes = NSIndexSet.indexSet;
    NSArray *previous = self.displaySamples;
    self.displaySamples = GARowsForDisplay(self.samples, self.pinnedSample);
    // Reordering the same rows doesn't change their labels or common size.
    BOOL reordered = previous == self.displaySamples || (previous.count == self.displaySamples.count &&
        [[NSSet setWithArray:previous] isEqualToSet:[NSSet setWithArray:self.displaySamples]]);
    if (!reordered || pathsChanged) [GACollectionSample updateSourceLabels:self.displaySamples];
    [self updateColumnInset:self.scroll.contentSize.width];
    [self.list reloadData];
    [self updateToolbarClearance];
    self.list.backgroundView.needsDisplay = YES;
    if (!reordered) [self fitText];
    [self updateItemSizeForViewport:self.scroll.contentSize];
}

- (void)selectSample:(GACollectionSample *)selection restoringPosition:(CGFloat)position {
    NSIndexPath *path = [self.list pathForSample:selection];
    if (path) self.list.selectionIndexPaths = [NSSet setWithObject:path];
    if (isfinite(position)) {
        [self restoreReadingPosition:position atFraction:0.5];
    } else if (path && selection != self.pinnedSample) {
        [self revealSelection];
    }
}

#pragma mark - Reference comparison

- (void)showReferenceInItem:(GACollectionPreviewItem *)item {
    if (item.representedObject == self.comparisonSample) return;
    [item showReference:self.comparisonSample text:self.inputText pointSize:self.pointSize
          atSourceIndex:self.comparisonIndex];
}

- (NSIndexPath *)previewAtPoint:(NSPoint)point sourceIndex:(NSUInteger *)sourceIndex {
    if (sourceIndex) *sourceIndex = NSNotFound;
    if (!NSPointInRect(point, self.visibleContent)) return nil;
    NSIndexPath *path = [self.list indexPathForItemAtPoint:point];
    if (!path || !sourceIndex || !self.inputText.length) return path;
    GACollectionPreviewItem *item = (id)[self.list itemAtIndexPath:path];
    if (!item) return nil;
    NSPoint local = [item.view convertPoint:point fromView:self.list];
    *sourceIndex = [item sourceIndexAtPoint:local text:self.inputText];
    return path;
}

- (void)compareAtPoint:(NSPoint)point {
    if (self.draggedSample || self.comparisonSample) return;
    NSUInteger sourceIndex;
    NSIndexPath *path = [self previewAtPoint:point sourceIndex:&sourceIndex];
    if (!path) return;
    // A pending addition should respect this position even after Space is released.
    [self noteBrowsing];
    // Keep the exact occurrence under the pointer even if it scrolls out of view.
    self.comparisonSample = self.pinnedSample ?: [self.list sampleAtPath:path];
    self.comparisonIndex = sourceIndex;
    // Include the row beneath the pin. Scrolling can expose it without reuse.
    for (GACollectionPreviewItem *item in self.list.visibleItems) [self showReferenceInItem:item];
}

- (void)endComparison {
    if (!self.comparisonSample) return;
    self.comparisonSample = nil;
    for (GACollectionPreviewItem *item in self.list.visibleItems) [item hideReference];
}

#pragma mark - Pin changes

- (void)pinSample:(NSMenuItem *)item {
    GACollectionSample *sample = item.representedObject;
    if (self.needsMemberRefresh || ![self.displaySamples containsObject:sample]) return;
    // A context click can leave the input editor focused. Let Space work
    // immediately after pinning without also moving focus on unpin.
    if (sample != self.pinnedSample && ![self focusList]) return;
    [self noteBrowsing];
    if (sample == self.pinnedSample) {
        GACollectionSample *selection = self.selectedRow;
        if (selection == sample) selection = nil;
        if ([self pinForSample:sample] == GACollectionPinTemporary) {
            [self removeSample:sample selecting:selection];
            return;
        }
        [self recordCollectionChange:GACollectionChangeUnpin];
        CGFloat position = [self positionAfterUnpinning:[self readingPositionAtFraction:0.5]];
        self.pinnedSample = nil;
        self.positionBeforePin = nil;
        [self reloadDisplayKeepingComparison:NO pathsChanged:NO];
        [self selectSample:selection restoringPosition:position];
        return;
    }
    // Replacing a carried reference also removes it from this window.
    if (self.pinnedSample && [self pinForSample:self.pinnedSample] == GACollectionPinTemporary)
        [self recordCollectionChange:GACollectionChangeUnpin];
    CGFloat position = [self readingPositionAtFraction:0.5];
    CGFloat unpinned = [self positionAfterUnpinning:position];
    GACollectionSample *anchor = [self sampleAtReadingPosition:position];
    self.pinnedSample = sample;
    [self reloadDisplayKeepingComparison:NO pathsChanged:NO];
    if (anchor && anchor != sample)
        [self restoreReadingPosition:[self positionForSample:anchor previousPosition:position] atFraction:0.5];
    else [self.list layoutSubtreeIfNeeded];
    self.positionBeforePin = @(unpinned);
}

- (CGFloat)positionAfterUnpinning:(CGFloat)position {
    if (self.positionBeforePin) return self.positionBeforePin.doubleValue;
    // Returning the pin to its original slot shifts only the rows before it.
    if (self.pinnedSample) {
        NSUInteger slot = [self.samples indexOfObjectIdenticalTo:self.pinnedSample];
        if (slot == NSNotFound || floor(position) <= slot) position -= 1;
    }
    return position;
}

// An import and its undo/redo can swap the row behind the same visible pin.
// Only transfer references to that exact occurrence, never to another copy.
- (void)replacePinWithSample:(GACollectionSample *)row {
    GACollectionSample *pin = self.pinnedSample;
    if (pin && row && pin != row) {
        if (self.comparisonSample == pin) self.comparisonSample = row;
        for (GACollectionLoad *pending in self.loads)
            if (!pending.destination) [pending.insertion replacePin:pin withSample:row];
    }
    self.pinnedSample = row;
}

#pragma mark - Collection membership

- (void)loadSamples:(NSArray *)samples keepingComparison:(BOOL)keep matchingPinIn:(NSArray *)incoming {
    self.positionBeforePin = nil;
    self.samples = samples;
    // Resolve old and incoming rows together at commit time, including a
    // reference carried from another collection and rows retained only by undo.
    GACollectionSample *pin = self.pinnedSample;
    BOOL carried = pin && ![samples containsObject:pin];
    BOOL moved = [self refreshFileLocationsInRows:carried
        ? [samples arrayByAddingObject:pin] : samples];
    // A regular import can adopt a temporary reference. Reordering, copying
    // and restoring a snapshot preserve the distinction between identical rows.
    if (carried && incoming.count) {
        GACollectionSample *match = GAMatchingPin(pin, incoming);
        if (match) [self replacePinWithSample:match];
    }
    [self reloadDisplayKeepingComparison:keep pathsChanged:moved];
    [self syncSidebarSelection];
}

- (void)duplicateRowsFrom:(GACollectionWindowController *)source {
    // Share immutable choices only. A repeated choice can be pinned at any occurrence.
    NSMutableArray *rows = [NSMutableArray arrayWithCapacity:source.samples.count];
    for (GACollectionSample *sample in source.samples) {
        GACollectionSample *row = [[GACollectionSample alloc] initWithChoice:sample.choice];
        [rows addObject:row];
        if (sample == source.pinnedSample) self.pinnedSample = row;
    }
    // A carried reference stays outside the saved order, even when it is the only row.
    if (source.pinnedSample && !self.pinnedSample)
        self.pinnedSample = [[GACollectionSample alloc] initWithChoice:source.pinnedSample.choice];
    [self useSavedCollection:nil rows:rows];
    [self loadSamples:rows keepingComparison:NO matchingPinIn:nil];
    [self restoreReadingPosition:[source readingPositionAtFraction:0] atFraction:0];
}

- (GACollectionSample *)sampleForMember:(GAFontCollectionMember *)member inRows:(NSArray<GACollectionSample *> *)rows {
    if (member) for (GACollectionSample *sample in rows)
        if (sample.member == member) return sample;
    return nil;
}

- (void)openSamples:(NSArray *)samples savedCollection:(GAFontCollection *)collection restorePin:(BOOL)restore {
    // Only the first load adopts the new samples' member identities.
    NSArray *reusableRows = self.switchFit.rows ?: (collection.members ? nil : samples);
    [collection loadIfNeeded:samples];
    [self useSavedCollection:collection rows:samples];
    samples = [self.collection rowsReusing:reusableRows];
    if (restore) self.pinnedSample = [self sampleForMember:collection.savedPin inRows:samples];
    [self loadSamples:samples keepingComparison:NO matchingPinIn:samples];
    [self revealFirstUnpinnedSample];
}

- (void)refreshCollectionMembersAdopting:(BOOL)adopt {
    if (self.loadDeferrals) {
        self.adoptIncomingPin |= adopt;
        self.needsMemberRefresh = YES;
        return;
    }
    [self.inputEditor breakUndoCoalescing];
    CGFloat position = [self readingPositionAtFraction:0.5];
    GACollectionSample *anchor = [self sampleAtReadingPosition:position];
    GACollectionSample *selection = self.selectedRow;
    NSArray *rows = [self.collection rowsReusing:self.samples];
    if ([rows isEqual:self.samples]) return;
    GACollectionSample *pin = self.pinnedSample;
    if (pin && ![rows containsObject:pin]) {
        NSUInteger oldIndex = [self.samples indexOfObjectIdenticalTo:pin];
        // A normal addition can adopt a temporary pin, while an explicit
        // copy keeps both occurrences. Never transfer to a surviving sibling.
        if (oldIndex != NSNotFound) {
            NSUInteger index = GACollectionReplacementIndex(self.samples, oldIndex, rows,
                ^BOOL(GACollectionSample *a, GACollectionSample *b) { return GASameCollectionChoice(a.choice, b.choice); });
            GACollectionSample *replacement = index == NSNotFound ? nil : rows[index];
            [self replacePinWithSample:[self.samples containsObject:replacement] ? nil : replacement];
        } else if (adopt) {
            NSSet *old = [NSSet setWithArray:self.samples];
            for (GACollectionSample *row in rows) {
                if (![old containsObject:row] && GASameCollectionChoice(pin.choice, row.choice)) {
                    [self replacePinWithSample:row];
                    break;
                }
            }
        }
        if (selection == pin) selection = self.pinnedSample;
    }
    [self loadSamples:rows keepingComparison:NO matchingPinIn:nil];
    if (anchor) position = [self positionForSample:anchor previousPosition:position];
    [self selectSample:selection restoringPosition:position];
}

#pragma mark - Undo and redo

- (NSUndoManager *)windowWillReturnUndoManager:(NSWindow *)window { return self.history; }

- (GACollectionDeparture *)departureForCollection:(GAFontCollection *)collection {
    for (GACollectionDeparture *departure in self.departures)
        if (departure.temporary == collection && !collection.name) return departure;
    return nil;
}

// A departure is not a separate undo step. Its edits stay in chronological
// order with the visible collection, the window’s text edits and deletions.
- (GAFontCollection *)collectionForUndo:(BOOL)undo afterOrder:(NSUInteger)order {
    GAFontCollection *latest = self.collection;
    NSUInteger latestOrder = (undo ? latest.undoStep : latest.redoStep).order;
    for (GACollectionDeparture *departure in self.departures) {
        GAFontCollection *list = departure.temporary;
        if (list.name || list == latest) continue;
        NSUInteger candidate = (undo ? list.undoStep : list.redoStep).order;
        if (candidate > latestOrder) {
            latest = list;
            latestOrder = candidate;
        }
    }
    return latestOrder > order ? latest : nil;
}

- (void)replayMembershipIn:(GAFontCollection *)collection undo:(BOOL)undo {
    if (collection != self.collection) {
        dispatch_block_t restore = [self departureForCollection:collection].returnToList;
        if (restore) restore();
    }
    [collection replayUndo:undo];
}

// Shared membership and private viewing choices have different lifetimes.
// Restore the user's own reading position, never the other window's pin or scroll.
- (dispatch_block_t)restoreViewForChange:(GACollectionChange)change originatingHere:(BOOL)local {
    [self.inputEditor breakUndoCoalescing];
    NSArray *rows = self.samples;
    GACollectionSample *pin = self.pinnedSample;
    BOOL dragging = local && self.draggedSample != nil;
    GACollectionSample *selection = dragging && self.draggedSample != pin ? self.draggedSample : self.selectedRow;
    CGFloat position = dragging ? self.dragStartPosition : [self readingPositionAtFraction:0.5];
    GACollectionSample *anchor = [self sampleAtReadingPosition:position];
    __weak typeof(self) weakSelf = self;
    return ^{
        GACollectionWindowController *window = weakSelf;
        if (window.loadDeferrals) {
            window.needsMemberRefresh = YES;
            return;
        }
        GACollectionSample *current = window.pinnedSample;
        GACollectionSample *survivor = [window sampleForMember:current.member inRows:rows];
        if (local && change == GACollectionChangePlacePin) window.pinnedSample = pin;
        else if (survivor) [window replacePinWithSample:survivor];
        else if (current && [window.samples containsObject:current] && ![rows containsObject:current]) {
            [window replacePinWithSample:GASameCollectionChoice(pin.choice, current.choice) ? pin : nil];
        } else if (pin && [rows containsObject:pin] && ![window.samples containsObject:pin] &&
                   (!current || (![window.samples containsObject:current] && GASameCollectionChoice(pin.choice, current.choice)))) {
            [window replacePinWithSample:pin];
        }
        [window loadSamples:[window.collection rowsReusing:rows] keepingComparison:NO matchingPinIn:nil];
        CGFloat restored = anchor && window.pinnedSample != pin
            ? [window positionForSample:anchor previousPosition:position] : position;
        [window selectSample:selection restoringPosition:restored];
    };
}

// The pin takes the first place in the display order.
- (NSUInteger)firstUnpinnedIndex {
    return self.pinnedSample ? 1 : 0;
}

- (void)revealFirstUnpinnedSample {
    // Revealing the always-visible pin would leave the previous preview scrolled.
    NSUInteger first = self.firstUnpinnedIndex;
    if (first >= self.displaySamples.count) return;
    self.list.selectionIndexes = [NSIndexSet indexSetWithIndex:[self oppositeIndex:first]];
    [self restoreReadingPosition:first atFraction:0];
}

- (void)recordCollectionChange:(GACollectionChange)change {
    if (change == GACollectionChangeUnpin) [self recordViewChange:change target:self.viewSession inHistory:self.history];
    else [self.collection recordChange:change inSession:self.viewSession];
}

// Navigation is not a collection edit. Keep one way back to a temporary collection
// that has no sidebar entry. Its inverse captures the then-current destination.
- (void)recordTemporaryDeparture {
    if (self.savedCollection) return;
    GACollectionDeparture *departure = [self departureForCollection:self.collection];
    if (departure) {
        departure.returnToList = [self viewRestorationReturningTo:self.collection];
        return;
    }
    GACollectionHistory *history = self.history;
    if (!self.samples.count || self.collection.restoredSource) {
        // An earlier return may still have a redo to the old destination.
        [self discardTemporaryDeparture];
        GACollectionLoad *first = [self firstAdditionTo:self.collection];
        if (!first) return;
        // Reserve the departure order without changing either live undo stack.
        history = [GACollectionHistory new];
        first.pendingReturn = history;
    }
    [self recordViewChange:GACollectionChangeSwitch target:self.collection inHistory:history];
}

- (dispatch_block_t)viewRestorationReturningTo:(GAFontCollection *)collection {
    NSArray *rows = self.samples;
    NSString *temporaryTitle = collection && [self departureForCollection:collection] ? self.window.title : nil;
    GAFontCollectionMember *selection = self.selectedRow.member;
    GACollectionSample *pin = self.pinnedSample;
    GAFontCollectionMember *pinnedMember = pin.member;
    NSNumber *positionBeforePin = self.positionBeforePin;
    CGFloat position = [self readingPositionAtFraction:0.5];
    [self.inputEditor breakUndoCoalescing];
    __weak typeof(self) weakSelf = self;
    return ^{
        GACollectionWindowController *target = weakSelf;
        [target noteBrowsing];
        if (collection) {
            [target leaveLoadsBeforeIndex:target.loads.count];
            [target useSavedCollection:collection rows:rows];
            if (temporaryTitle && !collection.name) target.window.title = temporaryTitle;
        }
        NSArray *samples = [target.collection rowsReusing:rows];
        GACollectionSample *restored = [target sampleForMember:pinnedMember inRows:samples];
        target.pinnedSample = restored ?: ([rows containsObject:pin] ? nil : pin);
        [target loadSamples:samples keepingComparison:NO matchingPinIn:nil];
        [target selectSample:[target sampleForMember:selection inRows:target.displaySamples] restoringPosition:position];
        target.positionBeforePin = positionBeforePin;
    };
}

- (void)recordViewChange:(GACollectionChange)change target:(id)undoTarget inHistory:(GACollectionHistory *)history {
    dispatch_block_t restore = [self viewRestorationReturningTo:change == GACollectionChangeSwitch ? self.collection : nil];
    __weak typeof(self) weakSelf = self;
    __weak GACollectionHistory *weakHistory = history;
    GARecordHistoryAction(history, GACollectionChangeName(change), undoTarget, ^(id sender) {
        [weakSelf recordViewChange:change target:sender inHistory:weakHistory];
        restore();
    });
}

#pragma mark - Insertion and deletion

- (GACollectionInsertion *)dropInsertion {
    if (!self.dropBefore) return nil;
    return [self insertionAtRow:[self.displaySamples indexOfObjectIdenticalTo:self.dropBefore] pasteAfter:NO];
}

- (GACollectionInsertion *)insertionAtRow:(NSUInteger)row pasteAfter:(BOOL)pasteAfter {
    return [[GACollectionInsertion alloc] initAtRow:row inDisplay:self.displaySamples
                                            pinned:self.pinnedSample pasteAfter:pasteAfter];
}

- (void)insertLoadedSamples:(GACollectionLoad *)load {
    GAFontCollection *collection = load.destination ?: self.collection;
    BOOL adopt = load.change == GACollectionChangeAddFonts;
    NSArray *rows = load.destination ? [collection rowsReusing:nil] : self.samples;
    NSArray *samples = [load insertingInto:rows pending:self.loads
                         currentCollection:self.collection pinned:self.pinnedSample.member];
    [collection recordChange:load.change inSession:load.destination ? nil : self.viewSession];
    if (load.destination) {
        // The user may already be back on this collection. Refresh it like any
        // other viewer, without revealing rows from a previous visit.
        [GAFontCollection refreshFileLocations:samples];
        [collection commitRows:samples from:nil adopting:adopt];
        return;
    }
    NSArray<GACollectionSample *> *added = load.samples;
    CGFloat position = [self readingPositionAtFraction:0.5];
    GACollectionSample *previous = self.selectedRow;
    BOOL selectedPin = previous && previous == self.pinnedSample;
    // Follow the same occurrence after browsing or while holding Space,
    // even when the new rows are inserted ahead of it.
    BOOL comparing = self.comparisonSample != nil;
    BOOL preserve = load.preservePosition || comparing;
    GACollectionSample *anchor = preserve ? [self sampleAtReadingPosition:position] : nil;
    // Explicit copies keep their own slot even beside an identical temporary pin.
    [self loadSamples:samples keepingComparison:comparing matchingPinIn:adopt ? added : nil];
    [collection commitRows:self.samples from:self adopting:adopt];
    if (selectedPin) previous = self.pinnedSample;
    if (preserve) {
        if (anchor) position = [self positionForSample:anchor previousPosition:position];
        [self selectSample:previous restoringPosition:position];
        return;
    }
    // Matching a temporary pin can absorb one of the new rows.
    GACollectionSample *first = added.firstObject;
    if (first == self.pinnedSample) first = added.count > 1 ? added[1] : nil;
    if (first && !NSIsEmptyRect(self.viewport)) position = NAN;
    [self selectSample:first ?: previous restoringPosition:position];
}

- (GACollectionSample *)removeSample:(GACollectionSample *)sample forKeyEvent:(NSEvent *)event {
    if (self.needsMemberRefresh) return nil;
    NSUInteger row = [self.displaySamples indexOfObjectIdenticalTo:sample];
    if (row == NSNotFound) return nil;
    [self noteBrowsing];
    // Follow reading order, skipping the pinned reference even at the end.
    GACollectionSample *previous = row > self.firstUnpinnedIndex ? self.displaySamples[row - 1] : nil;
    GACollectionSample *next = row + 1 < self.displaySamples.count ? self.displaySamples[row + 1] : nil;
    // Forward Delete keeps the current row until it becomes the last one.
    if (self.sidebarHidden && event.keyCode == GAForwardDeleteKeyCode && next) {
        [self removeSample:next selecting:sample];
        return sample;
    }
    BOOL removingPin = sample == self.pinnedSample;
    // The fallback is selectable on a fresh press, never by auto-repeat.
    GACollectionSample *successor = event.keyCode == GADeleteKeyCode ? previous : next;
    [self removeSample:sample selecting:successor ?: (previous ?: next)];
    // Removing the pin preserves the reading position, even far from the first row.
    if (removingPin && next && !self.visibleSelection) self.list.selectionIndexes = NSIndexSet.indexSet;
    return successor;
}

- (void)removeSample:(GACollectionSample *)sample selecting:(GACollectionSample *)selection {
    if (self.draggedSample) [self finishReordering:NO];
    [self recordCollectionChange:[self pinForSample:sample] == GACollectionPinTemporary
        ? GACollectionChangeUnpin : GACollectionChangeRemoveFont];
    CGFloat position = NAN;
    if (sample == self.pinnedSample) {
        // The pin occupies display index zero regardless of its saved position.
        position = [self readingPositionAtFraction:0.5] - 1;
        self.pinnedSample = nil;
    }
    NSMutableArray *samples = self.samples.mutableCopy;
    [samples removeObjectIdenticalTo:sample];
    [self loadSamples:samples keepingComparison:NO matchingPinIn:nil];
    [self.collection commitRows:self.samples from:self adopting:NO];
    [self selectSample:selection restoringPosition:position];
}

#pragma mark - Browsing and opening fonts

- (void)noteBrowsing {
    // Only requests already waiting yield to the user's new position. A
    // programmatic reveal or layout pass never marks subsequent additions.
    for (GACollectionLoad *load in self.loads) load.preservePosition = YES;
}

- (void)selectPathForBrowsing:(NSIndexPath *)path {
    // A click, drag or Return confirms a target even when it hasn't changed.
    [self noteBrowsing];
    if (path && [self.list.selectionIndexPaths containsObject:path]) return;
    self.list.selectionIndexPaths = path ? [NSSet setWithObject:path] : NSSet.set;
}

- (NSRect)contentRectAtPath:(NSIndexPath *)path {
    NSCollectionViewLayoutAttributes *item = [self.flow layoutAttributesForItemAtIndexPath:path];
    return item ? [GACollectionPreviewItem contentRectForFrame:item.frame vertical:self.vertical] : NSZeroRect;
}

- (GACollectionSample *)visibleSelection {
    GACollectionSample *sample = self.selectedRow;
    if (!sample) return nil;
    NSIndexPath *path = self.list.selectionIndexPaths.anyObject;
    NSRect visible = sample == self.pinnedSample ? self.visibleContent : self.viewport;
    return NSIntersectsRect(visible, [self contentRectAtPath:path]) ? sample : nil;
}

- (void)openSampleAtPath:(NSIndexPath *)path hit:(GAGlyphLayoutRun *)hit {
    GACollectionSample *sample = [self.list sampleAtPath:path];
    if (!sample) return;
    [self selectPathForBrowsing:path];
    if (![sample.choice.currentURL.path isEqual:sample.choice.url.path]) [self refreshFileLocations];
    self.openChoice(sample.choice, self.inputText, hit);
}

- (void)revealSelection {
    NSIndexPath *path = self.list.selectionIndexPaths.anyObject;
    if (!path) return;
    [self.list layoutSubtreeIfNeeded];
    NSRect visible = self.viewport;
    if (NSIsEmptyRect(visible)) return;
    NSRect content = [self contentRectAtPath:path];
    if (NSIsEmptyRect(content)) return;
    // Stop as soon as the content fits, or fills the viewport at large zoom.
    CGFloat start = self.vertical ? NSMinX(content) - NSMinX(visible) : NSMinY(content) - NSMinY(visible);
    CGFloat end = self.vertical ? NSMaxX(content) - NSMaxX(visible) : NSMaxY(content) - NSMaxY(visible);
    if (start * end <= 0) return;
    CGFloat shift = fabs(start) < fabs(end) ? start : end;
    GAScrollByOffset(self.scroll, self.vertical, shift);
}

#pragma mark - Scrolling

- (void)clipBoundsDidChange:(NSNotification *)notification {
    self.positionBeforePin = nil;
    if (self.vertical) [self updateItemSizeForViewport:self.scroll.contentSize];
    // Edge scrolling can move rows beneath a stationary pointer.
    if (self.dragPreview && !self.landingAnimation) [self updateDragSlot];
    [self updateToolbarAppearance];
}

// Exclude the part of the preview that scrolls under the toolbar.
- (NSRect)visibleContent {
    if (!self.sidebarHidden) return self.list.visibleRect;
    return NSIntersectionRect(self.list.visibleRect, [self.list convertRect:self.window.contentLayoutRect fromView:nil]);
}

- (CGFloat)rowStep {
    return self.vertical ? self.flow.itemSize.width : self.flow.itemSize.height;
}

- (NSRect)viewport {
    return [self viewportInContent:self.visibleContent];
}

- (NSRect)viewportInContent:(NSRect)visible {
    if (!self.pinnedSample) return visible;
    // A large reference can cover the entire scrollable area.
    NSRect pin, remainder;
    NSDivideRect(visible, &pin, &remainder, self.rowStep, self.vertical ? NSMaxXEdge : NSMinYEdge);
    return remainder;
}

- (NSIndexSet *)fullyVisibleSamples {
    NSRect rect = self.viewport;
    NSMutableIndexSet *rows = [NSMutableIndexSet indexSet];
    for (NSCollectionViewLayoutAttributes *item in [self.flow layoutAttributesForElementsInRect:rect]) {
        NSRect content = [GACollectionPreviewItem contentRectForFrame:item.frame vertical:self.vertical];
        if (NSContainsRect(rect, content)) [rows addIndex:[self oppositeIndex:item.indexPath.item]];
    }
    return rows;
}

// AppKit reports live scrolling separately from layout and programmatic jumps.
- (void)didLiveScroll:(NSNotification *)notification {
    [self noteBrowsing];
}

// Also cover discrete wheel events, keyboard commands and drag scrolling.
- (void)noteScrollFromOrigin:(NSPoint)origin {
    if (!NSEqualPoints(origin, self.scroll.contentView.bounds.origin)) [self noteBrowsing];
}

// Group consecutive occurrences in display order. The pin never participates.
- (void)scrollToSourceForward:(BOOL)forward {
    NSArray<GACollectionSample *> *rows = self.displaySamples;
    NSUInteger first = self.firstUnpinnedIndex;
    if (first >= rows.count) return;
    NSRect visible = self.visibleContent;
    CGFloat position = [self readingPositionAtFraction:0 inContent:visible];
    if (!isfinite(position)) return;
    // Allow for pixel rounding at a boundary restored by the previous jump.
    CGFloat tolerance = 0.5 / self.rowStep;
    NSUInteger index = MIN(rows.count - 1, MAX((CGFloat)first, floor(position + tolerance)));
    // Skip a row only when its content has entirely passed the leading edge.
    if (index + 1 < rows.count) {
        NSIndexPath *path = [NSIndexPath indexPathForItem:[self oppositeIndex:index] inSection:0];
        NSRect content = [self contentRectAtPath:path];
        NSRect viewport = [self viewportInContent:visible];
        BOOL passed = self.vertical ? NSMinX(content) >= NSMaxX(viewport) : NSMaxY(content) <= NSMinY(viewport);
        if (!NSIsEmptyRect(content) && passed) index++;
    }
    BOOL clippedTail = NO;
    if (forward || (position > index + tolerance &&
                    [self readingPositionAtFraction:1 inContent:visible] >= rows.count - tolerance)) {
        GAFontChoice *current = rows[index].choice;
        NSUInteger next = index + 1;
        while (next < rows.count && GASameCollectionFile(rows[next].choice, current)) next++;
        if (forward) {
            if (next < rows.count) [self restoreReadingPosition:next atFraction:0];
            return;
        }
        // A short last group couldn't reach the leading edge. Go back to the
        // first row of the group still partly visible above it, not past it.
        clippedTail = next < rows.count;
    }
    // The preceding row belongs to this group unless we're already at its start.
    if (!clippedTail && index > first) index--;
    GAFontChoice *target = rows[index].choice;
    while (index > first && GASameCollectionFile(rows[index - 1].choice, target)) index--;
    [self restoreReadingPosition:index atFraction:0];
}

// Navigation moves the viewport without changing the implicit keyboard target.
- (BOOL)scrollForEvent:(NSEvent *)event fromPreview:(BOOL)preview {
    // With the sidebar open, Up/Down belong to saved collections and Left/Right
    // always browse files. Option continues to work along either axis.
    BOOL horizontalKey = GAIsHorizontalArrow(event), verticalKey = GAIsVerticalArrow(event);
    BOOL group = (horizontalKey || verticalKey) && GAModifiersAre(event.modifierFlags, NSEventModifierFlagOption);
    if (GAModifiersAre(event.modifierFlags, 0)) group = self.sidebarHidden && self.vertical ? verticalKey : horizontalKey;
    GAPreviewScrollCommand command = group ? (GAPreviewScrollCommand){0} : GAPreviewCommandForEvent(event);
    BOOL page = command.unit == GAScrollPage;
    if (!group && (command.unit == GAScrollNone || (!preview && !page))) return NO;
    if (!self.displaySamples.count || (command.unit == GAScrollColumn && !self.vertical) || NSIsEmptyRect(self.viewport))
        return YES;
    [self.scroll layoutSubtreeIfNeeded];
    NSPoint origin = self.scroll.contentView.bounds.origin;
    if (group) {
        // Vertical previews run from right to left.
        [self scrollToSourceForward:GAIsForwardArrow(event) != (horizontalKey && self.vertical)];
    } else if (command.unit == GAScrollEdge) {
        GAScrollToReadingEdge(self.scroll, self.vertical, command.forward);
    } else {
        CGFloat step = self.rowStep;
        if (page) step *= MAX(1, self.fullyVisibleSamples.count);
        GAScrollByReadingDistance(self.scroll, self.vertical, command.forward ? step : -step);
    }
    [self noteScrollFromOrigin:origin];
    return YES;
}

// Fractional row in reading order, measured in the scrollable part only.
// Zero tracks the edge beside the pin, one half tracks the viewport center.
- (CGFloat)readingPositionAtFraction:(CGFloat)fraction {
    return [self readingPositionAtFraction:fraction inContent:self.visibleContent];
}

- (CGFloat)readingPositionAtFraction:(CGFloat)fraction inContent:(NSRect)rect {
    if (!self.displaySamples.count || NSIsEmptyRect(rect)) return NAN;
    CGFloat start = [self positionInList:NSMakePoint(NSMaxX(rect), NSMinY(rect))];
    if (self.vertical) start = self.displaySamples.count - start;
    CGFloat span = (self.vertical ? NSWidth(rect) : NSHeight(rect)) / self.rowStep;
    // When the pin fills the window, keep the reading position at its far edge.
    CGFloat pin = self.firstUnpinnedIndex;
    return start + pin + fraction * MAX(0, span - pin);
}

// Keep either edge in place across reflow. When everything fits, prefer the
// beginning. In the middle, keep the same font and offset under the center.
- (GACollectionAnchor)readingAnchor {
    CGFloat first = self.firstUnpinnedIndex;
    CGFloat last = self.displaySamples.count;
    CGFloat tolerance = 0.5 / MAX(1, self.rowStep);
    NSRect content = self.visibleContent;
    CGFloat start = [self readingPositionAtFraction:0 inContent:content];
    if (start <= first + tolerance) return (GACollectionAnchor){first, 0};
    CGFloat end = [self readingPositionAtFraction:1 inContent:content];
    if (end >= last - tolerance) return (GACollectionAnchor){last, 1};
    return (GACollectionAnchor){(start + end) * 0.5, 0.5};
}

// A pin can change the display order. Follow the exact occurrence among duplicates.
- (GACollectionSample *)sampleAtReadingPosition:(CGFloat)position {
    return position >= self.firstUnpinnedIndex && position < self.displaySamples.count
        ? self.displaySamples[(NSUInteger)position] : nil;
}

- (CGFloat)positionForSample:(GACollectionSample *)sample previousPosition:(CGFloat)position {
    NSUInteger index = [self.displaySamples indexOfObjectIdenticalTo:sample];
    return index == NSNotFound ? position : index + (position - floor(position));
}

- (void)restoreReadingPosition:(CGFloat)position atFraction:(CGFloat)fraction {
    if (!isfinite(position)) return;
    [self.list layoutSubtreeIfNeeded];
    CGFloat current = [self readingPositionAtFraction:fraction];
    if (!isfinite(current)) return;
    GAScrollByReadingDistance(self.scroll, self.vertical, (position - current) * self.rowStep);
}

- (NSUInteger)centralSample {
    NSRect rect = self.viewport;
    if (!self.displaySamples.count || NSIsEmptyRect(rect)) return NSNotFound;
    NSPoint center = NSMakePoint(NSMidX(rect), NSMidY(rect));
    // A short preview can put the center in blank space below or to the left.
    CGFloat position = [self positionInList:center];
    return [self oppositeIndex:MIN(self.displaySamples.count - 1, (NSUInteger)MAX(0, position))];
}

- (void)selectVisibleSample {
    NSIndexSet *rows = self.fullyVisibleSamples;
    NSUInteger row = self.selectedSample;
    if (![rows containsIndex:row]) row = rows.firstIndex;
    if (row == NSNotFound) row = self.centralSample;
    if (row == NSNotFound || (self.pinnedSample && row == 0)) return;
    [self selectPathForBrowsing:[NSIndexPath indexPathForItem:[self oppositeIndex:row] inSection:0]];
}

#pragma mark - Preview layout

- (void)relayoutRowsRotating:(BOOL)rotate countChanged:(BOOL)changed selected:(NSUInteger)selected {
    // Removing a temporary pin shortens the data source. Update AppKit's count
    // before a toolbar inset change can request newly exposed items.
    if (changed) [self.list reloadData];
    GACollectionFit *previous = self.fits[@(round(self.depth))];
    if (rotate) {
        // Restore the full-height clip while rows still run horizontally. The
        // native top inset settles after the resize, before we size columns.
        if (!self.vertical && self.sidebarHidden) [self useScrollTop:self.scrollAtTop];
        _vertical = !_vertical;
        self.currentFit = nil;
    }
    [self updateDirection];
    if (rotate) self.otherDirectionFit = previous;
    if (!changed) [self.list reloadData];
    if (selected < self.displaySamples.count)
        self.list.selectionIndexes = [NSIndexSet indexSetWithIndex:[self oppositeIndex:selected]];
}

- (void)updateDirection {
    // Legacy scrollers query the flow synchronously. Give it both new dimensions
    // before a row's full length can be used as the width of each column.
    if (!self.vertical) [self updateColumnInset:0];
    self.flow.scrollDirection = self.vertical ? NSCollectionViewScrollDirectionHorizontal : NSCollectionViewScrollDirectionVertical;
    [self prepareItemSizeForViewport:self.scroll.contentSize];
    self.scroll.scrollsHorizontally = self.vertical;
    [self updateToolbarClearance];
    [self.scroll tile];
    [self updateItemSizeForViewport:self.scroll.contentSize];
}

- (void)updateColumnInset:(CGFloat)width {
    NSEdgeInsets insets = self.scroll.contentInsets;
    width -= insets.left + insets.right;
    CGFloat gap = self.vertical ? MAX(0, floor(width) - self.flow.itemSize.width * self.displaySamples.count) : 0;
    if (gap != self.flow.sectionInset.left) {
        self.flow.sectionInset = NSEdgeInsetsMake(0, gap, 0, 0);
        self.list.backgroundView.needsDisplay = YES;
    }
}

- (BOOL)prepareItemSizeForViewport:(NSSize)viewport {
    NSEdgeInsets insets = self.scroll.contentInsets;
    CGFloat length = self.vertical ? viewport.height - insets.top - insets.bottom
                                   : viewport.width - insets.left - insets.right;
    NSSize size = [GACollectionPreviewItem itemSizeForLength:MAX(1, floor(length)) depth:round(self.depth) vertical:self.vertical];
    if (!NSEqualSizes(self.flow.itemSize, size)) self.flow.itemSize = size;
    return length >= 1;
}

- (void)updateItemSizeForViewport:(NSSize)viewport {
    if (![self prepareItemSizeForViewport:viewport]) return;
    NSSize size = self.flow.itemSize;
    // The clip view may have already adjusted the flow's line length before
    // AppKit validates it. Compare against the last area used for type fitting.
    NSSize area = [GACollectionPreviewItem previewAreaForSize:size vertical:self.vertical];
    NSSize old = self.previewArea;
    self.previewArea = area;
    NSEdgeInsets bar = GAPreviewScrollerInsets(self.scroll);
    CGFloat previousOffset = self.centerOffset;
    self.centerOffset = (self.vertical ? bar.bottom : bar.right - bar.left) / 2;
    [self updateColumnInset:viewport.width];
    if (NSEqualSizes(old, area) && (self.currentFit || !self.displaySamples.count)) {
        if (previousOffset != self.centerOffset && self.textAlignment == NSTextAlignmentCenter)
            [self updateVisibleItemsRefreshingText:YES];
        return;
    }
    [self.flow invalidateLayout];
    self.list.backgroundView.needsDisplay = YES;
    BOOL sameLength = self.vertical ? old.height == area.height : old.width == area.width;
    // Recheck the previous limiting fonts first even when line length changes.
    // Otherwise the first batch can make text grow while the window shrinks.
    if (!self.currentFit || !sameLength) [self.fits removeAllObjects];
    [self fitPointSize];
}

#pragma mark - Saved preview

- (void)applySavedPreview:(NSDictionary *)preview pin:(GACollectionSample *)pin {
    NSString *text = preview[@"text"];
    BOOL replaceText = !self.inputEditor.hasMarkedText && ![self.inputText isEqual:text];
    BOOL rotate = self.vertical != GAPreviewVertical(preview, nil);
    BOOL repin = self.pinnedSample != pin;
    CGFloat depth = GACollectionDepth([preview[@"depth"] doubleValue]);
    NSDictionary *previousStyle = self.sampleStyle;
    [self loadTextStyle:preview defaults:nil];
    BOOL refit = [self updateTextStyle];
    if (!replaceText && !rotate && !repin && (!refit || self.depth == depth)) {
        // A style-only save can require a redraw even when the size stays the same.
        BOOL sameFrame = round(self.depth) == round(depth);
        [self resizeToDepth:depth apply:YES];
        if (refit) [self fitText];
        else if (sameFrame && previousStyle != self.sampleStyle) [self updateVisibleItemsRefreshingText:YES];
        return;
    }

    [self endComparison];
    GACollectionAnchor anchor = self.readingAnchor;
    if (replaceText) {
        // Set the model first so the editor's synchronous notification won't
        // fit the new text with the old layout. Keep native undo even off focus.
        self.inputText = text;
        NSTextField *field = self.sidebar.inputField;
        if (!field.currentEditor) GAPrepareInputEditor(self.inputEditor, field.font);
        [self.inputEditor insertTextAsSeparateEdit:text append:NO];
        [self syncDetachedInput];
    }

    NSUInteger selected = self.selectedSample;
    BOOL removedReference = repin && self.displaySamples.count > self.samples.count;
    if (repin) {
        GACollectionSample *selection = self.selectedRow;
        GACollectionSample *center = [self sampleAtReadingPosition:anchor.position];
        self.list.selectionIndexes = NSIndexSet.indexSet;
        self.positionBeforePin = nil;
        self.pinnedSample = pin;
        self.displaySamples = GARowsForDisplay(self.samples, self.pinnedSample);
        if (removedReference) [GACollectionSample updateSourceLabels:self.displaySamples];
        self.list.backgroundView.needsDisplay = YES;
        selected = selection ? [self.displaySamples indexOfObjectIdenticalTo:selection] : NSNotFound;
        if (anchor.fraction == 0) anchor.position = pin ? 1 : 0;
        else if (anchor.fraction == 1) anchor.position = self.displaySamples.count;
        else if (center && center != pin) anchor.position = [self positionForSample:center previousPosition:anchor.position];
    }
    // A pin can reorder identical rows without changing their common size.
    if (replaceText || removedReference || self.depth != depth || refit) {
        self.depth = depth;
        self.currentFit = nil;
        self.otherDirectionFit = nil;
        [self.fits removeAllObjects];
    }
    if (rotate || repin) [self relayoutRowsRotating:rotate countChanged:removedReference selected:selected];
    else [self updateItemSizeForViewport:self.scroll.contentSize];
    [self restoreReadingPosition:anchor.position atFraction:anchor.fraction];
    [self updateToolbarAppearance];
}

#pragma mark - Preview measurement

- (void)fitText {
    [self.fits removeAllObjects];
    self.otherDirectionFit = nil;
    [self fitPointSize];
}

- (NSArray<GACollectionSample *> *)initialSamplesForRows:(NSArray *)rows {
    // Remeasure up to three surviving rows. Never carry their old size limits
    // into a new layout or let a removed font constrain the remaining rows.
    NSMutableArray *first = [NSMutableArray arrayWithCapacity:3];
    for (GACollectionSample *sample in self.currentFit.limitingSamples)
        if ([rows indexOfObjectIdenticalTo:sample] != NSNotFound) [first addObject:sample];
    if (first.count) return first;

    // Width variants may be grouped at the end of a large VF.
    NSMutableArray<GACollectionSample *> *wide = [NSMutableArray array];
    CGFloat maxWidth = 0;
    for (GACollectionSample *sample in rows) {
        CGFloat width = [sample.choice.instance.coordinates[@((uint32_t)'wdth')] doubleValue];
        if (width <= 0 || width < maxWidth) continue;
        if (width > maxWidth) {
            maxWidth = width;
            [wide removeAllObjects];
        }
        [wide addObject:sample];
    }
    if (!wide.count) return @[];
    GACollectionSample *largest = wide.firstObject;
    CGFloat maximum = 0;
    NSDictionary *attributes = @{NSFontAttributeName:[NSFont systemFontOfSize:self.maximumPointSize]};
    for (GACollectionSample *sample in wide) {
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
// with the fonts that constrained the last size before checking the remaining rows.
- (void)fitPointSize {
    if (!self.displaySamples.count) {
        self.currentFit = nil;
        return;
    }
    NSSize area = self.previewArea;
    NSNumber *depth = @(self.vertical ? area.width : area.height);
    if ([self.otherDirectionFit matchesArea:area vertical:self.vertical])
        self.fits[depth] = self.otherDirectionFit;
    GACollectionFit *cached = self.fits[depth];
    if (cached) {
        self.currentFit = cached;
        [self showCurrentFitRefreshingText:YES];
        return;
    }
    // Other windows may have edited the destination while it was being sized.
    GACollectionMeasurement *measurement = self.switchFit.measurement;
    if (self.switchFit.load.savedCollection != self.collection ||
        ![measurement matchesText:self.inputText area:area vertical:self.vertical] ||
        ![measurement.samples isEqualToArray:self.displaySamples]) {
        measurement = [self beginMeasurement:self.displaySamples];
        CFTimeInterval deadline = self.fitBeforeShowing ? INFINITY : CACurrentMediaTime() + GACollectionFitSlice;
        [measurement measureUsingView:self.measure until:deadline];
    }
    self.currentFit = measurement.fit;
    [self publishMeasurement:measurement depth:depth refresh:YES];
}

- (GACollectionMeasurement *)beginMeasurement:(NSArray *)rows {
    GACollectionMeasurement *measurement = [GACollectionMeasurement new];
    measurement.samples = rows;
    measurement.text = self.inputText;
    measurement.first = [self initialSamplesForRows:rows];
    measurement.fit = [[GACollectionFit alloc] initWithArea:self.previewArea vertical:self.vertical];
    for (GACollectionSample *sample in measurement.first)
        [measurement.fit includeSample:sample text:measurement.text usingView:self.measure];
    return measurement;
}

- (void)publishMeasurement:(GACollectionMeasurement *)measurement depth:(NSNumber *)depth refresh:(BOOL)refresh {
    if (measurement.complete) {
        self.fits[depth] = measurement.fit;
        [self showCurrentFitRefreshingText:refresh];
        return;
    }
    if (refresh) [self showCurrentFitRefreshingText:YES];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        GACollectionWindowController *window = weakSelf;
        if (window.currentFit != measurement.fit) return;
        [measurement measureUsingView:window.measure until:CACurrentMediaTime() + GACollectionFitSlice];
        [window publishMeasurement:measurement depth:depth refresh:NO];
    });
}

- (void)showCurrentFitRefreshingText:(BOOL)refresh {
    CGFloat pointSize = MIN(self.maximumPointSize, self.currentFit.pointSize);
    if (!refresh && self.pointSize == pointSize) return;
    self.pointSize = pointSize;
    [self updateVisibleItemsRefreshingText:YES];
}

#pragma mark - Visible previews

- (void)updateVisibleItemsRefreshingText:(BOOL)refresh {
    for (NSIndexPath *path in self.list.indexPathsForVisibleItems) {
        if ((NSUInteger)path.item >= self.displaySamples.count) continue;
        GACollectionPreviewItem *item = (id)[self.list itemAtIndexPath:path];
        [self configureItem:item index:path.item refresh:refresh];
    }
}

- (void)configureItem:(GACollectionPreviewItem *)item index:(NSUInteger)index refresh:(BOOL)refresh {
    GACollectionSample *sample = (self.dragPreview ?: self.displaySamples)[[self oppositeIndex:index]];
    // AppKit can retain a row at its old index after a move across the viewport.
    if (refresh || item.representedObject != sample) {
        [item showSample:sample text:self.inputText vertical:self.vertical pointSize:self.pointSize
                    size:self.flow.itemSize centerOffset:self.centerOffset
                   style:self.sampleStyle colors:self.previewColors pin:[self pinForSample:sample]];
        if (self.comparisonSample) [self showReferenceInItem:item];
    }
    BOOL hidden = self.dragSlot && (NSUInteger)self.dragSlot.item == index && !self.landingAnimation;
    [item setDragHidden:hidden lifting:NO];
}

- (NSInteger)collectionView:(NSCollectionView *)view numberOfItemsInSection:(NSInteger)section {
    return self.displaySamples.count;
}

- (NSCollectionViewItem *)collectionView:(NSCollectionView *)view itemForRepresentedObjectAtIndexPath:(NSIndexPath *)path {
    GACollectionPreviewItem *item = [view makeItemWithIdentifier:@"Sample" forIndexPath:path];
    [self configureItem:item index:path.item refresh:YES];
    return item;
}

#pragma mark - Background reads

- (void)enqueueFontRead:(GAFontBatch *(^)(NSProgress *))read
        savedCollection:(GAFontCollection *)collection at:(GACollectionInsertion *)insertion
             completion:(void (^)(GAFontBatch *))completion {
    [self enqueueLoad:[[GACollectionLoad alloc] initWithRead:read savedCollection:collection at:insertion completion:completion]];
}

- (void)insertChoices:(NSArray<GAFontChoice *> *)choices at:(GACollectionInsertion *)gap {
    [self enqueueLoad:[[GACollectionLoad alloc] initWithChoices:choices savedCollection:nil at:gap]];
}

- (void)openImportedCollection:(GAFontCollection *)collection choices:(NSArray<GAFontChoice *> *)choices {
    [self enqueueLoad:[[GACollectionLoad alloc] initWithChoices:choices savedCollection:collection at:nil]];
}

- (void)enqueueLoad:(GACollectionLoad *)load {
    // A switch with no additions behind it has no work to leave behind.
    GACollectionLoad *last = self.loads.lastObject;
    if (load.savedCollection && last.savedCollection && !last.destination) {
        [last cancel];
        [self.loads removeLastObject];
    }
    [self.loads addObject:load];
    if (load.savedCollection) [self syncSidebarSelection];
    [self applyReadyLoads];
}

// A failed or deleted switch takes its own additions with it. Never fall
// through to the current collection or to a newly created collection of the same name.
- (void)discardLoadsAtIndex:(NSUInteger)index {
    GAFontCollection *destination = self.loads[index].destination;
    NSUInteger end = index;
    do {
        [self.loads[end] cancel];
        end++;
    } while (end < self.loads.count && !self.loads[end].savedCollection && self.loads[end].destination == destination);
    [self.loads removeObjectsInRange:NSMakeRange(index, end - index)];
}

- (void)discardDeletedLoads {
    NSUInteger before = self.loads.count;
    for (NSUInteger i = 0; i < self.loads.count;) {
        GACollectionLoad *load = self.loads[i];
        if (load.savedCollection.deleted || load.destination.deleted) [self discardLoadsAtIndex:i];
        else i++;
    }
    // Finish broadcasting the deletion to all sidebars before another write.
    if (self.loads.count && self.loads.count != before)
        dispatch_async(dispatch_get_main_queue(), ^{ [self applyReadyLoads]; });
}

- (NSUInteger)latestSwitchIndex {
    for (NSUInteger i = self.loads.count; i > 0; i--) {
        GACollectionLoad *load = self.loads[i - 1];
        if (load.destination) break;
        if (load.savedCollection) return i - 1;
    }
    return NSNotFound;
}

- (BOOL)hasPendingLoads {
    for (GACollectionLoad *load in self.loads)
        if (!load.destination || load.destination == self.collection) return YES;
    return NO;
}

- (GACollectionLoad *)firstAdditionTo:(GAFontCollection *)collection {
    for (GACollectionLoad *load in self.loads)
        if (load.destination == collection && !load.savedCollection) return load;
    return nil;
}

// Bind unfinished additions only when navigation succeeds. Until then a failed
// switch can leave the original queue intact. A -> B, add, -> C still targets B.
- (void)leaveLoadsBeforeIndex:(NSUInteger)index {
    GAFontCollection *destination = self.collection;
    GAFontCollectionMember *pin = self.pinnedSample.member;
    for (NSUInteger i = 0; i < index; i++) {
        GACollectionLoad *load = self.loads[i];
        if (load.destination) continue;
        if (load.savedCollection) {
            destination = load.savedCollection;
            pin = nil;
        }
        load.destination = destination;
        load.destinationPin = pin;
    }
}

// Give the destination a chance to reach its final point size before replacing
// the old preview. Yield between batches so another selection can supersede it.
- (BOOL)prepareSwitch:(GACollectionLoad *)load {
    GACollectionSwitchFit *pending = self.switchFit;
    if (!pending) {
        pending = [GACollectionSwitchFit new];
        pending.load = load;
        pending.deadline = CACurrentMediaTime() + GACollectionSwitchFitBudget;
        GAFontCollection *collection = load.savedCollection;
        pending.rows = collection.members ? [collection rowsReusing:nil] : load.samples;
        self.switchFit = pending;
    }
    if (pending.scheduled) return NO;
    GACollectionMeasurement *measurement = pending.measurement;
    if (measurement && CACurrentMediaTime() >= pending.deadline) return YES;
    if (![measurement matchesText:self.inputText area:self.previewArea vertical:self.vertical]) {
        GACollectionSample *pin = GAMatchingPin(self.pinnedSample, pending.rows) ?: self.pinnedSample;
        measurement = [self beginMeasurement:GARowsForDisplay(pending.rows, pin)];
        pending.measurement = measurement;
    }
    [measurement measureUsingView:self.measure until:MIN(pending.deadline, CACurrentMediaTime() + GACollectionFitSlice)];
    if (measurement.complete || CACurrentMediaTime() >= pending.deadline) return YES;
    pending.scheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (weakSelf.switchFit != pending) return;
        pending.scheduled = NO;
        [weakSelf applyReadyLoads];
    });
    return NO;
}

- (void)applyReadyLoads {
    NSUInteger index = self.latestSwitchIndex;
    if (self.switchFit && (index == NSNotFound || self.loads[index] != self.switchFit.load)) self.switchFit = nil;
    if (!self.loads.count) {
        [self rejoinRestoredCollection];
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_block_t ready = ^{ [weakSelf applyReadyLoads]; };
    // Navigation never waits for an earlier folder read, even inside Core Text.
    for (; index != NSNotFound; index = self.latestSwitchIndex) {
        GACollectionLoad *load = self.loads[index];
        if (!load.samples || self.loadDeferrals) {
            [load startWithCompletion:ready];
            break;
        }
        if (load.failed) {
            [self discardLoadsAtIndex:index];
            [self syncSidebarSelection];
        } else {
            if (![self prepareSwitch:load]) break;
            [self.loads removeObjectAtIndex:index];
            [self leaveLoadsBeforeIndex:index];
            [self recordTemporaryDeparture];
            [self openSamples:load.samples savedCollection:load.savedCollection restorePin:NO];
            self.switchFit = nil;
        }
        [load finishReportingErrors:YES];
    }

    // Serialize requests for each destination, without blocking work in other collections.
    NSMutableSet *waiting = [NSMutableSet set];
    for (NSUInteger i = 0; i < self.loads.count;) {
        GACollectionLoad *load = self.loads[i];
        // A previous collection can finish even while the next switch is unresolved.
        if (index != NSNotFound && !load.destination) break;
        GAFontCollection *collection = load.destination ?: self.collection;
        if ([waiting containsObject:collection]) {
            i++;
            continue;
        }
        if (!load.samples || self.loadDeferrals) {
            [load startWithCompletion:ready];
            [waiting addObject:collection];
            i++;
            continue;
        }
        if (load.savedCollection && load.failed) {
            [self discardLoadsAtIndex:i];
            continue;
        }
        [self.loads removeObjectAtIndex:i];
        if (load.savedCollection) {
            // This intermediate collection was never shown. Only the requests
            // addressed to it need its base order, never its preview settings.
            [collection loadIfNeeded:load.samples];
            continue;
        }
        if (!load.failed) {
            [self insertLoadedSamples:load];
            if (load.pendingReturn) [self.history insertReturnStep:load.pendingReturn];
        } else if (load.pendingReturn) {
            [self firstAdditionTo:collection].pendingReturn = load.pendingReturn;
        }
        [load finishReportingErrors:collection == self.collection];
    }
    [self rejoinRestoredCollection];
}

- (void)resumeFontLoads {
    self.loadDeferrals--;
    if (!self.loadDeferrals) {
        if (self.needsMemberRefresh) [self refreshCollectionMembersAdopting:self.adoptIncomingPin];
        if (self.needsSavedPreview) [self receiveSavedPreview];
        self.needsMemberRefresh = self.needsSavedPreview = self.adoptIncomingPin = NO;
    }
    [self applyReadyLoads];
}

#pragma mark - Reordering

// The collection needs native selection for touch drags, including Shift.
// With a mouse, only our click and hold change the target, never a window drag.
- (NSSet<NSIndexPath *> *)collectionView:(NSCollectionView *)view shouldSelectItemsAtIndexPaths:(NSSet<NSIndexPath *> *)paths {
    return self.list.canBeginTouchDrag ? paths : NSSet.set;
}

- (NSSet<NSIndexPath *> *)collectionView:(NSCollectionView *)view shouldDeselectItemsAtIndexPaths:(NSSet<NSIndexPath *> *)paths {
    return self.list.canBeginTouchDrag ? paths : NSSet.set;
}

// Let AppKit own the touch from the initial lift through menu tracking and drop.
- (id<NSPasteboardWriting>)collectionView:(NSCollectionView *)view pasteboardWriterForItemAtIndexPath:(NSIndexPath *)path {
    if (!self.list.canBeginTouchDrag) return nil;
    // Moving focus can finish naming and insert queued fonts at the lift.
    // Keep the path stable until beginRowDrag: takes over, or the lift is abandoned.
    BOOL naming = self.sidebar.namingNewCollection;
    if (naming) self.loadDeferrals++;
    NSPasteboardItem *writer = [self.list dragWriterAtPath:path];
    if (naming) dispatch_async(dispatch_get_main_queue(), ^{ [self resumeFontLoads]; });
    return writer;
}

- (void)collectionView:(NSCollectionView *)view draggingSession:(NSDraggingSession *)session
      willBeginAtPoint:(NSPoint)point forItemsAtIndexPaths:(NSSet<NSIndexPath *> *)paths {
    if (!self.list.hasTouchPress || self.draggedSample || paths.count != 1) return;
    NSIndexPath *path = paths.anyObject;
    // AppKit hides the entire row. Our first drag update keeps the pinned
    // backdrop in place and also leaves the source visible when copying.
    [view itemAtIndexPath:path].view.hidden = NO;
    [self beginRowDrag:path];
}

- (void)beginRowDrag:(NSIndexPath *)path {
    self.loadDeferrals++;
    self.dragStartPosition = [self readingPositionAtFraction:0.5];
    self.dragSourcePath = path;
    self.draggedSample = [self.list sampleAtPath:path];
    self.dragLeftPin = self.draggedSample != self.pinnedSample;
    self.lastPinScroll = 0;
}

- (BOOL)updateDragSourceForShift {
    BOOL copy = (NSEvent.modifierFlags & NSEventModifierFlagShift) != 0;
    if (!self.draggedSample || self.preparedDrop) return copy;
    if (copy && self.dragSlot) {
        // Shift can be pressed after the preview has already made room.
        [self restoreDragPreview];
        self.dragSlot = nil;
        [self updateVisibleItemsRefreshingText:NO];
    } else if (!copy && !self.dragSlot) {
        // Wait for AppKit's first drag update before lifting either kind of row.
        self.dragSlot = self.dragSourcePath;
        GACollectionPreviewItem *item = (id)[self.list itemAtIndexPath:self.dragSlot];
        [item setDragHidden:YES lifting:YES];
    }
    return copy;
}

// Only move the gap in the preview. Keep the saved order until the drop is accepted.
- (void)moveDragSlotTo:(NSIndexPath *)slot {
    NSIndexPath *old = self.dragSlot;
    if ([old isEqual:slot]) return;
    NSCollectionView *view = self.list;
    NSCollectionView *updates = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ? view : view.animator;
    [updates performBatchUpdates:^{
        [self.dragPreview removeObjectAtIndex:[self oppositeIndex:old.item]];
        [self.dragPreview insertObject:self.draggedSample atIndex:[self oppositeIndex:slot.item]];
        self.dragSlot = slot;
        [view moveItemAtIndexPath:old toIndexPath:slot];
    } completionHandler:nil];
    [self updateVisibleItemsRefreshingText:NO];
}

- (CGFloat)positionInList:(NSPoint)point {
    return (self.vertical ? point.x - self.flow.sectionInset.left : point.y) / self.rowStep;
}

- (NSUInteger)insertionSlotAtPoint:(NSPoint)point viewport:(NSRect)viewport {
    // A drag above the scrolling rows targets their leading edge, even when
    // the reference covers several different insertion slots during scrolling.
    if (self.pinnedSample) {
        if (self.vertical) point.x = MIN(point.x, NSMaxX(viewport));
        else point.y = MAX(point.y, NSMinY(viewport));
    }
    return MIN((NSInteger)self.displaySamples.count, MAX(0, lround([self positionInList:point])));
}

- (void)scrollOverPinAtLocation:(NSPoint)location {
    if (!self.pinnedSample) return;
    NSPoint point = [self.list convertPoint:location fromView:nil];
    NSRect content = self.visibleContent;
    NSRect viewport = [self viewportInContent:content];
    if (NSIsEmptyRect(viewport) || !NSPointInRect(point, content) || NSPointInRect(point, viewport)) {
        self.lastPinScroll = 0;
        return;
    }
    // AppKit sends periodic draggingUpdated: calls even when the pointer rests.
    // Limit elapsed time so a pause in delivery cannot jump several rows.
    CFTimeInterval now = CACurrentMediaTime();
    CGFloat distance = 120 * MIN(0.05, now - self.lastPinScroll);
    if (distance < 1) return;
    self.lastPinScroll = now;
    NSPoint origin = self.scroll.contentView.bounds.origin;
    GAScrollByReadingDistance(self.scroll, self.vertical, -distance);
    [self noteScrollFromOrigin:origin];
}

- (void)updateInsertionLine:(id<NSDraggingInfo>)info {
    NSRect line = NSZeroRect;
    self.dropBefore = nil;
    if (info && self.displaySamples.count && [self.list containsPreviewPoint:info.draggingLocation]) {
        NSRect content = self.visibleContent;
        NSRect viewport = [self viewportInContent:content];
        NSPoint point = [self.list convertPoint:info.draggingLocation fromView:nil];
        if (!NSIsEmptyRect(viewport) && NSPointInRect(point, content)) {
            // The trailing blank area belongs to the last insertion boundary.
            NSUInteger slot = [self insertionSlotAtPoint:point viewport:viewport];
            NSUInteger index = self.vertical ? self.displaySamples.count - slot : slot;
            if (index < self.displaySamples.count) self.dropBefore = self.displaySamples[index];
            NSSize size = self.flow.itemSize;
            // Draw the first and last boundary inside the preview as well.
            CGFloat edge = slot == 0 ? 0 : slot == self.displaySamples.count ? 2 : 1;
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

- (void)updateDragSlot {
    NSPoint point = [self.list convertPoint:self.dragLocation fromView:nil];
    // Always hit-test against the original slots, even while neighbors are moving.
    NSRect viewport = self.pinnedSample ? self.viewport : NSZeroRect;
    NSUInteger insertion = [self insertionSlotAtPoint:point viewport:viewport];
    if (insertion > (NSUInteger)self.dragSourcePath.item) insertion--;
    if (self.pinnedSample) insertion = self.vertical ? MIN(insertion, self.displaySamples.count - 2) : MAX(insertion, 1);
    [self moveDragSlotTo:[NSIndexPath indexPathForItem:insertion inSection:0]];
}

- (void)restoreDragPreview {
    if (!self.dragPreview) return;
    [self finishLanding:NO];
    [self moveDragSlotTo:self.dragSourcePath];
    self.dragPreview = nil;
}

- (NSDragOperation)updateLocalDrag:(id<NSDraggingInfo>)info {
    if (!self.draggedSample || info.draggingSource != self.list) return NSDragOperationNone;
    if (self.preparedDrop) return self.preparedDrop;
    BOOL pin = self.draggedSample == self.pinnedSample;
    BOOL copy = [self updateDragSourceForShift];
    if (pin || copy) {
        NSPoint point = [self.list convertPoint:info.draggingLocation fromView:nil];
        if (pin && !NSPointInRect(point, self.viewport)) {
            [self updateInsertionLine:nil];
            return NSDragOperationNone;
        }
        self.dragLeftPin = YES;
        [self updateInsertionLine:info];
        if (NSIsEmptyRect(self.insertionLine)) return NSDragOperationNone;
        return copy ? NSDragOperationCopy : NSDragOperationMove;
    }
    [self updateInsertionLine:nil];
    if (!self.dragPreview) self.dragPreview = [self.displaySamples mutableCopy];
    self.dragLocation = info.draggingLocation;
    [self updateDragSlot];
    return NSDragOperationMove;
}

- (NSDragOperation)collectionView:(NSCollectionView *)view validateDrop:(id<NSDraggingInfo>)info
                proposedIndexPath:(NSIndexPath **)path dropOperation:(NSCollectionViewDropOperation *)operation {
    NSDragOperation result = [self updateLocalDrag:info];
    if (result == NSDragOperationNone) return result;
    *path = self.dragSlot ?: self.dragSourcePath;
    *operation = NSCollectionViewDropOn;
    info.draggingFormation = NSDraggingFormationNone;
    // Only the actual row animates after release.
    info.animatesToDestination = NO;
    return result;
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
        self.landingLayer = layer;
        CABasicAnimation *landing = self.landingAnimation;
        landing.fromValue = [NSValue valueWithPoint:start];
        landing.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionDefault];
        // CALayer copies the paused animation. Keep the original for acceptance.
        landing.speed = 0;
        [layer addAnimation:landing forKey:landing.keyPath];
        landing.speed = 1;
    }
    row.hidden = NO;
}

- (void)prepareLanding:(id<NSDraggingInfo>)info {
    if (!self.dragPreview || self.landingAnimation) return;
    // Freeze the slot throughout the handoff, even when the row has no distance to travel.
    self.landingAnimation = [CABasicAnimation animationWithKeyPath:@"position"];
    NSCollectionView *view = self.list;
    NSView *row = [view itemAtIndexPath:self.dragSlot].view;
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
    if (info.draggingSource != view || !self.draggedSample || self.needsMemberRefresh) return NO;
    if (!self.dragPreview) return [self acceptLocalInsertion:info];
    NSIndexPath *slot = self.dragSlot;
    if (![slot isEqual:self.dragSourcePath]) {
        [self noteBrowsing];
        [self recordCollectionChange:GACollectionChangeMoveFont];
        self.positionBeforePin = nil;
        NSArray *display = self.dragPreview.copy;
        if (self.pinnedSample) {
            // Move past the same neighbor in the saved order. The pin stays
            // between its original neighbors, even when the drag crosses it.
            GACollectionSample *neighbor = self.displaySamples[[self oppositeIndex:slot.item]];
            NSUInteger target = [self.samples indexOfObjectIdenticalTo:neighbor];
            NSMutableArray *rows = self.samples.mutableCopy;
            [rows removeObjectIdenticalTo:self.draggedSample];
            [rows insertObject:self.draggedSample atIndex:target];
            self.samples = rows;
        } else self.samples = display;
        self.displaySamples = display;
        [self.collection commitRows:self.samples from:self adopting:NO];
    }
    [self finishReordering:YES];
    NSSet *selection = [NSSet setWithObject:slot];
    if (![view.selectionIndexPaths isEqualToSet:selection]) view.selectionIndexPaths = selection;
    return YES;
}

- (BOOL)acceptLocalInsertion:(id<NSDraggingInfo>)info {
    NSDragOperation operation = [self updateLocalDrag:info];
    if (operation == NSDragOperationNone || self.dragPreview || NSIsEmptyRect(self.insertionLine)) return NO;
    BOOL copy = operation == NSDragOperationCopy;
    GACollectionSample *source = self.draggedSample;
    GACollectionSample *row = copy ? [[GACollectionSample alloc] initWithChoice:source.choice] : source;
    NSMutableArray *samples = self.samples.mutableCopy;
    // Removing the exact occurrence also works for a carried pin, which
    // has no slot in the saved order. The following row determines the gap.
    if (!copy) [samples removeObjectIdenticalTo:source];
    NSUInteger index = self.dropBefore ? [samples indexOfObjectIdenticalTo:self.dropBefore] : samples.count;
    if (index == NSNotFound) return NO;
    [samples insertObject:row atIndex:index];
    [self noteBrowsing];
    // Putting a pinned occurrence back in its original slot only unpins it here.
    if (!copy && [samples isEqual:self.samples])
        [self recordViewChange:GACollectionChangePlacePin target:self.viewSession inHistory:self.history];
    else [self recordCollectionChange:copy ? GACollectionChangeCopyFont : GACollectionChangePlacePin];
    [self updateInsertionLine:nil];
    [self finishReordering:YES];
    if (!copy) self.pinnedSample = nil;
    [self loadSamples:samples keepingComparison:NO matchingPinIn:nil];
    [self.collection commitRows:self.samples from:self adopting:NO];
    [self selectSample:row restoringPosition:NAN];
    return YES;
}

- (void)collectionView:(NSCollectionView *)view draggingSession:(NSDraggingSession *)session
          endedAtPoint:(NSPoint)point dragOperation:(NSDragOperation)operation {
    [self updateInsertionLine:nil];
    if (self.draggedSample) {
        [self restoreDragPreview];
        if (self.draggedSample != self.pinnedSample)
            view.selectionIndexPaths = [NSSet setWithObject:self.dragSourcePath];
        [self finishReordering:NO];
    }
    [self resumeFontLoads];
}

- (void)finishLanding:(BOOL)accepted {
    if (self.landingLayer) {
        if (accepted && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion)
            [self.landingLayer addAnimation:self.landingAnimation forKey:@"position"];
        else
            [self.landingLayer removeAnimationForKey:@"position"];
        self.landingLayer = nil;
    }
    self.landingAnimation = nil;
}

- (void)finishReordering:(BOOL)accepted {
    [self finishLanding:accepted];
    self.preparedDrop = NSDragOperationNone;
    self.dragPreview = nil;
    self.dragSlot = nil;
    self.dragSourcePath = nil;
    self.draggedSample = nil;
    [self updateVisibleItemsRefreshingText:NO];
}

@end
