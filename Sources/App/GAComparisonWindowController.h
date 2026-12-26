#import <Cocoa/Cocoa.h>
#import "Font/GAFontBatch.h"
#import "Views/GAComparisonSidebar.h"
#import "GAWindowContent.h"
#import "GASavedComparison.h"

NS_ASSUME_NONNULL_BEGIN

@class GAFontBookCopy, GAComparisonInsertion, GAGlyphLayoutRun;
@interface GAComparisonWindowController : NSWindowController <GAWindowContent>
- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices
                       settings:(nullable NSDictionary *)settings
                           menu:(NSMenu *)menu
                       onScreen:(nullable NSScreen *)screen;
- (instancetype)initDuplicating:(GAComparisonWindowController *)source menu:(NSMenu *)menu
                 avoidingNames:(NSSet<NSString *> *)names;
+ (NSString *)nextTitle:(NSString *)title numbered:(BOOL)numbered avoidingNames:(NSSet<NSString *> *)names;
@property (nonatomic, readonly) GAComparisonSidebar *sidebar;
@property (nonatomic, copy) void (^createList)(NSDictionary *snapshot);
- (void)chooseFonts:(nullable id)sender;
- (void)reloadListNames:(NSArray<NSString *> *)names counts:(NSArray<NSNumber *> *)counts;
@property (nonatomic, copy) void (^openChoice)(GAFontChoice *choice, NSString *text, GAGlyphLayoutRun * _Nullable hit);
@property (nonatomic, copy) void (^addFonts)(NSArray<NSURL *> * _Nullable urls, GAComparisonInsertion * _Nullable insertion);
@property (nonatomic, readonly) BOOL vertical;
@property (nonatomic, readonly, nullable) GASavedComparison *savedList;
@property (nonatomic, readonly) NSObject *viewSession;
- (void)detachSavedList;
- (void)refreshListMembersAdopting:(BOOL)adopt;
- (void)receiveSavedPreview;
- (dispatch_block_t)restoreViewForChange:(GAComparisonChange)change originatingHere:(BOOL)local;
- (GASavedComparison *)nameTemporaryList:(NSString *)name snapshot:(NSDictionary *)snapshot;
@property (nonatomic, readonly) BOOL canCopyFonts;
- (void)copyFontsToPasteboard;
- (void)addFilesToCopy:(GAFontBookCopy *)copy;
@property (nonatomic, readonly) BOOL canSaveList;
- (NSMutableDictionary *)snapshotForName:(NSString *)name;
- (void)savePreview;
@property (nonatomic, readonly) BOOL busyWithList;
@property (nonatomic) NSUInteger importSequence;
- (void)openImportedList:(GASavedComparison *)list choices:(NSArray<GAFontChoice *> *)choices;
- (void)beginSavingWithName:(NSString *)name completion:(void (^)(NSString *))save;
- (void)enqueueFontRead:(GAFontBatch * _Nullable (^)(NSProgress *progress))read
              savedList:(nullable GASavedComparison *)list at:(nullable GAComparisonInsertion *)insertion
             completion:(void (^)(GAFontBatch *batch))completion;
- (BOOL)canZoomBy:(CGFloat)factor;
- (void)toggleWritingDirection:(nullable id)sender;
@end
NS_ASSUME_NONNULL_END
