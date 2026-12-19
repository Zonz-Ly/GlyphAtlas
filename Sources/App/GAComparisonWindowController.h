#import <Cocoa/Cocoa.h>
#import "Font/GAFontBatch.h"
#import "Views/GAInput.h"
#import "Views/GAPreviewColors.h"

NS_ASSUME_NONNULL_BEGIN
@interface GAComparisonWindowController : NSWindowController <GASavedTextTarget, GAPreviewColorTarget>
- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices
                       settings:(nullable NSDictionary *)settings
                           menu:(NSMenu *)menu;
@property (nonatomic, copy) void (^openChoice)(GAFontChoice *choice, NSString *text);
@property (nonatomic, copy) void (^addFonts)(NSArray<NSURL *> * _Nullable urls);
@property (nonatomic, readonly) BOOL vertical;
@property (nonatomic, copy) void (^listChanged)(void);
- (void)setMatchingName:(nullable NSString *)name;
- (void)replaceChoices:(NSArray<GAFontChoice *> *)choices settings:(NSDictionary *)settings;
- (void)saveOpeningSettings;
+ (void)restoreOpeningSettings;
@property (nonatomic, readonly) NSDictionary *snapshot;
- (void)appendChoices:(NSArray<GAFontChoice *> *)choices;
- (void)zoomIn;
- (void)zoomOut;
- (void)resetZoom;
- (void)toggleWritingDirection:(nullable id)sender;
@end
NS_ASSUME_NONNULL_END
