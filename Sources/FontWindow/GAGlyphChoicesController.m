#import "GAGlyphChoicesController.h"
#import "SharedUI/GAAppKit.h"
#import "SharedUI/GAListSupport.h"
#import "SharedUI/GAScrollSupport.h"

@class GAGlyphChoicesTableView;

@interface GAGlyphChoicesController () <NSTableViewDataSource, NSTableViewDelegate,
                                       NSUserInterfaceValidations>
@property(nonatomic, copy, readonly) NSArray<GAGlyphListRow *> *rows;
@property(nonatomic, readonly) CGFloat maximumHeight;
@property(nonatomic) CGFloat columnContentWidth;
@property(nonatomic, readonly) NSInteger appliedRow;
@property(nonatomic, weak) NSPopover *popover;
@property(nonatomic, copy) void (^activate)(GACharacterGroup *, GAGlyphVariant *, BOOL);
@property(nonatomic, copy) void (^deleteRow)(GAGlyphListRow *, NSEvent *event);
@property(nonatomic, readonly) GAGlyphChoicesTableView *tableView;
@property(nonatomic, readwrite, getter=isTrackingSelection) BOOL trackingSelection;
- (BOOL)handleKeyEvent:(NSEvent *)event;
- (void)activateWithModifiers:(NSEventModifierFlags)modifiers;
- (void)copy:(id)sender;
@end

@interface GAGlyphChoicesTableView : NSTableView
@end
@implementation GAGlyphChoicesTableView
- (NSInteger)trackingRowForEvent:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    return NSPointInRect(point, self.visibleRect) ? [self rowAtPoint:point] : -1;
}
- (void)selectCandidateRow:(NSInteger)row {
    if (row >= 0) GASelectTableRow(self, (NSUInteger)row);
    else [self deselectAll:nil];
}
- (void)mouseDown:(NSEvent *)event {
    NSInteger row = [self trackingRowForEvent:event];
    if (row < 0) return;
    GAGlyphChoicesController *controller = self.target;
    controller.trackingSelection = YES;
    [self.window makeFirstResponder:self];
    [self selectCandidateRow:row];
    [self.window trackEventsMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp
        timeout:NSEventDurationForever mode:NSEventTrackingRunLoopMode handler:^(NSEvent *tracked, BOOL *stop) {
            NSInteger hovered = [self trackingRowForEvent:tracked];
            [self selectCandidateRow:hovered < 0 ? controller.appliedRow : hovered];
            if (tracked.type == NSEventTypeLeftMouseUp) {
                *stop = YES;
                if (hovered >= 0) [controller activateWithModifiers:tracked.modifierFlags];
            }
        }];
    controller.trackingSelection = NO;
    if (controller.onTrackingSelectionEnded) controller.onTrackingSelectionEnded();
}
- (void)keyDown:(NSEvent *)event {
    if (![self.target handleKeyEvent:event]) [super keyDown:event];
}
- (void)copy:(id)sender { [self.target copy:sender]; }
- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    return [self.target validateUserInterfaceItem:item];
}
@end

@implementation GAGlyphChoicesController {
    NSLayoutConstraint *_contentWidthConstraint;
    NSLayoutConstraint *_contentHeightConstraint;
}
- (GAGlyphChoicesTableView *)tableView {
    return (GAGlyphChoicesTableView *)((NSScrollView *)self.view).documentView;
}
- (NSSize)measureRows {
    CGFloat height = 0, width = 0;
    GAVariantCellView *measure = [[GAVariantCellView alloc] initWithFrame:NSZeroRect];
    for (GAGlyphListRow *row in self.rows) {
        NSSize size = [measure measureVariant:row.variant];
        height += size.height;
        width = MAX(width, size.width);
    }
    self.columnContentWidth = width;
    return NSMakeSize(width, height);
}
- (NSSize)contentSizeForMeasuredRows:(NSSize)rows {
    return NSMakeSize(MIN(GAGlyphPopoverMaximumWidth, rows.width), MIN(self.maximumHeight, rows.height));
}
- (void)updateRows:(NSArray<GAGlyphListRow *> *)rows appliedRow:(NSInteger)appliedRow
     maximumHeight:(CGFloat)height
        onActivate:(void (^)(GACharacterGroup *, GAGlyphVariant *, BOOL))activate
          onDelete:(void (^)(GAGlyphListRow *, NSEvent *event))deleteRow {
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
    GAGlyphChoicesTableView *table = self.tableView;
    [table reloadData];
    [table selectCandidateRow:appliedRow];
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
    GAGlyphChoicesTableView *table = [[GAGlyphChoicesTableView alloc] initWithFrame:NSMakeRect(0, 0, size.width, measured.height)];
    GAConfigureListTable(table, self);
    table.backgroundColor = NSColor.clearColor;
    table.action = @selector(activateRow:);
    scroll.documentView = table;
    [table reloadData];
    [table sizeLastColumnToFit];
    if (self.appliedRow >= 0) [table selectCandidateRow:self.appliedRow];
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
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { return self.rows.count; }
- (CGFloat)tableView:(NSTableView *)table heightOfRow:(NSInteger)row {
    return [GAVariantCellView rowHeightForVariant:self.rows[(NSUInteger)row].variant];
}
- (NSTableRowView *)tableView:(NSTableView *)table rowViewForRow:(NSInteger)row {
    return GARowViewForTable(table);
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    return GACellForVariant(table, self.rows[(NSUInteger)row].variant);
}
- (GAGlyphListRow *)selectedCandidate {
    return GARowAtIndex(self.rows, self.tableView.selectedRow);
}
- (void)activateRow:(NSTableView *)table {
    [self activateWithModifiers:NSApp.currentEvent.modifierFlags];
}
- (void)activateWithModifiers:(NSEventModifierFlags)modifiers {
    GAGlyphListRow *row = self.selectedCandidate;
    if (row) self.activate(row.group, row.variant, GAModifiersAre(modifiers, NSEventModifierFlagShift));
}
- (BOOL)handleKeyEvent:(NSEvent *)event {
    if (self.onNavigationKey && self.onNavigationKey(event)) return YES;
    if (event.keyCode == 53 && GAModifiersAre(event.modifierFlags, 0)) {
        [self cancelOperation:nil];
        return YES;
    }
    if (GAIsListDeletionKey(event)) {
        GAGlyphListRow *row = self.selectedCandidate;
        if (row) self.deleteRow(row, event);
        return YES;
    }
    if (GAIsListActivationKey(event)) {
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
    if (!GAIsGlyphChoiceNavigationKey(event)) return NO;
    GAGlyphChoicesTableView *table = self.tableView;
    BOOL edge;
    NSInteger row = GAGlyphNavigationRow(event, self.rows, table.selectedRow, &edge);
    if (row != NSNotFound) {
        [table selectCandidateRow:row];
        if (edge) GAScrollToVerticalEdge((NSScrollView *)self.view, event.keyCode == 125);
        else [table scrollRowToVisible:row];
    }
    return YES;
}
- (void)copy:(id)sender {
    GACopyGlyphEncoding(self.selectedCandidate.variant);
}
- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    return item.action == @selector(copy:) && self.selectedCandidate.variant.unicodeScalars.count > 0;
}
- (void)cancelOperation:(id)sender {
    [self.popover performClose:sender];
}

@end
