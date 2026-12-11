#import "GAGlyphList.h"
#import "GAAppKit.h"
#import "Font/GAUnicode.h"

@implementation GAGlyphListRow
@end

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
    return event.keyCode == 51 && GAModifiersAre(event.modifierFlags, 0);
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

NSInteger GAGlyphNavigationTarget(NSArray<GAGlyphListRow *> *rows, NSInteger selected,
                                 BOOL forward, BOOL group, BOOL edge) {
    if (!rows.count) return NSNotFound;
    if (group) {
        GAGlyphListRow *item = GARowAtIndex(rows, selected);
        NSInteger step = (forward || !item) ? 1 : -1;
        GACharacterGroup *skipped = (forward || item.variant.isBase) ? item.group : nil;
        return GAFindBaseRow(rows, item ? selected + step : 0, step, skipped);
    }
    return edge ? (forward ? (NSInteger)rows.count - 1 : 0)
        : (selected < 0 ? 0 : MIN((NSInteger)rows.count - 1, MAX(0, selected + (forward ? 1 : -1))));
}

/// Plain/Command row keys; each presentation owns its group shortcut.
BOOL GAGlyphNavigationRow(NSEvent *event, NSArray<GAGlyphListRow *> *rows, NSInteger selected,
                                 BOOL horizontal, NSInteger *target, BOOL *edge) {
    BOOL command = GAModifiersAre(event.modifierFlags, NSEventModifierFlagCommand);
    BOOL sideways = event.keyCode == 123 || event.keyCode == 124;
    BOOL arrow = event.keyCode == 125 || event.keyCode == 126 || (horizontal && sideways && !command);
    if (!arrow || !(command || GAModifiersAre(event.modifierFlags, 0))) return NO;
    *edge = command;
    BOOL forward = event.keyCode == 124 || event.keyCode == 125;
    *target = GAGlyphNavigationTarget(rows, selected, forward, NO, command);
    return YES;
}

BOOL GAGlyphChoiceNavigationRow(NSEvent *event, NSArray<GAGlyphListRow *> *rows,
                               NSInteger selected, NSInteger *target, BOOL *edge) {
    if ((event.keyCode == 125 || event.keyCode == 126) &&
        GAModifiersAre(event.modifierFlags, NSEventModifierFlagOption)) {
        *target = GAGlyphNavigationTarget(rows, selected, event.keyCode == 125, YES, NO);
        *edge = NO;
        return YES;
    }
    return GAGlyphNavigationRow(event, rows, selected, NO, target, edge);
}
