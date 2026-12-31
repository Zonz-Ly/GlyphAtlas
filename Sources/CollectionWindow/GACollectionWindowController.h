#import <Cocoa/Cocoa.h>
#import "GACollectionSidebar.h"
#import "GAFontCollection.h"
#import "Font/GAFontBatch.h"
#import "SharedUI/GAWindowContent.h"

NS_ASSUME_NONNULL_BEGIN

@class GACollectionInsertion, GAGlyphLayoutRun;

/// The toolbar and its menus use the same target, action and localized title.
typedef struct {
    NSString *title;
    SEL action;
    id target;
} GACollectionCommand;

/// The initiating window alone follows a deletion through undo and redo.
typedef void (^GACollectionDeletionTransition)(BOOL removing);

@interface GACollectionWindowController : GAPreviewWindowController <GAWindowContent>

#pragma mark - Window setup

- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices
                       settings:(nullable NSDictionary *)settings
                         colors:(nullable GAPreviewColorRepresentation *)colors
                           menu:(NSMenu *)menu
                       onScreen:(nullable NSScreen *)screen;
- (instancetype)initDuplicating:(GACollectionWindowController *)source menu:(NSMenu *)menu
                 avoidingNames:(NSSet<NSString *> *)names;
+ (NSString *)nextTitle:(NSString *)title numbered:(BOOL)numbered avoidingNames:(NSSet<NSString *> *)names;

#pragma mark - Sidebar and toolbar

@property (nonatomic, readonly) GACollectionSidebar *sidebar;
@property (nonatomic, readonly) GACollectionCommand addFontsCommand, createCollectionCommand, saveCollectionCommand;
- (void)reloadCollectionNames:(NSArray<NSString *> *)names counts:(NSArray<NSNumber *> *)counts;

@property (nonatomic, copy) void (^openChoice)(GAFontChoice *choice, NSString *text, GAGlyphLayoutRun * _Nullable hit);
@property (nonatomic, copy) void (^addFonts)(NSArray<NSURL *> * _Nullable urls, GACollectionInsertion * _Nullable insertion);

#pragma mark - Collection identity and persistence

@property (nonatomic, readonly, nullable) GAFontCollection *savedCollection;
/// Includes a pin from this collection, but not one carried over from another.
@property (nonatomic, readonly) NSUInteger loadedMemberCount;
@property (nonatomic, readonly) NSObject *viewSession;
- (nullable GACollectionDeletionTransition)deletionTransitionForCollections:(NSArray<GAFontCollection *> *)targets;
- (void)detachSavedCollection;
- (nullable GAFontCollection *)collectionForUndo:(BOOL)undo afterOrder:(NSUInteger)order;
- (void)replayMembershipIn:(GAFontCollection *)collection undo:(BOOL)undo;
- (void)refreshCollectionMembersAdopting:(BOOL)adopt;
- (void)receiveSavedPreview;
- (dispatch_block_t)restoreViewForChange:(GACollectionChange)change originatingHere:(BOOL)local;
- (GAFontCollection *)nameTemporaryCollection:(NSString *)name snapshot:(NSDictionary *)snapshot;
@property (nonatomic, readonly) BOOL canSaveCollection;
- (NSMutableDictionary *)snapshotForName:(NSString *)name;
- (void)savePreview;
@property (nonatomic, readonly) BOOL busyWithCollection;
- (void)beginSavingWithName:(NSString *)name completion:(void (^)(NSString *))save;

#pragma mark - Background reads

@property (nonatomic) NSUInteger importSequence;
- (void)openImportedCollection:(GAFontCollection *)collection choices:(NSArray<GAFontChoice *> *)choices;
- (void)enqueueFontRead:(GAFontBatch * _Nullable (^)(NSProgress *progress))read
        savedCollection:(nullable GAFontCollection *)collection at:(nullable GACollectionInsertion *)insertion
             completion:(void (^)(GAFontBatch *batch))completion;

@end

NS_ASSUME_NONNULL_END
