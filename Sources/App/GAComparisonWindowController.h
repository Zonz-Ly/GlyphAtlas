#import <Cocoa/Cocoa.h>
#import "Font/GAFontBatch.h"
#import "Views/GAInput.h"

NS_ASSUME_NONNULL_BEGIN
@interface GAComparisonWindowController : NSWindowController <GASavedTextTarget>
- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices
                       settings:(nullable NSDictionary *)settings
                           menu:(NSMenu *)menu;
@property (nonatomic, copy) void (^openChoice)(GAFontChoice *choice, NSString *text, BOOL vertical);
@property (nonatomic, copy) void (^addFonts)(NSArray<NSURL *> * _Nullable urls);
@property (nonatomic, readonly) BOOL vertical;
@property (nonatomic, readonly) BOOL hasFonts;
@property (nonatomic, readonly) NSDictionary *snapshot;
- (void)appendChoices:(NSArray<GAFontChoice *> *)choices;
- (void)zoomIn;
- (void)zoomOut;
- (void)resetZoom;
- (void)toggleWritingDirection:(nullable id)sender;
@end
NS_ASSUME_NONNULL_END
