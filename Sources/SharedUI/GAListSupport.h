#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

NS_INLINE void GASelectTableRow(NSTableView *table, NSUInteger row) {
    [table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
}

FOUNDATION_EXPORT void GAConfigureListTable(NSTableView *table, id<NSTableViewDataSource, NSTableViewDelegate> owner);
FOUNDATION_EXPORT BOOL GAIsListActivationKey(NSEvent *event);
FOUNDATION_EXPORT BOOL GAIsListDeletionKey(NSEvent *event);
FOUNDATION_EXPORT BOOL GAIsListNavigationKey(NSEvent *event, BOOL horizontal);

/// Move one row or jump to an edge. Use -1 for no selection. Empty lists return NSNotFound.
FOUNDATION_EXPORT NSInteger GAListNavigationTarget(NSUInteger count, NSInteger selected, BOOL forward, BOOL edge);

NS_ASSUME_NONNULL_END
