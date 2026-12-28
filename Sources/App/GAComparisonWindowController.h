#import <Cocoa/Cocoa.h>
#import "Font/GAFontBatch.h"
#import "Views/GAComparisonSidebar.h"
#import "GAWindowContent.h"
#import "GAFontCollection.h"

NS_ASSUME_NONNULL_BEGIN

@class GAFontBookCopy, GAComparisonInsertion, GAGlyphLayoutRun;

/// The toolbar and its menus use the same target, action and localized title.
typedef struct {
    NSString *title;
    SEL action;
    id target;
} GACollectionCommand;

@interface GAComparisonWindowController : GAPreviewWindowController <GAWindowContent>
- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices
                       settings:(nullable NSDictionary *)settings
                         colors:(nullable GAPreviewColorRepresentation *)colors
                           menu:(NSMenu *)menu
                       onScreen:(nullable NSScreen *)screen;
- (instancetype)initDuplicating:(GAComparisonWindowController *)source menu:(NSMenu *)menu
                 avoidingNames:(NSSet<NSString *> *)names;
+ (NSString *)nextTitle:(NSString *)title numbered:(BOOL)numbered avoidingNames:(NSSet<NSString *> *)names;
@property (nonatomic, readonly) GAComparisonSidebar *sidebar;
@property (nonatomic, readonly) GACollectionCommand addFontsCommand, createCollectionCommand, saveCollectionCommand;
- (void)reloadCollectionNames:(NSArray<NSString *> *)names counts:(NSArray<NSNumber *> *)counts;
@property (nonatomic, copy) void (^openChoice)(GAFontChoice *choice, NSString *text, GAGlyphLayoutRun * _Nullable hit);
@property (nonatomic, copy) void (^addFonts)(NSArray<NSURL *> * _Nullable urls, GAComparisonInsertion * _Nullable insertion);
@property (nonatomic, readonly) BOOL vertical;
@property (nonatomic, readonly, nullable) GAFontCollection *savedCollection;
/// Includes a pin from this collection, but not one carried over from another.
@property (nonatomic, readonly) NSUInteger loadedMemberCount;
@property (nonatomic, readonly) NSObject *viewSession;
- (void)detachSavedCollection;
- (void)refreshCollectionMembersAdopting:(BOOL)adopt;
- (void)receiveSavedPreview;
- (dispatch_block_t)restoreViewForChange:(GAComparisonChange)change originatingHere:(BOOL)local;
- (GAFontCollection *)nameTemporaryCollection:(NSString *)name snapshot:(NSDictionary *)snapshot;
@property (nonatomic, readonly) BOOL canCopyFonts;
- (void)copyFontsToPasteboard;
- (void)addFilesToCopy:(GAFontBookCopy *)copy;
@property (nonatomic, readonly) BOOL canSaveCollection;
- (NSMutableDictionary *)snapshotForName:(NSString *)name;
- (void)savePreview;
@property (nonatomic, readonly) BOOL busyWithCollection;
@property (nonatomic) NSUInteger importSequence;
- (void)openImportedCollection:(GAFontCollection *)collection choices:(NSArray<GAFontChoice *> *)choices;
- (void)beginSavingWithName:(NSString *)name completion:(void (^)(NSString *))save;
- (void)enqueueFontRead:(GAFontBatch * _Nullable (^)(NSProgress *progress))read
        savedCollection:(nullable GAFontCollection *)collection at:(nullable GAComparisonInsertion *)insertion
             completion:(void (^)(GAFontBatch *batch))completion;
- (BOOL)canZoomBy:(CGFloat)factor;
- (void)toggleWritingDirection:(nullable id)sender;
@end
NS_ASSUME_NONNULL_END
