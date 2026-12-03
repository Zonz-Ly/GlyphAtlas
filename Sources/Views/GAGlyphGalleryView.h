#import "GAGlyphViews.h"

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

@interface GAGlyphGalleryView : NSCollectionView
@property (nonatomic, weak) NSResponder<GAGlyphListActions> *commandTarget;
@property (nonatomic, strong) GAPreviewColors *previewColors;
/// Blank taps dismiss touch information without ending field editing.
@property (nonatomic, readonly) BOOL showsTouchNamePopover;
- (void)refreshAppearance;
- (void)closeNamePopover;
@end

/// Receives wheel events across the entire strip, including its empty edges.
@interface GAGlyphGalleryScrollView : NSScrollView
@property (nonatomic, copy, nullable) BOOL (^onScrollWheel)(NSEvent *event);
@end

NS_ASSUME_NONNULL_END
