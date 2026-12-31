#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Keep each change separate on both collection histories and ordinary window undo managers.
FOUNDATION_EXPORT void GARecordHistoryAction(NSUndoManager *history, NSString *name, id target, void (^handler)(id));

/// A window records its own edits here. Only playback and menu queries can
/// reach the history of its current collection, shared by every window on that collection.
@interface GACollectionHistory : NSUndoManager
@property (nonatomic, nullable) GACollectionHistory *sharedHistory;
/// A first background addition can make an earlier departure undoable.
- (void)insertReturnStep:(GACollectionHistory *)step;
@end

NS_ASSUME_NONNULL_END
