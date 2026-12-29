#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

NS_INLINE void GASelectTableRow(NSTableView *table, NSUInteger row) {
    [table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
}

FOUNDATION_EXPORT void GAConfigureListTable(NSTableView *table, id<NSTableViewDataSource, NSTableViewDelegate> owner);
FOUNDATION_EXPORT BOOL GAIsListActivationKey(NSEvent *event);
FOUNDATION_EXPORT BOOL GAIsListDeletionKey(NSEvent *event);
FOUNDATION_EXPORT BOOL GAIsListNavigationKey(NSEvent *event, BOOL horizontal);

NS_ASSUME_NONNULL_END
