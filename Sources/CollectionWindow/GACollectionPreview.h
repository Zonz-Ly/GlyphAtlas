#import "GACollectionLayout.h"

NS_ASSUME_NONNULL_BEGIN

@class GAPreviewColors;

void GADrawCollectionSeparator(NSRect frame, BOOL vertical, BOOL leading, CGFloat pixel);

typedef NS_ENUM(NSInteger, GACollectionPin) {
    GACollectionPinNone,
    GACollectionPinMember,
    GACollectionPinTemporary,
};

@interface GACollectionPreviewItem : NSCollectionViewItem
- (void)showSample:(GACollectionSample *)sample text:(NSString *)text
          vertical:(BOOL)vertical pointSize:(CGFloat)pointSize size:(NSSize)size centerOffset:(CGFloat)centerOffset
             style:(NSDictionary<NSAttributedStringKey, id> *)style colors:(GAPreviewColors *)colors pin:(GACollectionPin)pin;
- (void)refreshColors:(GAPreviewColors *)colors;
- (void)setDragHidden:(BOOL)hidden lifting:(BOOL)lifting;
- (NSUInteger)sourceIndexAtPoint:(NSPoint)point text:(NSString *)text;
- (nullable GAGlyphLayoutRun *)glyphAtSourceIndex:(NSUInteger)index text:(NSString *)text;
- (void)showReference:(GACollectionSample *)reference text:(NSString *)text pointSize:(CGFloat)pointSize
        atSourceIndex:(NSUInteger)index;
- (void)hideReference;
+ (NSSize)itemSizeForLength:(CGFloat)length depth:(CGFloat)depth vertical:(BOOL)vertical;
+ (NSSize)previewAreaForSize:(NSSize)size vertical:(BOOL)vertical;
+ (NSRect)contentRectForFrame:(NSRect)frame vertical:(BOOL)vertical;
@end
NS_ASSUME_NONNULL_END
