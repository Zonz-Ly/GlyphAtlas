#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class GACollectionWindowController;

/// Window groups and member edits share a chronological order, including their inverses.
FOUNDATION_EXPORT NSUInteger GANextCollectionEditOrder(void);

/// Keep each change separate on collection and ordinary window undo managers.
FOUNDATION_EXPORT void GARecordHistoryAction(NSUndoManager *history, NSString *name, id target, void (^handler)(id));

/// Only playback and menu queries consult the window’s member histories.
@interface GACollectionHistory : NSUndoManager
@property (nonatomic, weak, nullable) GACollectionWindowController *owner;
/// A first background addition can make an earlier departure undoable.
- (void)insertReturnStep:(GACollectionHistory *)step;
@end

NS_ASSUME_NONNULL_END
