#import "GAComparisonPasteboard.h"

static NSPasteboardType const GAComparisonCopyType = @"com.zonz.GlyphAtlas.comparison-choice";

// Only the empty private marker is promised. File URLs and names remain immediate.
@interface GAComparisonClipboard : NSObject <NSPasteboardItemDataProvider>
@property (nonatomic, copy) NSArray<GAFontChoice *> *choices;
@property (nonatomic) NSInteger changeCount;
@end

static GAComparisonClipboard *GACurrentCopy;

NSArray<GAFontChoice *> *GAChoicesOnPasteboard(NSPasteboard *board) {
    if (GACurrentCopy && board.changeCount != GACurrentCopy.changeCount) GACurrentCopy = nil;
    return GACurrentCopy.choices;
}

@implementation GAComparisonClipboard
- (void)pasteboard:(NSPasteboard *)board item:(NSPasteboardItem *)item provideDataForType:(NSPasteboardType)type {
    [item setData:NSData.data forType:type];
}

- (void)checkOwnership:(NSNotification *)notification {
    if (GACurrentCopy == self) GAChoicesOnPasteboard(NSPasteboard.generalPasteboard);
}

- (void)pasteboardFinishedWithDataProvider:(NSPasteboard *)board {
    // Reading the marker also finishes the promise. Check the generation only
    // after AppKit has completed the ownership change, never inside the callback.
    dispatch_async(dispatch_get_main_queue(), ^{ [self checkOwnership:nil]; });
}
@end

NSPasteboardItem *GAComparisonFileItem(GAFontChoice *choice, BOOL includeName) {
    NSPasteboardItem *item = [NSPasteboardItem new];
    // A missing source must never expose a different file at the old path.
    NSError *error = nil;
    NSURL *file = GAResolveFontFileReference(choice.fileReference, choice.url, &error);
    if (file) {
        if (![item setString:file.absoluteString forType:NSPasteboardTypeFileURL]) return nil;
        if (includeName && ![item setString:file.lastPathComponent forType:NSPasteboardTypeString]) return nil;
    }
    return item;
}

BOOL GACopyComparisonChoices(NSArray<GAFontChoice *> *choices) {
    if (!choices.count) return NO;
    // Finder needs one item per available file, in first-occurrence order.
    NSMutableSet<NSURL *> *files = [NSMutableSet set];
    NSMutableArray<NSPasteboardItem *> *items = [NSMutableArray array];
    for (GAFontChoice *choice in choices) {
        NSURL *reference = choice.fileReference;
        if (!reference || [files containsObject:reference]) continue;
        [files addObject:reference];
        NSPasteboardItem *item = GAComparisonFileItem(choice, YES);
        if (!item) return NO;
        if (item.types.count) [items addObject:item];
    }
    // Attach the private marker to a file when possible, never an extra Finder item.
    if (!items.count) [items addObject:[NSPasteboardItem new]];
    GAComparisonClipboard *copy = [GAComparisonClipboard new];
    if (![items.firstObject setDataProvider:copy forTypes:@[GAComparisonCopyType]]) return NO;
    NSPasteboard *board = NSPasteboard.generalPasteboard;
    [board prepareForNewContentsWithOptions:NSPasteboardContentsCurrentHostOnly];
    GACurrentCopy = nil;
    if (![board writeObjects:items]) return NO;
    copy.choices = choices;
    copy.changeCount = board.changeCount;
    GACurrentCopy = copy;
    // Another process may have fulfilled the promise before taking ownership.
    [NSNotificationCenter.defaultCenter addObserver:copy selector:@selector(checkOwnership:)
        name:NSApplicationDidBecomeActiveNotification object:NSApp];
    return YES;
}

BOOL GACopyComparisonChoice(GAFontChoice *choice) {
    return choice && GACopyComparisonChoices(@[choice]);
}
