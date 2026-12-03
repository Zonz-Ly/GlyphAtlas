#import "GASidebarViewController.h"
#import "GAScrollSupport.h"
#import "GAInput.h"
#import "GAGlyphGalleryView.h"
#import "Font/GAUnicode.h"
#import "GAAppKit.h"

@interface GARowItem : NSObject
@property (nonatomic, strong, nonnull) GACharacterGroup *group;
@property (nonatomic, strong, nonnull) GAGlyphVariant *variant;
@end

@implementation GARowItem
@end

static NSTableRowView *GARowViewForTable(NSTableView *table) {
    GAVariantRowView *view = [table makeViewWithIdentifier:@"VariantRow" owner:nil];
    if (!view) {
        view = [[GAVariantRowView alloc] initWithFrame:NSZeroRect];
        view.identifier = @"VariantRow";
    }
    return view;
}

static NSView *GACellForVariant(NSTableView *table, GAGlyphVariant *variant) {
    GAVariantCellView *cell = [table makeViewWithIdentifier:@"VariantCell" owner:nil];
    if (!cell) {
        cell = [[GAVariantCellView alloc] initWithFrame:NSZeroRect];
        cell.identifier = @"VariantCell";
    }
    [cell configureWithVariant:variant];
    return cell;
}

static GARowItem *GARowAtIndex(NSArray<GARowItem *> *rows, NSInteger index) {
    return index >= 0 && index < (NSInteger)rows.count ? rows[(NSUInteger)index] : nil;
}

static NSInteger GAFindBaseRow(NSArray<GARowItem *> *rows, NSInteger first, NSInteger step,
                               GACharacterGroup *skippedGroup) {
    for (NSInteger index = first; index >= 0 && index < (NSInteger)rows.count; index += step) {
        GARowItem *item = rows[(NSUInteger)index];
        if (item.group != skippedGroup && item.variant.isBase) return index;
    }
    return NSNotFound;
}

static BOOL GAIsGlyphActivationKey(NSEvent *event) {
    return (event.keyCode == 36 || event.keyCode == 76) &&
        (GAModifiersAre(event.modifierFlags, 0) || GAModifiersAre(event.modifierFlags, NSEventModifierFlagShift));
}

static BOOL GAIsGlyphDeletionKey(NSEvent *event) {
    return event.keyCode == 51 && GAModifiersAre(event.modifierFlags, 0);
}

static void GACopyGlyphEncoding(GAGlyphVariant *variant) {
    NSString *string = GAStringFromUnicodeScalars(variant.unicodeScalars);
    if (!string.length) {
        NSBeep();
        return;
    }
    NSPasteboard *pasteboard = NSPasteboard.generalPasteboard;
    [pasteboard clearContents];
    [pasteboard setString:string forType:NSPasteboardTypeString];
}

static BOOL GAIsGlyphCopyKey(NSEvent *event) {
    return GAModifiersAre(event.modifierFlags, NSEventModifierFlagCommand) &&
        [event.charactersIgnoringModifiers.lowercaseString isEqualToString:@"c"];
}

/// Shared navigation rules; each presentation scrolls its own row sequence.
static BOOL GAGlyphNavigationRow(NSEvent *event, NSArray<GARowItem *> *rows, NSInteger selected,
                                 BOOL horizontal, NSInteger *target, BOOL *edge) {
    BOOL command = GAModifiersAre(event.modifierFlags, NSEventModifierFlagCommand);
    BOOL option = GAModifiersAre(event.modifierFlags, NSEventModifierFlagOption);
    BOOL sideways = event.keyCode == 123 || event.keyCode == 124;
    BOOL arrow = event.keyCode == 125 || event.keyCode == 126 || (horizontal && sideways && !command);
    if (!arrow || !(command || option || GAModifiersAre(event.modifierFlags, 0))) return NO;
    *target = NSNotFound;
    *edge = command;
    if (!rows.count) return YES;
    BOOL forward = event.keyCode == 124 || event.keyCode == 125;
    if (option) {
        GARowItem *item = GARowAtIndex(rows, selected);
        NSInteger step = (forward || !item) ? 1 : -1;
        GACharacterGroup *skipped = (forward || item.variant.isBase) ? item.group : nil;
        *target = GAFindBaseRow(rows, item ? selected + step : 0, step, skipped);
    } else {
        *target = command ? (forward ? (NSInteger)rows.count - 1 : 0)
            : (selected < 0 ? 0 : MIN((NSInteger)rows.count - 1, MAX(0, selected + (forward ? 1 : -1))));
    }
    return YES;
}

@class GAGlyphChoicesTableView;
@interface GAGlyphChoicesController : NSViewController <NSTableViewDataSource, NSTableViewDelegate,
                                                       NSPopoverDelegate, NSUserInterfaceValidations>
@property(nonatomic, copy) NSArray<GARowItem *> *rows;
@property(nonatomic) CGFloat maximumHeight;
@property(nonatomic) CGFloat columnContentWidth;
@property(nonatomic) NSInteger selectedRow;
@property(nonatomic, weak) GASidebarViewController *owner;
@property(nonatomic, weak) NSPopover *popover;
@property(nonatomic, weak) NSWindow *previewWindow;
@property(nonatomic) BOOL cancelledByKeyboard;
@property(nonatomic, strong) id escapeMonitor;
@property(nonatomic, copy) void (^activate)(GACharacterGroup *, GAGlyphVariant *, BOOL);
- (BOOL)handleKeyEvent:(NSEvent *)event;
- (void)copy:(id)sender;
@end

@interface GAGlyphChoicesTableView : NSTableView
@property(nonatomic, weak) GAGlyphChoicesController *commandTarget;
@property(nonatomic) NSInteger pressedRow;
@end
@implementation GAGlyphChoicesTableView
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) _pressedRow = -1;
    return self;
}
- (void)mouseDown:(NSEvent *)event {
    self.pressedRow = [self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    [super mouseDown:event];
    self.pressedRow = -1;
}
- (void)keyDown:(NSEvent *)event {
    if (![self.commandTarget handleKeyEvent:event]) [super keyDown:event];
}
- (void)copy:(id)sender { [self.commandTarget copy:sender]; }
- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    return [self.commandTarget validateUserInterfaceItem:item];
}
@end

@implementation GAGlyphChoicesController
- (void)dealloc {
    if (_escapeMonitor) [NSEvent removeMonitor:_escapeMonitor];
}
- (void)loadView {
    CGFloat height = 0, width = 0;
    GAVariantCellView *measure = [[GAVariantCellView alloc] initWithFrame:NSZeroRect];
    for (GARowItem *row in self.rows) {
        height += [GAVariantCellView rowHeightForVariant:row.variant];
        [measure configureWithVariant:row.variant];
        width = MAX(width, measure.fullyExpandedSize.width);
    }
    self.columnContentWidth = ceil(width);
    NSSize size = NSMakeSize(MIN(GAGlyphPopoverMaximumWidth, self.columnContentWidth), MIN(self.maximumHeight, height));
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:(NSRect){NSZeroPoint, size}];
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.drawsBackground = NO;
    NSTableView *table = [[GAGlyphChoicesTableView alloc] initWithFrame:NSMakeRect(0, 0, size.width, height)];
    table.headerView = nil;
    table.style = NSTableViewStyleSourceList;
    table.backgroundColor = NSColor.clearColor;
    table.intercellSpacing = NSZeroSize;
    table.focusRingType = NSFocusRingTypeNone;
    table.autoresizingMask = NSViewWidthSizable;
    table.dataSource = self;
    table.delegate = self;
    table.target = self;
    table.action = @selector(activateRow:);
    ((GAGlyphChoicesTableView *)table).commandTarget = self;
    NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"main"];
    column.resizingMask = NSTableColumnAutoresizingMask;
    [table addTableColumn:column];
    scroll.documentView = table;
    [table reloadData];
    [table sizeLastColumnToFit];
    if (self.selectedRow >= 0) {
        [table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)self.selectedRow] byExtendingSelection:NO];
    }
    self.view = scroll;
    self.preferredContentSize = size;
}
- (void)popoverWillShow:(NSNotification *)notification {
    // Source List padding is resolved only after attachment to a window.
    NSScrollView *scroll = (NSScrollView *)self.view;
    NSTableView *table = (NSTableView *)scroll.documentView;
    [table tile];
    NSSize size = self.preferredContentSize;
    size.height = MIN(self.maximumHeight, NSHeight(table.frame));
    [scroll setFrameSize:size];
    [scroll tile];
    [table sizeLastColumnToFit];
    // The measured cell does not include Source List insets or a visible scroller.
    CGFloat horizontalInsets = NSWidth(scroll.bounds) - table.tableColumns.firstObject.width;
    size.width = MIN(GAGlyphPopoverMaximumWidth, ceil(self.columnContentWidth + horizontalInsets));
    self.preferredContentSize = size;
    [scroll setFrameSize:size];
    [table sizeLastColumnToFit];
    self.popover = notification.object;
    self.popover.contentSize = size;
    table.window.initialFirstResponder = table;
    [table.window makeFirstResponder:table];
    if (self.selectedRow >= 0) [table scrollRowToVisible:self.selectedRow];
}
- (void)popoverDidShow:(NSNotification *)notification {
    (void)notification;
    // NSPopover consumes Escape before the table's keyDown:.
    __weak GAGlyphChoicesController *weakSelf = self;
    self.escapeMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
        GAGlyphChoicesController *controller = weakSelf;
        NSTableView *table = (NSTableView *)((NSScrollView *)controller.view).documentView;
        if (event.keyCode == 53 && GAModifiersAre(event.modifierFlags, 0) && event.window.firstResponder == table) {
            [controller cancelOperation:nil];
            return nil;
        }
        return event;
    }];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { (void)table; return self.rows.count; }
- (CGFloat)tableView:(NSTableView *)table heightOfRow:(NSInteger)row {
    (void)table; return [GAVariantCellView rowHeightForVariant:self.rows[(NSUInteger)row].variant];
}
- (NSTableRowView *)tableView:(NSTableView *)table rowViewForRow:(NSInteger)row {
    (void)row; return GARowViewForTable(table);
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    (void)column; return GACellForVariant(table, self.rows[(NSUInteger)row].variant);
}
- (void)activateRow:(GAGlyphChoicesTableView *)table {
    NSEvent *event = NSApp.currentEvent;
    if (event.type == NSEventTypeLeftMouseUp) {
        NSPoint point = [table convertPoint:event.locationInWindow fromView:nil];
        if (table.pressedRow < 0 || !NSPointInRect(point, table.visibleRect) ||
            [table rowAtPoint:point] != table.pressedRow) return;
    }
    GARowItem *row = GARowAtIndex(self.rows, table.selectedRow);
    if (row) self.activate(row.group, row.variant, GAModifiersAre(event.modifierFlags, NSEventModifierFlagShift));
}
- (BOOL)handleKeyEvent:(NSEvent *)event {
    NSTableView *table = (NSTableView *)((NSScrollView *)self.view).documentView;
    if (event.keyCode == 53 && GAModifiersAre(event.modifierFlags, 0)) {
        [self cancelOperation:nil];
        return YES;
    }
    if (GAIsGlyphDeletionKey(event)) {
        GARowItem *row = GARowAtIndex(self.rows, table.selectedRow);
        if (row) {
            [self.owner selectGlyphIdentity:row.variant.glyphIdentity
                textRange:GAExactGlyphSourceRange(row.variant, row.group)];
            [self.owner performGlyphDeletionForEvent:event];
        }
        return YES;
    }
    if (GAIsGlyphActivationKey(event)) {
        [self activateRow:(GAGlyphChoicesTableView *)table];
        return YES;
    }
    if (GAIsGlyphCopyKey(event)) {
        [self copy:nil];
        return YES;
    }
    NSInteger row;
    BOOL edge;
    if (!GAGlyphNavigationRow(event, self.rows, table.selectedRow, NO, &row, &edge)) return NO;
    if (row != NSNotFound) {
        [table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
        if (edge) GAScrollToVerticalEdge((NSScrollView *)self.view, event.keyCode == 125);
        else [table scrollRowToVisible:row];
    }
    return YES;
}
- (void)copy:(id)sender {
    (void)sender;
    NSTableView *table = (NSTableView *)((NSScrollView *)self.view).documentView;
    GACopyGlyphEncoding(GARowAtIndex(self.rows, table.selectedRow).variant);
}
- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    return item.action == @selector(copy:) &&
        GARowAtIndex(self.rows, ((NSTableView *)((NSScrollView *)self.view).documentView).selectedRow).variant.unicodeScalars.count > 0;
}
- (void)cancelOperation:(id)sender {
    self.cancelledByKeyboard = YES;
    [self.popover performClose:sender];
}
- (void)popoverDidClose:(NSNotification *)notification {
    (void)notification;
    if (self.escapeMonitor) [NSEvent removeMonitor:self.escapeMonitor];
    self.escapeMonitor = nil;
    if (self.cancelledByKeyboard) [self.previewWindow makeFirstResponder:nil];
}

@end

/// Repeated Delete waiting for the current text's nominal source boundaries.
@interface GAPendingGlyphDeletions : NSObject
@property (nonatomic, copy) NSString *text;
@property (nonatomic) NSUInteger count;
@end
@implementation GAPendingGlyphDeletions
@end

static NSArray<GARowItem *> *GARowsForGroups(NSArray<GACharacterGroup *> *groups,
                                            GAGlyphResolution *temporary) {
    NSMutableArray<GARowItem *> *rows = [NSMutableArray array];
    for (GACharacterGroup *group in groups) {
        for (GAGlyphVariant *variant in group.variants) {
            GARowItem *variantRow = [[GARowItem alloc] init];
            variantRow.group = group;
            variantRow.variant = variant;
            [rows addObject:variantRow];
            if (variant == temporary.parent) {
                GARowItem *temporaryRow = [[GARowItem alloc] init];
                temporaryRow.group = group;
                temporaryRow.variant = temporary.variant;
                [rows addObject:temporaryRow];
            }
        }
    }
    return rows;
}

@interface GASidebarTableView : NSTableView
@property (nonatomic, weak) NSResponder<GAGlyphListActions> *commandTarget;
@end

@implementation GASidebarTableView

- (void)keyDown:(NSEvent *)event {
    if (![self.commandTarget performGlyphListKeyEvent:event horizontal:NO])
        [super keyDown:event];
}

@end

@interface GASidebarViewController () <NSTextFieldDelegate,
                                       NSTableViewDataSource,
                                       NSTableViewDelegate, GAGlyphGalleryDataSource,
                                       NSCollectionViewDelegate, GAGlyphListActions>
// Input fields and layout
@property (nonatomic, strong) NSTextField *inputField;
@property (nonatomic, strong) GASearchField *sidebarInputField;
@property (nonatomic, strong, nullable) NSTextField *toolbarInputField;
@property (nonatomic, strong) NSLayoutConstraint *sidebarListTopConstraint;
@property (nonatomic, strong, nullable) NSLayoutConstraint *pinnedSidebarListTopConstraint;
@property (nonatomic, copy) NSArray<NSLayoutConstraint *> *sidebarInputConstraints;
@property (nonatomic, copy, nullable) NSArray<NSLayoutConstraint *> *pinnedSidebarInputConstraints;
@property (nonatomic, strong, nullable) NSLayoutConstraint *pinnedAccessoryHeightConstraint;
@property (nonatomic) BOOL sidebarAdjustsContentInsets;
// List and gallery presentation
@property (nonatomic, strong) NSTableView *tableView;
@property (nonatomic, strong) NSScrollView *scrollView;
@property (nonatomic, strong) NSScrollView *glyphGalleryView;
@property (nonatomic, strong) GAGlyphGalleryView *galleryCollectionView;
@property (nonatomic) BOOL synchronizingGallerySelection;
@property (nonatomic) NSRange galleryRows;
@property (nonatomic) BOOL galleryDataInvalid;
@property (nonatomic, strong) NSViewController *inputAccessory;
// Published rows and source tracking
@property (nonatomic, strong) NSArray<GACharacterGroup *> *groups;
@property (nonatomic, strong) NSArray<GARowItem *> *rows;
@property (nonatomic, strong, nullable) GAGlyphResolution *temporaryResolution;
@property (nonatomic, copy, nullable) NSString *displayedText;
@property (nonatomic, copy, nullable) NSString *trackedFieldText;
@property (nonatomic, strong, nullable) NSMutableData *displayedSourceEdits;
@property (nonatomic, strong) NSHashTable<GAInputSourceAnchor *> *inputSourceAnchors;
// Selection and pending glyph commands
@property (nonatomic, strong, nullable) GAGlyphVariant *selectedVariant;
@property (nonatomic) NSRange selectedVariantTextRange;
@property (nonatomic) BOOL suppressSelectionCallback;
@property (nonatomic, copy, nullable) NSArray<NSNumber *> *pendingSelectionGlyphIDs;
@property (nonatomic, copy, nullable) GAGlyphIdentity *pendingSelectionIdentity;
@property (nonatomic) NSRange pendingSelectionTextRange;
@property (nonatomic) GAPendingSelectionScroll pendingSelectionScroll;
@property (nonatomic, strong, nullable) GAPendingGlyphDeletions *pendingGlyphDeletions;
@property (nonatomic, copy, nullable) GAGlyphIdentity *lastNotifiedIdentity;
@property (nonatomic) NSRange lastNotifiedRange;
@property (nonatomic, strong, nullable) NSLayoutConstraint *searchTopConstraint;
// Native input editing
@property (nonatomic) BOOL suppressTextChangeCallback;
@property (nonatomic) BOOL handlingNativeInputEdit;
@property (nonatomic) BOOL inputChangedDuringReplay;
@property (nonatomic) NSRange inputAutoSelectionRange;
@property (nonatomic) NSRange inputCommitRange;
@property (nonatomic, strong) GAGlyphInputEditor *inputEditor;
/// Rebinds the same visual row sequence, including shifted source ranges,
/// without reloading the table or changing the selected row.
/// The horizontal glyph list still reveals the selection by its existing rules.
/// Returns NO if the rows or selected source need to change.
- (BOOL)updateGroupsWithSameRows:(NSArray<GACharacterGroup *> *)groups
                           rows:(NSArray<GARowItem *> *)rows
                  selectedRange:(NSRange)selectedRange;
- (void)clearTemporaryGlyph;
- (BOOL)selectVariant:(GAGlyphVariant *)variant inGroup:(GACharacterGroup *)group
    temporaryResolution:(nullable GAGlyphResolution *)temporary;
@end

static const CGFloat GASidebarInactiveGlyphListAlpha = 0.37;
static const CGFloat GASidebarInputSpacing = 9;

static void GAApplyInputAttributes(NSTextStorage *storage, NSAttributedString *text) {
    [storage beginEditing];
    [text enumerateAttributesInRange:NSMakeRange(0, text.length) options:0
        usingBlock:^(NSDictionary<NSAttributedStringKey, id> *attributes, NSRange range, BOOL *stop) {
            (void)stop;
            [storage setAttributes:attributes range:range];
        }];
    [storage endEditing];
}

@implementation GASidebarViewController

- (void)loadView {
    // The sidebar item + NSTableView Source List style provide the material.
    self.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 280, 760)];
}

- (NSTextField *)newInputFieldForToolbar:(BOOL)toolbar {
    NSTextField *field = toolbar
        ? [[GAGlyphInputField alloc] initWithFrame:NSZeroRect]
        : [[GASearchField alloc] initWithFrame:NSZeroRect];
    field.translatesAutoresizingMaskIntoConstraints = NO;
    NSControlSize controlSize = NSControlSizeLarge;
    if (toolbar) {
        if (@available(macOS 26.0, *)) controlSize = NSControlSizeExtraLarge;
        field.bezelStyle = NSTextFieldRoundedBezel;
    } else {
        field.placeholderString = NSLocalizedString(@"Enter text", @"Enter text");
        NSSearchFieldCell *cell = (NSSearchFieldCell *)field.cell;
        cell.searchButtonCell = nil;
        cell.cancelButtonCell = nil;
    }
    field.controlSize = controlSize;
    field.font = [NSFont systemFontOfSize:0];
    // Custom selection attributes live in the field's attributed string and
    // must survive the field editor's edit cycle.
    field.allowsEditingTextAttributes = YES;
    field.delegate = self;
    field.accessibilityLabel = NSLocalizedString(@"Enter text", @"Enter text");
    return field;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.sidebarInputField = (GASearchField *)[self newInputFieldForToolbar:NO];
    self.inputField = self.sidebarInputField;
    self.inputEditor = [[GAGlyphInputEditor alloc] initWithFrame:NSZeroRect];
    self.inputEditor.fieldEditor = YES;
    self.inputEditor.allowsUndo = YES;
    __weak typeof(self) weakSelf = self;
    self.inputEditor.onTextCommitted = ^(NSRange range) {
        weakSelf.inputCommitRange = range;
    };
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(recordFieldEdit:)
        name:NSTextStorageWillProcessEditingNotification object:self.inputEditor.textStorage];

    GASidebarTableView *tableView = [[GASidebarTableView alloc] initWithFrame:NSZeroRect];
    tableView.commandTarget = self;
    self.tableView = tableView;
    self.tableView.autoresizingMask = NSViewWidthSizable;
    self.tableView.rowHeight = 44;
    self.tableView.headerView = nil;
    self.tableView.style = NSTableViewStyleSourceList;
    self.tableView.intercellSpacing = NSMakeSize(0, 0);
    self.tableView.focusRingType = NSFocusRingTypeNone;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.target = self;
    self.tableView.doubleAction = @selector(tableDoubleClicked:);

    NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"main"];
    column.resizingMask = NSTableColumnAutoresizingMask;
    [self.tableView addTableColumn:column];

    self.scrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrollView.hasVerticalScroller = YES;
    self.scrollView.autohidesScrollers = YES;
    self.scrollView.documentView = self.tableView;
    // Preserve AppKit's native Source List background setup before automatic inset adjustment.
    self.scrollView.contentInsets = NSEdgeInsetsMake(4, 0, 14, 0);
    CGFloat selectionBottomInset = 10;
    if (@available(macOS 26.0, *)) {
        selectionBottomInset = 9;
        self.scrollView.drawsBackground = NO;
        self.tableView.backgroundColor = NSColor.clearColor;
    }
    self.scrollView.contentView.additionalSafeAreaInsets = NSEdgeInsetsMake(0, 0, selectionBottomInset, 0);
    self.scrollView.accessibilityLabel = NSLocalizedString(@"Text and alternate glyph list", @"Text and alternate glyph list");

    [self.view addSubview:self.inputField];
    [self.view addSubview:self.scrollView];

    BOOL tahoeLayout = GAUsesMacOS26Layout();
    NSLayoutGuide *safeArea = self.view.safeAreaLayoutGuide;
    self.sidebarListTopConstraint =
        [self.scrollView.topAnchor constraintEqualToAnchor:self.sidebarInputField.bottomAnchor
                                                  constant:GASidebarInputSpacing];
    [NSLayoutConstraint activateConstraints:@[
        [self.inputField.leadingAnchor constraintEqualToAnchor:
            tahoeLayout ? safeArea.leadingAnchor : self.view.leadingAnchor
                                                        constant:tahoeLayout ? 12 : 9],
        [self.inputField.trailingAnchor constraintEqualToAnchor:
            tahoeLayout ? safeArea.trailingAnchor : self.view.trailingAnchor
                                                         constant:tahoeLayout ? -12 : -9],
        self.sidebarListTopConstraint,
        [self.scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.scrollView.bottomAnchor constraintEqualToAnchor:
            tahoeLayout ? safeArea.bottomAnchor : self.view.bottomAnchor
                                                    constant:tahoeLayout ? -8 : 0],
    ]];
}

- (void)viewDidAppear {
    [super viewDidAppear];
    [self prepareInputLayout];
}

- (void)enableScrollEdgeEffectForSplitViewItem:(NSSplitViewItem *)item {
    [self view];
    self.searchTopConstraint.active = NO;
    self.searchTopConstraint = nil;
    self.sidebarListTopConstraint.active = NO;
    [self.sidebarInputField removeFromSuperview];

    NSView *content = [[NSView alloc] initWithFrame:
        NSMakeRect(0, 0, NSWidth(self.view.bounds),
                   self.sidebarInputField.fittingSize.height + GASidebarInputSpacing)];
    [content addSubview:self.sidebarInputField];
    self.sidebarInputConstraints = @[
        [self.sidebarInputField.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:12],
        [self.sidebarInputField.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
        [self.sidebarInputField.topAnchor constraintEqualToAnchor:content.topAnchor],
        [self.sidebarInputField.bottomAnchor constraintEqualToAnchor:content.bottomAnchor
                                                          constant:-GASidebarInputSpacing],
    ];
    [NSLayoutConstraint activateConstraints:self.sidebarInputConstraints];

    // Resolve at runtime so builds with an older SDK can use the public class.
    NSSplitViewItemAccessoryViewController *accessory =
        [NSClassFromString(@"NSSplitViewItemAccessoryViewController") new];
    accessory.automaticallyAppliesContentInsets = NO;
    if (@available(macOS 26.1, *)) {
        accessory.preferredScrollEdgeEffectStyle =
            [NSClassFromString(@"NSScrollEdgeEffectStyle") softStyle];
    }
    accessory.view = content;
    self.inputAccessory = accessory;
    self.sidebarListTopConstraint =
        [self.scrollView.topAnchor constraintEqualToAnchor:self.view.topAnchor];
    self.sidebarListTopConstraint.active = YES;
    [item addTopAlignedAccessoryViewController:accessory];
}

- (void)prepareInputLayout {
    self.searchTopConstraint.active = NO;
    self.searchTopConstraint = nil;
    if (self.inputAccessory) return;
    NSLayoutGuide *guide = (NSLayoutGuide *)self.view.window.contentLayoutGuide;
    if (!guide) return;

    self.searchTopConstraint = [self.sidebarInputField.topAnchor constraintEqualToAnchor:guide.topAnchor constant:-1];
    self.searchTopConstraint.active = YES;
}

- (void)setSidebarContentTopPinned:(BOOL)pinned {
    if (pinned == (self.pinnedSidebarInputConstraints != nil)) return;
    self.pinnedSidebarListTopConstraint.active = NO;
    self.pinnedSidebarListTopConstraint = nil;
    self.sidebarListTopConstraint.active = !pinned;
    if (pinned) {
        NSEdgeInsets insets = self.scrollView.contentInsets;
        NSPoint origin = self.scrollView.contentView.bounds.origin;
        self.sidebarAdjustsContentInsets = self.scrollView.automaticallyAdjustsContentInsets;
        self.scrollView.automaticallyAdjustsContentInsets = NO;
        self.scrollView.contentInsets = insets;
        [self.scrollView tile];
        [self.scrollView.contentView scrollToPoint:origin];
        [self.scrollView reflectScrolledClipView:self.scrollView.contentView];
        NSRect inputFrame = [self.view convertRect:self.sidebarInputField.bounds fromView:self.sidebarInputField];
        self.searchTopConstraint.active = NO;
        if (self.inputAccessory) {
            NSView *host = self.inputAccessory.view;
            self.pinnedAccessoryHeightConstraint =
                [host.heightAnchor constraintEqualToConstant:NSHeight(host.frame)];
            self.pinnedAccessoryHeightConstraint.active = YES;
            [NSLayoutConstraint deactivateConstraints:self.sidebarInputConstraints];
            [self.sidebarInputField removeFromSuperview];
            [self.view addSubview:self.sidebarInputField positioned:NSWindowAbove relativeTo:self.scrollView];
        }
        CGFloat inputTop = GATopOffsetInView(self.view, inputFrame);
        NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
            [self.sidebarInputField.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:inputTop],
            [self.sidebarInputField.heightAnchor constraintEqualToConstant:NSHeight(inputFrame)],
        ]];
        if (self.inputAccessory) {
            [constraints addObjectsFromArray:@[
                [self.sidebarInputField.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor
                                                                   constant:NSMinX(inputFrame)],
                [self.sidebarInputField.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor
                                                                    constant:NSMaxX(inputFrame) - NSWidth(self.view.bounds)],
            ]];
        }
        self.pinnedSidebarInputConstraints = constraints;
        [NSLayoutConstraint activateConstraints:constraints];
        NSRect frame = self.scrollView.frame;
        CGFloat top = GATopOffsetInView(self.view, frame);
        self.pinnedSidebarListTopConstraint =
            [self.scrollView.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:top];
        self.pinnedSidebarListTopConstraint.active = YES;
    } else {
        [NSLayoutConstraint deactivateConstraints:self.pinnedSidebarInputConstraints];
        self.pinnedSidebarInputConstraints = nil;
        if (self.inputAccessory) {
            [self.sidebarInputField removeFromSuperview];
            [self.inputAccessory.view addSubview:self.sidebarInputField];
            [NSLayoutConstraint activateConstraints:self.sidebarInputConstraints];
            self.pinnedAccessoryHeightConstraint.active = NO;
            self.pinnedAccessoryHeightConstraint = nil;
        } else {
            [self prepareInputLayout];
        }
        NSPoint origin = self.scrollView.contentView.bounds.origin;
        self.scrollView.automaticallyAdjustsContentInsets = self.sidebarAdjustsContentInsets;
        [self.scrollView tile];
        [self.scrollView.contentView scrollToPoint:origin];
        [self.scrollView reflectScrolledClipView:self.scrollView.contentView];
    }
}

- (void)useInputInToolbar:(BOOL)toolbar {
    if (toolbar && !self.toolbarInputField) {
        GAGlyphInputField *field = (GAGlyphInputField *)[self newInputFieldForToolbar:YES];
        self.toolbarInputField = field;
        [field setContentHuggingPriority:NSLayoutPriorityFittingSizeCompression
                          forOrientation:NSLayoutConstraintOrientationHorizontal];
        [field.widthAnchor constraintGreaterThanOrEqualToConstant:120].active = YES;
    }
    NSTextField *input = toolbar ? self.toolbarInputField : self.sidebarInputField;
    if (input == self.inputField) return;
    // Both controls use the same editor and undo history, one at a time.
    self.inputField.editable = NO;
    self.inputField.selectable = NO;
    self.inputField = input;
    input.editable = YES;
    [self updateGalleryInputKeyView];
    [self syncDetachedInput];
}

- (void)updateGalleryInputKeyView {
    self.galleryCollectionView.nextKeyView = self.inputField;
}

- (void)setToolbarInputPlaceholder:(NSString *)placeholder {
    self.toolbarInputField.placeholderString = placeholder;
}

- (void)viewDidLayout {
    [super viewDidLayout];
    [self.tableView sizeLastColumnToFit];
}

- (NSFont *)inputFont {
    return self.inputField.font ?: [NSFont systemFontOfSize:0];
}

- (NSColor *)inputTextColor {
    return [NSColor controlTextColor];
}

/// Returns only the attributes this app understands: the default font,
/// the app-owned foreground color, selection runs, and line-break markers. Everything else
/// (pasted colors, backgrounds, paragraph styles, links, attachments) is
/// discarded.
- (NSAttributedString *)plainCopyOfAttributedText:(NSAttributedString *)text {
    return GANormalizedSidebarInput(text, [self inputFont], [self inputTextColor]);
}

- (void)prepareFieldEditor {
    NSTextView *editor = (NSTextView *)self.inputField.currentEditor;
    if (editor == nil) {
        return;
    }
    NSFont *font = [self inputFont];
    NSColor *color = [self inputTextColor];
    // Allow programmatic attributes (selection runs), but keep user edits and
    // pastes plain so external formatting cannot enter the field.
    BOOL wasSuppressed = self.suppressTextChangeCallback;
    self.suppressTextChangeCallback = YES;
    editor.richText = NO;
    editor.usesFontPanel = NO;
    editor.typingAttributes = @{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
    };
    self.suppressTextChangeCallback = wasSuppressed;

    NSTextStorage *storage = editor.textStorage;
    if (storage.length == 0) {
        return;
    }
    NSRange all = NSMakeRange(0, storage.length);
    __block BOOL needsNormalization = NO;
    [storage enumerateAttributesInRange:all
                                options:0
                             usingBlock:^(NSDictionary<NSAttributedStringKey, id> *attrs,
                                          NSRange range, BOOL *stop) {
        // AppKit may extend a marker's attributes to adjacent pasted text.
        if (attrs[GALineBreakAttributeName] != nil) {
            unichar marker = GAInputSeparatorMarker([attrs[GALineBreakAttributeName] unsignedShortValue]);
            for (NSUInteger i = range.location; i < NSMaxRange(range); i++) {
                if (!marker || [storage.string characterAtIndex:i] != marker) {
                    needsNormalization = YES;
                    *stop = YES;
                    break;
                }
            }
            return;
        }
        for (NSAttributedStringKey key in attrs) {
            if ([key isEqualToString:GAGlyphSelectionAttributeName] ||
                [key isEqualToString:GAGlyphDisplaySelectionAttributeName]) {
                continue;
            }
            if ([key isEqualToString:NSFontAttributeName] &&
                [attrs[key] isEqual:font]) {
                continue;
            }
            if ([key isEqualToString:NSForegroundColorAttributeName] &&
                [attrs[key] isEqual:color]) {
                continue;
            }
            needsNormalization = YES;
            *stop = YES;
            return;
        }
    }];
    if (!needsNormalization) {
        return;
    }

    self.suppressTextChangeCallback = YES;
    GAApplyInputAttributes(storage, GANormalizedSidebarInput(storage, font, color));
    self.suppressTextChangeCallback = wasSuppressed;
}

- (NSAttributedString *)attributedText {
    return GAModelTextFromFieldText([self plainCopyOfAttributedText:self.inputEditor.textStorage]);
}

- (NSString *)text {
    return GAModelStringFromFieldText(self.inputEditor.textStorage);
}

- (NSRange)inputSelectionRange {
    NSTextView *editor = (NSTextView *)self.inputField.currentEditor;
    return editor != nil ? editor.selectedRange : NSMakeRange(NSNotFound, 0);
}

- (BOOL)isInputFocused {
    NSText *editor = self.inputField.currentEditor;
    return editor != nil && self.inputField.window.firstResponder == editor;
}

- (void)setGlyphSelection:(GAGlyphSelection *)selection inRange:(NSRange)range
                attribute:(NSAttributedStringKey)key registerUndo:(BOOL)registerUndo {
    NSTextStorage *storage = self.inputEditor.textStorage;
    if (NSMaxRange(range) > storage.length) return;
    GAGlyphSelection *previous = [storage attribute:key
                                            atIndex:range.location effectiveRange:NULL];
    if (selection == previous) return;
    if (registerUndo) {
        [self.inputEditor.undoManager registerUndoWithTarget:self
            handler:^(GASidebarViewController *target) {
                [target setGlyphSelection:previous inRange:range attribute:key registerUndo:YES];
            }];
    }
    if (selection) [storage addAttribute:key value:selection range:range];
    else [storage removeAttribute:key range:range];
}

- (void)updateGlyphSelectionsFromText:(NSAttributedString *)text ranges:(NSArray<NSValue *> *)ranges {
    GAGlyphInputEditor *editor = self.inputEditor;
    NSTextStorage *storage = editor.textStorage;
    NSUndoManager *manager = editor.undoManager;
    BOOL registerUndo = self.handlingNativeInputEdit && manager.undoRegistrationEnabled && manager.groupingLevel > 0;
    // Keep the cleanup with its text edit, and prevent the next keystroke
    // from being coalesced into the text operation ahead of this cleanup.
    if (registerUndo) [editor breakUndoCoalescing];
    [storage beginEditing];
    for (NSAttributedStringKey key in @[GAGlyphSelectionAttributeName, GAGlyphDisplaySelectionAttributeName]) {
        for (NSValue *value in ranges) {
            NSRange range = value.rangeValue;
            [text enumerateAttribute:key inRange:range options:0
                usingBlock:^(GAGlyphSelection *selection, NSRange subrange, BOOL *stop) {
                    (void)stop;
                    [self setGlyphSelection:selection inRange:subrange attribute:key registerUndo:registerUndo];
                }];
        }
    }
    [storage endEditing];
    [self syncDetachedInput];
}

- (void)syncDetachedInput {
    NSAttributedString *text = [self.inputEditor.textStorage copy];
    if (self.sidebarInputField.currentEditor == nil)
        self.sidebarInputField.attributedStringValue =
            GANormalizedSidebarInput(text, self.sidebarInputField.font, [self inputTextColor]);
    if (self.toolbarInputField && self.toolbarInputField.currentEditor == nil)
        self.toolbarInputField.attributedStringValue =
            GANormalizedSidebarInput(text, self.toolbarInputField.font, [self inputTextColor]);
}

- (GAInputSourceAnchor *)trackInputSourceRange:(NSRange)range {
    GAInputSourceAnchor *anchor = [[GAInputSourceAnchor alloc] initWithRange:range];
    if (!self.inputSourceAnchors) self.inputSourceAnchors = NSHashTable.weakObjectsHashTable;
    [self.inputSourceAnchors addObject:anchor];
    return anchor;
}

- (void)recordSourceEdit:(GASourceEdit)edit text:(NSString *)text exact:(BOOL)exact {
    self.pendingGlyphDeletions = nil;
    for (GAInputSourceAnchor *anchor in self.inputSourceAnchors) {
        [anchor applyEdit:edit exact:exact];
    }
    if (exact) [self.displayedSourceEdits appendBytes:&edit length:sizeof(edit)];
    else self.displayedSourceEdits = nil;
    self.trackedFieldText = text;
}

- (BOOL)commitGlyphInput:(NSAttributedString *)attributedText
          replacingRange:(NSRange)range actionName:(NSString *)actionName {
    GAGlyphInputEditor *editor = self.inputEditor;
    if (editor.hasMarkedText) return NO;
    NSAttributedString *replacement = [self plainCopyOfAttributedText:GAFieldTextFromModelText(attributedText)];
    NSTextStorage *storage = editor.textStorage;
    if ([storage isEqualToAttributedString:replacement]) return YES;

    NSRange all = NSMakeRange(0, storage.length);
    NSRange selection = editor.selectedRange;
    BOOL changesCharacters = ![storage.string isEqualToString:replacement.string];
    NSUndoManager *undoManager = editor.undoManager;
    BOOL registersUndo = undoManager.undoRegistrationEnabled;
    [editor breakUndoCoalescing];
    if (registersUndo) [undoManager beginUndoGrouping];
    self.suppressTextChangeCallback = YES;
    BOOL applied = [editor shouldChangeTextInRange:all
                               replacementString:changesCharacters ? replacement.string : nil];
    if (applied) {
        if (changesCharacters) {
            GASourceEdit edit = {range, (NSInteger)replacement.length - (NSInteger)storage.length};
            [self recordSourceEdit:edit text:replacement.string
                exact:[self.trackedFieldText isEqualToString:storage.string]];
            [storage replaceCharactersInRange:all withAttributedString:replacement];
        } else {
            GAApplyInputAttributes(storage, replacement);
        }
        [editor didChangeText];
        if (self.inputField.currentEditor == editor && selection.location != NSNotFound) {
            NSUInteger location = MIN(selection.location, storage.length);
            editor.selectedRange = NSMakeRange(location, MIN(selection.length, storage.length - location));
        }
        if (registersUndo) [undoManager setActionName:actionName];
    }
    self.suppressTextChangeCallback = NO;
    if (registersUndo) [undoManager endUndoGrouping];
    if (applied) {
        self.pendingGlyphDeletions = nil;
        self.pendingSelectionGlyphIDs = nil;
        self.pendingSelectionIdentity = nil;
        [self syncDetachedInput];
    }
    return applied;
}

- (void)replaceInputText:(NSString *)text {
    if (!self.inputFocused && ![self.inputField.window makeFirstResponder:self.inputField]) return;
    [self prepareFieldEditor];
    NSTextView *editor = (NSTextView *)self.inputField.currentEditor;
    [editor insertText:text replacementRange:NSMakeRange(0, editor.string.length)];
}

- (BOOL)performGlyphDeletionForEvent:(NSEvent *)event {
    if (!GAIsGlyphDeletionKey(event) ||
        [self.inputField.window.firstResponder isKindOfClass:NSText.class]) return NO;
    [self deleteSelectedGlyphSource];
    return YES;
}

- (void)deleteSelectedGlyphSource {
    if (self.pendingGlyphDeletions) {
        self.pendingGlyphDeletions.count++;
        return;
    }
    GARowItem *row = [self selectedVariantRow];
    if (!row) return;
    NSRange displayedRange = GAExactGlyphSourceRange(row.variant, row.group);
    NSRange range = [self currentInputRangeForDisplayedRange:displayedRange];
    NSMutableAttributedString *text = [self.attributedText mutableCopy];
    if (range.location == NSNotFound && self.pendingSelectionGlyphIDs != nil &&
        self.pendingSelectionGlyphIDs.count == 0) {
        // The deleted row can outlive its source until analysis publishes.
        // Resolve the automatic target through surviving nominal sources,
        // keeping surrogate pairs, UVS and explicit GID runs indivisible.
        GACharacterGroup *group = [self groupForPendingTextRange:self.pendingSelectionTextRange
                                                inCurrentInput:YES nearest:YES];
        if (!group) {
            // Separators have no source row. Let publication apply the usual
            // pending-selection fallback before consuming another Delete.
            [self deferSelectedGlyphDeletion];
            return;
        }
        displayedRange = group.textRange;
        range = [self currentInputRangeForDisplayedRange:displayedRange];
    }
    if (range.location == NSNotFound || !range.length || NSMaxRange(range) > text.length) return;
    // A surviving old range may now belong to a new composed source (aX +
    // acute becomes a + acute after deleting X). Only the pending analysis
    // knows whether the font keeps its components separate or normalizes them.
    NSRange oldCluster = [self.displayedText rangeOfComposedCharacterSequencesForRange:displayedRange];
    NSRange mappedCluster = [self currentInputRangeForDisplayedRange:oldCluster];
    NSRange currentCluster = [text.string rangeOfComposedCharacterSequencesForRange:range];
    if (!NSEqualRanges(range, currentCluster) && !NSEqualRanges(mappedCluster, currentCluster)) {
        [self selectGlyphIDsAfterNextReload:@[] textRange:range scroll:GAPendingSelectionScrollGroup];
        [self deferSelectedGlyphDeletion];
        return;
    }
    GASourceEdit edit = {range, -(NSInteger)range.length};
    NSRange next = [self autoSelectionRangeAfterDeleting:edit];
    [text deleteCharactersInRange:range];
    if (![self commitGlyphInput:text replacingRange:range
                    actionName:NSLocalizedString(@"Delete", @"Delete")]) return;
    [self inputDidChangeSelectingGlyphIDs:text.length && next.length ? @[] : nil textRange:next];
}

- (void)deferSelectedGlyphDeletion {
    GAPendingGlyphDeletions *pending = [GAPendingGlyphDeletions new];
    pending.text = self.text;
    pending.count = 1;
    self.pendingGlyphDeletions = pending;
}

- (void)selectGlyphIDsAfterNextReload:(NSArray<NSNumber *> *)glyphIDs
                            textRange:(NSRange)textRange
                               scroll:(GAPendingSelectionScroll)scroll {
    self.inputCommitRange = NSMakeRange(0, 0);
    if (!glyphIDs) self.pendingGlyphDeletions = nil;
    self.pendingSelectionIdentity = nil;
    self.pendingSelectionGlyphIDs = glyphIDs;
    self.pendingSelectionTextRange = textRange;
    self.pendingSelectionScroll = scroll;
}

- (NSRange)pendingInputCommitRange {
    return !self.inputEditor.hasMarkedText && self.pendingSelectionGlyphIDs != nil &&
        self.pendingSelectionGlyphIDs.count == 0
        ? self.inputCommitRange : NSMakeRange(0, 0);
}
- (void)selectGlyphIdentityAfterNextReload:(GAGlyphIdentity *)identity textRange:(NSRange)range
                                  scroll:(GAPendingSelectionScroll)scroll {
    [self selectGlyphIDsAfterNextReload:identity.glyphIDs textRange:range scroll:scroll];
    self.pendingSelectionIdentity = identity;
}

/// Native input and grid appends share the same pending-selection handoff.
- (void)inputDidChangeSelectingGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
                            textRange:(NSRange)range {
    [self selectGlyphIDsAfterNextReload:glyphIDs textRange:range
                                scroll:GAPendingSelectionScrollGroup];
    if (self.onTextChanged) self.onTextChanged();
}

- (NSString *)selectedGlyphSourceText {
    GARowItem *row = [self selectedVariantRow];
    NSRange range = GAExactGlyphSourceRange(row.variant, row.group);
    if (row.variant.isLigature && range.location != NSNotFound) {
        NSString *text = self.displayedText;
        if (NSMaxRange(range) <= text.length) return [text substringWithRange:range];
    }
    return row.group.text ?: @"";
}

- (GARowItem *)rowItemAtIndex:(NSInteger)row {
    return GARowAtIndex(self.rows, row);
}

- (GARowItem *)selectedVariantRow {
    return [self rowItemAtIndex:self.tableView.selectedRow];
}

/// Keep the selected variant and its source range as one state update.
- (void)rememberSelectedRow:(NSInteger)row {
    GARowItem *item = [self rowItemAtIndex:row];
    self.selectedVariant = item.variant;
    self.selectedVariantTextRange = item ? item.group.textRange : NSMakeRange(NSNotFound, 0);
}

- (void)activateRowAtIndex:(NSInteger)row
                 modifiers:(NSEventModifierFlags)modifiers {
    GARowItem *item = [self rowItemAtIndex:row];
    if (item && self.onGlyphActivated) {
        self.onGlyphActivated(item.group, item.variant,
                              GAModifiersAre(modifiers, NSEventModifierFlagShift));
    }
}

- (BOOL)performGlyphActivationForEvent:(NSEvent *)event {
    if (!GAIsGlyphActivationKey(event)) return NO;
    [self activateSelectedVariantWithModifiers:event.modifierFlags];
    return YES;
}

- (BOOL)performGlyphListKeyEvent:(NSEvent *)event horizontal:(BOOL)horizontal {
    if ([self performGlyphDeletionForEvent:event] || [self performGlyphActivationForEvent:event]) return YES;
    if (GAIsGlyphCopyKey(event)) {
        [self copySelectedGlyphEncoding];
        return YES;
    }
    return [self performGlyphNavigationForEvent:event horizontal:horizontal];
}

- (BOOL)performGlyphNavigationForEvent:(NSEvent *)event horizontal:(BOOL)horizontal {
    if ([self.inputField.window.firstResponder isKindOfClass:NSText.class]) return NO;
    NSInteger row;
    BOOL edge;
    if (!GAGlyphNavigationRow(event, self.rows, self.tableView.selectedRow, horizontal, &row, &edge)) return NO;
    [self.galleryCollectionView closeNamePopover];
    if (row == NSNotFound) return YES;
    [self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
    if (edge && !self.glyphListIsHorizontal) GAScrollToVerticalEdge(self.scrollView, event.keyCode == 125);
    else [self revealGlyphListSelection];
    return YES;
}

- (void)copy:(id)sender {
    (void)sender;
    [self copySelectedGlyphEncoding];
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    return item.action == @selector(copy:) && [self selectedGlyphHasEncoding];
}

- (void)activateSelectedVariantWithModifiers:(NSEventModifierFlags)modifiers {
    [self activateRowAtIndex:self.tableView.selectedRow modifiers:modifiers];
}

- (BOOL)selectedGlyphHasEncoding {
    GARowItem *item = [self selectedVariantRow];
    return item.variant.unicodeScalars.count > 0;
}

- (void)copySelectedGlyphEncoding {
    GACopyGlyphEncoding([self selectedVariantRow].variant);
}

- (void)tableDoubleClicked:(id)sender {
    [self activateRowAtIndex:self.tableView.clickedRow
                   modifiers:NSApp.currentEvent.modifierFlags];
}

- (BOOL)appendInputString:(NSString *)string
               selection:(GAGlyphSelection *)selection
       selectingGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
              actionName:(NSString *)actionName {
    if (string.length == 0) {
        return NO;
    }
    NSMutableAttributedString *text = [self.attributedText mutableCopy];
    NSRange range = NSMakeRange(text.length, string.length);
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:string]];
    if (selection != nil) {
        [text addAttribute:GAGlyphSelectionAttributeName value:selection range:range];
    }
    if (![self commitGlyphInput:text replacingRange:NSMakeRange(range.location, 0) actionName:actionName]) return NO;
    [self inputDidChangeSelectingGlyphIDs:glyphIDs textRange:range];
    return YES;
}

- (void)focusInput {
    NSWindow *window = self.inputField.window;
    if (window == nil || ![window makeFirstResponder:self.inputField]) return;
    [self prepareFieldEditor];
}

- (void)restoreInputSelection:(NSRange)selection {
    [self focusInput];
    NSTextView *editor = (NSTextView *)self.inputField.currentEditor;
    NSUInteger start = MIN(selection.location, editor.string.length);
    editor.selectedRange = NSMakeRange(start, MIN(selection.length, editor.string.length - start));
}

- (void)focusGlyphList {
    BOOL inputInSidebar = self.inputField == self.sidebarInputField;
    NSView *list = self.glyphListIsHorizontal
        ? self.galleryCollectionView : (inputInSidebar ? self.tableView : nil);
    [self.inputField.window makeFirstResponder:list];
}

/// The active glyph input gets the retained editor; other controls keep the
/// window's default editor.
- (NSTextView *)fieldEditorForControl:(id)control {
    if (control != self.inputField) {
        return nil;
    }
    NSUndoManager *manager = self.inputField.window.undoManager;
    NSUndoManager *previousManager = self.inputEditor.inputUndoManager;
    if (manager != previousManager) {
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        for (NSNotificationName name in @[NSUndoManagerDidUndoChangeNotification,
                                           NSUndoManagerDidRedoChangeNotification]) {
            if (previousManager) [center removeObserver:self name:name object:previousManager];
            if (manager) [center addObserver:self selector:@selector(didReplayInputEdit:) name:name object:manager];
        }
        self.inputEditor.inputUndoManager = manager;
    }
    return self.inputEditor;
}

- (NSString *)currentFieldText {
    return self.inputEditor.string;
}

- (void)didReplayInputEdit:(NSNotification *)notification {
    if (!self.inputChangedDuringReplay) return;
    self.inputChangedDuringReplay = NO;
    [self syncDetachedInput];
    [self prepareFieldEditor];
    self.pendingSelectionGlyphIDs = nil;
    self.pendingSelectionIdentity = nil;
    if (self.onInputUndoRedo) self.onInputUndoRedo();
}

/// Uses the source before this deletion, including edits not yet published.
- (NSRange)autoSelectionRangeAfterDeleting:(GASourceEdit)edit {
    NSRange selectedRange = GARemapSourceRangeThroughEdits(self.selectedVariantTextRange,
                                                          self.displayedSourceEdits);
    // Repeated deletions can remove the selected source before its query
    // publishes. Continue from the pending target in that case.
    BOOL followsPendingSelection = selectedRange.location == NSNotFound &&
        self.pendingSelectionGlyphIDs != nil && self.pendingSelectionGlyphIDs.count == 0;
    if (followsPendingSelection)
        selectedRange = self.pendingSelectionTextRange;
    if (selectedRange.location != NSNotFound &&
        NSIntersectionRange(selectedRange, edit.changed).length) {
        return NSMakeRange(edit.changed.location ? edit.changed.location - 1 : 0, 1);
    }
    return followsPendingSelection ? GARemapSourceRange(selectedRange, edit) : NSMakeRange(0, 0);
}

- (void)recordFieldEdit:(NSNotification *)notification {
    NSTextStorage *storage = notification.object;
    NSUndoManager *manager = self.inputEditor.undoManager;
    BOOL replaying = manager.isUndoing || manager.isRedoing;
    if (replaying) {
        self.inputAutoSelectionRange = NSMakeRange(0, 0);
        self.inputChangedDuringReplay = YES;
    } else if (self.suppressTextChangeCallback || self.inputField.currentEditor != self.inputEditor) {
        return;
    }
    if (!(storage.editedMask & NSTextStorageEditedCharacters)) return;
    self.inputCommitRange = NSMakeRange(0, 0);
    NSRange changed = storage.editedRange;
    if (!replaying) {
        self.inputAutoSelectionRange = changed.length
            ? NSMakeRange(NSMaxRange(changed) - 1, 1) : NSMakeRange(0, 0);
    }
    NSString *before = self.trackedFieldText;
    NSString *after = storage.string;
    NSInteger shift = storage.changeInLength;
    NSInteger oldLength = (NSInteger)changed.length - shift;
    if (!before || changed.location > before.length || NSMaxRange(changed) > after.length ||
        oldLength < 0 || (NSUInteger)oldLength > before.length - changed.location ||
        (NSInteger)before.length + shift != (NSInteger)after.length) {
        [self recordSourceEdit:(GASourceEdit){} text:after exact:NO];
        return;
    }
    NSRange replaced = NSMakeRange(changed.location, (NSUInteger)oldLength);
    // Programmatic glyph edits can register a whole-field replacement with
    // AppKit. Such a replay does not identify the source spans that survived.
    if (replaying && replaced.location == 0 && replaced.length == before.length &&
        replaced.length && changed.length) {
        [self recordSourceEdit:(GASourceEdit){} text:after exact:NO];
        return;
    }
    if (![[before substringToIndex:replaced.location] isEqualToString:[after substringToIndex:changed.location]] ||
        ![[before substringFromIndex:NSMaxRange(replaced)] isEqualToString:[after substringFromIndex:NSMaxRange(changed)]]) {
        [self recordSourceEdit:(GASourceEdit){} text:after exact:NO];
        return;
    }
    GASourceEdit edit = { replaced, shift };
    if (self.displayedSourceEdits && !replaying && changed.length == 0 && replaced.length && after.length)
        self.inputAutoSelectionRange = [self autoSelectionRangeAfterDeleting:edit];
    [self recordSourceEdit:edit text:after exact:YES];
}

- (NSRange)currentInputRangeForDisplayedRange:(NSRange)range {
    if (!self.displayedSourceEdits || ![self.trackedFieldText isEqualToString:self.currentFieldText]) {
        return NSMakeRange(NSNotFound, 0);
    }
    return GARemapSourceRangeThroughEdits(range, self.displayedSourceEdits);
}

- (NSRange)navigationRangeForDisplayedRange:(NSRange)range {
    if (self.displayedSourceEdits) return [self currentInputRangeForDisplayedRange:range];
    NSString *before = self.displayedText;
    NSString *after = self.text;
    if (range.location == NSNotFound || !range.length || NSMaxRange(range) > before.length)
        return NSMakeRange(NSNotFound, 0);
    if ([before isEqualToString:after]) return range;
    NSString *source = [before substringWithRange:range];
    NSRange mapped = GARemapSourceRange(range, GASourceEditBetween(before, after));
    // Undo can replace the entire native storage. Recover only an unchanged,
    // unique source; repeated occurrences must not silently bind elsewhere.
    if (mapped.location != NSNotFound &&
        NSEqualRanges([before rangeOfString:source], range) &&
        NSEqualRanges([before rangeOfString:source options:NSBackwardsSearch], range) &&
        NSEqualRanges([after rangeOfString:source], mapped) &&
        NSEqualRanges([after rangeOfString:source options:NSBackwardsSearch], mapped))
        return mapped;
    return NSMakeRange(NSNotFound, 0);
}

- (void)setGlyphListDimmed:(BOOL)dimmed {
    self.tableView.alphaValue = dimmed ? GASidebarInactiveGlyphListAlpha : 1.0;
}

- (void)controlTextDidBeginEditing:(NSNotification *)obj {
    if (obj.object != self.inputField) return;
    [self prepareFieldEditor];
}

- (void)controlTextDidChange:(NSNotification *)obj {
    if (obj.object != self.inputField || self.suppressTextChangeCallback) {
        return;
    }
    NSTextView *editor = (NSTextView *)self.inputField.currentEditor;
    NSUndoManager *manager = self.inputEditor.undoManager;
    if (editor.hasMarkedText || manager.isUndoing || manager.isRedoing) {
        return;
    }
    NSRange autoSelectionRange = self.inputAutoSelectionRange;
    self.inputAutoSelectionRange = NSMakeRange(0, 0);
    [self prepareFieldEditor];
    self.handlingNativeInputEdit = YES;
    [self inputDidChangeSelectingGlyphIDs:autoSelectionRange.length ? @[] : nil
                               textRange:autoSelectionRange];
    self.handlingNativeInputEdit = NO;
}

- (BOOL)control:(NSControl *)control
    textView:(NSTextView *)textView
    doCommandBySelector:(SEL)commandSelector {
    BOOL backwards = commandSelector == @selector(insertBacktab:);
    if (control == self.inputField && (commandSelector == @selector(insertTab:) || backwards)) {
        if (textView.hasMarkedText) return NO;
        NSArray<NSString *> *texts = [NSUserDefaults.standardUserDefaults arrayForKey:GASavedTextsKey];
        if (!texts.count) {
            NSBeep();
            return YES;
        }
        NSUInteger current = [texts indexOfObject:self.text];
        NSUInteger next = backwards
            ? (current == NSNotFound || current == 0 ? texts.count - 1 : current - 1)
            : (current == NSNotFound || current + 1 == texts.count ? 0 : current + 1);
        [self replaceInputText:texts[next]];
        return YES;
    }
    if (commandSelector == @selector(cancelOperation:) ||
        commandSelector == @selector(insertNewline:)) {
        [self focusGlyphList];
        return YES;
    }
    if (commandSelector == @selector(insertNewlineIgnoringFieldEditor:)) {
        [textView insertText:@"\n" replacementRange:textView.selectedRange];
        return YES;
    }
    return NO;
}

#pragma mark - Row lookup

/// Restores the first row matching both the source range and complete glyph sequence.
- (NSInteger)rowForGlyphIDs:(NSArray<NSNumber *> *)glyphIDs textRange:(NSRange)textRange {
    if (textRange.length == 0) {
        return NSNotFound;
    }
    for (NSInteger index = 0; index < (NSInteger)self.rows.count; index++) {
        GARowItem *item = self.rows[(NSUInteger)index];
        if (NSEqualRanges(item.group.textRange, textRange) &&
            [item.variant.glyphIDs isEqualToArray:glyphIDs]) {
            return index;
        }
    }
    return NSNotFound;
}

- (NSInteger)rowForGlyphIdentity:(GAGlyphIdentity *)identity textRange:(NSRange)range {
    if (!range.length) return NSNotFound;
    for (NSUInteger i=0;i<self.rows.count;++i) {
        GARowItem *row=self.rows[i];
        if (NSEqualRanges(row.group.textRange,range) && [row.variant.glyphIdentity isEqual:identity]) return i;
    }
    return NSNotFound;
}

- (NSInteger)rowForGlyphIdentity:(GAGlyphIdentity *)identity inGroup:(GACharacterGroup *)group {
    for (NSInteger index = 0; index < (NSInteger)self.rows.count; index++) {
        GARowItem *item = self.rows[index];
        if (item.group == group && [item.variant.glyphIdentity isEqual:identity]) {
            return index;
        }
    }
    return NSNotFound;
}

/// Finds the group at an exact source range.
- (GACharacterGroup *)groupForTextRange:(NSRange)textRange {
    if (textRange.length == 0) {
        return nil;
    }
    for (GACharacterGroup *group in self.groups) {
        if (NSEqualRanges(group.textRange, textRange)) {
            return group;
        }
    }
    return nil;
}

/// Exact glyph requests never move to another source. Automatic base selection
/// skips separators to the nearest preceding source, then the next source.
/// Before publication, only groups that survived the actual edits can match.
- (GACharacterGroup *)groupForPendingTextRange:(NSRange)textRange
                              inCurrentInput:(BOOL)currentInput nearest:(BOOL)nearest {
    if (!textRange.length || textRange.location == NSNotFound) return nil;
    GACharacterGroup *containing, *before, *after;
    NSUInteger beforeEnd = 0, afterStart = NSNotFound;
    for (GACharacterGroup *group in self.groups) {
        if (!group.variants.count) continue;
        if (nearest) {
            BOOL hasBase = NO;
            for (GAGlyphVariant *variant in group.variants)
                if (variant.isBase) { hasBase = YES; break; }
            if (!hasBase) continue;
        }
        NSRange range = currentInput
            ? [self currentInputRangeForDisplayedRange:group.textRange] : group.textRange;
        if (range.location == NSNotFound) continue;
        if (NSEqualRanges(range, textRange)) return group;
        if (!containing && textRange.location >= range.location && NSMaxRange(textRange) <= NSMaxRange(range))
            containing = group;
        if (nearest && !group.insertedLigature && range.length) {
            if (NSMaxRange(range) <= textRange.location && (!before || NSMaxRange(range) > beforeEnd)) {
                before = group;
                beforeEnd = NSMaxRange(range);
            } else if (range.location > textRange.location && range.location < afterStart) {
                after = group;
                afterStart = range.location;
            }
        }
    }
    return containing ?: before ?: after;
}

/// Resolves the pending selection by text range first. An empty GID list
/// requests the base row directly; an unavailable GID also falls back to it.
- (NSInteger)rowForPendingSelection {
    NSArray<NSNumber *> *glyphIDs = self.pendingSelectionGlyphIDs;
    if (glyphIDs == nil) {
        return NSNotFound;
    }
    NSRange range = self.pendingSelectionTextRange;
    GACharacterGroup *group = [self groupForPendingTextRange:range inCurrentInput:NO nearest:glyphIDs.count == 0];
    if (group == nil)
        return NSNotFound;
    BOOL requestsExactGlyph = glyphIDs.count > 0;
    NSInteger baseRow = NSNotFound;
    for (NSInteger index = 0; index < (NSInteger)self.rows.count; index++) {
        GARowItem *item = self.rows[(NSUInteger)index];
        if (item.group != group) continue;
        if (requestsExactGlyph && (self.pendingSelectionIdentity
            ? [item.variant.glyphIdentity isEqual:self.pendingSelectionIdentity]
            : [item.variant.glyphIDs isEqualToArray:glyphIDs])) return index;
        if (item.variant.isBase && baseRow == NSNotFound) {
            if (!requestsExactGlyph) return index;
            // Keep the first base as fallback while looking for the exact GID.
            baseRow = index;
        }
    }
    return baseRow;
}

- (NSRange)rowRangeContainingRow:(NSInteger)row {
    GARowItem *item = [self rowItemAtIndex:row];
    if (!item) return NSMakeRange(NSNotFound, 0);
    NSInteger first = row, last = row;
    while (first > 0 && self.rows[(NSUInteger)first - 1].group == item.group) first--;
    while (last + 1 < (NSInteger)self.rows.count && self.rows[(NSUInteger)last + 1].group == item.group) last++;
    return NSMakeRange((NSUInteger)first, (NSUInteger)(last - first + 1));
}

- (BOOL)containsGlyphIDs:(NSArray<NSNumber *> *)glyphIDs textRange:(NSRange)range {
    return [self rowForGlyphIDs:glyphIDs textRange:range] != NSNotFound;
}

- (BOOL)containsGlyphIdentity:(GAGlyphIdentity *)identity textRange:(NSRange)range {
    return [self rowForGlyphIdentity:identity textRange:range] != NSNotFound;
}

- (NSDictionary<NSValue *, NSSet<NSArray<NSNumber *> *> *> *)glyphSequencesForTextRanges:(NSSet<NSValue *> *)ranges {
    NSMutableDictionary<NSValue *, NSMutableSet<NSArray<NSNumber *> *> *> *sequences =
        [NSMutableDictionary dictionary];
    for (GARowItem *row in self.rows) {
        NSRange range = row.group.textRange;
        if (!range.length) continue;
        NSValue *key = [NSValue valueWithRange:range];
        if (![ranges containsObject:key]) continue;
        NSMutableSet<NSArray<NSNumber *> *> *atRange = sequences[key];
        if (!atRange) sequences[key] = atRange = [NSMutableSet set];
        [atRange addObject:row.variant.glyphIDs];
    }
    return sequences;
}

#pragma mark - Selection

- (NSRange)selectedGlyphTextRange {
    return self.selectedVariant ? self.selectedVariantTextRange : NSMakeRange(NSNotFound, 0);
}

- (BOOL)selectGlyphIdentity:(GAGlyphIdentity *)identity textRange:(NSRange)range {
    return [self selectRowAtIndex:[self rowForGlyphIdentity:identity textRange:range]];
}

- (BOOL)selectGlyphIDs:(NSArray<NSNumber *> *)glyphIDs textRange:(NSRange)range {
    return [self selectRowAtIndex:[self rowForGlyphIDs:glyphIDs textRange:range]];
}

- (BOOL)selectRowAtIndex:(NSInteger)index {
    if (index == NSNotFound) return NO;
    GARowItem *row = self.rows[(NSUInteger)index];
    return [self selectVariant:row.variant inGroup:row.group
        temporaryResolution:row.variant.isTemporary ? self.temporaryResolution : nil];
}

- (BOOL)selectVariant:(GAGlyphVariant *)variant inGroup:(GACharacterGroup *)group
    temporaryResolution:(GAGlyphResolution *)temporary {
    BOOL replacesRows = self.temporaryResolution != temporary;
    NSArray<GARowItem *> *rows = replacesRows ? GARowsForGroups(self.groups, temporary) : self.rows;
    for (NSUInteger index = 0; index < rows.count; index++) {
        GARowItem *row = rows[index];
        if (row.group != group || row.variant != variant) continue;
        [self notifyWillNavigateToRow:row];
        NSDictionary *anchor = replacesRows ? [self captureScrollAnchor] : nil;
        self.suppressSelectionCallback = YES;
        self.pendingSelectionGlyphIDs = nil;
        self.pendingSelectionIdentity = nil;
        // Publish only the final row set. Removing an old temporary item must
        // not select/notify its parent or navigate before the target is ready.
        if (replacesRows) {
            self.temporaryResolution = temporary;
            self.rows = rows;
            [self reloadTableGeometry];
        }
        [self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:index]
                    byExtendingSelection:NO];
        [self rememberSelectedRow:(NSInteger)index];
        if (replacesRows) [self restoreScrollAnchor:anchor];
        [self scrollGroupContainingRow:index];
        self.suppressSelectionCallback = NO;
        [self notifySelection];
        return YES;
    }
    return NO;
}

- (void)clearTemporaryGlyph {
    if (!self.temporaryResolution) return;
    NSDictionary *anchor = [self captureScrollAnchor];
    GAGlyphVariant *selected = self.selectedVariant;
    self.temporaryResolution = nil;
    self.rows = GARowsForGroups(self.groups, nil);
    self.suppressSelectionCallback = YES;
    [self reloadTableGeometry];
    [self.tableView deselectAll:nil];
    for (NSUInteger i = 0; i < self.rows.count; i++)
        if (self.rows[i].variant == selected) {
            [self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
            break;
        }
    [self restoreScrollAnchor:anchor];
    self.suppressSelectionCallback = NO;
}

- (void)showGlyphResolution:(GAGlyphResolution *)resolution {
    for (GARowItem *parent in self.rows) {
        if (parent.variant != resolution.parent) continue;
        [self selectVariant:resolution.variant inGroup:parent.group temporaryResolution:resolution];
        return;
    }
}

- (void)selectBaseForTextRange:(NSRange)range {
    GACharacterGroup *group = [self groupForTextRange:range];
    if (!group)
        for (GACharacterGroup *candidate in self.groups)
            if (NSIntersectionRange(candidate.textRange, range).length) {
                group = candidate;
                break;
            }
    for (GARowItem *row in self.rows)
        if (row.variant.isBase && (!group || row.group == group)) {
            [self selectGlyphIDs:row.variant.glyphIDs textRange:row.group.textRange];
            return;
        }
}

/// Consumes the request when its query publishes, even if there is no target row.
- (BOOL)applyPendingSelection {
    NSInteger row = [self rowForPendingSelection];
    self.pendingSelectionGlyphIDs = nil;
    self.pendingSelectionIdentity = nil;
    if (row == NSNotFound) {
        return NO;
    }
    [self.tableView rectOfRow:row];
    [self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row]
                byExtendingSelection:NO];
    if (self.pendingSelectionScroll == GAPendingSelectionScrollSelectedToTopIfNeeded) {
        [self scrollSelectedRowToTopIfNeeded:row];
    } else {
        [self scrollGroupContainingRow:row];
    }
    [self rememberSelectedRow:row];
    self.suppressSelectionCallback = NO;
    [self notifySelectionWithQuickReveal:self.pendingSelectionScroll == GAPendingSelectionScrollGroup];
    return YES;
}

- (void)notifyWillNavigateToRow:(GARowItem *)row {
    self.pendingGlyphDeletions = nil;
    if ((!NSEqualRanges(self.selectedVariantTextRange, row.group.textRange) ||
         ![self.selectedVariant.glyphIdentity isEqual:row.variant.glyphIdentity]) && self.onWillNavigate)
        self.onWillNavigate();
}

- (void)notifySelection {
    [self notifySelectionWithQuickReveal:NO];
}

- (void)notifySelectionWithQuickReveal:(BOOL)quickReveal {
    [self synchronizeGallerySelection];
    GAGlyphIdentity *identity = self.selectedVariant.glyphIdentity;
    NSRange range = self.selectedVariantTextRange;
    BOOL same = (identity == nil && self.lastNotifiedIdentity == nil) ||
                ([identity isEqual:self.lastNotifiedIdentity] &&
                 NSEqualRanges(range, self.lastNotifiedRange));
    if (same) {
        if (self.onSelectedVariantUpdated) self.onSelectedVariantUpdated(self.selectedVariant);
        return;
    }
    if (!self.onSelectionChanged) return;
    self.lastNotifiedIdentity = identity;
    self.lastNotifiedRange = range;
    self.onSelectionChanged(self.selectedVariant, quickReveal);
}

#pragma mark - Glyph list geometry and scrolling

- (BOOL)glyphListIsHorizontal {
    return self.galleryCollectionView && !self.galleryCollectionView.hiddenOrHasHiddenAncestor;
}

- (NSScrollView *)activeGlyphScrollView {
    return self.glyphListIsHorizontal ? self.glyphGalleryView : self.scrollView;
}

- (NSRect)glyphListVisibleRect {
    // Hidden lists still have a viewport for positioning before they appear;
    // their document view's visibleRect can be empty during either transition.
    if (self.glyphListIsHorizontal) return self.glyphGalleryView.contentView.documentVisibleRect;
    NSClipView *clipView = self.scrollView.contentView;
    return [self.tableView convertRect:clipView.safeAreaRect fromView:clipView];
}

- (NSRect)rectForGlyphAtIndex:(NSInteger)index {
    if (self.glyphListIsHorizontal) {
        if (self.galleryRows.location == NSNotFound || index < (NSInteger)self.galleryRows.location ||
            (NSUInteger)index >= NSMaxRange(self.galleryRows)) return NSZeroRect;
        return [self.galleryCollectionView layoutAttributesForItemAtIndexPath:
            [NSIndexPath indexPathForItem:index - (NSInteger)self.galleryRows.location inSection:0]].frame;
    }
    return [self.tableView rectOfRow:index];
}

- (CGFloat)glyphListStart:(NSRect)rect {
    return self.glyphListIsHorizontal ? NSMinX(rect) : NSMinY(rect);
}

- (NSRect)rectToRevealGlyphAtIndex:(NSInteger)index {
    NSRect rect = [self rectForGlyphAtIndex:index];
    return self.glyphListIsHorizontal ? GAGlyphGalleryRevealRect(rect) : rect;
}

- (CGFloat)glyphListLength:(NSRect)rect {
    return self.glyphListIsHorizontal ? NSWidth(rect) : NSHeight(rect);
}

- (void)scrollGlyphListToOffset:(CGFloat)offset {
    NSScrollView *scrollView = self.activeGlyphScrollView;
    NSRect bounds = scrollView.contentView.bounds;
    CGFloat shift = offset - [self glyphListStart:self.glyphListVisibleRect];
    if (self.glyphListIsHorizontal) bounds.origin.x += shift;
    else bounds.origin.y += shift;
    GAScrollToProposedBounds(scrollView, bounds);
}

- (void)scrollSelectedRowToTopIfNeeded:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)self.rows.count) return;
    if (self.glyphListIsHorizontal) [self synchronizeGallerySelection];
    [self.activeGlyphScrollView layoutSubtreeIfNeeded];
    NSRect rect = [self rectToRevealGlyphAtIndex:row];
    if (!NSIntersectsRect(rect, self.glyphListVisibleRect))
        [self scrollGlyphListToOffset:[self glyphListStart:rect]];
}

- (void)scrollGroupContainingRow:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)self.rows.count) return;
    if (self.isViewLoaded) [self.view.window.contentView layoutSubtreeIfNeeded];
    if (self.glyphListIsHorizontal) [self synchronizeGallerySelection];
    [self.activeGlyphScrollView layoutSubtreeIfNeeded];
    NSRect selectedRect = [self rectToRevealGlyphAtIndex:row];
    NSRect visibleRect = self.glyphListVisibleRect;
    CGFloat selectedStart = [self glyphListStart:selectedRect];
    CGFloat selectedEnd = selectedStart + [self glyphListLength:selectedRect];
    CGFloat visibleStart = [self glyphListStart:visibleRect];
    CGFloat visibleLength = [self glyphListLength:visibleRect];
    if (selectedStart >= visibleStart && selectedEnd <= visibleStart + visibleLength) return;

    if (!self.glyphListIsHorizontal) {
        NSRange groupRows = [self rowRangeContainingRow:row];
        NSInteger first = (NSInteger)groupRows.location, last = (NSInteger)NSMaxRange(groupRows) - 1;
        [self rectForGlyphAtIndex:first];
        [self rectForGlyphAtIndex:last];
        NSRect firstRect = [self rectForGlyphAtIndex:first];
        NSRect lastRect = [self rectForGlyphAtIndex:last];
        visibleLength = [self glyphListLength:self.glyphListVisibleRect];
        CGFloat groupCenter = ([self glyphListStart:firstRect] + [self glyphListStart:lastRect] +
                               [self glyphListLength:lastRect]) * 0.5;
        [self scrollGlyphListToOffset:groupCenter - visibleLength * 0.5];
    }
    // The gallery only reveals the selection; the sidebar first centers its group.
    selectedRect = [self rectToRevealGlyphAtIndex:row];
    selectedStart = [self glyphListStart:selectedRect];
    selectedEnd = selectedStart + [self glyphListLength:selectedRect];
    visibleStart = [self glyphListStart:self.glyphListVisibleRect];
    if (selectedStart < visibleStart) [self scrollGlyphListToOffset:selectedStart];
    else if (selectedEnd > visibleStart + visibleLength)
        [self scrollGlyphListToOffset:selectedEnd - visibleLength];
}

- (void)revealGlyphListSelection {
    [self scrollGroupContainingRow:self.tableView.selectedRow];
}

// Preserve the visible row, not just a pixel offset that becomes stale when
// candidates above it change height or the native scroller changes width.
- (NSDictionary *)captureScrollAnchor {
    NSScrollView *scrollView = self.activeGlyphScrollView;
    NSPoint origin = scrollView.contentView.bounds.origin;
    NSMutableIndexSet *visible = [NSMutableIndexSet indexSet];
    if (self.glyphListIsHorizontal) {
        for (NSIndexPath *path in self.galleryCollectionView.indexPathsForVisibleItems) {
            NSInteger row = [self rowForGalleryItemAtIndex:(NSUInteger)path.item];
            if (row != NSNotFound) [visible addIndex:(NSUInteger)row];
        }
    } else {
        NSRange range = [self.tableView rowsInRect:self.tableView.visibleRect];
        if (range.location != NSNotFound) [visible addIndexesInRange:range];
    }
    NSMutableArray *rows = [NSMutableArray array];
    [visible enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
        (void)stop;
        if (i >= self.rows.count) return;
        GARowItem *row = self.rows[i];
        [rows addObject:@{
            @"identity" : row.variant.glyphIdentity,
            @"range" : [NSValue valueWithRange:row.group.textRange],
            @"text" : row.group.text,
            @"ligature" : @(row.group.insertedLigature),
            @"offset" : @([self glyphListStart:scrollView.contentView.documentVisibleRect] -
                           [self glyphListStart:[self rectForGlyphAtIndex:(NSInteger)i]])
        }];
    }];
    NSMutableDictionary *anchor = [@{@"origin" : [NSValue valueWithPoint:origin], @"rows" : rows} mutableCopy];
    if (self.displayedText != nil) anchor[@"text"] = self.displayedText;
    return anchor;
}

- (void)restoreScrollAnchor:(NSDictionary *)anchor {
    // Row reloads invalidate gallery data. Establish the final selected group
    // and native layout before reading any of its item positions.
    [self synchronizeGallerySelection];
    if (self.glyphListIsHorizontal) [self.activeGlyphScrollView layoutSubtreeIfNeeded];
    NSPoint origin = [anchor[@"origin"] pointValue];
    GASourceEdit edit = GASourceEditBetween(anchor[@"text"], self.displayedText);
    for (NSDictionary *visible in anchor[@"rows"]) {
        NSRange range = GARemapSourceRange([visible[@"range"] rangeValue], edit);
        GACharacterGroup *group;
        for (GACharacterGroup *candidate in self.groups)
            if (NSEqualRanges(candidate.textRange, range) &&
                [candidate.text isEqualToString:visible[@"text"]] &&
                candidate.insertedLigature == [visible[@"ligature"] boolValue]) {
                group = candidate;
                break;
            }
        if (group == nil) continue;
        NSInteger row = [self rowForGlyphIdentity:visible[@"identity"] inGroup:group];
        if (row == NSNotFound && group.variants.count)
            row = [self rowForGlyphIdentity:group.variants.firstObject.glyphIdentity inGroup:group];
        if (row == NSNotFound) continue;
        if (self.glyphListIsHorizontal &&
            (self.galleryRows.location == NSNotFound ||
             !NSLocationInRange((NSUInteger)row, self.galleryRows))) continue;
        NSRect rect = [self rectForGlyphAtIndex:row];
        if (NSIsEmptyRect(rect)) continue;
        CGFloat target = [self glyphListStart:rect] +
            MIN([visible[@"offset"] doubleValue], [self glyphListLength:rect] - 1);
        NSClipView *clipView = self.activeGlyphScrollView.contentView;
        CGFloat shift = target - [self glyphListStart:clipView.documentVisibleRect];
        // AppKit can clamp/reset the clip origin while reloading its document.
        // The shift was measured from that current origin, not the saved one.
        if (self.glyphListIsHorizontal) origin.x = clipView.bounds.origin.x + shift;
        else origin.y = clipView.bounds.origin.y + shift;
        break;
    }
    NSScrollView *scrollView = self.activeGlyphScrollView;
    NSRect bounds = scrollView.contentView.bounds;
    bounds.origin = origin;
    GAScrollToProposedBounds(scrollView, bounds);
}

- (NSViewController *)glyphChoicesForTextRange:(NSRange)range maximumHeight:(CGFloat)height
                                    inWindow:(NSWindow *)window
                                  onActivate:(void (^)(GACharacterGroup *, GAGlyphVariant *, BOOL))activate {
    NSRange extent = range;
    for (GARowItem *row in self.rows)
        if (row.group.insertedLigature && NSIntersectionRange(row.group.textRange, range).length)
            extent = NSUnionRange(extent, row.group.textRange);
    NSMutableArray<GARowItem *> *rows = [NSMutableArray array];
    for (GARowItem *row in self.rows) {
        NSRange source = row.group.textRange;
        if (source.location >= extent.location && NSMaxRange(source) <= NSMaxRange(extent))
            [rows addObject:row];
    }
    if (!rows.count) return nil;
    GAGlyphChoicesController *controller = [GAGlyphChoicesController new];
    controller.rows = rows;
    controller.owner = self;
    controller.previewWindow = window;
    NSUInteger selected = [rows indexOfObjectIdenticalTo:[self selectedVariantRow]];
    controller.selectedRow = selected == NSNotFound ? -1 : (NSInteger)selected;
    controller.maximumHeight = height;
    controller.activate = activate;
    [controller view];
    return controller;
}

#pragma mark - Group publication

- (void)updateGroups:(NSArray<GACharacterGroup *> *)groups
           sourceText:(NSString *)text
         fontDocument:(GAFontDocument *)document {
    // Compute the previous selection's source before resetting the edit baseline.
    NSRange selectedRange = self.selectedGlyphTextRange;
    if (selectedRange.location != NSNotFound) {
        selectedRange = self.displayedSourceEdits
            ? [self currentInputRangeForDisplayedRange:selectedRange]
            : GARemapSourceRange(selectedRange, GASourceEditBetween(self.displayedText, text));
    }
    self.temporaryResolution = [self rebindTemporaryForGroups:groups sourceRange:selectedRange document:document];
    self.trackedFieldText = self.currentFieldText;
    self.displayedSourceEdits = [NSMutableData data];
    NSArray<GARowItem *> *rows = GARowsForGroups(groups, self.temporaryResolution);
    if ([self updateGroupsWithSameRows:groups rows:rows selectedRange:selectedRange]) {
        self.displayedText = text;
    } else {
        [self setGroups:groups sourceText:text rows:rows selectedRange:selectedRange];
    }
    GAPendingGlyphDeletions *pending = self.pendingGlyphDeletions;
    if (pending && [pending.text isEqualToString:text]) {
        // Let the controller finish publishing its snapshot before an edit
        // requests a new generation. Explicit edits/selections cancel this token.
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            GASidebarViewController *controller = weakSelf;
            if (!controller || controller.pendingGlyphDeletions != pending) return;
            controller.pendingGlyphDeletions = nil;
            if (![controller.text isEqualToString:pending.text] ||
                [controller.inputField.window.firstResponder isKindOfClass:NSText.class]) return;
            NSUInteger remaining = pending.count;
            while (remaining > 0) {
                remaining--;
                [controller deleteSelectedGlyphSource];
                if (controller.pendingGlyphDeletions) {
                    controller.pendingGlyphDeletions.count += remaining;
                    break;
                }
            }
        });
    }
}

- (GAGlyphResolution *)rebindTemporaryForGroups:(NSArray<GACharacterGroup *> *)groups
                                    sourceRange:(NSRange)range
                                      document:(GAFontDocument *)document {
    GAGlyphResolution *temporary = self.temporaryResolution;
    if (!temporary || self.selectedVariant != temporary.variant ||
        self.pendingSelectionGlyphIDs || range.location == NSNotFound)
        return nil;
    GARowItem *selected = [self selectedVariantRow];
    if (selected.variant != temporary.variant) return nil;
    GACharacterGroup *oldGroup = selected.group;
    for (GACharacterGroup *group in groups) {
        if (!NSEqualRanges(group.textRange, range) ||
            ![group.text isEqualToString:oldGroup.text] ||
            group.seeded != oldGroup.seeded ||
            group.insertedLigature != oldGroup.insertedLigature)
            continue;
        GAGlyphVariant *parent;
        for (GAGlyphVariant *variant in group.variants) {
            // A newly persistent result takes over without a duplicate row.
            if ([variant.glyphIdentity isEqual:temporary.variant.glyphIdentity]) return nil;
            if ([variant.glyphIdentity isEqual:temporary.parent.glyphIdentity]) parent = variant;
        }
        if (!parent) return nil;
        GAGlyphResolution *rebound = [[GAGlyphResolution alloc] init];
        rebound.parent = parent;
        rebound.variant = [document rebindVariant:temporary.variant content:group.text];
        rebound.variant.sourceTextRange = range;
        return rebound;
    }
    return nil;
}

- (BOOL)updateGroupsWithSameRows:(NSArray<GACharacterGroup *> *)groups
                           rows:(NSArray<GARowItem *> *)rows
                  selectedRange:(NSRange)selectedRange {
    if (self.pendingSelectionGlyphIDs != nil) return NO;
    if (rows.count != self.rows.count) return NO;
    NSInteger selected = self.tableView.selectedRow;
    if (selected >= 0 && selected < (NSInteger)rows.count &&
        !NSEqualRanges(rows[(NSUInteger)selected].group.textRange, selectedRange)) return NO;
    for (NSUInteger i = 0; i < rows.count; i++) {
        GARowItem *old = self.rows[i], *updated = rows[i];
        BOOL oldGroupStarts = i == 0 || self.rows[i - 1].group != old.group;
        BOOL newGroupStarts = i == 0 || rows[i - 1].group != updated.group;
        // Absolute source locations move after edits. They are rebound below,
        // not a reason to reload an otherwise identical visual row sequence.
        if (oldGroupStarts != newGroupStarts ||
            old.group.textRange.length != updated.group.textRange.length ||
            ![old.group.text isEqualToString:updated.group.text] ||
            old.group.seeded != updated.group.seeded ||
            old.group.insertedLigature != updated.group.insertedLigature ||
            old.variant.isBase != updated.variant.isBase ||
            old.variant.isLigature != updated.variant.isLigature ||
            old.variant.isTemporary != updated.variant.isTemporary ||
            ![old.variant.glyphIdentity isEqual:updated.variant.glyphIdentity] ||
            ![old.variant.featureSources isEqualToArray:updated.variant.featureSources] ||
            ![old.variant.unicodeScalars isEqualToArray:updated.variant.unicodeScalars] ||
            ![old.variant.glyphName isEqualToString:updated.variant.glyphName]) return NO;
    }
    _groups = [groups copy];
    self.rows = rows;
    if (selected >= 0 && selected < (NSInteger)rows.count) {
        [self rememberSelectedRow:selected];
        // Identity is unchanged; move the notification baseline with its source.
        self.lastNotifiedRange = self.selectedVariantTextRange;
    }
    NSRange visible = [self.tableView rowsInRect:self.tableView.visibleRect];
    if (visible.location != NSNotFound) {
        for (NSUInteger i = visible.location; i < MIN(rows.count, NSMaxRange(visible)); i++) {
            GAVariantCellView *cell = [self.tableView viewAtColumn:0 row:(NSInteger)i makeIfNecessary:NO];
            [cell configureWithVariant:rows[i].variant];
        }
    }
    for (GAGlyphGalleryItem *item in self.galleryCollectionView.visibleItems) {
        NSIndexPath *path = [self.galleryCollectionView indexPathForItem:item];
        if (path) [item configureWithVariant:[self glyphGalleryVariantAtIndex:(NSUInteger)path.item]];
    }
    [self.galleryCollectionView.collectionViewLayout invalidateLayout];
    [self synchronizeGallerySelection];
    if (self.glyphListIsHorizontal) [self scrollGroupContainingRow:selected];
    if (self.onSelectedVariantUpdated) self.onSelectedVariantUpdated(self.selectedVariant);
    return YES;
}

- (void)setGroups:(NSArray<GACharacterGroup *> *)groups sourceText:(NSString *)text
             rows:(NSArray<GARowItem *> *)rows selectedRange:(NSRange)selectedRange {
    [NSAnimationContext beginGrouping];
    NSAnimationContext.currentContext.duration = 0;
    @try {
        NSDictionary *scrollAnchor = [self captureScrollAnchor];
        GAGlyphIdentity *oldIdentity = self.selectedVariant.glyphIdentity;

        _groups = [groups copy];
        self.displayedText = text;
        self.rows = rows;

        self.suppressSelectionCallback = YES;
        [self reloadTableGeometry];

        if ([self applyPendingSelection]) return;

        NSInteger rowToSelect = NSNotFound;
        if (oldIdentity != nil) {
            rowToSelect = [self rowForGlyphIdentity:oldIdentity textRange:selectedRange];
        }
        // The selected text may have been deleted; fall back to the first base row.
        if (rowToSelect == NSNotFound) {
            rowToSelect = GAFindBaseRow(self.rows, 0, 1, nil);
        }

        if (rowToSelect != NSNotFound) {
            if (rowToSelect != self.tableView.selectedRow) {
                [self.tableView
                        selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)rowToSelect]
                    byExtendingSelection:NO];
            }
        }
        [self rememberSelectedRow:rowToSelect];
        self.suppressSelectionCallback = NO;
        [self notifySelection];
        [self restoreScrollAnchor:scrollAnchor];
    } @finally {
        [NSAnimationContext endGrouping];
    }
}

- (void)clearGroups {
    self.pendingGlyphDeletions = nil;
    self.pendingSelectionGlyphIDs = nil;
    self.pendingSelectionIdentity = nil;
    self.displayedSourceEdits = nil;
    self.temporaryResolution = nil;
    [self setGroups:@[] sourceText:nil rows:@[] selectedRange:NSMakeRange(NSNotFound, 0)];
}

- (void)reloadTableGeometry {
    [self.tableView reloadData];
    self.galleryDataInvalid = YES;
    if (self.rows.count) {
        [NSAnimationContext beginGrouping];
        NSAnimationContext.currentContext.duration = 0;
        NSIndexSet *allRows = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, self.rows.count)];
        [self.tableView noteHeightOfRowsWithIndexesChanged:allRows];
        [NSAnimationContext endGrouping];
        // rectOfRow: realizes the final row before a scroll position is clamped.
        [self.tableView rectOfRow:(NSInteger)self.rows.count - 1];
    }
    [self.tableView tile];
}

#pragma mark - Gallery presentation of the shared rows

- (NSScrollView *)glyphGalleryView {
    [self view];
    if (!_glyphGalleryView) {
        GAGlyphGalleryView *collection = [[GAGlyphGalleryView alloc]
            initWithFrame:NSMakeRect(0, 0, 300, GAGlyphGalleryHeightForScrollView(nil))];
        collection.commandTarget = self;
        collection.dataSource = self;
        collection.delegate = self;
        self.galleryCollectionView = collection;
        [self updateGalleryInputKeyView];
        _glyphGalleryView = [[GAGlyphGalleryScrollView alloc] initWithFrame:NSZeroRect];
        _glyphGalleryView.hasHorizontalScroller = YES;
        _glyphGalleryView.autohidesScrollers = YES;
        _glyphGalleryView.automaticallyAdjustsContentInsets = NO;
        _glyphGalleryView.documentView = collection;
        _glyphGalleryView.contentView.postsBoundsChangedNotifications = YES;
        _glyphGalleryView.accessibilityLabel = self.scrollView.accessibilityLabel;
        [collection reloadData];
        [self synchronizeGallerySelection];
    }
    return _glyphGalleryView;
}

- (void)synchronizeGallerySelection {
    GAGlyphGalleryView *gallery = self.galleryCollectionView;
    if (!gallery) return;
    NSInteger row = self.tableView.selectedRow;
    NSRange range = [self rowRangeContainingRow:row];
    self.synchronizingGallerySelection = YES;
    if (self.galleryDataInvalid || !NSEqualRanges(self.galleryRows, range)) {
        self.galleryDataInvalid = NO;
        self.galleryRows = range;
        [gallery reloadData];
    }
    NSSet<NSIndexPath *> *selection = range.length
        ? [NSSet setWithObject:[NSIndexPath indexPathForItem:row - (NSInteger)range.location inSection:0]] : [NSSet set];
    if (![gallery.selectionIndexPaths isEqualToSet:selection]) gallery.selectionIndexPaths = selection;
    self.synchronizingGallerySelection = NO;
    [gallery refreshAppearance];
}

- (NSInteger)rowForGalleryItemAtIndex:(NSUInteger)index {
    return self.galleryRows.location != NSNotFound && index < self.galleryRows.length
        ? (NSInteger)(self.galleryRows.location + index) : NSNotFound;
}

- (GAGlyphVariant *)glyphGalleryVariantAtIndex:(NSUInteger)index {
    return [self rowItemAtIndex:[self rowForGalleryItemAtIndex:index]].variant;
}

- (NSInteger)collectionView:(NSCollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    (void)collectionView; (void)section;
    return (NSInteger)self.galleryRows.length;
}

- (NSCollectionViewItem *)collectionView:(NSCollectionView *)collectionView
    itemForRepresentedObjectAtIndexPath:(NSIndexPath *)indexPath {
    GAGlyphGalleryItem *item = [collectionView makeItemWithIdentifier:@"Glyph" forIndexPath:indexPath];
    [item configureWithVariant:[self glyphGalleryVariantAtIndex:(NSUInteger)indexPath.item]];
    return item;
}

- (void)collectionView:(NSCollectionView *)collectionView
    didSelectItemsAtIndexPaths:(NSSet<NSIndexPath *> *)indexPaths {
    (void)collectionView;
    if (self.synchronizingGallerySelection) return;
    NSIndexPath *path = indexPaths.anyObject;
    if (path) [self selectGlyphGalleryItemAtIndex:(NSUInteger)path.item];
}

- (void)selectGlyphGalleryItemAtIndex:(NSUInteger)index {
    NSInteger row = [self rowForGalleryItemAtIndex:index];
    if (row != NSNotFound)
        [self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row]
                   byExtendingSelection:NO];
}

#pragma mark - Table data source / delegate

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    return (NSInteger)self.rows.count;
}

- (CGFloat)tableView:(NSTableView *)tableView heightOfRow:(NSInteger)row {
    GARowItem *item = [self rowItemAtIndex:row];
    return item ? [GAVariantCellView rowHeightForVariant:item.variant] : 0;
}

- (NSTableRowView *)tableView:(NSTableView *)tableView rowViewForRow:(NSInteger)row {
    (void)row;
    return GARowViewForTable(tableView);
}

- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
    (void)tableColumn;
    GARowItem *item = [self rowItemAtIndex:row];
    return item ? GACellForVariant(tableView, item.variant) : nil;
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    if (self.suppressSelectionCallback) {
        return;
    }
    NSInteger row = self.tableView.selectedRow;
    GARowItem *target = [self rowItemAtIndex:row];
    if (!target) {
        self.pendingGlyphDeletions = nil;
        [self rememberSelectedRow:NSNotFound];
        [self clearTemporaryGlyph];
        [self notifySelection];
        return;
    }
    [self notifyWillNavigateToRow:target];
    // A manual click overrides any pending auto-selection from an append or
    // activation; later list snapshots must not snap the user back.
    self.pendingSelectionGlyphIDs = nil;
    self.pendingSelectionIdentity = nil;
    [self rememberSelectedRow:row];
    if (!self.selectedVariant.isTemporary) [self clearTemporaryGlyph];
    [self notifySelection];
}

@end
