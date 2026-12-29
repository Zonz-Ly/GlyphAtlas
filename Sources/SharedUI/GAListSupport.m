#import "GAListSupport.h"
#import "GAAppKit.h"

void GAConfigureListTable(NSTableView *table, id<NSTableViewDataSource, NSTableViewDelegate> owner) {
    table.headerView = nil;
    table.style = NSTableViewStyleSourceList;
    table.intercellSpacing = NSZeroSize;
    table.focusRingType = NSFocusRingTypeNone;
    table.autoresizingMask = NSViewWidthSizable;
    table.dataSource = owner;
    table.delegate = owner;
    table.target = owner;
    NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"main"];
    column.resizingMask = NSTableColumnAutoresizingMask;
    [table addTableColumn:column];
}

BOOL GAIsListActivationKey(NSEvent *event) {
    return (event.keyCode == 36 || event.keyCode == 76) &&
        (GAModifiersAre(event.modifierFlags, 0) || GAModifiersAre(event.modifierFlags, NSEventModifierFlagShift));
}

BOOL GAIsListDeletionKey(NSEvent *event) {
    return (event.keyCode == GADeleteKeyCode || event.keyCode == GAForwardDeleteKeyCode) && GAModifiersAre(event.modifierFlags, 0);
}

BOOL GAIsListNavigationKey(NSEvent *event, BOOL horizontal) {
    BOOL vertical = event.keyCode == 125 || event.keyCode == 126;
    if (GAModifiersAre(event.modifierFlags, NSEventModifierFlagCommand)) return vertical;
    return (vertical || (horizontal && (event.keyCode == 123 || event.keyCode == 124))) &&
        GAModifiersAre(event.modifierFlags, 0);
}

NSInteger GAListNavigationTarget(NSUInteger count, NSInteger selected, BOOL forward, BOOL edge) {
    if (!count) return NSNotFound;
    NSInteger last = (NSInteger)count - 1;
    if (edge) return forward ? last : 0;
    if (selected < 0) return 0;
    return MIN(last, MAX(0, selected + (forward ? 1 : -1)));
}
