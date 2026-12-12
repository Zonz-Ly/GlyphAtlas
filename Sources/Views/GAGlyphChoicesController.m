#import "GAGlyphChoicesController.h"
#import "GAScrollSupport.h"
#import "GAAppKit.h"

@interface GAGlyphChoicesController () <NSTableViewDataSource, NSTableViewDelegate,
                                       NSUserInterfaceValidations>
@property(nonatomic, copy, readonly) NSArray<GAGlyphListRow *> *rows;
@property(nonatomic, readonly) CGFloat maximumHeight;
@property(nonatomic) CGFloat columnContentWidth;
@property(nonatomic, readonly) NSInteger appliedRow;
@property(nonatomic, weak) NSPopover *popover;
@property(nonatomic, copy) void (^activate)(GACharacterGroup *, GAGlyphVariant *, BOOL);
@property(nonatomic, copy) void (^deleteRow)(GAGlyphListRow *, NSEvent *);
@property(nonatomic, readonly) NSTableView *tableView;
@property(nonatomic, readwrite, getter=isTrackingSelection) BOOL trackingSelection;
- (BOOL)handleKeyEvent:(NSEvent *)event;
- (void)activateWithModifiers:(NSEventModifierFlags)modifiers;
- (void)copy:(id)sender;
@end

@interface GAGlyphChoicesTableView : NSTableView
@property(nonatomic, weak) GAGlyphChoicesController *commandTarget;
@end
@implementation GAGlyphChoicesTableView
- (NSInteger)trackingRowForEvent:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    return NSPointInRect(point, self.visibleRect) ? [self rowAtPoint:point] : -1;
}
- (void)selectTrackingRow:(NSInteger)row {
    if (row < 0) row = self.commandTarget.appliedRow;
    if (row >= 0) [self selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
    else [self deselectAll:nil];
}
- (void)mouseDown:(NSEvent *)event {
    NSInteger row = [self trackingRowForEvent:event];
    if (row < 0) return;
    GAGlyphChoicesController *controller = self.commandTarget;
    controller.trackingSelection = YES;
    [self.window makeFirstResponder:self];
    [self selectTrackingRow:row];
    [self.window trackEventsMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp
        timeout:NSEventDurationForever mode:NSEventTrackingRunLoopMode handler:^(NSEvent *tracked, BOOL *stop) {
            NSInteger hovered = [self trackingRowForEvent:tracked];
            [self selectTrackingRow:hovered];
            if (tracked.type == NSEventTypeLeftMouseUp) {
                *stop = YES;
                if (hovered >= 0) [controller activateWithModifiers:tracked.modifierFlags];
            }
        }];
    controller.trackingSelection = NO;
    if (controller.onTrackingSelectionEnded) controller.onTrackingSelectionEnded();
}
- (void)keyDown:(NSEvent *)event {
    if (![self.commandTarget handleKeyEvent:event]) [super keyDown:event];
}
- (void)copy:(id)sender { [self.commandTarget copy:sender]; }
- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    return [self.commandTarget validateUserInterfaceItem:item];
}
@end

@implementation GAGlyphChoicesController {
    NSLayoutConstraint *_contentWidthConstraint;
    NSLayoutConstraint *_contentHeightConstraint;
}
- (instancetype)initWithRows:(NSArray<GAGlyphListRow *> *)rows appliedRow:(NSInteger)appliedRow
               maximumHeight:(CGFloat)height
                  onActivate:(void (^)(GACharacterGroup *, GAGlyphVariant *, BOOL))activate
                    onDelete:(void (^)(GAGlyphListRow *, NSEvent *))deleteRow {
    self = [super initWithNibName:nil bundle:nil];
    if (self) [self updateRows:rows appliedRow:appliedRow maximumHeight:height
                   onActivate:activate onDelete:deleteRow];
    return self;
}
- (NSTableView *)tableView {
    return (NSTableView *)((NSScrollView *)self.view).documentView;
}
- (NSSize)measureRows {
    CGFloat height = 0, width = 0;
    GAVariantCellView *measure = [[GAVariantCellView alloc] initWithFrame:NSZeroRect];
    for (GAGlyphListRow *row in self.rows) {
        [measure configureWithVariant:row.variant];
        NSSize size = measure.fullyExpandedSize;
        height += size.height;
        width = MAX(width, size.width);
    }
    self.columnContentWidth = ceil(width);
    return NSMakeSize(self.columnContentWidth, height);
}
- (NSSize)contentSizeForMeasuredRows:(NSSize)rows {
    return NSMakeSize(MIN(GAGlyphPopoverMaximumWidth, rows.width), MIN(self.maximumHeight, rows.height));
}
- (void)updateRows:(NSArray<GAGlyphListRow *> *)rows appliedRow:(NSInteger)appliedRow
     maximumHeight:(CGFloat)height
        onActivate:(void (^)(GACharacterGroup *, GAGlyphVariant *, BOOL))activate
          onDelete:(void (^)(GAGlyphListRow *, NSEvent *))deleteRow {
    _rows = [rows copy];
    _appliedRow = appliedRow;
    _maximumHeight = height;
    self.activate = activate;
    self.deleteRow = deleteRow;
    if (!self.isViewLoaded) return;
    NSSize size = [self contentSizeForMeasuredRows:[self measureRows]];
    _contentWidthConstraint.constant = size.width;
    _contentHeightConstraint.constant = size.height;
    self.preferredContentSize = size;
    NSTableView *table = self.tableView;
    [table reloadData];
    if (appliedRow >= 0) [table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)appliedRow]
                         byExtendingSelection:NO];
    else [table deselectAll:nil];
    [self fitContentToTable];
    GAScrollToVerticalEdge((NSScrollView *)self.view, NO);
    if (appliedRow >= 0) [table scrollRowToVisible:appliedRow];
}
- (void)loadView {
    NSSize measured = [self measureRows];
    NSSize size = [self contentSizeForMeasuredRows:measured];
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:(NSRect){NSZeroPoint, size}];
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.drawsBackground = NO;
    NSTableView *table = [[GAGlyphChoicesTableView alloc] initWithFrame:NSMakeRect(0, 0, size.width, measured.height)];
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
    if (self.appliedRow >= 0) {
        [table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)self.appliedRow] byExtendingSelection:NO];
    }
    self.view = scroll;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    _contentWidthConstraint = [scroll.widthAnchor constraintEqualToConstant:size.width];
    _contentHeightConstraint = [scroll.heightAnchor constraintEqualToConstant:size.height];
    [NSLayoutConstraint activateConstraints:@[_contentWidthConstraint, _contentHeightConstraint]];
    self.preferredContentSize = size;
}
- (void)fitContentToTable {
    // Source List padding is resolved only after attachment to a window.
    NSScrollView *scroll = (NSScrollView *)self.view;
    NSTableView *table = self.tableView;
    [scroll.superview layoutSubtreeIfNeeded];
    [table tile];
    NSSize size = self.preferredContentSize;
    size.height = MIN(self.maximumHeight, NSHeight(table.frame));
    _contentHeightConstraint.constant = size.height;
    [scroll.superview layoutSubtreeIfNeeded];
    [scroll tile];
    [table sizeLastColumnToFit];
    // The measured cell does not include Source List insets or a visible scroller.
    CGFloat horizontalInsets = NSWidth(scroll.bounds) - table.tableColumns.firstObject.width;
    size.width = MIN(GAGlyphPopoverMaximumWidth, ceil(self.columnContentWidth + horizontalInsets));
    // Keep native popover sizing tied to the measured content during presentation.
    _contentWidthConstraint.constant = size.width;
    self.preferredContentSize = size;
    [scroll.superview layoutSubtreeIfNeeded];
    [table sizeLastColumnToFit];
}
- (void)popoverWillShow:(NSNotification *)notification {
    self.popover = notification.object;
    [self fitContentToTable];
    NSTableView *table = self.tableView;
    table.window.initialFirstResponder = table;
    [table.window makeFirstResponder:table];
    if (self.appliedRow >= 0) [table scrollRowToVisible:self.appliedRow];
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
- (void)activateRow:(NSTableView *)table {
    (void)table;
    [self activateWithModifiers:NSApp.currentEvent.modifierFlags];
}
- (void)activateWithModifiers:(NSEventModifierFlags)modifiers {
    NSTableView *table = self.tableView;
    GAGlyphListRow *row = GARowAtIndex(self.rows, table.selectedRow);
    if (row) self.activate(row.group, row.variant, GAModifiersAre(modifiers, NSEventModifierFlagShift));
}
- (BOOL)handleKeyEvent:(NSEvent *)event {
    if (self.onNavigationKey && self.onNavigationKey(event)) return YES;
    NSTableView *table = self.tableView;
    if (event.keyCode == 53 && GAModifiersAre(event.modifierFlags, 0)) {
        [self cancelOperation:nil];
        return YES;
    }
    if (GAIsGlyphDeletionKey(event)) {
        GAGlyphListRow *row = GARowAtIndex(self.rows, table.selectedRow);
        if (row) self.deleteRow(row, event);
        return YES;
    }
    if (GAIsGlyphActivationKey(event)) {
        [self activateWithModifiers:event.modifierFlags];
        return YES;
    }
    if (GAIsGlyphCopyKey(event)) {
        [self copy:nil];
        return YES;
    }
    return [self performCandidateNavigationForEvent:event];
}
- (BOOL)performCandidateNavigationForEvent:(NSEvent *)event {
    NSTableView *table = self.tableView;
    NSInteger row;
    BOOL edge;
    if (!GAGlyphChoiceNavigationRow(event, self.rows, table.selectedRow, &row, &edge)) return NO;
    if (row != NSNotFound) {
        [table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
        if (edge) GAScrollToVerticalEdge((NSScrollView *)self.view, event.keyCode == 125);
        else [table scrollRowToVisible:row];
    }
    return YES;
}
- (void)copy:(id)sender {
    (void)sender;
    NSTableView *table = self.tableView;
    GACopyGlyphEncoding(GARowAtIndex(self.rows, table.selectedRow).variant);
}
- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    return item.action == @selector(copy:) &&
        GARowAtIndex(self.rows, self.tableView.selectedRow).variant.unicodeScalars.count > 0;
}
- (void)cancelOperation:(id)sender {
    [self.popover performClose:sender];
}

@end
