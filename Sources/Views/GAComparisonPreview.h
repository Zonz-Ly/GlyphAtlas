#import <Cocoa/Cocoa.h>
#import "Font/GAFontBatch.h"
#import "GAInput.h"

NS_ASSUME_NONNULL_BEGIN
@class GAGlyphLayoutRun, GAPreviewColors;
@interface GAComparisonSample : NSObject
- (instancetype)initWithChoice:(GAFontChoice *)choice;
+ (BOOL)refreshFileLocations:(NSArray<GAComparisonSample *> *)samples;
+ (void)updateSourceLabels:(NSArray<GAComparisonSample *> *)samples;
@property (nonatomic, readonly) GAFontChoice *choice;
@end

/// Use one TextKit 2 view for all the measurements in a window.
@interface GAComparisonTextView : GATextKit2View
@property (nonatomic, strong) NSColor *glyphColor;
@end

/// Shared limits for all fonts at one preview depth.
@interface GAComparisonFit : NSObject
- (instancetype)initWithArea:(NSSize)area vertical:(BOOL)vertical;
- (BOOL)matchesArea:(NSSize)area vertical:(BOOL)vertical;
- (void)includeSample:(GAComparisonSample *)sample text:(NSString *)text usingView:(GAComparisonTextView *)view;
- (void)measureDepthOfSample:(GAComparisonSample *)sample text:(NSString *)text
                  pointSize:(CGFloat)size usingView:(GAComparisonTextView *)view;
@property (nonatomic, readonly) CGFloat measuredPointSize;
@property (nonatomic, readonly) CGFloat usedDepth;
@property (nonatomic, readonly) CGFloat pointSize;
@property (nonatomic, readonly) NSArray<GAComparisonSample *> *limitingSamples;
@end

void GADrawComparisonSeparator(NSRect frame, BOOL vertical, BOOL leading, CGFloat pixel);

typedef NS_ENUM(NSInteger, GAComparisonPin) {
    GAComparisonPinNone,
    GAComparisonPinInList,
    GAComparisonPinTemporary,
};

@interface GAComparisonItem : NSCollectionViewItem
- (void)showSample:(GAComparisonSample *)sample text:(NSString *)text
          vertical:(BOOL)vertical pointSize:(CGFloat)pointSize size:(NSSize)size
            colors:(GAPreviewColors *)colors pin:(GAComparisonPin)pin;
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
