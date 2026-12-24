#import <Cocoa/Cocoa.h>
#import "Font/GAFontBatch.h"
#import "Views/GAInput.h"
#import "Views/GAPreviewColors.h"

NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT BOOL GACopyComparisonChoice(GAFontChoice * _Nullable choice);

@class GAComparisonInsertion, GAGlyphLayoutRun;
@interface GAComparisonWindowController : NSWindowController <GASavedTextTarget, GAPreviewColorTarget>
- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices
                       settings:(nullable NSDictionary *)settings
                           menu:(NSMenu *)menu
                       onScreen:(nullable NSScreen *)screen;
- (instancetype)initDuplicating:(GAComparisonWindowController *)source menu:(NSMenu *)menu;
@property (nonatomic, copy) void (^openChoice)(GAFontChoice *choice, NSString *text, GAGlyphLayoutRun * _Nullable hit);
@property (nonatomic, copy) void (^addFonts)(NSArray<NSURL *> * _Nullable urls, GAComparisonInsertion * _Nullable insertion);
@property (nonatomic, readonly) BOOL vertical;
@property (nonatomic, copy, nullable) NSString *listName;
@property (nonatomic, copy) void (^listChanged)(void);
- (void)setMatchingName:(nullable NSString *)name listNameExists:(BOOL)exists;
- (void)saveOpeningSettings;
+ (void)restoreOpeningSettings;
@property (nonatomic, readonly) BOOL hasListFonts;
@property (nonatomic, readonly) NSArray<NSDictionary *> *fontReferences;
/// Refreshes the stored paths from live file references at save time.
@property (nonatomic, readonly) NSDictionary *snapshot;
- (void)enqueueFontRead:(GAFontBatch * _Nullable (^)(NSProgress *progress))read
               listName:(nullable NSString *)name at:(nullable GAComparisonInsertion *)insertion
             completion:(void (^)(GAFontBatch *batch))completion;
- (void)presentSaveSheet:(NSAlert *)alert completion:(void (^)(NSModalResponse response))completion;
- (BOOL)canZoomBy:(CGFloat)factor;
- (void)zoomIn;
- (void)zoomOut;
- (void)resetZoom;
- (void)toggleWritingDirection:(nullable id)sender;
@end
NS_ASSUME_NONNULL_END
