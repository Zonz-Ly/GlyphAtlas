#import "GAComparisonLayout.h"

NS_ASSUME_NONNULL_BEGIN

@class GAPreviewColors;

void GADrawComparisonSeparator(NSRect frame, BOOL vertical, BOOL leading, CGFloat pixel);
void GADrawComparisonToolbarEdge(NSView *view, BOOL vertical, CGFloat pixel);

typedef NS_ENUM(NSInteger, GAComparisonPin) {
    GAComparisonPinNone,
    GAComparisonPinInCollection,
    GAComparisonPinTemporary,
};

@interface GAComparisonItem : NSCollectionViewItem
- (void)showSample:(GAComparisonSample *)sample text:(NSString *)text
          vertical:(BOOL)vertical pointSize:(CGFloat)pointSize size:(NSSize)size centerOffset:(CGFloat)centerOffset
             style:(NSDictionary<NSAttributedStringKey, id> *)style colors:(GAPreviewColors *)colors pin:(GAComparisonPin)pin;
- (void)refreshColors:(GAPreviewColors *)colors;
- (void)setDragHidden:(BOOL)hidden lifting:(BOOL)lifting;
- (NSUInteger)sourceIndexAtPoint:(NSPoint)point text:(NSString *)text;
- (nullable GAGlyphLayoutRun *)glyphAtSourceIndex:(NSUInteger)index text:(NSString *)text;
- (void)showReference:(GAComparisonSample *)reference text:(NSString *)text pointSize:(CGFloat)pointSize
        atSourceIndex:(NSUInteger)index;
- (void)hideReference;
+ (NSSize)itemSizeForLength:(CGFloat)length depth:(CGFloat)depth vertical:(BOOL)vertical;
+ (NSSize)previewAreaForSize:(NSSize)size vertical:(BOOL)vertical;
+ (NSRect)contentRectForFrame:(NSRect)frame vertical:(BOOL)vertical;
@end
NS_ASSUME_NONNULL_END
