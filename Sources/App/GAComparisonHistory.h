#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// A window records its own edits here. Only playback and menu queries can
/// reach the history of its current collection, shared by every window on that collection.
@interface GAComparisonHistory : NSUndoManager
@property (nonatomic, strong, nullable) GAComparisonHistory *sharedHistory;
- (void)recordAction:(NSString *)name target:(id)target handler:(void (^)(id))handler;
/// A first background addition can make an earlier departure undoable.
- (void)insertReturnStep:(GAComparisonHistory *)step;
@end

NS_ASSUME_NONNULL_END
