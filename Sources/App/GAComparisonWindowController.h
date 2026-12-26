#import <Cocoa/Cocoa.h>
#import "Font/GAFontBatch.h"
#import "Views/GAComparisonSidebar.h"
#import "GAWindowContent.h"

NS_ASSUME_NONNULL_BEGIN

/// The exact stored version this window opened or last wrote.
@interface GASavedComparison : NSObject
- (instancetype)initWithName:(NSString *)name snapshot:(NSDictionary *)snapshot;
@property (nonatomic, readonly, getter=isEmpty) BOOL empty;
- (void)renameTo:(NSString *)name numbered:(BOOL)numbered;
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, copy, readonly) NSDictionary *snapshot;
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
- (void)chooseFonts:(nullable id)sender;
- (void)reloadListNames:(NSArray<NSString *> *)names counts:(NSArray<NSNumber *> *)counts;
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
- (NSMutableDictionary *)snapshotForName:(NSString *)name numberedSuggestion:(nullable NSString *)suggestion;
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
