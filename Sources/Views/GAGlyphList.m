#import "GAGlyphList.h"
#import "GAAppKit.h"
#import "Font/GAUnicode.h"

@implementation GAGlyphListRow
+ (instancetype)rowWithGroup:(GACharacterGroup *)group variant:(GAGlyphVariant *)variant {
    GAGlyphListRow *row = [self new];
    row.group = group;
    row.variant = variant;
    return row;
}
@end

void GAConfigureGlyphTable(NSTableView *table, id<NSTableViewDataSource, NSTableViewDelegate> owner) {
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

NSTableRowView *GARowViewForTable(NSTableView *table) {
    GAVariantRowView *view = [table makeViewWithIdentifier:@"VariantRow" owner:nil];
    if (!view) {
        view = [[GAVariantRowView alloc] initWithFrame:NSZeroRect];
        view.identifier = @"VariantRow";
    }
    return view;
}

NSView *GACellForVariant(NSTableView *table, GAGlyphVariant *variant) {
    GAVariantCellView *cell = [table makeViewWithIdentifier:@"VariantCell" owner:nil];
    if (!cell) {
        cell = [[GAVariantCellView alloc] initWithFrame:NSZeroRect];
        cell.identifier = @"VariantCell";
    }
    [cell configureWithVariant:variant];
    return cell;
}

GAGlyphListRow *GARowAtIndex(NSArray<GAGlyphListRow *> *rows, NSInteger index) {
    return index >= 0 && index < (NSInteger)rows.count ? rows[(NSUInteger)index] : nil;
}

NSInteger GAFindVariantRow(NSArray<GAGlyphListRow *> *rows, GACharacterGroup *group, GAGlyphVariant *variant) {
    for (NSUInteger i = 0; i < rows.count; i++) {
        GAGlyphListRow *row = rows[i];
        if (row.group == group && row.variant == variant) return (NSInteger)i;
    }
    return NSNotFound;
}

NSInteger GAFindBaseRow(NSArray<GAGlyphListRow *> *rows, NSInteger first, NSInteger step,
                               GACharacterGroup *skippedGroup) {
    for (NSInteger index = first; index >= 0 && index < (NSInteger)rows.count; index += step) {
        GAGlyphListRow *item = rows[(NSUInteger)index];
        if (item.group != skippedGroup && item.variant.isBase) return index;
    }
    return NSNotFound;
}

BOOL GAIsGlyphActivationKey(NSEvent *event) {
    return (event.keyCode == 36 || event.keyCode == 76) &&
        (GAModifiersAre(event.modifierFlags, 0) || GAModifiersAre(event.modifierFlags, NSEventModifierFlagShift));
}

BOOL GAIsGlyphDeletionKey(NSEvent *event) {
    return (event.keyCode == GADeleteKeyCode || event.keyCode == GAForwardDeleteKeyCode) && GAModifiersAre(event.modifierFlags, 0);
}

void GACopyGlyphEncoding(GAGlyphVariant *variant) {
    NSString *string = GAStringFromUnicodeScalars(variant.unicodeScalars);
    if (!string.length) {
        NSBeep();
        return;
    }
    NSPasteboard *pasteboard = NSPasteboard.generalPasteboard;
    [pasteboard clearContents];
    [pasteboard setString:string forType:NSPasteboardTypeString];
}

BOOL GAIsGlyphCopyKey(NSEvent *event) {
    return GAModifiersAre(event.modifierFlags, NSEventModifierFlagCommand) &&
        [event.charactersIgnoringModifiers.lowercaseString isEqualToString:@"c"];
}

BOOL GAIsGlyphNavigationKey(NSEvent *event, BOOL horizontal) {
    BOOL vertical = event.keyCode == 125 || event.keyCode == 126;
    if (GAModifiersAre(event.modifierFlags, NSEventModifierFlagCommand)) return vertical;
    return (vertical || (horizontal && (event.keyCode == 123 || event.keyCode == 124))) &&
        GAModifiersAre(event.modifierFlags, 0);
}

BOOL GAIsGlyphChoiceNavigationKey(NSEvent *event) {
    return GAIsGlyphNavigationKey(event, NO) ||
        (GAModifiersAre(event.modifierFlags, NSEventModifierFlagOption) &&
         (event.keyCode == 125 || event.keyCode == 126));
}

NSInteger GAGlyphNavigationTarget(NSArray<GAGlyphListRow *> *rows, NSInteger selected,
                                 BOOL forward, BOOL group, BOOL edge) {
    if (!rows.count) return NSNotFound;
    if (group) {
        GAGlyphListRow *item = GARowAtIndex(rows, selected);
        NSInteger step = (forward || !item) ? 1 : -1;
        GACharacterGroup *skipped = (forward || item.variant.isBase) ? item.group : nil;
        return GAFindBaseRow(rows, item ? selected + step : 0, step, skipped);
    }
    NSInteger last = (NSInteger)rows.count - 1;
    if (edge) return forward ? last : 0;
    if (selected < 0) return 0;
    return MIN(last, MAX(0, selected + (forward ? 1 : -1)));
}

NSInteger GAGlyphNavigationRow(NSEvent *event, NSArray<GAGlyphListRow *> *rows,
                               NSInteger selected, BOOL *edge) {
    BOOL forward = event.keyCode == 124 || event.keyCode == 125;
    BOOL group = GAModifiersAre(event.modifierFlags, NSEventModifierFlagOption);
    BOOL toEdge = GAModifiersAre(event.modifierFlags, NSEventModifierFlagCommand);
    if (edge) *edge = toEdge;
    return GAGlyphNavigationTarget(rows, selected, forward, group, toEdge);
}
