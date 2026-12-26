#import <Cocoa/Cocoa.h>
#import "Font/GAFontBatch.h"
#import "Views/GAComparisonSidebar.h"
#import "GAWindowContent.h"

NS_ASSUME_NONNULL_BEGIN

@class GAFontBookCollection;

/// The version opened by this window. Only local lists have a writable snapshot.
@interface GASavedComparison : NSObject
- (instancetype)initWithName:(NSString *)name snapshot:(NSDictionary *)snapshot;
- (instancetype)initWithCollection:(GAFontBookCollection *)collection;
@property (nonatomic, readonly) NSUInteger count;
@property (nonatomic, readonly, getter=isEmpty) BOOL empty;
- (void)renameTo:(NSString *)name;
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, copy, readonly, nullable) NSDictionary *snapshot;
@property (nonatomic, readonly, nullable) GAFontBookCollection *collection;
@property (nonatomic, copy, readonly, nullable) NSArray<NSFontDescriptor *> *descriptors;
@end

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
- (void)reloadListNames:(NSArray<NSString *> *)names counts:(NSArray<NSNumber *> *)counts;
- (void)reloadCollectionNames:(NSArray<NSString *> *)names counts:(NSArray<NSNumber *> *)counts;
- (NSString *)nextTitleAvoidingNames:(NSSet<NSString *> *)names;
@property (nonatomic, copy) void (^openChoice)(GAFontChoice *choice, NSString *text, GAGlyphLayoutRun * _Nullable hit);
@property (nonatomic, copy) void (^addFonts)(NSArray<NSURL *> * _Nullable urls, GAComparisonInsertion * _Nullable insertion);
@property (nonatomic, readonly) BOOL vertical;
@property (nonatomic, readonly, nullable) GASavedComparison *savedList;
@property (nonatomic, readonly) BOOL hasMissingListFonts;
- (void)didSaveList:(GASavedComparison *)list;
@property (nonatomic, readonly) BOOL canCopyFonts;
- (void)copyFontsToPasteboard;
- (void)addFilesToCopy:(GAFontBookCopy *)copy;
@property (nonatomic, readonly) BOOL canSaveList;
@property (nonatomic, readonly) BOOL listEdited;
/// Resolve current file locations when saving or confirming replacement.
- (NSArray<NSDictionary *> *)fontReferences;
- (NSDictionary *)snapshotForName:(NSString *)name numberedSuggestion:(nullable NSString *)suggestion;
- (void)enqueueFontRead:(GAFontBatch * _Nullable (^)(NSProgress *progress))read
              savedList:(nullable GASavedComparison *)list at:(nullable GAComparisonInsertion *)insertion
             completion:(void (^)(GAFontBatch *batch))completion;
- (void)presentSaveSheet:(NSAlert *)alert completion:(void (^)(NSModalResponse response))completion;
- (BOOL)canZoomBy:(CGFloat)factor;
- (void)toggleWritingDirection:(nullable id)sender;
@end
NS_ASSUME_NONNULL_END
