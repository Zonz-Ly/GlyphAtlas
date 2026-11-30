#import <AppKit/AppKit.h>

@class GAGlyphVariant;
@class GAPreviewColors;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *GAVariantDisplayName(GAGlyphVariant *variant);
/// Extra bottom space applies only while a legacy horizontal scroller is shown.
/// nil gives the ordinary row height before the scroll view is created.
FOUNDATION_EXPORT CGFloat GAGlyphGalleryHeightForScrollView(NSScrollView * _Nullable scrollView);
/// Advance/highlight union plus the shared top and horizontal clearance.
FOUNDATION_EXPORT NSRect GAGlyphGalleryRevealRect(NSRect itemFrame);

/// Both list presentations send commands to the same selection owner.
@protocol GAGlyphListActions <NSObject, NSUserInterfaceValidations>
- (void)copy:(nullable id)sender;
- (BOOL)performGlyphListKeyEvent:(NSEvent *)event horizontal:(BOOL)horizontal;
- (void)activateSelectedVariantWithModifiers:(NSEventModifierFlags)modifiers;
- (void)selectGlyphGalleryItemAtIndex:(NSUInteger)index;
@end

@interface GAVariantRowView : NSTableRowView
@end

@interface GAVariantCellView : NSTableCellView
- (void)configureWithVariant:(GAGlyphVariant *)variant;
+ (CGFloat)rowHeightForVariant:(GAGlyphVariant *)variant;
@property (nonatomic, readonly) NSSize fullyExpandedSize;
@end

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
- (void)refreshAppearance;
- (void)closeNamePopover;
@end

/// Receives wheel events across the entire strip, including its empty edges.
@interface GAGlyphGalleryScrollView : NSScrollView
@property (nonatomic, copy, nullable) BOOL (^onScrollWheel)(NSEvent *event);
@end

NS_ASSUME_NONNULL_END
