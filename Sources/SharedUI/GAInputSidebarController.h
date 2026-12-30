#import "GAInput.h"

NS_ASSUME_NONNULL_BEGIN

static const CGFloat GAMinimumSidebarWidth = 200, GAMaximumSidebarWidth = 1000;

NS_INLINE CGFloat GAClampedSidebarWidth(CGFloat width) {
    return MIN(GAMaximumSidebarWidth, MAX(GAMinimumSidebarWidth, width));
}

FOUNDATION_EXPORT NSToolbar *GAInputToolbar(id<NSToolbarDelegate> delegate);
FOUNDATION_EXPORT NSUInteger GAIndexOfToolbarItem(NSToolbar *toolbar, NSToolbarItemIdentifier identifier);
FOUNDATION_EXPORT void GAReplaceToolbarItems(NSToolbar *toolbar, NSArray<NSToolbarItemIdentifier> *identifiers);
FOUNDATION_EXPORT NSWindowToolbarStyle GAInputToolbarStyle(BOOL sidebarHidden);
FOUNDATION_EXPORT void GAConfigureInputItem(NSToolbarItem *item, NSTextField * _Nullable field);

/// Single-selection views route Select All to their window's text input.
@interface GAInputSidebarTable : NSTableView
/// Subclasses capture a stable identity while AppKit still tracks the tap.
- (nullable id)pressTargetAtRow:(NSInteger)row;
- (nullable id)pressTargetForEvent:(NSEvent *)event previous:(nullable id)previous;
@end
@interface GAInputPreviewList : NSCollectionView
@end

/// Shared sidebar chrome. Subclasses supply the table contents and input delegate.
@interface GAInputSidebarController : NSViewController <NSTableViewDataSource, NSTableViewDelegate>
@property (nonatomic, weak, readonly) NSSplitViewItem *splitItem;
/// Read after transitions finish. A collapsed sidebar keeps its last expanded width.
@property (nonatomic, readonly) CGFloat expandedWidth;
@property (nonatomic, readonly) NSTextField *inputField;
@property (nonatomic, readonly) GASearchField *sidebarInputField;
/// Created on first use. The placeholder can change before the toolbar exists.
@property (nonatomic, readonly, nullable) GAGlyphInputField *toolbarInputField;
@property (nonatomic, copy, nullable) NSString *toolbarInputPlaceholder;
@property (nonatomic, readonly) NSTableView *tableView;
@property (nonatomic, readonly) NSScrollView *scrollView;
- (void)installTable:(NSTableView *)table inputDelegate:(id<NSSearchFieldDelegate>)delegate;
- (void)useInputInToolbar:(BOOL)toolbar windowWidth:(CGFloat)width;
- (void)updateToolbarInputWidthForWindow:(NSWindow *)window;
/// Call once after installing the window's toolbar.
- (void)prepareForOpeningInSplitView:(NSSplitViewController *)split hidden:(BOOL)hidden;
- (void)prepareInputLayout;
- (void)setSidebarContentTopPinned:(BOOL)pinned;
@end

FOUNDATION_EXPORT NSSplitViewController *GAInputSidebarSplit(GAInputSidebarController *sidebar,
                                                             NSViewController *detail, BOOL hidden, CGFloat width);
FOUNDATION_EXPORT void GALayoutOpeningSidebar(NSSplitViewController *split);
FOUNDATION_EXPORT void GAUpdateSidebarInsets(NSSplitViewController *split, BOOL hidden);
FOUNDATION_EXPORT void GASetSidebarCollapsed(NSWindow *window, NSSplitViewItem *item, BOOL hidden,
                                              dispatch_block_t completion);
NS_ASSUME_NONNULL_END
