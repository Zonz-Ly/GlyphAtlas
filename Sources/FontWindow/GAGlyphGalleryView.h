#import "GAGlyphList.h"
#import "SharedUI/GAInputSidebarController.h"

@class GAPreviewColors;

NS_ASSUME_NONNULL_BEGIN

/// Extra bottom space applies only while a legacy horizontal scroller is shown.
/// nil gives the ordinary row height before the scroll view is created.
FOUNDATION_EXPORT CGFloat GAGlyphGalleryHeightForScrollView(NSScrollView * _Nullable scrollView);
/// Advance/highlight union plus the shared top and horizontal clearance.
FOUNDATION_EXPORT NSRect GAGlyphGalleryRevealRect(NSRect itemFrame);

@protocol GAGlyphGalleryDataSource <NSCollectionViewDataSource>
- (nullable GAGlyphVariant *)glyphGalleryVariantAtIndex:(NSUInteger)index;
@end

@interface GAGlyphGalleryItem : NSCollectionViewItem
- (void)configureWithVariant:(GAGlyphVariant *)variant;
- (void)refreshAppearance;
@end

@interface GAGlyphGalleryView : GAInputPreviewList
@property (nonatomic, weak) NSResponder<GAGlyphListActions> *commandTarget;
@property (nonatomic) GAPreviewColors *previewColors;
/// Capture the first hit even when AppKit consumes it to activate the window.
- (BOOL)preparePrimaryClick:(NSEvent *)event;
- (void)refreshAppearance;
- (void)closeNamePopover;
@property (nonatomic, readonly) BOOL informationPopoverShown;
/// Record keyboard intent before selection may wait for analysis.
- (void)prepareKeyboardSelection;
/// Preserve the current information owner while committing a selection.
- (void)performSelectionChange:(void (^)(void))changes;
@end

/// Receives wheel events across the entire strip, including its empty edges.
@interface GAGlyphGalleryScrollView : NSScrollView
@property (nonatomic, copy, nullable) BOOL (^onScrollWheel)(NSEvent *event);
@end

NS_ASSUME_NONNULL_END
