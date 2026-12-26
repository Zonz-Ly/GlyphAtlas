#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// A window records its own edits here. Only playback and menu queries can
/// reach the history of its current list, shared by every window on that list.
@interface GAComparisonHistory : NSUndoManager
@property (nonatomic, strong, nullable) GAComparisonHistory *sharedHistory;
@end

NS_ASSUME_NONNULL_END
