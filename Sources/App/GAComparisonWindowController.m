#import "GAComparisonWindowController.h"
#import "GAComparisonLoad.h"
#import "GAComparisonPasteboard.h"
#import "GAFontBookCopy.h"
#import "GAComparisonWindow.h"
#import "GAAppDelegate.h"
#import "Views/GAAppKit.h"
#import "Views/GABoundingBoxView.h"
#import "Views/GAGlyphInteraction.h"
#import "Views/GAGlyphList.h"
#import "Views/GAGlyphTextLayout.h"
#import "Views/GAScrollSupport.h"
#import <QuartzCore/QuartzCore.h>

static NSString *const GAComparisonAdd = @"GAComparisonAdd";
static NSString *const GAComparisonInput = @"GAComparisonInput";
static NSString *const GAComparisonDefaults = @"GAComparisonDefaults";
static const CGFloat GADefaultPreviewDepth = 72;
// Preserve the opening budget of one synchronous fit per 59 pt of available
// stack space, independent of zoom and the preview's margins.
static const CGFloat GAOpeningFitPointsPerSample = 59;
static const CFTimeInterval GAComparisonFitSlice = 0.006;
static const CFTimeInterval GACollectionSwitchFitBudget = 0.050;

typedef struct {
    CGFloat position; // Fractional row in reading order.
    CGFloat fraction; // Leading edge, center or trailing edge of the scrolling area.
} GAComparisonAnchor;

static CGFloat GAComparisonDepth(CGFloat depth) {
    return GAClampTextZoom(depth, GADefaultPreviewDepth);
}

// Keep the order fixed across batches, even if the user reorders the list.
@interface GAComparisonMeasurement : NSObject
@property (nonatomic, copy) NSArray<GAComparisonSample *> *samples, *first;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, strong) GAComparisonFit *fit;
@property (nonatomic, readonly) BOOL complete;
- (BOOL)matchesText:(NSString *)text area:(NSSize)area vertical:(BOOL)vertical;
- (void)measureUsingView:(GAComparisonTextView *)view until:(CFTimeInterval)deadline;
@end

@implementation GAComparisonMeasurement {
    NSUInteger _next;
}

- (BOOL)complete { return _next == _samples.count; }

- (BOOL)matchesText:(NSString *)text area:(NSSize)area vertical:(BOOL)vertical {
    return [_text isEqualToString:text] && [_fit matchesArea:area vertical:vertical];
}

- (void)measureUsingView:(GAComparisonTextView *)view until:(CFTimeInterval)deadline {
    while (_next < _samples.count) {
        GAComparisonSample *sample = _samples[_next++];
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
@property (nonatomic, weak) GAComparisonLoad *load;
@property (nonatomic, copy) NSArray *rows;
@property (nonatomic, strong) GAComparisonMeasurement *measurement;
@property (nonatomic) CFTimeInterval deadline;
@property (nonatomic) BOOL scheduled;
@end

@implementation GACollectionSwitchFit
@end

@interface GAComparisonWindowController () <NSToolbarDelegate,
    GAComparisonSidebarDelegate, NSCollectionViewDelegate, NSCollectionViewDataSource>
// Committed orders are immutable. Undo and in-flight layout can hold the
// same array while a drag changes only its private preview.
@property (nonatomic, copy) NSArray<GAComparisonSample *> *samples;
@property (nonatomic, strong) NSNumber *positionBeforePin;
@property (nonatomic, copy) NSString *sourceName;
@property (nonatomic, copy) NSString *duplicateTitle;
@property (nonatomic, strong) GAComparisonHistory *history;
@property (nonatomic, strong) GAFontCollection *collection;
@property (nonatomic) BOOL needsMemberRefresh;
@property (nonatomic) BOOL adoptIncomingPin;
@property (nonatomic) BOOL needsSavedPreview;
@property (nonatomic) NSUInteger comparisonIndex;

@property (nonatomic, strong) GAPreviewColors *previewColors;
@property (nonatomic, strong) GAPreviewBackgroundView *previewContainer;
@property (nonatomic, strong) GAGlyphPreviewScrollView *scroll;
@property (nonatomic, strong) GAComparisonToolbarLine *toolbarLine;
@property (nonatomic, strong) NSLayoutConstraint *scrollAtTop, *scrollBelowToolbar;
@property (nonatomic, strong) NSTextField *input;
@property (nonatomic, strong) GAGlyphInputField *toolbarInput;
@property (nonatomic, strong) NSSplitViewController *split;
@property (nonatomic, strong) GAComparisonSidebar *sidebar;
@property (nonatomic) CGFloat sidebarWidth;
@property (nonatomic) BOOL sidebarTransition;
@property (nonatomic, copy) dispatch_block_t pendingNaming;

@property (nonatomic, strong) GAGlyphInputEditor *inputEditor;

@property (nonatomic, strong) GAComparisonTextView *measure;
@property (nonatomic, copy) NSDictionary<NSAttributedStringKey, id> *sampleStyle;
@property (nonatomic) BOOL fitBeforeShowing;
@property (nonatomic) CGFloat depth;
@property (nonatomic) NSSize previewArea;
@property (nonatomic) CGFloat centerOffset;
@property (nonatomic) CGFloat pointSize;
@property (nonatomic) BOOL vertical;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, GAComparisonFit *> *fits;
@property (nonatomic, strong) GAComparisonFit *currentFit;
@property (nonatomic, strong) GAComparisonFit *otherDirectionFit;
@property (nonatomic, strong) GACollectionSwitchFit *switchFit;

@property (nonatomic, strong) NSMutableArray<GAComparisonLoad *> *loads;
@property (nonatomic, strong) NSObject *viewSession;

@property (nonatomic, copy) NSIndexSet *dragSlots;
@property (nonatomic, strong) NSMutableArray<GAComparisonSample *> *dragPreview;
@property (nonatomic) NSPoint dragLocation;
@property (nonatomic) CGFloat dragStartPosition;
@property (nonatomic) CFTimeInterval lastPinScroll;
@property (nonatomic, strong) GAComparisonSample *dropBefore;
@property (nonatomic, strong) NSMapTable<CALayer *, CABasicAnimation *> *pendingLandings;
@end

static NSWindow *GAFrontComparisonWindow(NSScreen *screen) {
    for (NSWindow *candidate in NSApp.orderedWindows) {
        if ([candidate isKindOfClass:GAComparisonWindow.class] && GACanCascadeFromWindow(candidate, screen))
            return candidate;
    }
    return nil;
}

@implementation GAComparisonWindowController
@synthesize sidebarHidden = _sidebarHidden;

- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices settings:(NSDictionary *)settings
                           menu:(NSMenu *)menu onScreen:(NSScreen *)screen {
    return [self initWithChoices:choices settings:settings menu:menu onScreen:screen duplicating:nil];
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

- (instancetype)initDuplicating:(GAComparisonWindowController *)source menu:(NSMenu *)menu
                 avoidingNames:(NSSet<NSString *> *)names {
    NSMutableDictionary *settings = [source previewSettings];
    settings[@"colors"] = source.previewColors.representation;
    settings[@"duplicateTitle"] = [source nextTitleAvoidingNames:names];
    return [self initWithChoices:nil settings:settings menu:menu onScreen:source.window.screen duplicating:source];
}

- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices settings:(NSDictionary *)settings
                           menu:(NSMenu *)menu onScreen:(NSScreen *)display duplicating:(GAComparisonWindowController *)source {
    NSDictionary *defaults = [NSUserDefaults.standardUserDefaults dictionaryForKey:GAComparisonDefaults];
    GAFontCollection *collection = settings[@"savedCollection"];
    NSDictionary *preview = collection.snapshot ?: settings;
    BOOL vertical = GAPreviewVertical(preview, defaults);
    NSWindow *previous = source.window ?: GAFrontComparisonWindow(display);
    // Open saved collections and blank windows with the sidebar. A file batch
    // may resolve to just one face, so its count cannot identify Current Font.
    BOOL hidden = source ? source.sidebarHidden : choices.count && !collection && ![settings[@"fromPanelButton"] boolValue];
    BOOL fitToFonts = !source && choices.count && ![settings[@"fromCurrentFont"] boolValue];
    CGFloat width = source ? source.currentSidebarWidth : [defaults[@"sidebarWidth"] doubleValue];
    width = GAClampedSidebarWidth(width);
    NSSize size;
    if (source) size = previous.frame.size;
    else if (defaults[@"windowSize"]) size = NSSizeFromString(defaults[@"windowSize"]);
    else size = vertical ? NSMakeSize(600, 750) : NSMakeSize(750, 500);
    // Keep the saved dimension along the text and fit only the stacking axis.
    if (fitToFonts) {
        if (vertical) size.width = 1000 + (hidden ? 0 : width + 1);
        else size.height = 1000;
    }
    if (!hidden) size.width = MAX(size.width, GAMinimumSidebarWidth + 1 + GAMinimumPreviewDimension);
    display = display ?: previous.screen ?: NSScreen.mainScreen;
    NSRect screen = display.visibleFrame;
    if (!NSIsEmptyRect(screen)) {
        size.width = MIN(size.width, NSWidth(screen));
        size.height = MIN(size.height, NSHeight(screen));
    }
    if (!hidden) width = MIN(width, MAX(GAMinimumSidebarWidth, size.width - 1 - GAMinimumPreviewDimension));
    NSRect frame = {NSZeroPoint, size};
    GAComparisonWindow *window = [[GAComparisonWindow alloc] initWithContentSize:size
        draggedTypes:@[NSPasteboardTypeFileURL, GAComparisonDragType, NSPasteboardTypeString]];
    if (!(self = [super initWithWindow:window])) return nil;
    __weak typeof(self) weakSelf = self;
    window.onFontDrop = ^(NSArray<NSURL *> *urls) { [weakSelf addURLs:urls]; };
    window.contentMinSize = NSMakeSize(GAMinimumPreviewDimension, GAMinimumPreviewDimension);
    _sidebarHidden = hidden;
    _sidebarWidth = width;
    window.toolbarStyle = GAInputToolbarStyle(hidden);
    _loads = [NSMutableArray array];
    _collectionsMenu = menu;
    _displaySamples = @[];
    _sourceName = [settings[@"sourceName"] copy];
    _duplicateTitle = [settings[@"duplicateTitle"] copy];
    _depth = GAComparisonDepth([(preview[@"depth"] ?: defaults[@"depth"]) doubleValue] ?: GADefaultPreviewDepth);
    _vertical = vertical;
    [self updateToolbarAppearance];
    _previewColors = [[GAPreviewColors alloc] initWithRepresentation:settings[@"colors"]];
    _inputText = preview[@"text"] ?: @"";
    _pointSize = 36;
    _measure = [[GAComparisonTextView alloc] initWithTextKit2];
    [self loadTextStyle:preview defaults:defaults];
    [self updateTextStyle];
    _fits = [NSMutableDictionary dictionary];

    _sidebar = [GAComparisonSidebar new];
    _sidebar.delegate = self;
    NSViewController *detail = [NSViewController new];
    _previewContainer = [[GAPreviewBackgroundView alloc] initWithFrame:window.contentView.bounds];
    detail.view = _previewContainer;
    _split = GAInputSidebarSplit(_sidebar, detail, hidden, width);
    NSSplitViewItem *sidebarItem = _split.splitViewItems.firstObject;
    _split.splitViewItems.lastObject.minimumThickness = GAMinimumPreviewDimension;
    window.contentViewController = _split;
    [window setFrame:frame display:NO];
    _toolbarInput = [GAGlyphInputField toolbarInputWithDelegate:self];
    _input = hidden ? _toolbarInput : _sidebar.sidebarInputField;
    [_toolbarInput limitWidthTo:NSWidth(window.frame)];
    _inputEditor = [[GAComparisonInputEditor alloc] initWithTextKit2];
    _history = [GAComparisonHistory new];
    window.delegate = self;
    _inputEditor.inputUndoManager = _history;
    _input.attributedStringValue = GAFieldTextFromModelText([[NSAttributedString alloc] initWithString:_inputText],
        _input.font, NSColor.controlTextColor);
    _inputEditor.textStorage.attributedString = _input.attributedStringValue;
    for (NSNotificationName name in @[NSUndoManagerDidUndoChangeNotification, NSUndoManagerDidRedoChangeNotification])
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(undoDidChange:)
            name:name object:window.undoManager];
    window.toolbar = GAInputToolbar(NSUUID.UUID.UUIDString, self);
    if (@available(macOS 26.0, *)) [_sidebar enableScrollEdgeEffectForSplitViewItem:sidebarItem];
    GAUpdateSidebarInsets(_split, hidden);
    _sidebar.sidebarInputField.editable = !hidden;
    _sidebar.sidebarInputField.selectable = !hidden;
    GALayoutOpeningSidebar(_split, width);

    _scroll = [[GAGlyphPreviewScrollView alloc] initWithFrame:window.contentView.bounds];
    _scroll.contentView = [[GAComparisonClipView alloc] initWithFrame:_scroll.bounds];
    _scroll.translatesAutoresizingMaskIntoConstraints = NO;
    _scroll.automaticallyAdjustsContentInsets = hidden;
    GAComparisonFlow *flow = [GAComparisonFlow new];
    flow.owner = self;
    _flow = flow;
    _flow.minimumLineSpacing = 0;
    _flow.minimumInteritemSpacing = 0;
    _list = [[GAComparisonList alloc] initWithFrame:_scroll.contentView.bounds];
    _list.owner = self;
    _list.collectionViewLayout = _flow;
    [self updatePreviewBackground];
    GAComparisonSeparators *separators = [GAComparisonSeparators new];
    separators.owner = self;
    _list.backgroundViewScrollsWithContent = YES;
    _list.backgroundView = separators;
    _list.selectable = YES;
    [_list registerClass:GAComparisonItem.class forItemWithIdentifier:@"Sample"];
    [_list registerForDraggedTypes:@[GAComparisonDragType]];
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
        _toolbarLine = [GAComparisonToolbarLine new];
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
    if (fitToFonts) {
        // Balance the toolbar with equal space below the rows at opening only.
        CGFloat sidebar = vertical && !hidden ? width + 1 : 0;
        CGFloat margins = !vertical && hidden ? 2 * (NSHeight(window.frame) - NSHeight(window.contentLayoutRect)) : 0;
        CGFloat limit = vertical ? size.width : size.height;
        _fitBeforeShowing = GAOpeningFitPointsPerSample * choices.count + margins + sidebar < limit;
        // Zoom fixes the actual row height or column width before text fitting.
        CGFloat stack = MAX(GAMinimumPreviewDimension, self.rowStep * choices.count + margins) + sidebar;
        if (stack < limit) {
            if (vertical) frame.size.width = stack;
            else frame.size.height = stack;
            [window setFrame:frame display:NO];
            [window.contentView.superview layoutSubtreeIfNeeded];
        }
    }
    if (source) [self duplicateRowsFrom:source];
    else [self openSamples:[GAComparisonSample samplesForChoices:choices] savedCollection:collection restorePin:YES];
    _fitBeforeShowing = NO;
    [self updateToolbarAppearance];
    window.initialFirstResponder = _input;
    if (!previous) [window center];
    GAPlaceFontWindow(window, display, previous, NSMaxYEdge);
    return self;
}

#pragma mark - Collections sidebar

- (CGFloat)currentSidebarWidth {
    return self.sidebarHidden || self.sidebarTransition ? self.sidebarWidth : NSWidth(self.sidebar.view.frame);
}

- (void)reloadCollectionNames:(NSArray<NSString *> *)names counts:(NSArray<NSNumber *> *)counts {
    [self.sidebar reloadNames:names counts:counts];
    [self discardDeletedLoads];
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
    if (self.sidebarTransition || self.dragSources) return;
    NSWindow *window = self.window;
    BOOL hidden = !self.sidebarHidden;
    BOOL editing = self.input.currentEditor != nil;
    NSRange range = editing ? self.inputEditor.selectedRange : NSMakeRange(NSNotFound, 0);
    NSView *oldList = self.activeList;
    BOOL leavingList = window.firstResponder == oldList ||
        (hidden && !editing && [window.firstResponder isKindOfClass:NSText.class]);
    if ((editing || leavingList) && ![window makeFirstResponder:nil]) return;
    [self endComparison];
    NSSplitViewItem *item = self.split.splitViewItems.firstObject;
    if (hidden) {
        self.sidebarWidth = self.currentSidebarWidth;
        [self.sidebar setSidebarContentTopPinned:YES];
    }
    self.sidebarTransition = YES;
    _sidebarHidden = hidden;
    self.input.editable = NO;
    self.input.selectable = NO;
    self.input = hidden ? self.toolbarInput : self.sidebar.sidebarInputField;
    self.input.editable = YES;
    self.input.selectable = YES;
    self.input.attributedStringValue = self.inputEditor.textStorage;
    window.toolbarStyle = GAInputToolbarStyle(hidden);
    GAUpdateSidebarInsets(self.split, hidden);
    if (!hidden) [self.sidebar setSidebarContentTopPinned:NO];
    NSToolbar *toolbar = window.toolbar;
    GAReplaceToolbarItems(toolbar, [self toolbarDefaultItemIdentifiers:toolbar]);
    window.initialFirstResponder = self.input;

    GAPreserveScrollPosition(self.scroll, ^{
        [self updateToolbarClearance];
        if (hidden && self.vertical) {
            // AppKit validates column height as soon as the toolbar inset returns.
            [window.contentView.superview layoutSubtreeIfNeeded];
            NSRect content = [self.scroll convertRect:window.contentLayoutRect fromView:nil];
            CGFloat height = NSHeight(NSIntersectionRect(self.scroll.contentView.frame, content));
            self.flow.itemSize = NSMakeSize(self.flow.itemSize.width, MAX(1, floor(height)));
        }
        self.scroll.automaticallyAdjustsContentInsets = hidden;
        if (!hidden) self.scroll.contentInsets = NSEdgeInsetsZero;
        [self.scroll tile];
        [window.contentView.superview layoutSubtreeIfNeeded];
    });
    [self updateToolbarAppearance];
    void (^finish)(void) = ^{
        if (!hidden) {
            [self.sidebar prepareInputLayout];
            NSInteger row = self.sidebar.tableView.selectedRow;
            if (row >= 0) [self.sidebar.tableView scrollRowToVisible:row];
        }
        self.sidebarTransition = NO;
        [window.contentView.superview layoutSubtreeIfNeeded];
        if (self.pendingNaming) {
            dispatch_block_t begin = self.pendingNaming;
            self.pendingNaming = nil;
            begin();
            // A superseded save leaves normal focus restoration to this transition.
            if (self.sidebarTransition) return;
        }
        // A click or keyboard command during the transition owns the new focus and selection.
        if (window.firstResponder != window && window.firstResponder != oldList) return;
        if (editing && [window makeFirstResponder:self.input]) {
            self.inputEditor.selectedRange = GAClampedInputSelection(range, self.inputEditor.string.length);
        } else if (!hidden || leavingList || window.firstResponder == oldList) [self focusList];
    };
    GASetSidebarCollapsed(window, item, hidden, finish);
}

#pragma mark - Toolbar

- (GACollectionCommand)addFontsCommand {
    return (GACollectionCommand){NSLocalizedString(@"Add Fonts…", @"Add fonts to comparison"),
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
    NSUInteger index = GAIndexOfToolbarItem(toolbar, GAComparisonAdd);
    return index == NSNotFound ? nil : toolbar.items[index];
}

- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar {
    return self.sidebarHidden ? @[GAComparisonAdd, GAComparisonInput, NSToolbarFlexibleSpaceItemIdentifier]
        : @[NSToolbarFlexibleSpaceItemIdentifier, GAComparisonAdd, NSToolbarSidebarTrackingSeparatorItemIdentifier];
}
- (NSSet *)toolbarImmovableItemIdentifiers:(NSToolbar *)toolbar {
    return [NSSet setWithArray:[self toolbarAllowedItemIdentifiers:toolbar]];
}
- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar {
    return @[GAComparisonAdd, GAComparisonInput, NSToolbarFlexibleSpaceItemIdentifier,
             NSToolbarSidebarTrackingSeparatorItemIdentifier];
}

- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSString *)identifier
    willBeInsertedIntoToolbar:(BOOL)insert {
    NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:identifier];
    if ([identifier isEqual:GAComparisonAdd]) {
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
    } else if ([identifier isEqual:GAComparisonInput]) {
        GAConfigureInputItem(item, self.toolbarInput);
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

- (BOOL)hasFonts { return self.displaySamples.count > 0; }
- (BOOL)canCopyFonts { return self.samples.count > 0 && !self.hasPendingLoads; }

- (void)copyFontsToPasteboard {
    if (!self.canCopyFonts) return;
    NSMutableArray *choices = [NSMutableArray arrayWithCapacity:self.samples.count];
    for (GAComparisonSample *sample in self.samples) [choices addObject:sample.choice];
    GACopyComparisonChoices(choices);
}

- (void)addFilesToCopy:(GAFontBookCopy *)copy {
    for (GAComparisonSample *sample in self.samples)
        [copy addFile:sample.choice.url reference:sample.choice.fileReference];
}

#pragma mark - Collection identity and persistence

- (NSUndoManager *)windowWillReturnUndoManager:(NSWindow *)window { return self.history; }

- (BOOL)canSaveCollection {
    return (self.savedCollection || self.samples.count) && self.latestSwitchIndex == NSNotFound &&
        !self.pendingNaming && !self.dragSources && !self.needsMemberRefresh && !self.inputEditor.hasMarkedText;
}

- (BOOL)busyWithCollection {
    return self.hasPendingLoads || self.loadDeferrals || self.sidebarTransition || self.sidebar.renamingName;
}

- (GAFontCollection *)savedCollection { return self.collection.name ? self.collection : nil; }

- (void)attachCollection:(GAFontCollection *)collection rows:(NSArray<GAComparisonSample *> *)samples {
    if (!collection || collection.deleted) collection = [[GAFontCollection alloc] initWithSamples:samples];
    if (self.collection == collection) return;
    [self.collection.windows removeObject:self];
    // View-only unpins and scroll anchors belong to one visit to a collection.
    if (_viewSession) [self.history removeAllActionsWithTarget:_viewSession];
    self.viewSession = [NSObject new];
    self.importSequence++;
    self.collection = collection;
    [collection.windows addObject:self];
    self.history.sharedHistory = collection.history;
    self.needsSavedPreview = self.needsMemberRefresh = self.adoptIncomingPin = NO;
}

- (void)useSavedCollection:(GAFontCollection *)collection rows:(NSArray<GAComparisonSample *> *)samples {
    [self attachCollection:collection rows:samples];
    // A family or folder is only a suggested name, never a save destination.
    NSString *title = self.collection.name ?: self.sourceName;
    self.toolbarInput.placeholderString = title ?: GAInputPlaceholder();
    if (!title) title = self.duplicateTitle;
    if (!title && samples.count) {
        title = [NSString localizedStringWithFormat:
            NSLocalizedString(@"%@ (%lu)", @"First font and item count of an unnamed collection"),
            samples.firstObject.choice.title, (unsigned long)samples.count];
    }
    self.window.title = title ?: NSLocalizedString(@"Collections", @"Font collection window");
}

- (GAFontCollection *)nameTemporaryCollection:(NSString *)name snapshot:(NSDictionary *)snapshot {
    [self.inputEditor breakUndoCoalescing];
    // Once the collection has its own sidebar entry, redoing the departure would
    // just navigate between two saved collections. Keep its membership redo intact.
    [self.history removeAllActionsWithTarget:self.collection];
    [self.collection nameTemporaryCollection:name snapshot:snapshot];
    [self useSavedCollection:self.collection rows:self.samples];
    [self syncSidebarSelection];
    return self.collection;
}

- (void)detachSavedCollection {
    // Preserve the title and rows as this window starts a private collection history.
    [self attachCollection:nil rows:self.samples];
    self.toolbarInput.placeholderString = GAInputPlaceholder();
    [self syncSidebarSelection];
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
    GAComparisonSample *pin = [self sampleForMember:self.savedCollection.savedPin inRows:self.samples];
    [self applySavedPreview:self.savedCollection.snapshot pin:pin];
}

- (NSArray<NSDictionary *> *)fontReferences {
    [self refreshFileLocations];
    NSMutableArray *refs = [NSMutableArray array];
    for (GAComparisonSample *sample in self.samples) [refs addObject:sample.choice.reference];
    return refs;
}

- (void)refreshSourceLabels {
    [GAComparisonSample updateSourceLabels:self.displaySamples];
    [self updateVisibleItemsRefreshingText:YES];
}

// The resolved URL is shared, but each window formats its own source labels.
- (BOOL)refreshFileLocationsInRows:(NSArray *)rows {
    if (![GAComparisonSample refreshFileLocations:rows]) return NO;
    for (GAComparisonWindowController *window in self.collection.windows)
        if (window != self) [window refreshSourceLabels];
    return YES;
}

- (void)refreshFileLocations {
    if ([self refreshFileLocationsInRows:self.displaySamples]) [self refreshSourceLabels];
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
    snapshot[@"fonts"] = self.fontReferences;
    if (self.pinnedSample) {
        NSUInteger index = [self.samples indexOfObjectIdenticalTo:self.pinnedSample];
        if (index != NSNotFound) snapshot[@"pinnedIndex"] = @(index);
    }
    return snapshot;
}

- (void)saveOpeningSettings {
    NSMutableDictionary *settings = [self layoutSettings];
    settings[@"windowSize"] = NSStringFromSize(self.windowedSize);
    settings[@"sidebarWidth"] = @(self.currentSidebarWidth);
    [NSUserDefaults.standardUserDefaults setObject:settings forKey:GAComparisonDefaults];
}

+ (void)restoreOpeningSettings {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:GAComparisonDefaults];
}

#pragma mark - Preview colors

- (void)updatePreviewBackground {
    NSColor *color = [self.previewColors colorForRole:GAPreviewColorBackground];
    self.previewContainer.previewColors = self.previewColors;
    self.scroll.backgroundColor = color;
    self.list.backgroundColors = @[color];
    self.toolbarLine.needsDisplay = YES;
}

- (void)refreshColors {
    [self updatePreviewBackground];
    self.list.backgroundView.needsDisplay = YES;
    for (GAComparisonItem *item in self.list.visibleItems) [item refreshColors:self.previewColors];
}

- (void)applyPreviewColorRepresentation:(NSDictionary *)representation {
    self.previewColors = [[GAPreviewColors alloc] initWithRepresentation:representation];
    [self refreshColors];
}

- (void)setPreviewColor:(NSColor *)color forRole:(GAPreviewColorRole)role {
    [self.previewColors setColor:color forRole:role];
    if (role != GAPreviewColorBackground) {
        [self refreshColors];
        return;
    }
    [self updatePreviewBackground];
    // Only the reference paints an opaque background over the scrolling rows.
    if (self.pinnedSample) {
        NSIndexPath *path = [NSIndexPath indexPathForItem:[self oppositeIndex:0] inSection:0];
        [self.list itemAtIndexPath:path].view.needsDisplay = YES;
    }
}

#pragma mark - Selection and pinning

// Model order is stable across orientations. Only the physical columns reverse.
- (NSUInteger)oppositeIndex:(NSUInteger)index {
    return self.vertical && index < self.displaySamples.count ? self.displaySamples.count - 1 - index : index;
}

- (NSUInteger)selectedSample {
    return [self oppositeIndex:self.list.selectionIndexes.firstIndex];
}

- (GAComparisonSample *)selectedRow {
    NSUInteger index = self.selectedSample;
    return index < self.displaySamples.count ? self.displaySamples[index] : nil;
}

// A path may now hold a different file. Prefer the live file identity for
// in-memory matches, keeping the saved path format for reopening collections.
static BOOL GASameComparisonFile(GAFontChoice *a, GAFontChoice *b) {
    if (a.fileReference && b.fileReference) return [a.fileReference isEqual:b.fileReference];
    return [a.url.path isEqual:b.url.path];
}

static BOOL GASameComparisonChoice(GAFontChoice *a, GAFontChoice *b) {
    return GASameComparisonFile(a, b) &&
           [a.reference[@"face"] isEqual:b.reference[@"face"]] &&
           [a.reference[@"axes"] isEqual:b.reference[@"axes"]];
}

// Returning to a collection restores the original occurrence even when
// another copy precedes it.
static GAComparisonSample *GAMatchingPin(GAComparisonSample *pin, NSArray *incoming) {
    if (!pin) return nil;
    GAComparisonSample *match = nil;
    for (GAComparisonSample *row in incoming) {
        if (row.member == pin.member) return row;
        if (!match && GASameComparisonChoice(row.choice, pin.choice)) match = row;
    }
    return match;
}

// Only an exact row belongs to the collection. A carried pin can coexist with
// an explicit Shift-copy of the same face and instance.
static NSArray *GARowsForDisplay(NSArray *samples, GAComparisonSample *pin) {
    if (!pin) return samples;
    NSUInteger index = [samples indexOfObjectIdenticalTo:pin];
    if (index == 0) return samples;
    NSMutableArray *rows = samples.mutableCopy;
    if (index != NSNotFound) [rows removeObjectAtIndex:index];
    [rows insertObject:pin atIndex:0];
    return rows;
}

- (GAComparisonPin)pinForSample:(GAComparisonSample *)sample {
    if (sample != self.pinnedSample) return GAComparisonPinNone;
    // Only a reference carried over from another collection adds a display row.
    return self.displaySamples.count > self.samples.count ? GAComparisonPinTemporary : GAComparisonPinInCollection;
}

- (void)reloadDisplayKeepingComparison:(BOOL)keep pathsChanged:(BOOL)pathsChanged {
    if (!keep) [self endComparison];
    self.list.selectionIndexes = NSIndexSet.indexSet;
    NSArray *previous = self.displaySamples;
    self.displaySamples = GARowsForDisplay(self.samples, self.pinnedSample);
    // Reordering the same rows doesn't change their labels or common size.
    BOOL reordered = previous == self.displaySamples || (previous.count == self.displaySamples.count &&
        [[NSSet setWithArray:previous] isEqualToSet:[NSSet setWithArray:self.displaySamples]]);
    if (!reordered || pathsChanged) [GAComparisonSample updateSourceLabels:self.displaySamples];
    [self updateColumnInset:self.scroll.contentSize.width];
    [self.list reloadData];
    [self updateToolbarClearance];
    self.list.backgroundView.needsDisplay = YES;
    if (!reordered) [self fitText];
    [self updateItemSizeForViewport:self.scroll.contentSize];
}

- (void)selectSample:(GAComparisonSample *)selection restoringPosition:(CGFloat)position {
    NSUInteger index = selection ? [self.displaySamples indexOfObjectIdenticalTo:selection] : NSNotFound;
    if (index != NSNotFound)
        self.list.selectionIndexes = [NSIndexSet indexSetWithIndex:[self oppositeIndex:index]];
    if (isfinite(position)) {
        [self restoreReadingPosition:position atFraction:0.5];
    } else if (index != NSNotFound && selection != self.pinnedSample) {
        [self revealSelection];
    }
}

- (void)showReferenceInItem:(GAComparisonItem *)item {
    if (item.representedObject == self.comparisonSample) return;
    [item showReference:self.comparisonSample text:self.inputText pointSize:self.pointSize
          atSourceIndex:self.comparisonIndex];
}

- (NSIndexPath *)previewAtPoint:(NSPoint)point sourceIndex:(NSUInteger *)sourceIndex {
    if (sourceIndex) *sourceIndex = NSNotFound;
    if (!NSPointInRect(point, self.visibleContent)) return nil;
    NSIndexPath *path = [self.list indexPathForItemAtPoint:point];
    if (!path || !sourceIndex || !self.inputText.length) return path;
    GAComparisonItem *item = (id)[self.list itemAtIndexPath:path];
    if (!item) return nil;
    NSPoint local = [item.view convertPoint:point fromView:self.list];
    *sourceIndex = [item sourceIndexAtPoint:local text:self.inputText];
    return path;
}

- (void)compareAtPoint:(NSPoint)point {
    if (self.dragSources || self.comparisonSample) return;
    NSUInteger sourceIndex;
    NSIndexPath *path = [self previewAtPoint:point sourceIndex:&sourceIndex];
    if (!path) return;
    // A pending addition should respect this position even after Space is released.
    [self noteBrowsing];
    // Keep the exact occurrence under the pointer even if it scrolls out of view.
    self.comparisonSample = self.pinnedSample ?: [self.list sampleAtPath:path];
    self.comparisonIndex = sourceIndex;
    // Include the row beneath the pin. Scrolling can expose it without reuse.
    for (GAComparisonItem *item in self.list.visibleItems) [self showReferenceInItem:item];
}

- (void)endComparison {
    if (!self.comparisonSample) return;
    self.comparisonSample = nil;
    for (GAComparisonItem *item in self.list.visibleItems) [item hideReference];
}

- (void)pinSample:(NSMenuItem *)item {
    GAComparisonSample *sample = item.representedObject;
    if (self.needsMemberRefresh || ![self.displaySamples containsObject:sample]) return;
    // A context click can leave the input editor focused. Let Space work
    // immediately after pinning without also moving focus on unpin.
    if (sample != self.pinnedSample && ![self focusList]) return;
    [self noteBrowsing];
    if (sample == self.pinnedSample) {
        GAComparisonSample *selection = self.selectedRow;
        if (selection == sample) selection = nil;
        if ([self pinForSample:sample] == GAComparisonPinTemporary) {
            [self removeSample:sample selecting:selection];
            return;
        }
        [self recordCollectionChange:GAComparisonUnpin];
        CGFloat position = [self positionAfterUnpinning:[self readingPositionAtFraction:0.5]];
        self.pinnedSample = nil;
        self.positionBeforePin = nil;
        [self reloadDisplayKeepingComparison:NO pathsChanged:NO];
        [self selectSample:selection restoringPosition:position];
        return;
    }
    // Replacing a carried reference also removes it from this window.
    if (self.pinnedSample && [self pinForSample:self.pinnedSample] == GAComparisonPinTemporary)
        [self recordCollectionChange:GAComparisonUnpin];
    CGFloat position = [self readingPositionAtFraction:0.5];
    CGFloat unpinned = [self positionAfterUnpinning:position];
    GAComparisonSample *anchor = [self sampleAtReadingPosition:position];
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
- (void)replacePinWithSample:(GAComparisonSample *)row {
    GAComparisonSample *pin = self.pinnedSample;
    if (pin && row && pin != row) {
        if (self.comparisonSample == pin) self.comparisonSample = row;
        for (GAComparisonLoad *pending in self.loads)
            if (!pending.destination) [pending.insertion replacePin:pin withSample:row];
    }
    self.pinnedSample = row;
}

- (void)loadSamples:(NSArray *)samples keepingComparison:(BOOL)keep matchingPinIn:(NSArray *)incoming {
    self.positionBeforePin = nil;
    self.samples = samples;
    // Resolve old and incoming rows together at commit time, including a
    // reference carried from another collection and rows retained only by undo.
    GAComparisonSample *pin = self.pinnedSample;
    BOOL carried = pin && ![samples containsObject:pin];
    BOOL moved = [self refreshFileLocationsInRows:carried
        ? [samples arrayByAddingObject:pin] : samples];
    // A regular import can adopt a temporary reference. Reordering, copying
    // and restoring a snapshot preserve the distinction between identical rows.
    if (carried && incoming.count) {
        GAComparisonSample *match = GAMatchingPin(pin, incoming);
        if (match) [self replacePinWithSample:match];
    }
    [self reloadDisplayKeepingComparison:keep pathsChanged:moved];
    [self syncSidebarSelection];
}

- (void)duplicateRowsFrom:(GAComparisonWindowController *)source {
    // Share immutable choices only. A repeated choice can be pinned at any occurrence.
    NSMutableArray *rows = [NSMutableArray arrayWithCapacity:source.samples.count];
    for (GAComparisonSample *sample in source.samples) {
        GAComparisonSample *row = [[GAComparisonSample alloc] initWithChoice:sample.choice];
        [rows addObject:row];
        if (sample == source.pinnedSample) self.pinnedSample = row;
    }
    // A carried reference stays outside the saved order, even when it is the only row.
    if (source.pinnedSample && !self.pinnedSample)
        self.pinnedSample = [[GAComparisonSample alloc] initWithChoice:source.pinnedSample.choice];
    [self useSavedCollection:nil rows:rows];
    [self loadSamples:rows keepingComparison:NO matchingPinIn:nil];
    [self restoreReadingPosition:[source readingPositionAtFraction:0] atFraction:0];
}

- (GAComparisonSample *)sampleForMember:(GAFontCollectionMember *)member inRows:(NSArray<GAComparisonSample *> *)rows {
    if (member) for (GAComparisonSample *sample in rows)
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
    GAComparisonSample *anchor = [self sampleAtReadingPosition:position];
    GAComparisonSample *selection = self.selectedRow;
    NSArray *rows = [self.collection rowsReusing:self.samples];
    if ([rows isEqual:self.samples]) return;
    GAComparisonSample *pin = self.pinnedSample;
    if (pin && ![rows containsObject:pin]) {
        NSUInteger oldIndex = [self.samples indexOfObjectIdenticalTo:pin];
        // A normal addition can adopt a temporary pin, while an explicit
        // copy keeps both occurrences. Never transfer to a surviving sibling.
        if (oldIndex != NSNotFound) {
            NSUInteger index = GACollectionReplacementIndex(self.samples, oldIndex, rows,
                ^BOOL(GAComparisonSample *a, GAComparisonSample *b) { return GASameComparisonChoice(a.choice, b.choice); });
            GAComparisonSample *replacement = index == NSNotFound ? nil : rows[index];
            [self replacePinWithSample:[self.samples containsObject:replacement] ? nil : replacement];
        } else if (adopt) {
            NSSet *old = [NSSet setWithArray:self.samples];
            for (GAComparisonSample *row in rows) {
                if (![old containsObject:row] && GASameComparisonChoice(pin.choice, row.choice)) {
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

// Shared membership and private viewing choices have different lifetimes.
// Restore the user's own reading position, never the other window's pin or scroll.
- (dispatch_block_t)restoreViewForChange:(GAComparisonChange)change originatingHere:(BOOL)local {
    [self.inputEditor breakUndoCoalescing];
    NSArray *rows = self.samples;
    GAComparisonSample *pin = self.pinnedSample;
    BOOL dragging = local && self.draggedSample != nil;
    GAComparisonSample *selection = dragging && self.draggedSample != pin ? self.draggedSample : self.selectedRow;
    CGFloat position = dragging ? self.dragStartPosition : [self readingPositionAtFraction:0.5];
    GAComparisonSample *anchor = [self sampleAtReadingPosition:position];
    __weak typeof(self) weakSelf = self;
    return ^{
        GAComparisonWindowController *window = weakSelf;
        if (window.loadDeferrals) {
            window.needsMemberRefresh = YES;
            return;
        }
        GAComparisonSample *current = window.pinnedSample;
        GAComparisonSample *survivor = [window sampleForMember:current.member inRows:rows];
        if (local && change == GAComparisonPlacePin) window.pinnedSample = pin;
        else if (survivor) [window replacePinWithSample:survivor];
        else if (current && [window.samples containsObject:current] && ![rows containsObject:current]) {
            [window replacePinWithSample:GASameComparisonChoice(pin.choice, current.choice) ? pin : nil];
        } else if (pin && [rows containsObject:pin] && ![window.samples containsObject:pin] &&
                   (!current || (![window.samples containsObject:current] && GASameComparisonChoice(pin.choice, current.choice)))) {
            [window replacePinWithSample:pin];
        }
        [window loadSamples:[window.collection rowsReusing:rows] keepingComparison:NO matchingPinIn:nil];
        CGFloat restored = anchor && window.pinnedSample != pin
            ? [window positionForSample:anchor previousPosition:position] : position;
        [window selectSample:selection restoringPosition:restored];
    };
}

- (void)revealFirstUnpinnedSample {
    // Revealing the always-visible pin would leave the previous preview scrolled.
    NSUInteger first = self.pinnedSample ? 1 : 0;
    if (first >= self.displaySamples.count) return;
    self.list.selectionIndexes = [NSIndexSet indexSetWithIndex:[self oppositeIndex:first]];
    [self restoreReadingPosition:first atFraction:0];
}

#pragma mark - Undo and redo

static NSString *GAComparisonActionName(GAComparisonChange change) {
    switch (change) {
        case GAComparisonCopyFont:
        case GAComparisonAddFonts: return NSLocalizedString(@"Add Fonts", @"Undo adding comparison fonts");
        case GAComparisonRemoveFont: return NSLocalizedString(@"Remove from Collection", @"Remove a font from the collection only");
        case GAComparisonUnpin: return NSLocalizedString(@"Unpin", @"Unpin reference font");
        case GAComparisonPlacePin:
        case GAComparisonMoveFont: return NSLocalizedString(@"Move Font", @"Undo moving a comparison font");
        case GAComparisonSwitchCollection: return NSLocalizedString(@"Switch Collection", @"Return to an unsaved comparison");
    }
}

- (void)recordCollectionChange:(GAComparisonChange)change {
    if (change == GAComparisonUnpin) [self recordViewChange:change target:self.viewSession inHistory:self.history];
    else [self.collection recordChange:change action:GAComparisonActionName(change) inSession:self.viewSession];
}

// Navigation is not a collection edit. Keep one way back to a temporary comparison
// that has no sidebar entry. Its inverse captures the then-current destination.
- (void)recordTemporaryDeparture {
    if (self.savedCollection) return;
    GAComparisonHistory *history = self.history;
    if (!self.samples.count) {
        // An earlier return to this collection may still have a redo to the old destination.
        [history removeAllActionsWithTarget:self.collection];
        GAComparisonLoad *first = [self firstAdditionTo:self.collection];
        if (!first) return;
        // Reserve the departure order without changing either live undo stack.
        history = [GAComparisonHistory new];
        first.pendingReturn = history;
    }
    [self recordViewChange:GAComparisonSwitchCollection target:self.collection inHistory:history];
}

- (void)recordViewChange:(GAComparisonChange)change target:(id)undoTarget inHistory:(GAComparisonHistory *)history {
    BOOL switching = change == GAComparisonSwitchCollection;
    GAFontCollection *collection = switching ? self.collection : nil;
    NSArray *rows = self.samples;
    GAComparisonSample *selection = self.selectedRow;
    GAComparisonSample *pin = self.pinnedSample;
    NSNumber *positionBeforePin = self.positionBeforePin;
    CGFloat position = [self readingPositionAtFraction:0.5];
    [self.inputEditor breakUndoCoalescing];
    __weak typeof(self) weakSelf = self;
    __weak GAComparisonHistory *weakHistory = history;
    [history recordAction:GAComparisonActionName(change) target:undoTarget handler:^(id sender) {
        GAComparisonWindowController *target = weakSelf;
        [target noteBrowsing];
        [target recordViewChange:change target:sender inHistory:weakHistory];
        if (switching) {
            [target leaveLoadsBeforeIndex:target.loads.count];
            [target useSavedCollection:collection rows:rows];
        }
        NSArray *samples = [target.collection rowsReusing:rows];
        GAComparisonSample *restored = [target sampleForMember:pin.member inRows:samples];
        target.pinnedSample = restored ?: ([rows containsObject:pin] ? nil : pin);
        [target loadSamples:samples keepingComparison:NO matchingPinIn:nil];
        [target selectSample:selection restoringPosition:position];
        target.positionBeforePin = positionBeforePin;
    }];
}

#pragma mark - Insertion and deletion

- (GAComparisonInsertion *)dropInsertion {
    if (!self.dropBefore) return nil;
    return [self insertionAtRow:[self.displaySamples indexOfObjectIdenticalTo:self.dropBefore] pasteAfter:NO];
}

- (GAComparisonInsertion *)insertionAtRow:(NSUInteger)row pasteAfter:(BOOL)pasteAfter {
    return [[GAComparisonInsertion alloc] initAtRow:row inDisplay:self.displaySamples
                                            pinned:self.pinnedSample pasteAfter:pasteAfter];
}

- (void)insertLoadedSamples:(GAComparisonLoad *)load {
    GAFontCollection *collection = load.destination ?: self.collection;
    BOOL adopt = load.change == GAComparisonAddFonts;
    NSArray *rows = load.destination ? [collection rowsReusing:nil] : self.samples;
    GAFontCollectionMember *pin = load.destination ? load.destinationPin : self.pinnedSample.member;
    NSArray *samples = [load insertingInto:rows pinned:pin pending:self.loads];
    [collection recordChange:load.change action:GAComparisonActionName(load.change) inSession:load.destination ? nil : self.viewSession];
    if (load.destination) {
        // The user may already be back on this collection. Refresh it like any
        // other viewer, without revealing rows from a previous visit.
        [GAComparisonSample refreshFileLocations:samples];
        [collection commitRows:samples from:nil adopting:adopt];
        return;
    }
    NSArray<GAComparisonSample *> *added = load.samples;
    CGFloat position = [self readingPositionAtFraction:0.5];
    GAComparisonSample *previous = self.selectedRow;
    BOOL selectedPin = previous && previous == self.pinnedSample;
    // Follow the same occurrence after browsing or while holding Space,
    // even when the new rows are inserted ahead of it.
    BOOL comparing = self.comparisonSample != nil;
    BOOL preserve = load.preservePosition || comparing;
    GAComparisonSample *anchor = preserve ? [self sampleAtReadingPosition:position] : nil;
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
    GAComparisonSample *first = added.firstObject;
    if (first == self.pinnedSample) first = added.count > 1 ? added[1] : nil;
    if (first && !NSIsEmptyRect(self.viewport)) position = NAN;
    [self selectSample:first ?: previous restoringPosition:position];
}

- (void)noteBrowsing {
    // Only requests already waiting yield to the user's new position. A
    // programmatic reveal or layout pass never marks subsequent additions.
    for (GAComparisonLoad *load in self.loads) load.preservePosition = YES;
}

- (void)selectPathForBrowsing:(NSIndexPath *)path {
    // A click, drag or Return confirms a target even when it hasn't changed.
    [self noteBrowsing];
    if (path && [self.list.selectionIndexPaths containsObject:path]) return;
    self.list.selectionIndexPaths = path ? [NSSet setWithObject:path] : NSSet.set;
}

- (NSRect)contentRectAtPath:(NSIndexPath *)path {
    NSCollectionViewLayoutAttributes *item = [self.flow layoutAttributesForItemAtIndexPath:path];
    return item ? [GAComparisonItem contentRectForFrame:item.frame vertical:self.vertical] : NSZeroRect;
}

- (GAComparisonSample *)visibleSelection {
    GAComparisonSample *sample = self.selectedRow;
    if (!sample) return nil;
    NSIndexPath *path = self.list.selectionIndexPaths.anyObject;
    NSRect visible = sample == self.pinnedSample ? self.visibleContent : self.viewport;
    return NSIntersectsRect(visible, [self contentRectAtPath:path]) ? sample : nil;
}

- (void)openSampleAtPath:(NSIndexPath *)path hit:(GAGlyphLayoutRun *)hit {
    GAComparisonSample *sample = [self.list sampleAtPath:path];
    if (!sample) return;
    [self selectPathForBrowsing:path];
    if (![sample.choice.currentURL.path isEqual:sample.choice.url.path]) [self refreshFileLocations];
    self.openChoice(sample.choice, self.inputText, hit);
}

- (GAComparisonSample *)removeSample:(GAComparisonSample *)sample forward:(BOOL)forward {
    if (self.needsMemberRefresh) return nil;
    NSUInteger row = [self.displaySamples indexOfObjectIdenticalTo:sample];
    if (row == NSNotFound) return nil;
    [self noteBrowsing];
    // Follow reading order, skipping the pinned reference even at the end.
    GAComparisonSample *previous = row > (self.pinnedSample ? 1 : 0) ? self.displaySamples[row - 1] : nil;
    GAComparisonSample *next = row + 1 < self.displaySamples.count ? self.displaySamples[row + 1] : nil;
    BOOL removingPin = sample == self.pinnedSample;
    // The fallback is selectable on a fresh press, never by auto-repeat.
    GAComparisonSample *successor = forward ? next : previous;
    [self removeSample:sample selecting:successor ?: (previous ?: next)];
    // Removing the pin preserves the reading position, even far from the first row.
    if (removingPin && next && !self.visibleSelection) self.list.selectionIndexes = NSIndexSet.indexSet;
    return successor;
}

- (void)removeSample:(GAComparisonSample *)sample selecting:(GAComparisonSample *)selection {
    if (self.dragSources) [self finishReordering:NO];
    [self recordCollectionChange:[self pinForSample:sample] == GAComparisonPinTemporary
        ? GAComparisonUnpin : GAComparisonRemoveFont];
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
    NSRect bounds = self.scroll.contentView.bounds;
    if (self.vertical) bounds.origin.x += shift;
    else bounds.origin.y += shift;
    GAScrollToProposedBounds(self.scroll, bounds);
}

#pragma mark - Scrolling

// Exclude the part of the preview that scrolls under the toolbar.
- (NSRect)visibleContent {
    if (!self.sidebarHidden) return self.list.visibleRect;
    return NSIntersectionRect(self.list.visibleRect, [self.list convertRect:self.window.contentLayoutRect fromView:nil]);
}

- (CGFloat)rowStep {
    return self.vertical ? self.flow.itemSize.width : self.flow.itemSize.height;
}

- (NSRect)viewport {
    NSRect visible = self.visibleContent;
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
        NSRect content = [GAComparisonItem contentRectForFrame:item.frame vertical:self.vertical];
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
    NSArray<GAComparisonSample *> *rows = self.displaySamples;
    NSUInteger first = self.pinnedSample ? 1 : 0;
    if (first >= rows.count) return;
    CGFloat position = [self readingPositionAtFraction:0];
    if (!isfinite(position)) return;
    // Allow for pixel rounding at a boundary restored by the previous jump.
    CGFloat tolerance = 0.5 / self.rowStep;
    NSUInteger index = MIN(rows.count - 1, MAX((CGFloat)first, floor(position + tolerance)));
    // Skip a row only when its content has entirely passed the leading edge.
    if (index + 1 < rows.count) {
        NSIndexPath *path = [NSIndexPath indexPathForItem:[self oppositeIndex:index] inSection:0];
        NSRect content = [self contentRectAtPath:path];
        NSRect visible = self.viewport;
        BOOL passed = self.vertical ? NSMinX(content) >= NSMaxX(visible) : NSMaxY(content) <= NSMinY(visible);
        if (!NSIsEmptyRect(content) && passed) index++;
    }
    BOOL clippedTail = NO;
    if (forward || (position > index + tolerance && [self readingPositionAtFraction:1] >= rows.count - tolerance)) {
        GAFontChoice *current = rows[index].choice;
        NSUInteger next = index + 1;
        while (next < rows.count && GASameComparisonFile(rows[next].choice, current)) next++;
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
    while (index > first && GASameComparisonFile(rows[index - 1].choice, target)) index--;
    [self restoreReadingPosition:index atFraction:0];
}

// Navigation moves the viewport without changing the implicit keyboard target.
- (BOOL)scrollForEvent:(NSEvent *)event fromPreview:(BOOL)preview {
    // With the sidebar open, Up/Down belong to saved collections and Left/Right
    // always browse files. Option continues to work along either axis.
    BOOL horizontalKey = event.keyCode == 123 || event.keyCode == 124;
    BOOL verticalKey = event.keyCode == 125 || event.keyCode == 126;
    BOOL group = (horizontalKey || verticalKey) && GAModifiersAre(event.modifierFlags, NSEventModifierFlagOption);
    if (GAModifiersAre(event.modifierFlags, 0)) group = self.sidebarHidden && self.vertical ? verticalKey : horizontalKey;
    SEL command = group ? NULL : GAPreviewCommandForEvent(event);
    BOOL start = command == @selector(moveToBeginningOfDocument:);
    BOOL end = command == @selector(moveToEndOfDocument:);
    BOOL page = command == @selector(pageUp:) || command == @selector(pageDown:);
    if (!preview && !group && !page) return NO;
    BOOL sideways = command == @selector(moveLeft:) || command == @selector(moveRight:);
    if (!group && !start && !end && !page && !sideways && command != @selector(moveUp:) && command != @selector(moveDown:))
        return NO;
    if (!self.displaySamples.count || (sideways && !self.vertical) || NSIsEmptyRect(self.viewport)) return YES;
    [self.scroll layoutSubtreeIfNeeded];
    NSRect bounds = self.scroll.contentView.bounds;
    NSPoint origin = bounds.origin;
    if (group) {
        BOOL forward = verticalKey ? event.keyCode == 125 : event.keyCode == (self.vertical ? 123 : 124);
        [self scrollToSourceForward:forward];
    } else if (start || end) {
        GAScrollToReadingEdge(self.scroll, self.vertical, end);
    } else {
        CGFloat step = self.rowStep;
        if (page) step *= MAX(1, self.fullyVisibleSamples.count);
        BOOL forward = command == @selector(moveDown:) || command == @selector(moveLeft:) || command == @selector(pageDown:);
        if (self.vertical) bounds.origin.x += forward ? -step : step;
        else bounds.origin.y += forward ? step : -step;
        GAScrollToProposedBounds(self.scroll, bounds);
    }
    [self noteScrollFromOrigin:origin];
    return YES;
}

// Fractional row in reading order, measured in the scrollable part only.
// Zero tracks the edge beside the pin, one half tracks the viewport center.
- (CGFloat)readingPositionAtFraction:(CGFloat)fraction {
    NSRect rect = self.visibleContent;
    if (!self.displaySamples.count || NSIsEmptyRect(rect)) return NAN;
    CGFloat start = [self positionInList:NSMakePoint(NSMaxX(rect), NSMinY(rect))];
    if (self.vertical) start = self.displaySamples.count - start;
    CGFloat span = (self.vertical ? NSWidth(rect) : NSHeight(rect)) / self.rowStep;
    // When the pin fills the window, keep the reading position at its far edge.
    CGFloat pin = self.pinnedSample ? 1 : 0;
    return start + pin + fraction * MAX(0, span - pin);
}

// Keep either edge in place across reflow. When everything fits, prefer the
// beginning. In the middle, keep the same font and offset under the center.
- (GAComparisonAnchor)readingAnchor {
    CGFloat first = self.pinnedSample ? 1 : 0;
    CGFloat last = self.displaySamples.count;
    CGFloat tolerance = 0.5 / MAX(1, self.rowStep);
    CGFloat start = [self readingPositionAtFraction:0];
    if (start <= first + tolerance) return (GAComparisonAnchor){first, 0};
    CGFloat end = [self readingPositionAtFraction:1];
    if (end >= last - tolerance) return (GAComparisonAnchor){last, 1};
    return (GAComparisonAnchor){(start + end) * 0.5, 0.5};
}

// A pin can change the display order. Follow the exact occurrence among duplicates.
- (GAComparisonSample *)sampleAtReadingPosition:(CGFloat)position {
    return position >= (self.pinnedSample ? 1 : 0) && position < self.displaySamples.count
        ? self.displaySamples[(NSUInteger)position] : nil;
}

- (CGFloat)positionForSample:(GAComparisonSample *)sample previousPosition:(CGFloat)position {
    NSUInteger index = [self.displaySamples indexOfObjectIdenticalTo:sample];
    return index == NSNotFound ? position : index + (position - floor(position));
}

- (void)restoreReadingPosition:(CGFloat)position atFraction:(CGFloat)fraction {
    if (!isfinite(position)) return;
    [self.list layoutSubtreeIfNeeded];
    CGFloat current = [self readingPositionAtFraction:fraction];
    if (!isfinite(current)) return;
    NSRect bounds = self.scroll.contentView.bounds;
    CGFloat delta = (position - current) * self.rowStep;
    if (self.vertical) bounds.origin.x -= delta;
    else bounds.origin.y += delta;
    GAScrollToProposedBounds(self.scroll, bounds);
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

#pragma mark - Input

- (NSText *)windowWillReturnFieldEditor:(NSWindow *)sender toObject:(id)client {
    return client == self.input ? self.inputEditor : nil;
}

- (BOOL)canUseSavedText { return YES; }

- (GAGlyphInputEditor *)focusInputEditorForAppend:(BOOL)append {
    if (!GAEndInputEditingOutsideWindow(self.window)) return nil;
    if (!self.window.isKeyWindow) [self.window makeKeyAndOrderFront:nil];
    if (![self.inputEditor focusField:self.input appending:append]) return nil;
    [self prepareInputEditor];
    return self.inputEditor;
}

- (void)applyInputText:(NSString *)text append:(BOOL)append {
    [[self focusInputEditorForAppend:append] insertTextAsSeparateEdit:text append:append];
}

- (void)selectAll:(id)sender {
    [[self focusInputEditorForAppend:NO] selectAll:sender];
}

- (BOOL)canPasteIncludingText:(BOOL)includeText {
    NSPasteboard *board = NSPasteboard.generalPasteboard;
    if (GAChoicesOnPasteboard(board)) return YES;
    NSArray *types = board.types;
    if (![types containsObject:NSPasteboardTypeFileURL])
        return includeText && [types containsObject:NSPasteboardTypeString];
    return self.addFonts && GACanPasteFontURLs(board);
}

- (BOOL)pasteFontsFromPasteboard:(NSPasteboard *)board at:(GAComparisonInsertion *)gap {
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
- (GAComparisonSample *)keyboardSample {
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
    if (self.sidebarHidden) GACopyComparisonChoice(self.keyboardSample.choice);
    else if (self.sidebar.selectedName) [self copyFontsToPasteboard];
}

- (void)cut:(id)sender {
    GAComparisonSample *sample = self.keyboardSample;
    if (GACopyComparisonChoice(sample.choice)) [self removeSample:sample forward:YES];
}

- (void)delete:(id)sender {
    if (self.sidebarHidden) {
        GAComparisonSample *sample = self.keyboardSample;
        if (sample) [self removeSample:sample forward:YES];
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
    [self appendTextFromPasteboard:board];
}

- (BOOL)appendTextFromPasteboard:(NSPasteboard *)board {
    NSString *text = [board stringForType:NSPasteboardTypeString];
    if (!text.length) return NO;
    GAGlyphInputEditor *editor = [self focusInputEditorForAppend:YES];
    if (!editor) return NO;
    [editor insertTextAsSeparateEdit:GANormalizeInputLineBreaks(text) append:YES];
    return YES;
}

- (void)prepareInputEditor {
    GAPrepareInputEditor(self.inputEditor, self.input.font, NSColor.controlTextColor);
}

- (void)controlTextDidBeginEditing:(NSNotification *)notification {
    [self prepareInputEditor];
}

- (void)undoDidChange:(NSNotification *)notification {
    if (!self.input.currentEditor) self.input.attributedStringValue = self.inputEditor.textStorage;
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
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command {
    if (textView != self.inputEditor) return NO;
    return [self.inputEditor handleInputCommand:command finish:^(BOOL cancelled) {
        if ([self focusList] && self.sidebarHidden && !cancelled) [self selectVisibleSample];
    }];
}

#pragma mark - Preview layout

- (void)windowDidBecomeKey:(NSNotification *)notification {
    [self refreshFileLocations];
}
- (void)windowDidResignKey:(NSNotification *)notification {
    self.list.repeatDeleteTarget = nil;
    [self endComparison];
}
- (void)windowWillClose:(NSNotification *)notification {
    [self.collection.windows removeObject:self];
    for (GAComparisonLoad *load in self.loads) [load cancel];
    [self.loads removeAllObjects];
    self.switchFit = nil;
    [self endComparison];
    self.currentFit = nil;
}
- (void)clipBoundsDidChange:(NSNotification *)notification {
    self.positionBeforePin = nil;
    if (self.vertical) [self updateItemSizeForViewport:self.scroll.contentSize];
    // Edge scrolling can move rows beneath a stationary pointer.
    if (self.dragPreview && !self.pendingLandings) [self updateDragSlots];
    [self updateToolbarAppearance];
}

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
    GASetToolbarSeparatorStyle(self.window, overlap ? NSTitlebarSeparatorStyleAutomatic : NSTitlebarSeparatorStyleNone);
}

- (void)windowDidResize:(NSNotification *)notification {
    [self.toolbarInput limitWidthTo:NSWidth(self.window.frame)];
    [self updateItemSizeForViewport:self.scroll.contentSize];
}
- (void)zoomIn { [self resizeToDepth:self.depth * GAGlyphZoomStep]; }
- (void)zoomOut { [self resizeToDepth:self.depth / GAGlyphZoomStep]; }
- (void)resetZoom { [self resizeToDepth:GADefaultPreviewDepth]; }

- (void)magnify:(GAMagnificationGestureRecognizer *)pinch {
    if (pinch.state != NSGestureRecognizerStateBegan && pinch.state != NSGestureRecognizerStateChanged) return;
    [self resizeToDepth:self.depth * [pinch consumeScaleWithTrackpadSensitivity:0.8]];
}

- (BOOL)canZoomBy:(CGFloat)factor {
    return fabs(GAComparisonDepth(self.depth * factor) - self.depth) >= 1e-9;
}

- (void)resizeToDepth:(CGFloat)depth {
    depth = GAComparisonDepth(depth);
    CGFloat previous = self.depth;
    if (fabs(depth - previous) < 1e-9) return;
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
}

- (CGFloat)maximumPointSize {
    return self.depth * 0.6;
}

// Return whether the shared point size needs to be measured again.
- (BOOL)updateTextStyle {
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
    paragraph.alignment = self.textAlignment;
    NSDictionary *style = GAPreviewTextStyle(paragraph, self.underlined, self.struckThrough, self.outlined);
    if ([style isEqualToDictionary:self.sampleStyle]) return NO;
    self.sampleStyle = style;

    // Center and right alignment can shift the usage bounds without changing line breaks.
    // Justification can wrap differently. Legacy .notdef attachments also measure the stroke.
    NSMutableParagraphStyle *fitParagraph = [NSMutableParagraphStyle new];
    fitParagraph.alignment = self.textAlignment == NSTextAlignmentJustified ? NSTextAlignmentJustified : NSTextAlignmentLeft;
    BOOL measureStroke = NO;
    if (!@available(macOS 15.0, *)) measureStroke = self.outlined;
    NSDictionary *fitStyle = GAPreviewTextStyle(fitParagraph, NO, NO, measureStroke);
    if ([fitStyle isEqualToDictionary:self.measure.sampleStyle]) return NO;
    self.measure.sampleStyle = fitStyle;
    self.switchFit.measurement = nil;
    return YES;
}

- (void)refreshTextStyle {
    if ([self updateTextStyle]) [self fitText];
    else [self updateVisibleItemsRefreshingText:YES];
}

- (void)setTextAlignment:(NSTextAlignment)alignment {
    if (self.textAlignment == alignment) return;
    super.textAlignment = alignment;
    [self refreshTextStyle];
}

- (void)setUnderlined:(BOOL)enabled {
    if (self.underlined == enabled) return;
    super.underlined = enabled;
    [self refreshTextStyle];
}

- (void)setStruckThrough:(BOOL)enabled {
    if (self.struckThrough == enabled) return;
    super.struckThrough = enabled;
    [self refreshTextStyle];
}

- (void)setOutlined:(BOOL)enabled {
    if (self.outlined == enabled) return;
    super.outlined = enabled;
    [self refreshTextStyle];
}

- (void)applySavedPreview:(NSDictionary *)preview pin:(GAComparisonSample *)pin {
    NSString *text = preview[@"text"];
    BOOL replaceText = !self.inputEditor.hasMarkedText && ![self.inputText isEqual:text];
    BOOL rotate = self.vertical != GAPreviewVertical(preview, nil);
    BOOL repin = self.pinnedSample != pin;
    CGFloat depth = GAComparisonDepth([preview[@"depth"] doubleValue]);
    NSDictionary *previousStyle = self.sampleStyle;
    [self loadTextStyle:preview defaults:nil];
    BOOL refit = [self updateTextStyle];
    if (!replaceText && !rotate && !repin && (!refit || self.depth == depth)) {
        // A style-only save can require a redraw even when the size stays the same.
        BOOL sameFrame = round(self.depth) == round(depth);
        [self resizeToDepth:depth];
        if (refit) [self fitText];
        else if (sameFrame && previousStyle != self.sampleStyle) [self updateVisibleItemsRefreshingText:YES];
        return;
    }

    [self endComparison];
    GAComparisonAnchor anchor = self.readingAnchor;
    if (replaceText) {
        // Set the model first so the editor's synchronous notification won't
        // fit the new text with the old layout. Keep native undo even off focus.
        self.inputText = text;
        [self prepareInputEditor];
        [self.inputEditor insertTextAsSeparateEdit:text append:NO];
        if (!self.input.currentEditor) self.input.attributedStringValue = self.inputEditor.textStorage;
    }

    NSUInteger selected = self.selectedSample;
    BOOL removedReference = repin && self.displaySamples.count > self.samples.count;
    if (repin) {
        GAComparisonSample *selection = self.selectedRow;
        GAComparisonSample *center = [self sampleAtReadingPosition:anchor.position];
        self.list.selectionIndexes = NSIndexSet.indexSet;
        self.positionBeforePin = nil;
        self.pinnedSample = pin;
        self.displaySamples = GARowsForDisplay(self.samples, self.pinnedSample);
        if (removedReference) [GAComparisonSample updateSourceLabels:self.displaySamples];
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

- (void)toggleWritingDirection:(id)sender {
    if (self.displaySamples.count) [self noteBrowsing];
    [self endComparison];
    GAComparisonAnchor anchor = self.readingAnchor;
    id clicked = [sender isKindOfClass:NSMenuItem.class] ? [sender representedObject] : nil;
    NSUInteger row = clicked && clicked != self.pinnedSample ? [self.displaySamples indexOfObjectIdenticalTo:clicked] : NSNotFound;
    [self relayoutRowsRotating:YES countChanged:NO selected:self.selectedSample];
    // Only a context click on a scrolling row requests its midpoint.
    if (row != NSNotFound && !NSIsEmptyRect(self.viewport)) anchor = (GAComparisonAnchor){row + 0.5, 0.5};
    [self restoreReadingPosition:anchor.position atFraction:anchor.fraction];
    [self updateToolbarAppearance];
}

- (void)relayoutRowsRotating:(BOOL)rotate countChanged:(BOOL)changed selected:(NSUInteger)selected {
    // Removing a temporary pin shortens the data source. Update AppKit's count
    // before a toolbar inset change can request newly exposed items.
    if (changed) [self.list reloadData];
    GAComparisonFit *previous = self.fits[@(round(self.depth))];
    if (rotate) {
        // Restore the full-height clip while rows still run horizontally. The
        // native top inset settles after the resize, before we size columns.
        if (!self.vertical && self.sidebarHidden) [self useScrollTop:self.scrollAtTop];
        self.vertical = !self.vertical;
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
    NSSize size = [GAComparisonItem itemSizeForLength:MAX(1, floor(length)) depth:round(self.depth) vertical:self.vertical];
    if (!NSEqualSizes(self.flow.itemSize, size)) self.flow.itemSize = size;
    return length >= 1;
}

- (void)updateItemSizeForViewport:(NSSize)viewport {
    if (![self prepareItemSizeForViewport:viewport]) return;
    NSSize size = self.flow.itemSize;
    // The clip view may have already adjusted the flow's line length before
    // AppKit validates it. Compare against the last area used for type fitting.
    NSSize area = [GAComparisonItem previewAreaForSize:size vertical:self.vertical];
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

- (void)fitText {
    [self.fits removeAllObjects];
    self.otherDirectionFit = nil;
    [self fitPointSize];
}

- (NSArray<GAComparisonSample *> *)initialSamplesForRows:(NSArray *)rows {
    // Remeasure up to three surviving rows. Never carry their old size limits
    // into a new layout or let a removed font constrain the remaining rows.
    NSMutableArray *first = [NSMutableArray arrayWithCapacity:3];
    for (GAComparisonSample *sample in self.currentFit.limitingSamples)
        if ([rows indexOfObjectIdenticalTo:sample] != NSNotFound) [first addObject:sample];
    if (first.count) return first;

    // Width variants may be grouped at the end of a large VF.
    NSMutableArray<GAComparisonSample *> *wide = [NSMutableArray array];
    CGFloat maxWidth = 0;
    for (GAComparisonSample *sample in rows) {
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
    NSDictionary *attributes = @{NSFontAttributeName:[NSFont systemFontOfSize:self.maximumPointSize]};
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
    GAComparisonFit *cached = self.fits[depth];
    if (cached) {
        self.currentFit = cached;
        [self showCurrentFitRefreshingText:YES];
        return;
    }
    // Other windows may have edited the destination while it was being sized.
    GAComparisonMeasurement *measurement = self.switchFit.measurement;
    if (self.switchFit.load.savedCollection != self.collection ||
        ![measurement matchesText:self.inputText area:area vertical:self.vertical] ||
        ![measurement.samples isEqualToArray:self.displaySamples]) {
        measurement = [self beginMeasurement:self.displaySamples];
        CFTimeInterval deadline = self.fitBeforeShowing ? INFINITY : CACurrentMediaTime() + GAComparisonFitSlice;
        [measurement measureUsingView:self.measure until:deadline];
    }
    self.currentFit = measurement.fit;
    [self publishMeasurement:measurement depth:depth refresh:YES];
}

- (GAComparisonMeasurement *)beginMeasurement:(NSArray *)rows {
    GAComparisonMeasurement *measurement = [GAComparisonMeasurement new];
    measurement.samples = rows;
    measurement.text = self.inputText;
    measurement.first = [self initialSamplesForRows:rows];
    measurement.fit = [[GAComparisonFit alloc] initWithArea:self.previewArea vertical:self.vertical];
    for (GAComparisonSample *sample in measurement.first)
        [measurement.fit includeSample:sample text:measurement.text usingView:self.measure];
    return measurement;
}

- (void)publishMeasurement:(GAComparisonMeasurement *)measurement depth:(NSNumber *)depth refresh:(BOOL)refresh {
    if (measurement.complete) {
        self.fits[depth] = measurement.fit;
        [self showCurrentFitRefreshingText:refresh];
        return;
    }
    if (refresh) [self showCurrentFitRefreshingText:YES];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        GAComparisonWindowController *window = weakSelf;
        if (window.currentFit != measurement.fit) return;
        [measurement measureUsingView:window.measure until:CACurrentMediaTime() + GAComparisonFitSlice];
        [window publishMeasurement:measurement depth:depth refresh:NO];
    });
}

- (void)showCurrentFitRefreshingText:(BOOL)refresh {
    CGFloat pointSize = MIN(self.maximumPointSize, self.currentFit.pointSize);
    if (!refresh && self.pointSize == pointSize) return;
    self.pointSize = pointSize;
    [self updateVisibleItemsRefreshingText:YES];
}

- (void)updateVisibleItemsRefreshingText:(BOOL)refresh {
    for (NSIndexPath *path in self.list.indexPathsForVisibleItems) {
        if ((NSUInteger)path.item >= self.displaySamples.count) continue;
        GAComparisonItem *item = (id)[self.list itemAtIndexPath:path];
        [self configureItem:item index:path.item refresh:refresh];
    }
}

- (void)configureItem:(GAComparisonItem *)item index:(NSUInteger)index refresh:(BOOL)refresh {
    GAComparisonSample *sample = (self.dragPreview ?: self.displaySamples)[[self oppositeIndex:index]];
    // AppKit can retain a row at its old index after a move across the viewport.
    if (refresh || item.representedObject != sample) {
        [item showSample:sample text:self.inputText vertical:self.vertical pointSize:self.pointSize
                    size:self.flow.itemSize centerOffset:self.centerOffset
                   style:self.sampleStyle colors:self.previewColors pin:[self pinForSample:sample]];
        if (self.comparisonSample) [self showReferenceInItem:item];
    }
    [item setDragHidden:!self.pendingLandings && [self.dragSlots containsIndex:index] lifting:NO];
}

- (NSInteger)collectionView:(NSCollectionView *)view numberOfItemsInSection:(NSInteger)section {
    return self.displaySamples.count;
}

- (NSCollectionViewItem *)collectionView:(NSCollectionView *)view itemForRepresentedObjectAtIndexPath:(NSIndexPath *)path {
    GAComparisonItem *item = [view makeItemWithIdentifier:@"Sample" forIndexPath:path];
    [self configureItem:item index:path.item refresh:YES];
    return item;
}

#pragma mark - Background reads

- (void)enqueueFontRead:(GAFontBatch *(^)(NSProgress *))read
        savedCollection:(GAFontCollection *)collection at:(GAComparisonInsertion *)insertion
             completion:(void (^)(GAFontBatch *))completion {
    [self enqueueLoad:[[GAComparisonLoad alloc] initWithRead:read savedCollection:collection at:insertion completion:completion]];
}

- (void)insertChoices:(NSArray<GAFontChoice *> *)choices at:(GAComparisonInsertion *)gap {
    [self enqueueLoad:[[GAComparisonLoad alloc] initWithChoices:choices savedCollection:nil at:gap]];
}

- (void)openImportedCollection:(GAFontCollection *)collection choices:(NSArray<GAFontChoice *> *)choices {
    [self enqueueLoad:[[GAComparisonLoad alloc] initWithChoices:choices savedCollection:collection at:nil]];
}

- (void)enqueueLoad:(GAComparisonLoad *)load {
    // A switch with no additions behind it has no work to leave behind.
    GAComparisonLoad *last = self.loads.lastObject;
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
        GAComparisonLoad *load = self.loads[i];
        if (load.savedCollection.deleted || load.destination.deleted) [self discardLoadsAtIndex:i];
        else i++;
    }
    // Finish broadcasting the deletion to all sidebars before another write.
    if (self.loads.count && self.loads.count != before)
        dispatch_async(dispatch_get_main_queue(), ^{ [self applyReadyLoads]; });
}

- (NSUInteger)latestSwitchIndex {
    for (NSUInteger i = self.loads.count; i > 0; i--) {
        GAComparisonLoad *load = self.loads[i - 1];
        if (load.destination) break;
        if (load.savedCollection) return i - 1;
    }
    return NSNotFound;
}

- (BOOL)hasPendingLoads {
    for (GAComparisonLoad *load in self.loads)
        if (!load.destination || load.destination == self.collection) return YES;
    return NO;
}

- (GAComparisonLoad *)firstAdditionTo:(GAFontCollection *)collection {
    for (GAComparisonLoad *load in self.loads)
        if (load.destination == collection && !load.savedCollection) return load;
    return nil;
}

// Bind unfinished additions only when navigation succeeds. Until then a failed
// switch can leave the original queue intact. A -> B, add, -> C still targets B.
- (void)leaveLoadsBeforeIndex:(NSUInteger)index {
    GAFontCollection *destination = self.collection;
    GAFontCollectionMember *pin = self.pinnedSample.member;
    for (NSUInteger i = 0; i < index; i++) {
        GAComparisonLoad *load = self.loads[i];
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
- (BOOL)prepareSwitch:(GAComparisonLoad *)load {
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
    GAComparisonMeasurement *measurement = pending.measurement;
    if (measurement && CACurrentMediaTime() >= pending.deadline) return YES;
    if (![measurement matchesText:self.inputText area:self.previewArea vertical:self.vertical]) {
        GAComparisonSample *pin = GAMatchingPin(self.pinnedSample, pending.rows) ?: self.pinnedSample;
        measurement = [self beginMeasurement:GARowsForDisplay(pending.rows, pin)];
        pending.measurement = measurement;
    }
    [measurement measureUsingView:self.measure until:MIN(pending.deadline, CACurrentMediaTime() + GAComparisonFitSlice)];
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
    if (!self.loads.count) return;
    __weak typeof(self) weakSelf = self;
    dispatch_block_t ready = ^{ [weakSelf applyReadyLoads]; };
    // Navigation never waits for an earlier folder read, even inside Core Text.
    for (; index != NSNotFound; index = self.latestSwitchIndex) {
        GAComparisonLoad *load = self.loads[index];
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
        GAComparisonLoad *load = self.loads[i];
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

// A queued switch blocks saving. Undo and redo can replace the collection immediately.
- (BOOL)canNameCollectionInSession:(NSObject *)session {
    return self.viewSession == session && !self.savedCollection && self.canSaveCollection;
}

- (void)beginSavingWithName:(NSString *)name completion:(void (^)(NSString *))save {
    __weak typeof(self) weakSelf = self;
    NSObject *session = self.viewSession;
    if (self.sidebarTransition) {
        self.pendingNaming = ^{
            if ([weakSelf canNameCollectionInSession:session])
                [weakSelf beginSavingWithName:name completion:save];
        };
        return;
    }
    if (!GAEndInputEditingOutsideWindow(self.window) || ![self focusList]) return;
    if (self.sidebarHidden) [self toggleSidebar];
    if (self.sidebarHidden) return;
    self.loadDeferrals++;
    dispatch_block_t begin = ^{
        GAComparisonWindowController *owner = weakSelf;
        if (![owner canNameCollectionInSession:session]) {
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
    else begin();
}

#pragma mark - Reordering

- (void)beginRowDrag:(NSIndexPath *)path {
    self.loadDeferrals++;
    self.dragStartPosition = [self readingPositionAtFraction:0.5];
    self.dragSources = [NSIndexSet indexSetWithIndex:path.item];
    self.draggedSample = self.displaySamples[[self oppositeIndex:path.item]];
    self.dragLeftPin = self.draggedSample != self.pinnedSample;
    self.lastPinScroll = 0;
}

- (BOOL)updateDragSourceForShift {
    BOOL copy = (NSEvent.modifierFlags & NSEventModifierFlagShift) != 0;
    if (!self.dragSources || self.preparedDrop) return copy;
    if (copy && self.dragSlots) {
        // Shift can be pressed after the preview has already made room.
        [self restoreDragPreview];
        self.dragSlots = nil;
        [self updateVisibleItemsRefreshingText:NO];
    } else if (!copy && !self.dragSlots) {
        // Wait for AppKit's first drag update before lifting either kind of row.
        self.dragSlots = self.dragSources;
        NSIndexPath *path = [NSIndexPath indexPathForItem:self.dragSources.firstIndex inSection:0];
        GAComparisonItem *item = (id)[self.list itemAtIndexPath:path];
        [item setDragHidden:YES lifting:YES];
    }
    return copy;
}

// Move empty slots, never a second copy of the glyphs riding under the pointer.
// The saved order stays unchanged until the drop is accepted.
- (void)moveDragSlotsTo:(NSIndexSet *)slots {
    NSIndexSet *old = self.dragSlots;
    if ([old isEqualToIndexSet:slots]) return;
    NSCollectionView *view = self.list;
    NSCollectionView *updates = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ? view : view.animator;
    [updates performBatchUpdates:^{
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
    return (self.vertical ? point.x - self.flow.sectionInset.left : point.y) / self.rowStep;
}

- (NSUInteger)insertionSlotAtPoint:(NSPoint)point {
    // A drag above the scrolling rows targets their leading edge, even when
    // the reference covers several different insertion slots during scrolling.
    if (self.pinnedSample) {
        if (self.vertical) point.x = MIN(point.x, NSMaxX(self.viewport));
        else point.y = MAX(point.y, NSMinY(self.viewport));
    }
    return MIN((NSInteger)self.displaySamples.count, MAX(0, lround([self positionInList:point])));
}

- (void)scrollOverPinAtLocation:(NSPoint)location {
    if (!self.pinnedSample) return;
    NSPoint point = [self.list convertPoint:location fromView:nil];
    NSRect viewport = self.viewport;
    if (NSIsEmptyRect(viewport) || !NSPointInRect(point, self.visibleContent) || NSPointInRect(point, viewport)) {
        self.lastPinScroll = 0;
        return;
    }
    // AppKit sends periodic draggingUpdated: calls even when the pointer rests.
    // Limit elapsed time so a pause in delivery cannot jump several rows.
    CFTimeInterval now = CACurrentMediaTime();
    CGFloat distance = 120 * MIN(0.05, now - self.lastPinScroll);
    if (distance < 1) return;
    self.lastPinScroll = now;
    NSRect bounds = self.scroll.contentView.bounds;
    NSPoint origin = bounds.origin;
    if (self.vertical) bounds.origin.x += distance;
    else bounds.origin.y -= distance;
    GAScrollToProposedBounds(self.scroll, bounds);
    [self noteScrollFromOrigin:origin];
}

- (void)updateInsertionLine:(id<NSDraggingInfo>)info {
    NSRect line = NSZeroRect;
    self.dropBefore = nil;
    if (info && self.displaySamples.count && !NSIsEmptyRect(self.viewport) &&
        [self.list containsPreviewPoint:info.draggingLocation]) {
        NSPoint point = [self.list convertPoint:info.draggingLocation fromView:nil];
        if (NSPointInRect(point, self.visibleContent)) {
            // The trailing blank area belongs to the last insertion boundary.
            NSUInteger slot = [self insertionSlotAtPoint:point];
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

- (void)updateDragSlots {
    NSPoint point = [self.list convertPoint:self.dragLocation fromView:nil];
    // Always hit-test against the original slots, even while neighbors are moving.
    NSUInteger insertion = [self insertionSlotAtPoint:point];
    if (insertion > self.dragSources.firstIndex) insertion--;
    if (self.pinnedSample) insertion = self.vertical ? MIN(insertion, self.displaySamples.count - 2) : MAX(insertion, 1);
    [self moveDragSlotsTo:[NSIndexSet indexSetWithIndex:insertion]];
}

- (void)restoreDragPreview {
    if (!self.dragPreview) return;
    [self finishLanding:NO];
    [self moveDragSlotsTo:self.dragSources];
    self.dragPreview = nil;
}

- (NSDragOperation)updateLocalDrag:(id<NSDraggingInfo>)info {
    if (!self.dragSources || info.draggingSource != self.list) return NSDragOperationNone;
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
    [self updateDragSlots];
    return NSDragOperationMove;
}

- (NSDragOperation)collectionView:(NSCollectionView *)view validateDrop:(id<NSDraggingInfo>)info
                proposedIndexPath:(NSIndexPath **)path dropOperation:(NSCollectionViewDropOperation *)operation {
    NSDragOperation result = [self updateLocalDrag:info];
    if (result == NSDragOperationNone) return result;
    *path = [NSIndexPath indexPathForItem:(self.dragSlots ?: self.dragSources).firstIndex inSection:0];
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
    if (info.draggingSource != view || !self.dragSources || self.needsMemberRefresh) return NO;
    if (!self.dragPreview) return [self acceptLocalInsertion:info];
    NSIndexSet *slots = self.dragSlots;
    BOOL moved = ![slots isEqualToIndexSet:self.dragSources];
    if (moved) {
        [self noteBrowsing];
        [self recordCollectionChange:GAComparisonMoveFont];
        self.positionBeforePin = nil;
        NSArray *display = self.dragPreview.copy;
        if (self.pinnedSample) {
            // Move past the same neighbor in the saved order. The pin stays
            // between its original neighbors, even when the drag crosses it.
            GAComparisonSample *neighbor = self.displaySamples[[self oppositeIndex:slots.firstIndex]];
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
    if (![view.selectionIndexes isEqualToIndexSet:slots]) view.selectionIndexes = slots;
    return YES;
}

- (BOOL)acceptLocalInsertion:(id<NSDraggingInfo>)info {
    NSDragOperation operation = [self updateLocalDrag:info];
    if (operation == NSDragOperationNone || self.dragPreview || NSIsEmptyRect(self.insertionLine)) return NO;
    BOOL copy = operation == NSDragOperationCopy;
    GAComparisonSample *source = self.draggedSample;
    GAComparisonSample *row = copy ? [[GAComparisonSample alloc] initWithChoice:source.choice] : source;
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
        [self recordViewChange:GAComparisonPlacePin target:self.viewSession inHistory:self.history];
    else [self recordCollectionChange:copy ? GAComparisonCopyFont : GAComparisonPlacePin];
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
    if (self.dragSources) {
        [self restoreDragPreview];
        if (self.draggedSample != self.pinnedSample) view.selectionIndexes = self.dragSources;
        [self finishReordering:NO];
    }
    [self resumeFontLoads];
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
    self.preparedDrop = NSDragOperationNone;
    self.dragPreview = nil;
    self.dragSlots = nil;
    self.dragSources = nil;
    self.draggedSample = nil;
    [self updateVisibleItemsRefreshingText:NO];
}
@end
