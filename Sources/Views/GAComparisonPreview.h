#import <Cocoa/Cocoa.h>
#import "Font/GAFontBatch.h"
#import "GAInput.h"

NS_ASSUME_NONNULL_BEGIN
@interface GAComparisonSample : NSObject
- (instancetype)initWithChoice:(GAFontChoice *)choice;
@property (nonatomic, readonly) GAFontChoice *choice;
@end

/// The same TextKit 2 layout is used for measuring the whole list and drawing visible rows.
@interface GAComparisonTextView : GATextKit2View
- (CGFloat)fittingSizeForSample:(GAComparisonSample *)sample text:(NSString *)text
                      vertical:(BOOL)vertical area:(NSSize)area
                     preferred:(CGFloat)preferred limit:(CGFloat)limit;
@end

@interface GAComparisonItem : NSCollectionViewItem
- (void)showSample:(GAComparisonSample *)sample text:(NSString *)text
          vertical:(BOOL)vertical pointSize:(CGFloat)pointSize size:(NSSize)size;
+ (NSSize)previewAreaForSize:(NSSize)size;
@end
NS_ASSUME_NONNULL_END
