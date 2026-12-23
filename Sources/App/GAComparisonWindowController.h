#import <Cocoa/Cocoa.h>
#import "Font/GAFontBatch.h"
#import "Views/GAInput.h"
#import "Views/GAPreviewColors.h"

NS_ASSUME_NONNULL_BEGIN
@class GAComparisonInsertion, GAGlyphLayoutRun;
@interface GAComparisonWindowController : NSWindowController <GASavedTextTarget, GAPreviewColorTarget>
- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices
                       settings:(nullable NSDictionary *)settings
                           menu:(NSMenu *)menu;
@property (nonatomic, copy) void (^openChoice)(GAFontChoice *choice, NSString *text, GAGlyphLayoutRun * _Nullable hit);
@property (nonatomic, copy) void (^addFonts)(NSArray<NSURL *> * _Nullable urls, GAComparisonInsertion * _Nullable insertion);
@property (nonatomic, readonly) BOOL vertical;
@property (nonatomic, copy, nullable) NSString *listName;
@property (nonatomic, copy) void (^listChanged)(void);
- (void)setMatchingName:(nullable NSString *)name;
- (void)replaceChoices:(NSArray<GAFontChoice *> *)choices name:(NSString *)name;
- (void)saveOpeningSettings;
+ (void)restoreOpeningSettings;
@property (nonatomic, readonly) BOOL hasListFonts;
@property (nonatomic, readonly) NSArray<NSDictionary *> *fontReferences;
/// Refreshes the stored paths from live file references at save time.
@property (nonatomic, readonly) NSDictionary *snapshot;
/// Run the returned block after the switch succeeds or fails, before showing any errors.
- (nullable dispatch_block_t)beginFontRead:(NSProgress *)read switchingList:(BOOL)switching;
- (void)applyFontLoad:(dispatch_block_t)work;
- (void)presentSaveSheet:(NSAlert *)alert completion:(void (^)(NSModalResponse response))completion;
@property (nonatomic, readonly) NSUInteger browsingGeneration;
- (void)insertChoices:(NSArray<GAFontChoice *> *)choices at:(nullable GAComparisonInsertion *)insertion
    preservingPosition:(BOOL)preserve;
- (BOOL)canZoomBy:(CGFloat)factor;
- (void)zoomIn;
- (void)zoomOut;
- (void)resetZoom;
- (void)toggleWritingDirection:(nullable id)sender;
@end
NS_ASSUME_NONNULL_END
