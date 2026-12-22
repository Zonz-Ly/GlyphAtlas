#import <Cocoa/Cocoa.h>
#import "Font/GAFontBatch.h"
#import "Views/GAInput.h"
#import "Views/GAPreviewColors.h"

NS_ASSUME_NONNULL_BEGIN
@class GAComparisonSample, GAGlyphLayoutRun;
@interface GAComparisonWindowController : NSWindowController <GASavedTextTarget, GAPreviewColorTarget>
- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices
                       settings:(nullable NSDictionary *)settings
                           menu:(NSMenu *)menu;
@property (nonatomic, copy) void (^openChoice)(GAFontChoice *choice, NSString *text, GAGlyphLayoutRun * _Nullable hit);
@property (nonatomic, copy) void (^addFonts)(NSArray<NSURL *> * _Nullable urls, GAComparisonSample * _Nullable before);
@property (nonatomic, readonly) BOOL vertical;
@property (nonatomic, copy) void (^listChanged)(void);
- (void)setMatchingName:(nullable NSString *)name;
- (void)replaceChoices:(NSArray<GAFontChoice *> *)choices name:(NSString *)name;
- (void)saveOpeningSettings;
+ (void)restoreOpeningSettings;
@property (nonatomic, readonly) BOOL hasListFonts;
@property (nonatomic, readonly) NSArray<NSDictionary *> *fontReferences;
/// Refreshes the stored paths from live file references at save time.
@property (nonatomic, readonly) NSDictionary *snapshot;
@property (nonatomic, readonly) NSProgress *fontReads;
- (void)afterRowDrag:(dispatch_block_t)work;
- (nullable GAComparisonSample *)sampleBefore:(nullable GAComparisonSample *)sample;
- (void)insertChoices:(NSArray<GAFontChoice *> *)choices before:(nullable GAComparisonSample *)sample
        fallbackAfter:(nullable GAComparisonSample *)prior;
- (BOOL)canZoomBy:(CGFloat)factor;
- (void)zoomIn;
- (void)zoomOut;
- (void)resetZoom;
- (void)toggleWritingDirection:(nullable id)sender;
@end
NS_ASSUME_NONNULL_END
