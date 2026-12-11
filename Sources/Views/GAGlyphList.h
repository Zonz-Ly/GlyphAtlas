#import "GAGlyphViews.h"
#import "Font/GAGlyphModels.h"

NS_ASSUME_NONNULL_BEGIN

/// The sidebar and gallery send commands to the same selection owner.
@protocol GAGlyphListActions <NSObject>
- (BOOL)performGlyphListKeyEvent:(NSEvent *)event horizontal:(BOOL)horizontal;
- (void)activateSelectedVariantWithModifiers:(NSEventModifierFlags)modifiers;
- (void)selectGlyphGalleryItemAtIndex:(NSUInteger)index;
@end

/// One published candidate and its source group, shared by list presentations.
@interface GAGlyphListRow : NSObject
@property (nonatomic, strong) GACharacterGroup *group;
@property (nonatomic, strong) GAGlyphVariant *variant;
@end

FOUNDATION_EXPORT NSTableRowView *GARowViewForTable(NSTableView *table);
FOUNDATION_EXPORT NSView *GACellForVariant(NSTableView *table, GAGlyphVariant *variant);
FOUNDATION_EXPORT GAGlyphListRow * _Nullable GARowAtIndex(NSArray<GAGlyphListRow *> *rows, NSInteger index);
FOUNDATION_EXPORT NSInteger GAFindBaseRow(NSArray<GAGlyphListRow *> *rows, NSInteger first, NSInteger step,
                                         GACharacterGroup * _Nullable skippedGroup);
FOUNDATION_EXPORT BOOL GAIsGlyphActivationKey(NSEvent *event);
FOUNDATION_EXPORT BOOL GAIsGlyphDeletionKey(NSEvent *event);
FOUNDATION_EXPORT BOOL GAIsGlyphCopyKey(NSEvent *event);
FOUNDATION_EXPORT void GACopyGlyphEncoding(GAGlyphVariant * _Nullable variant);
FOUNDATION_EXPORT NSInteger GAGlyphNavigationTarget(NSArray<GAGlyphListRow *> *rows, NSInteger selected,
                                                   BOOL forward, BOOL group, BOOL edge);
/// Shared navigation rules; each presentation scrolls its own row sequence.
FOUNDATION_EXPORT BOOL GAGlyphNavigationRow(NSEvent *event, NSArray<GAGlyphListRow *> *rows, NSInteger selected,
                                           BOOL horizontal, NSInteger *target, BOOL *edge);
FOUNDATION_EXPORT BOOL GAGlyphChoiceNavigationRow(NSEvent *event, NSArray<GAGlyphListRow *> *rows,
                                                 NSInteger selected, NSInteger *target, BOOL *edge);

NS_ASSUME_NONNULL_END
