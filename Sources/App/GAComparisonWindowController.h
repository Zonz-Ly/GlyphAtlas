#import <Cocoa/Cocoa.h>
#import "Font/GAFontBatch.h"
#import "Views/GAComparisonSidebar.h"
#import "Views/GAPreviewColors.h"

NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT BOOL GACopyComparisonChoice(GAFontChoice * _Nullable choice);

/// The exact stored version this window opened or last wrote.
@interface GASavedComparison : NSObject
- (instancetype)initWithName:(NSString *)name snapshot:(NSDictionary *)snapshot;
@property (nonatomic, readonly, getter=isEmpty) BOOL empty;
- (void)renameTo:(NSString *)name;
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, copy, readonly) NSDictionary *snapshot;
@end

@class GAFontBookCopy, GAComparisonInsertion, GAGlyphLayoutRun;
@interface GAComparisonWindowController : NSWindowController <GASavedTextTarget, GAPreviewColorTarget>
- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices
                       settings:(nullable NSDictionary *)settings
                           menu:(NSMenu *)menu
                       onScreen:(nullable NSScreen *)screen;
- (instancetype)initDuplicating:(GAComparisonWindowController *)source menu:(NSMenu *)menu
                 avoidingNames:(NSSet<NSString *> *)names;
+ (NSString *)nextTitle:(NSString *)title numbered:(BOOL)numbered avoidingNames:(NSSet<NSString *> *)names;
@property (nonatomic, readonly) GAComparisonSidebar *sidebar;
@property (nonatomic, readonly, getter=isSidebarHidden) BOOL sidebarHidden;
- (void)toggleSidebar;
@property (nonatomic, copy) void (^createList)(NSDictionary *snapshot);
- (void)reloadListNames:(NSArray<NSString *> *)names lists:(NSDictionary *)lists;
- (NSString *)nextTitleAvoidingNames:(NSSet<NSString *> *)names;
@property (nonatomic, copy) void (^openChoice)(GAFontChoice *choice, NSString *text, GAGlyphLayoutRun * _Nullable hit);
@property (nonatomic, copy) void (^addFonts)(NSArray<NSURL *> * _Nullable urls, GAComparisonInsertion * _Nullable insertion);
@property (nonatomic, readonly) BOOL vertical;
@property (nonatomic, readonly, nullable) GASavedComparison *savedList;
@property (nonatomic, readonly) BOOL hasMissingListFonts;
- (void)didSaveList:(GASavedComparison *)list;
- (void)saveOpeningSettings;
+ (void)restoreOpeningSettings;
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
- (void)zoomIn;
- (void)zoomOut;
- (void)resetZoom;
- (void)toggleWritingDirection:(nullable id)sender;
@end
NS_ASSUME_NONNULL_END
