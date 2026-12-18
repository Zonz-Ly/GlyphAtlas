#import "GAGlyphViews.h"
#import "Font/GAGlyphModels.h"

NS_ASSUME_NONNULL_BEGIN

/// The sidebar and gallery send commands to the same selection owner.
@protocol GAGlyphListActions <NSObject>
- (BOOL)performGlyphListKeyEvent:(NSEvent *)event horizontal:(BOOL)horizontal;
- (void)activateSelectedVariantWithModifiers:(NSEventModifierFlags)modifiers;
- (void)selectGlyphGalleryItemAtIndex:(NSUInteger)index;
- (void)revealGlyphListSelection;
@end

/// One published candidate and its source group, shared by list presentations.
@interface GAGlyphListRow : NSObject
+ (instancetype)rowWithGroup:(GACharacterGroup *)group variant:(GAGlyphVariant *)variant;
@property (nonatomic, strong) GACharacterGroup *group;
@property (nonatomic, strong) GAGlyphVariant *variant;
@end

/// Source position for the next selection when deleting the selected glyph.
NS_INLINE NSRange GASelectionAfterGlyphDeletion(NSRange deleted) {
    return NSMakeRange(deleted.location ? deleted.location - 1 : 0, 1);
}

NS_INLINE void GASelectGlyphRow(NSTableView *table, NSUInteger row) {
    [table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
}

FOUNDATION_EXPORT void GAConfigureGlyphTable(NSTableView *table, id<NSTableViewDataSource, NSTableViewDelegate> owner);
FOUNDATION_EXPORT NSTableRowView *GARowViewForTable(NSTableView *table);
FOUNDATION_EXPORT NSView *GACellForVariant(NSTableView *table, GAGlyphVariant *variant);
FOUNDATION_EXPORT GAGlyphListRow * _Nullable GARowAtIndex(NSArray<GAGlyphListRow *> *rows, NSInteger index);
/// Match the original objects, even when several rows share glyph IDs.
FOUNDATION_EXPORT NSInteger GAFindVariantRow(NSArray<GAGlyphListRow *> *rows, GACharacterGroup *group,
                                            GAGlyphVariant *variant);
FOUNDATION_EXPORT NSInteger GAFindBaseRow(NSArray<GAGlyphListRow *> *rows, NSInteger first, NSInteger step,
                                         GACharacterGroup * _Nullable skippedGroup);
FOUNDATION_EXPORT BOOL GAIsGlyphActivationKey(NSEvent *event);
FOUNDATION_EXPORT BOOL GAIsGlyphDeletionKey(NSEvent *event);
FOUNDATION_EXPORT BOOL GAIsGlyphCopyKey(NSEvent *event);
FOUNDATION_EXPORT BOOL GAIsGlyphNavigationKey(NSEvent *event, BOOL horizontal);
FOUNDATION_EXPORT BOOL GAIsGlyphChoiceNavigationKey(NSEvent *event);
FOUNDATION_EXPORT void GACopyGlyphEncoding(GAGlyphVariant * _Nullable variant);
FOUNDATION_EXPORT NSInteger GAGlyphNavigationTarget(NSArray<GAGlyphListRow *> *rows, NSInteger selected,
                                                   BOOL forward, BOOL group, BOOL edge);
/// Resolve an accepted key against the current rows. Only visible lists need the scroll edge.
FOUNDATION_EXPORT NSInteger GAGlyphNavigationRow(NSEvent *event, NSArray<GAGlyphListRow *> *rows,
                                                NSInteger selected, BOOL * _Nullable edge);

NS_ASSUME_NONNULL_END
