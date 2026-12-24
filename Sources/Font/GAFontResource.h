#import <Foundation/Foundation.h>
#import <CoreText/CoreText.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <sys/types.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSArray<UTType *> *GAFontContentTypes(void);
FOUNDATION_EXPORT BOOL GAIsFontContentType(UTType *type);
FOUNDATION_EXPORT BOOL GAFontURLIsFont(NSURL *url);
/// Inspect the directory entry itself, including broken symlinks.
FOUNDATION_EXPORT mode_t GAFontFileItemType(NSURL *url, NSError * _Nullable *error);
FOUNDATION_EXPORT NSURL * _Nullable GAResolveFontFileReference(NSURL * _Nullable reference,
    NSURL *openedURL, NSError * _Nullable *error);
/// Return the native file error on failure. Stage the copy on the destination volume.
FOUNDATION_EXPORT NSError * _Nullable GACopyFontFile(NSURL * _Nullable reference,
    NSURL *openedURL, NSURL *destination, BOOL replace);

FOUNDATION_EXPORT NSNumberFormatter *GANewAxisValueFormatter(void);
/// Format the displayed axes in order. Only distinguish values within the same file and face.
FOUNDATION_EXPORT NSArray<NSString *> *GAFontAxisLabels(NSArray<NSDictionary *> *positions,
                                                       NSArray * _Nullable groups);

@interface GAFontInstance : NSObject
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, copy, readonly) NSDictionary<NSNumber *, NSNumber *> *coordinates;
@end

/// One font resource and the named-instance descriptors which resolve to it.
@interface GAFontResource : NSObject
@property (nonatomic, readonly) CTFontDescriptorRef defaultDescriptor;
@property (nonatomic, copy, readonly) NSString *name;
/// Family prefix of the display name, or the intact name if it cannot be split.
@property (nonatomic, copy, readonly) NSString *displayFamily;
/// Whether this VF uses a localized family name unique among the remaining resources.
@property (nonatomic, readonly) BOOL usesFamilyName;
@property (nonatomic, copy, readonly) NSArray<NSDictionary *> *axes;
@property (nonatomic, copy, readonly) NSDictionary<NSNumber *, NSNumber *> *defaultCoordinates;
@property (nonatomic, copy, readonly) NSArray<GAFontInstance *> *instances;
@property (nonatomic, readonly) NSUInteger namedInstanceCount;
+ (nullable NSArray<GAFontResource *> *)resourcesFromDescriptors:(NSArray *)descriptors
                                                       progress:(nullable NSProgress *)progress;
- (nullable GAFontInstance *)instanceAtCoordinates:(NSDictionary<NSNumber *, NSNumber *> *)coordinates;
- (CTFontDescriptorRef)copyDescriptorWithCoordinates:(NSDictionary<NSNumber *, NSNumber *> *)coordinates CF_RETURNS_RETAINED;
@end

NS_ASSUME_NONNULL_END
