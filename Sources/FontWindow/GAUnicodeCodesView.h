#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// A vertical column of Unicode code badges, including their leading separation.
@interface GAUnicodeCodesView : NSView
@property (nonatomic, getter=isRowSelected) BOOL rowSelected;
@property (nonatomic) NSBackgroundStyle backgroundStyle;
@property (nonatomic, copy) NSArray<NSNumber *> *unicodeScalars;
@property (nonatomic, readonly) CGFloat columnWidth;
+ (CGFloat)heightForScalars:(NSArray<NSNumber *> *)scalars;
+ (CGFloat)widthForScalars:(NSArray<NSNumber *> *)scalars;
@end

NS_ASSUME_NONNULL_END
