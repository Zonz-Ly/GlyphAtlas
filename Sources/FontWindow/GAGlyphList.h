#import "GAGlyphViews.h"
#import "Font/GAGlyphModels.h"

NS_ASSUME_NONNULL_BEGIN

/// Select the original occurrence and return its current gallery position.
typedef NSIndexPath * _Nullable (^GAGlyphGallerySelection)(void);

/// The sidebar and gallery send commands to the same selection owner.
@protocol GAGlyphListActions <NSObject>
- (BOOL)performGlyphListKeyEvent:(NSEvent *)event horizontal:(BOOL)horizontal;
- (void)activateSelectedVariantWithModifiers:(NSEventModifierFlags)modifiers;
- (void)selectGlyphGalleryItemAtIndex:(NSUInteger)index;
- (nullable GAGlyphGallerySelection)selectionForGalleryItemAtIndex:(NSUInteger)index;
- (void)revealGlyphListSelection;
@end

/// One published candidate and its source group, shared by list presentations.
@interface GAGlyphListRow : NSObject
+ (instancetype)rowWithGroup:(GACharacterGroup *)group variant:(GAGlyphVariant *)variant;
@property (nonatomic) GACharacterGroup *group;
@property (nonatomic) GAGlyphVariant *variant;
@end

FOUNDATION_EXPORT NSTableRowView *GARowViewForTable(NSTableView *table);
FOUNDATION_EXPORT NSView *GACellForVariant(NSTableView *table, GAGlyphVariant *variant);
FOUNDATION_EXPORT GAGlyphListRow * _Nullable GARowAtIndex(NSArray<GAGlyphListRow *> *rows, NSInteger index);
/// Match the original objects, even when several rows share glyph IDs.
FOUNDATION_EXPORT NSInteger GAFindVariantRow(NSArray<GAGlyphListRow *> *rows, GACharacterGroup *group,
                                            GAGlyphVariant *variant);
FOUNDATION_EXPORT NSInteger GAFindBaseRow(NSArray<GAGlyphListRow *> *rows, NSInteger first, NSInteger step,
                                         GACharacterGroup * _Nullable skippedGroup);
FOUNDATION_EXPORT BOOL GAIsGlyphCopyKey(NSEvent *event);
FOUNDATION_EXPORT BOOL GAIsGlyphChoiceNavigationKey(NSEvent *event);
FOUNDATION_EXPORT void GACopyGlyphEncoding(GAGlyphVariant * _Nullable variant);
FOUNDATION_EXPORT NSInteger GAGlyphNavigationTarget(NSArray<GAGlyphListRow *> *rows, NSInteger selected,
                                                   BOOL forward, BOOL group, BOOL edge);
/// Resolve an accepted key against the current rows. Only visible lists need the scroll edge.
FOUNDATION_EXPORT NSInteger GAGlyphNavigationRow(NSEvent *event, NSArray<GAGlyphListRow *> *rows,
                                                NSInteger selected, BOOL * _Nullable edge);

NS_ASSUME_NONNULL_END
