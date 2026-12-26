#import "GAComparisonSidebar.h"
#import "GAAppKit.h"
#import "GAGlyphList.h"

@interface GAComparisonSidebar () <NSTextFieldDelegate>
@property (nonatomic, weak) NSTextField *nameField;
@property (nonatomic, copy) NSString *originalName;
@property (nonatomic, copy) dispatch_block_t deferredReload;
@property (nonatomic, copy) void (^saveName)(NSString * _Nullable name);
@property (nonatomic) NSUInteger draftCount;
@property (nonatomic, copy) NSArray<NSString *> *names;
@property (nonatomic, copy) NSArray<NSNumber *> *counts;
@property (nonatomic, copy) NSString *editedName;
@property (nonatomic) BOOL updating;
- (NSString *)nameAtRow:(NSInteger)row;
@end

@interface GAComparisonNameCell : NSTableCellView
@property (nonatomic, strong) NSTextField *countField;
@end
@implementation GAComparisonNameCell
@end

// The named list stays active while its preview text is being edited.
// Leave the actual selection, colors and field editor to AppKit.
@interface GAComparisonNameRow : NSTableRowView
@end
@implementation GAComparisonNameRow
- (BOOL)isEmphasized {
    return self.window ? self.window.isKeyWindow : [super isEmphasized];
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    self.emphasized = self.window.isKeyWindow;
}
@end

@interface GAComparisonNamesTable : NSTableView
@end

@implementation GAComparisonNamesTable
- (NSString *)nameAtEvent:(NSEvent *)event {
    NSInteger row = [self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    return [(GAComparisonSidebar *)self.target nameAtRow:row];
}

- (void)mouseDown:(NSEvent *)event {
    NSString *name = [self nameAtEvent:event];
    NSInteger rows = self.numberOfRows;
    if (!GAEndInputEditingOutsideWindow(self.window)) return;
    // A rename in another window changes this row's title. A save inserts a row above it.
    BOOL shifted = rows != self.numberOfRows;
    if (!shifted) name = [self nameAtEvent:event];
    if (!name) {
        [self.window makeFirstResponder:self];
        return;
    }
    GAComparisonSidebar *sidebar = self.target;
    BOOL separate = GAModifiersAre(event.modifierFlags, NSEventModifierFlagShift);
    BOOL editing = sidebar.namingNewList || sidebar.deferredReload;
    if (separate || shifted || editing) {
        // Ending a draft can shift every saved row. Open the name hit before resigning.
        if (editing && ![self.window makeFirstResponder:self]) return;
        sidebar.performAction(separate ? GAListOpenWindow : GAListSwitch, name);
        return;
    }
    [super mouseDown:event];
}

- (void)pressureChangeWithEvent:(NSEvent *)event {
    if (event.stage == 2 && GAModifiersAre(event.modifierFlags, 0)) {
        NSString *name = [self nameAtEvent:event];
        if (name) [(GAComparisonSidebar *)self.target beginRenaming:name];
        return;
    }
    [super pressureChangeWithEvent:event];
}

// Tab leaves the single-column table instead of moving between cells.
- (void)keyDown:(NSEvent *)event {
    if (event.keyCode == 48 && GAModifiersAre(event.modifierFlags, 0)) [self.window selectNextKeyView:self];
    else if (event.keyCode == 48 && GAModifiersAre(event.modifierFlags, NSEventModifierFlagShift))
        [self.window selectPreviousKeyView:self];
    else [super keyDown:event];
}

- (void)selectAll:(id)sender {
    GAComparisonSidebar *sidebar = self.target;
    [sidebar.sidebarInputField selectText:sender];
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    return item.action == @selector(selectAll:) || [super validateUserInterfaceItem:item];
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSString *name = [self nameAtEvent:event];
    if (!name) return nil;
    NSMenu *menu = [NSMenu new];
    const GAComparisonListAction actions[] = {GAListRename, GAListDuplicate, GAListDelete};
    NSArray *titles = @[NSLocalizedString(@"Rename", @"Rename saved comparison in the row"),
                        NSLocalizedString(@"Duplicate List", @"Duplicate saved comparison"),
                        NSLocalizedString(@"Delete", @"Delete saved comparison")];
    for (NSInteger i = 0; i < (NSInteger)titles.count; i++) {
        if (actions[i] == GAListDelete) [menu addItem:NSMenuItem.separatorItem];
        NSMenuItem *item = [menu addItemWithTitle:titles[i] action:@selector(actOnName:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = name;
        item.tag = actions[i];
    }
    return menu;
}

- (void)actOnName:(NSMenuItem *)item {
    GAComparisonSidebar *sidebar = self.target;
    if (item.tag == GAListRename) [sidebar beginRenaming:item.representedObject];
    else sidebar.performAction(item.tag, item.representedObject);
}
@end

@implementation GAComparisonSidebar
- (void)viewDidLoad {
    [super viewDidLoad];
    GAComparisonNamesTable *table = [GAComparisonNamesTable new];
    [self installTable:table inputDelegate:self.inputDelegate];
    table.doubleAction = @selector(renameClickedRow:);
    table.pressureConfiguration = [[NSPressureConfiguration alloc]
        initWithPressureBehavior:NSPressureBehaviorPrimaryDeepClick];
    table.rowHeight = 28;
    self.scrollView.accessibilityLabel = NSLocalizedString(@"Font Comparison", @"Saved comparison lists");
}

- (NSString *)nameAtRow:(NSInteger)row {
    row -= self.namingNewList;
    return row >= 0 && row < (NSInteger)self.names.count ? self.names[row] : nil;
}

- (NSString *)selectedName {
    return [self nameAtRow:self.tableView.selectedRow];
}

- (void)renameClickedRow:(NSTableView *)table {
    NSString *name = [self nameAtRow:table.clickedRow];
    if (name) [self beginRenaming:name];
}

- (NSString *)titleForName:(NSString *)name {
    return [name isEqual:self.editedName] ? [@"• " stringByAppendingString:name] : name;
}

- (BOOL)namingNewList { return self.saveName != nil; }
- (NSString *)renamingName { return self.namingNewList ? nil : self.originalName; }

- (void)beginSavingWithName:(NSString *)name count:(NSUInteger)count
                completion:(void (^)(NSString *))completion {
    NSTableView *table = self.tableView;
    if (self.namingNewList || ![table.window makeFirstResponder:table]) {
        completion(nil);
        return;
    }
    // Keep the draft out of the persisted names. Its suggestion may match a real list.
    self.originalName = name;
    self.draftCount = count;
    self.saveName = completion;
    self.updating = YES;
    [table reloadData];
    GASelectGlyphRow(table, 0);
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
    // Keep the unsaved marker and count out of the native field editor.
    field.stringValue = self.originalName;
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
    if (editor.hasMarkedText || (!self.namingNewList && ![self validatedName:editor.string])) return NO;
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
    field.editable = NO;
    field.selectable = NO;
    if (self.namingNewList) {
        void (^completion)(NSString *) = self.saveName;
        self.saveName = nil;
        self.updating = YES;
        [self.tableView reloadData];
        self.updating = NO;
        completion(name);
        return;
    }
    field.stringValue = [self titleForName:old];
    if (self.deferredReload) {
        dispatch_block_t reload = self.deferredReload;
        self.deferredReload = nil;
        reload();
    }
    if (name && ![old isEqual:name]) self.renameList(old, name);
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
                NSString *selected = weakSelf.selectedName;
                [weakSelf reloadNames:names counts:counts];
                [weakSelf selectName:selected editedName:weakSelf.editedName];
            };
            return;
        }
        [self cancelRenaming];
    }
    NSUInteger previous = self.names.count;
    self.names = names;
    self.counts = counts;
    self.updating = YES;
    if (self.namingNewList) {
        // The draft stays in row zero even as other windows add or remove lists.
        if (previous != names.count) [self.tableView noteNumberOfRowsChanged];
        NSRange rows = NSMakeRange(1, MIN(previous, names.count));
        if (rows.length) [self.tableView reloadDataForRowIndexes:[NSIndexSet indexSetWithIndexesInRange:rows]
                                                 columnIndexes:[NSIndexSet indexSetWithIndex:0]];
    } else [self.tableView reloadData];
    self.updating = NO;
}

// Selection follows the pending request, then the committed source on success or failure.
- (void)selectName:(NSString *)name editedName:(NSString *)editedName {
    // A saved window establishes its source before it receives the sidebar data.
    if (!self.names) return;
    self.updating = YES;
    if (self.editedName != editedName && ![self.editedName isEqual:editedName]) {
        self.editedName = editedName;
        NSRange visible = [self.tableView rowsInRect:self.tableView.visibleRect];
        for (NSUInteger i = visible.location; i < NSMaxRange(visible); i++) {
            NSString *rowName = [self nameAtRow:i];
            if (!rowName) continue;
            NSTableCellView *cell = [self.tableView viewAtColumn:0 row:i makeIfNecessary:NO];
            if (cell.textField != self.nameField) cell.textField.stringValue = [self titleForName:rowName];
        }
    }
    NSUInteger index = self.namingNewList ? 0 : name ? [self.names indexOfObject:name] : NSNotFound;
    self.tableView.allowsEmptySelection = index == NSNotFound;
    if (index == NSNotFound) [self.tableView deselectAll:nil];
    else if (self.tableView.selectedRow != (NSInteger)index) {
        GASelectGlyphRow(self.tableView, index);
        [self.tableView scrollRowToVisible:index];
    }
    self.updating = NO;
}

- (void)navigateForward:(BOOL)forward toEdge:(BOOL)edge {
    if (self.namingNewList) return;
    NSTableView *table = self.tableView;
    NSInteger last = (NSInteger)self.names.count - 1;
    if (last < 0) return;
    // The selected row already tracks the most recent request, even during a read.
    NSInteger row = edge ? (forward ? last : 0) : MIN(last, MAX(0, table.selectedRow + (forward ? 1 : -1)));
    if (row != table.selectedRow) GASelectGlyphRow(table, row);
    [table scrollRowToVisible:row];
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    if (self.updating || self.namingNewList) return;
    NSString *name = self.selectedName;
    if (name) self.performAction(GAListSwitch, name);
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView { return self.names.count + self.namingNewList; }

- (NSTableRowView *)tableView:(NSTableView *)table rowViewForRow:(NSInteger)row {
    NSTableRowView *view = [table makeViewWithIdentifier:@"SavedComparisonRow" owner:nil];
    if (!view) {
        view = [GAComparisonNameRow new];
        view.identifier = @"SavedComparisonRow";
    }
    return view;
}

- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    GAComparisonNameCell *cell = [table makeViewWithIdentifier:@"SavedComparison" owner:nil];
    if (!cell) {
        cell = [GAComparisonNameCell new];
        cell.identifier = @"SavedComparison";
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
    cell.textField.stringValue = name ? [self titleForName:name] : self.originalName;
    NSNumber *count = name ? self.counts[row - self.namingNewList] : @(self.draftCount);
    cell.countField.stringValue = count.stringValue;
    return cell;
}
@end
