#import "GAComparisonSidebar.h"
#import "GAAppKit.h"

@interface GAComparisonSidebar ()
@property (nonatomic, copy) NSArray<NSString *> *names;
@property (nonatomic, copy) NSArray<NSNumber *> *counts;
@property (nonatomic, copy) NSString *editedName;
@property (nonatomic) BOOL updating;
@end

@interface GAComparisonNameCell : NSTableCellView
@property (nonatomic, strong) NSTextField *countField;
@end
@implementation GAComparisonNameCell
@end

@interface GAComparisonNamesTable : NSTableView
@end

@implementation GAComparisonNamesTable
- (NSString *)nameAtEvent:(NSEvent *)event {
    NSInteger row = [self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    GAComparisonSidebar *sidebar = self.target;
    return row >= 0 && row < (NSInteger)sidebar.names.count ? sidebar.names[row] : nil;
}

- (void)mouseDown:(NSEvent *)event {
    NSString *name = [self nameAtEvent:event];
    if (!name || !GAEndInputEditingOutsideWindow(self.window)) return;
    if (GAModifiersAre(event.modifierFlags, NSEventModifierFlagShift)) {
        GAComparisonSidebar *sidebar = self.target;
        sidebar.performAction(GAListOpenWindow, name);
        return;
    }
    [super mouseDown:event];
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSString *name = [self nameAtEvent:event];
    if (!name) return nil;
    NSMenu *menu = [NSMenu new];
    const GAComparisonListAction actions[] = {GAListRename, GAListDuplicate, GAListDelete};
    NSArray *titles = @[NSLocalizedString(@"Rename…", @"Rename saved comparison"),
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
    sidebar.performAction(item.tag, item.representedObject);
}
@end

@implementation GAComparisonSidebar
- (void)viewDidLoad {
    [super viewDidLoad];
    GAComparisonNamesTable *table = [GAComparisonNamesTable new];
    [self installTable:table inputDelegate:self.inputDelegate];
    table.allowsMultipleSelection = NO;
    table.rowHeight = 28;
    self.scrollView.accessibilityLabel = NSLocalizedString(@"Font Comparison", @"Saved comparison lists");
}

- (void)reloadNames:(NSArray<NSString *> *)names lists:(NSDictionary *)lists {
    NSMutableArray *counts = [NSMutableArray arrayWithCapacity:names.count];
    for (NSString *name in names) [counts addObject:@([lists[name][@"fonts"] count])];
    self.names = names;
    self.counts = counts;
    self.updating = YES;
    [self.tableView reloadData];
    self.updating = NO;
}

// Selection follows the pending request, then the committed source on success or failure.
- (void)selectName:(NSString *)name editedName:(NSString *)editedName {
    self.updating = YES;
    if (self.editedName != editedName && ![self.editedName isEqual:editedName]) {
        self.editedName = editedName;
        [self.tableView reloadData];
    }
    NSUInteger index = name ? [self.names indexOfObject:name] : NSNotFound;
    if (index == NSNotFound) [self.tableView deselectAll:nil];
    else if (self.tableView.selectedRow != (NSInteger)index) {
        [self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:index] byExtendingSelection:NO];
        [self.tableView scrollRowToVisible:index];
    }
    self.updating = NO;
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    NSInteger row = self.tableView.selectedRow;
    if (self.updating || row < 0 || row >= (NSInteger)self.names.count) return;
    self.performAction(GAListSwitch, self.names[row]);
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView { return self.names.count; }

- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    GAComparisonNameCell *cell = [table makeViewWithIdentifier:@"SavedComparison" owner:nil];
    if (!cell) {
        cell = [GAComparisonNameCell new];
        cell.identifier = @"SavedComparison";
        NSTextField *title = [NSTextField labelWithString:@""];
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
    NSString *name = self.names[row];
    cell.textField.stringValue = [name isEqual:self.editedName] ? [@"• " stringByAppendingString:name] : name;
    cell.countField.stringValue = self.counts[row].stringValue;
    return cell;
}
@end
