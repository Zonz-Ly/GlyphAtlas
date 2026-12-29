#import "GAGlyphList.h"
#import "Font/GAUnicode.h"
#import "SharedUI/GAAppKit.h"
#import "SharedUI/GAListSupport.h"

@implementation GAGlyphListRow
+ (instancetype)rowWithGroup:(GACharacterGroup *)group variant:(GAGlyphVariant *)variant {
    GAGlyphListRow *row = [self new];
    row.group = group;
    row.variant = variant;
    return row;
}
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

BOOL GAIsGlyphChoiceNavigationKey(NSEvent *event) {
    return GAIsListNavigationKey(event, NO) ||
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
