#import "GACollectionSidebar.h"
#import "GAFontCollection.h"
#import "App/GAAppDelegate.h"
#import "SharedUI/GAAppKit.h"
#import "SharedUI/GAListSupport.h"

@interface GACollectionSidebar () <NSTextFieldDelegate>
@property (nonatomic, weak) NSTextField *nameField;
@property (nonatomic, copy) NSString *originalName;
@property (nonatomic, copy) dispatch_block_t deferredReload;
@property (nonatomic, copy) void (^saveName)(NSString * _Nullable name);
@property (nonatomic) NSUInteger draftCount;
@property (nonatomic, copy) NSArray<NSString *> *names;
@property (nonatomic, copy) NSArray<NSNumber *> *counts;
@property (nonatomic) BOOL updating;
- (NSString *)nameAtRow:(NSInteger)row;
@end

@interface GACollectionNameCell : NSTableCellView
@property (nonatomic) NSTextField *countField;
@end
@implementation GACollectionNameCell
@end

// The named collection stays active while its preview text is being edited.
// Leave the actual selection, colors and field editor to AppKit.
@interface GACollectionNameRow : NSTableRowView
@end
@implementation GACollectionNameRow
- (BOOL)isEmphasized {
    return self.window ? self.window.isKeyWindow : [super isEmphasized];
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    self.emphasized = self.window.isKeyWindow;
}
@end

@interface GACollectionNamesTable : GAInputSidebarTable
@property (nonatomic) GAFontCollection *pressedCollection;
@end

@implementation GACollectionNamesTable {
    GAFontCollection *_openOnMouseUp;
}

- (GAFontCollection *)pressTargetAtRow:(NSInteger)row {
    GACollectionSidebar *sidebar = self.target;
    NSString *name = [sidebar nameAtRow:row];
    return name && sidebar.collectionNamed ? sidebar.collectionNamed(name) : nil;
}

- (void)mouseDown:(NSEvent *)event {
    _openOnMouseUp = nil;
    GACollectionSidebar *sidebar = self.target;
    GAFontCollection *collection = [self pressTargetForEvent:event previous:self.pressedCollection];
    self.pressedCollection = nil;
    if (!GAEndInputEditingOutsideWindow(self.window)) return;
    if (!collection || collection.deleted) {
        [self.window makeFirstResponder:self];
        return;
    }
    // Finishing a draft can reset the selection and move every saved row.
    BOOL editing = sidebar.namingNewCollection || sidebar.deferredReload;
    if (editing && (![self.window makeFirstResponder:self] || collection.deleted)) return;
    if (GAModifiersAre(event.modifierFlags, NSEventModifierFlagShift)) {
        // Finish the source window's click before a fast load can bring up a new window.
        _openOnMouseUp = collection;
        return;
    }
    self.pressedCollection = collection;
    NSInteger row = [self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    BOOL shifted = ![collection.name isEqual:[sidebar nameAtRow:row]];
    if (shifted || editing) {
        if (event.clickCount == 2) [sidebar beginRenaming:collection.name];
        else sidebar.performAction(GACollectionSwitch, collection.name);
        return;
    }
    [super mouseDown:event];
}

- (void)mouseUp:(NSEvent *)event {
    if (!_openOnMouseUp) {
        [super mouseUp:event];
        return;
    }
    GAFontCollection *collection = _openOnMouseUp;
    _openOnMouseUp = nil;
    GACollectionSidebar *sidebar = self.target;
    if (!collection.deleted && sidebar.performAction)
        sidebar.performAction(GACollectionOpenWindow, collection.name);
}

- (void)pressureChangeWithEvent:(NSEvent *)event {
    if (event.stage == 2 && GAModifiersAre(event.modifierFlags, 0)) {
        if (self.pressedCollection && !self.pressedCollection.deleted)
            [(GACollectionSidebar *)self.target beginRenaming:self.pressedCollection.name];
        return;
    }
    [super pressureChangeWithEvent:event];
}

// Tab leaves the single-column table instead of moving between cells.
- (void)keyDown:(NSEvent *)event {
    if (event.keyCode == GATabKeyCode && GAModifiersAre(event.modifierFlags, 0)) [self.window selectNextKeyView:self];
    else if (event.keyCode == GATabKeyCode && GAModifiersAre(event.modifierFlags, NSEventModifierFlagShift))
        [self.window selectPreviousKeyView:self];
    else [super keyDown:event];
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    GAFontCollection *collection = [self pressTargetForEvent:event previous:nil];
    if (!collection || collection.deleted) return nil;
    NSMenu *menu = [NSMenu new];
    const struct {
        GACollectionAction action;
        NSString *identifier;
        NSString *title;
    } commands[] = {
        {GACollectionRename, @"RenameCollection", NSLocalizedString(@"Rename Collection", @"Rename the collection in its row")},
        {GACollectionDuplicate, @"DuplicateCollection", NSLocalizedString(@"Duplicate", @"Duplicate the collection in the sidebar")},
        {GACollectionDelete, @"DeleteCollection", NSLocalizedString(@"Delete Collection", @"Delete this collection")},
    };
    for (NSUInteger i = 0; i < sizeof(commands) / sizeof(*commands); i++) {
        if (commands[i].action == GACollectionDelete) [menu addItem:NSMenuItem.separatorItem];
        NSMenuItem *item = [menu addItemWithTitle:commands[i].title action:@selector(actOnName:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = collection;
        item.tag = commands[i].action;
        item.identifier = commands[i].identifier;
    }
    [(GAAppDelegate *)NSApp.delegate updateMenuImages:menu];
    return menu;
}

- (void)actOnName:(NSMenuItem *)item {
    GACollectionSidebar *sidebar = self.target;
    GAFontCollection *collection = item.representedObject;
    if (collection.deleted) return;
    if (item.tag == GACollectionRename) [sidebar beginRenaming:collection.name];
    else sidebar.performAction(item.tag, collection.name);
}
@end

@implementation GACollectionSidebar
- (void)viewDidLoad {
    [super viewDidLoad];
    GACollectionNamesTable *table = [GACollectionNamesTable new];
    [self installTable:table inputDelegate:self.delegate];
    table.doubleAction = @selector(renameClickedRow:);
    table.pressureConfiguration = [[NSPressureConfiguration alloc]
        initWithPressureBehavior:NSPressureBehaviorPrimaryDeepClick];
    table.rowHeight = 28;
    self.scrollView.accessibilityLabel = NSLocalizedString(@"Collections", @"Saved font collections");
}

- (NSString *)nameAtRow:(NSInteger)row {
    row -= self.namingNewCollection;
    return row >= 0 && row < (NSInteger)self.names.count ? self.names[row] : nil;
}

- (NSString *)selectedName {
    return [self nameAtRow:self.tableView.selectedRow];
}

- (void)renameClickedRow:(GACollectionNamesTable *)table {
    GAFontCollection *collection = table.pressedCollection;
    if (collection && !collection.deleted) [self beginRenaming:collection.name];
}

- (BOOL)namingNewCollection { return self.saveName != nil; }
- (NSString *)renamingName { return self.namingNewCollection ? nil : self.originalName; }

- (void)beginSavingWithName:(NSString *)name count:(NSUInteger)count
                completion:(void (^)(NSString *))completion {
    NSTableView *table = self.tableView;
    if (self.namingNewCollection || ![table.window makeFirstResponder:table]) {
        completion(nil);
        return;
    }
    // Keep the draft out of the persisted names. Its suggestion may match a real collection.
    self.originalName = name;
    self.draftCount = count;
    self.saveName = completion;
    self.updating = YES;
    [table reloadData];
    GASelectTableRow(table, 0);
    self.updating = NO;
    [self editNameAtRow:0];
}

- (void)beginRenaming:(NSString *)name {
    if ([self.renamingName isEqual:name]) return;
    NSTableView *table = self.tableView;
    if (![table.window makeFirstResponder:table]) return;
    NSUInteger index = [self.names indexOfObject:name];
    if (index == NSNotFound) return;
    self.originalName = name;
    [self editNameAtRow:index];
}

- (void)editNameAtRow:(NSUInteger)index {
    NSTableView *table = self.tableView;
    [table scrollRowToVisible:index];
    NSTableCellView *cell = [table viewAtColumn:0 row:index makeIfNecessary:YES];
    NSTextField *field = cell.textField;
    self.nameField = field;
    field.delegate = self;
    field.editable = YES;
    [field selectText:nil];
    if (!field.currentEditor) [self finishRenaming:NO];
}

- (NSString *)validatedName:(NSString *)text {
    NSString *name = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return name.length ? name : nil;
}

- (BOOL)commitRenamingForSave {
    if (!self.originalName) return YES;
    // Validate the live draft before resigning focus. AppKit commits it through
    // controlTextDidEndEditing: and updates the source before Save resolves it.
    NSTextView *editor = (NSTextView *)self.nameField.currentEditor;
    if (editor.hasMarkedText || (!self.namingNewCollection && ![self validatedName:editor.string])) return NO;
    return [self.tableView.window makeFirstResponder:self.tableView] && !self.originalName;
}

- (void)finishRenaming:(BOOL)commit {
    NSTextField *field = self.nameField;
    NSString *old = self.originalName;
    if (!old) return;
    NSString *name = commit ? [self validatedName:field.stringValue] : nil;
    self.originalName = nil;
    self.nameField = nil;
    field.delegate = nil;
    field.selectable = NO;
    if (self.namingNewCollection) {
        void (^completion)(NSString *) = self.saveName;
        self.saveName = nil;
        self.updating = YES;
        [self.tableView reloadData];
        self.updating = NO;
        completion(name);
        return;
    }
    field.stringValue = old;
    if (self.deferredReload) {
        dispatch_block_t reload = self.deferredReload;
        self.deferredReload = nil;
        reload();
    }
    if (name && ![old isEqual:name]) self.renameCollection(old, name);
}

- (void)cancelRenaming {
    if (!self.originalName) return;
    self.nameField.delegate = nil;
    [self.nameField abortEditing];
    [self finishRenaming:NO];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)command {
    if (command != @selector(cancelOperation:) || editor.hasMarkedText) return NO;
    [self cancelRenaming];
    [self.tableView.window makeFirstResponder:self.tableView];
    return YES;
}

- (void)controlTextDidEndEditing:(NSNotification *)notification {
    if (notification.object != self.nameField) return;
    NSInteger movement = [notification.userInfo[@"NSTextMovement"] integerValue];
    [self finishRenaming:movement != NSCancelTextMovement];
    if (movement == NSReturnTextMovement) [self.tableView.window makeFirstResponder:self.tableView];
}

- (void)reloadNames:(NSArray<NSString *> *)names counts:(NSArray<NSNumber *> *)counts {
    self.deferredReload = nil;
    if ([self.names isEqual:names] && [self.counts isEqual:counts]) return;
    // Keep the field editor and its marked text attached to the same row until
    // editing ends. If the target itself disappeared, the rename is obsolete.
    if (self.renamingName) {
        if ([names containsObject:self.renamingName]) {
            __weak typeof(self) weakSelf = self;
            self.deferredReload = ^{
                [weakSelf reloadNames:names counts:counts];
                // The File menu can select a collection absent from the old rows.
                [weakSelf.delegate syncSidebarSelection];
            };
            return;
        }
        [self cancelRenaming];
    }
    NSUInteger previous = self.names.count;
    self.names = names;
    self.counts = counts;
    self.updating = YES;
    if (self.namingNewCollection) {
        // The draft stays in row zero even as other windows add or remove collections.
        if (previous != names.count) [self.tableView noteNumberOfRowsChanged];
        NSRange rows = NSMakeRange(1, MIN(previous, names.count));
        if (rows.length) [self.tableView reloadDataForRowIndexes:[NSIndexSet indexSetWithIndexesInRange:rows]
                                                 columnIndexes:[NSIndexSet indexSetWithIndex:0]];
    } else [self.tableView reloadData];
    self.updating = NO;
}

// Selection follows the pending request, then the committed source on success or failure.
- (void)selectName:(NSString *)name {
    // A saved window establishes its source before it receives the sidebar data.
    if (!self.names) return;
    // Keyboard and menu switches must also release the previous collection's fonts.
    GACollectionNamesTable *table = (id)self.tableView;
    if (![table.pressedCollection.name isEqual:name]) table.pressedCollection = nil;
    self.updating = YES;
    NSUInteger index = self.namingNewCollection ? 0 : name ? [self.names indexOfObject:name] : NSNotFound;
    self.tableView.allowsEmptySelection = index == NSNotFound;
    if (index == NSNotFound) [self.tableView deselectAll:nil];
    else if (self.tableView.selectedRow != (NSInteger)index) {
        GASelectTableRow(self.tableView, index);
        [self.tableView scrollRowToVisible:index];
    }
    self.updating = NO;
}

- (void)navigateForward:(BOOL)forward toEdge:(BOOL)edge {
    if (self.namingNewCollection) return;
    NSTableView *table = self.tableView;
    // The selected row already tracks the most recent request, even during a read.
    NSInteger row = GAListNavigationTarget(self.names.count, table.selectedRow, forward, edge);
    if (row == NSNotFound) return;
    if (row != table.selectedRow) GASelectTableRow(table, row);
    [table scrollRowToVisible:row];
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    if (self.updating || self.namingNewCollection) return;
    NSString *name = self.selectedName;
    if (name) self.performAction(GACollectionSwitch, name);
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView { return self.names.count + self.namingNewCollection; }

- (NSTableRowView *)tableView:(NSTableView *)table rowViewForRow:(NSInteger)row {
    NSTableRowView *view = [table makeViewWithIdentifier:@"FontCollectionRow" owner:nil];
    if (!view) {
        view = [GACollectionNameRow new];
        view.identifier = @"FontCollectionRow";
    }
    return view;
}

- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    GACollectionNameCell *cell = [table makeViewWithIdentifier:@"FontCollection" owner:nil];
    if (!cell) {
        cell = [GACollectionNameCell new];
        cell.identifier = @"FontCollection";
        NSTextField *title = [NSTextField labelWithString:@""];
        title.focusRingType = NSFocusRingTypeNone;
        title.lineBreakMode = NSLineBreakByTruncatingTail;
        title.font = [NSFont systemFontOfSize:NSFont.systemFontSize];
        [title setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                       forOrientation:NSLayoutConstraintOrientationHorizontal];
        NSTextField *count = [NSTextField labelWithString:@""];
        count.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightRegular];
        count.textColor = NSColor.secondaryLabelColor;
        for (NSTextField *field in @[title, count]) {
            field.translatesAutoresizingMaskIntoConstraints = NO;
            [cell addSubview:field];
            [field.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor].active = YES;
        }
        cell.textField = title;
        cell.countField = count;
        [NSLayoutConstraint activateConstraints:@[
            [title.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:4],
            [count.leadingAnchor constraintEqualToAnchor:title.trailingAnchor constant:8],
            [count.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-4],
        ]];
    }
    NSString *name = [self nameAtRow:row];
    cell.textField.stringValue = name ?: self.originalName;
    NSNumber *count = name ? self.counts[row - self.namingNewCollection] : @(self.draftCount);
    cell.countField.stringValue = count.stringValue;
    return cell;
}
@end
