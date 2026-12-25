#import "GAInput.h"

NS_ASSUME_NONNULL_BEGIN

/// Shared sidebar chrome. Subclasses supply the table contents and input delegate.
@interface GAInputSidebarController : NSViewController <NSTableViewDataSource, NSTableViewDelegate>
@property (nonatomic, readonly) GASearchField *sidebarInputField;
@property (nonatomic, readonly) NSTableView *tableView;
@property (nonatomic, readonly) NSScrollView *scrollView;
- (void)installTable:(NSTableView *)table inputDelegate:(id<NSSearchFieldDelegate>)delegate;
- (void)prepareInputLayout;
- (void)setSidebarContentTopPinned:(BOOL)pinned;
- (void)enableScrollEdgeEffectForSplitViewItem:(NSSplitViewItem *)item API_AVAILABLE(macos(26.0));
@end

FOUNDATION_EXPORT NSSplitViewController *GAInputSidebarSplit(GAInputSidebarController *sidebar,
                                                             NSViewController *detail, BOOL hidden);
FOUNDATION_EXPORT void GAUpdateSidebarInsets(NSSplitViewController *split, BOOL hidden);
NS_ASSUME_NONNULL_END
