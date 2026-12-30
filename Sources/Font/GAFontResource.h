#import <Foundation/Foundation.h>
#import <CoreText/CoreText.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <sys/stat.h>

NS_ASSUME_NONNULL_BEGIN

@class GAFontProgram, GAGlyphInventory, GAGlyphLabels, NSFont;

FOUNDATION_EXPORT NSArray<UTType *> *GAFontContentTypes(void);
FOUNDATION_EXPORT BOOL GAIsFontContentType(UTType *type);
FOUNDATION_EXPORT BOOL GAFontURLIsFont(NSURL *url);
/// Inspect the directory entry itself, including broken symlinks.
FOUNDATION_EXPORT mode_t GAFontFileItemType(NSURL *url, struct stat * _Nullable status, NSError * _Nullable *error);
FOUNDATION_EXPORT BOOL GAFontFileUnchanged(const struct stat *before, const struct stat *after);
FOUNDATION_EXPORT NSURL * _Nullable GAResolveFontFileReference(NSURL * _Nullable reference,
    NSURL *openedURL, NSError * _Nullable *error);
/// Return the native file error on failure. Stage the copy on the destination volume.
FOUNDATION_EXPORT NSError * _Nullable GACopyFontFile(NSURL * _Nullable reference,
    NSURL *openedURL, NSURL *destination, const struct stat * _Nullable replacing);

FOUNDATION_EXPORT NSNumberFormatter *GANewAxisValueFormatter(void);

@interface GAFontInstance : NSObject
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, copy, readonly) NSDictionary<NSNumber *, NSNumber *> *coordinates;
/// Non-default axes used to compose a custom name, in VF control order.
@property (nonatomic, copy, readonly, nullable) NSArray<NSNumber *> *nameAxes;
@end

/// One component per axis, ordered by nameAxes for custom names and by keys otherwise.
FOUNDATION_EXPORT NSArray<NSArray<NSString *> *> *GAFontAxisLabels(
    NSArray<GAFontInstance *> *instances, NSArray<NSNumber *> *keys);

/// Data common to every coordinate instance of one loaded face.
@interface GAFontFaceData : NSObject
- (instancetype)init NS_UNAVAILABLE;
@property (nonatomic, readonly) GAFontProgram *program;
@property (nonatomic, readonly, nullable) GAGlyphLabels *glyphLabels;
@property (nonatomic, readonly) BOOL hasRightToLeftLanguages;
@property (nonatomic, readonly) NSArray<NSString *> *typesettingLanguageTags;
- (GAGlyphInventory *)glyphInventoryForFont:(CTFontRef)font;
@end

/// One font resource and the named-instance descriptors which resolve to it.
@interface GAFontResource : NSObject
@property (nonatomic, readonly) CTFontDescriptorRef defaultDescriptor;
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, copy, readonly, nullable) NSString *familyName;
/// Family prefix of the display name, or the intact name if it cannot be split.
@property (nonatomic, copy, readonly) NSString *displayFamily;
/// Numeric part of the font version, preserving trailing zeroes.
@property (nonatomic, copy, readonly, nullable) NSString *versionNumber;
/// Whether this VF uses a localized family name unique among the remaining resources.
@property (nonatomic, readonly) BOOL usesFamilyName;
@property (nonatomic, copy, readonly) NSArray<NSDictionary *> *axes;
@property (nonatomic, copy, readonly) NSDictionary<NSNumber *, NSNumber *> *defaultCoordinates;
@property (nonatomic, copy, readonly) NSArray<GAFontInstance *> *instances;
@property (nonatomic, readonly) NSUInteger namedInstanceCount;
+ (nullable NSArray<GAFontResource *> *)resourcesFromDescriptors:(NSArray *)descriptors
                                                       progress:(nullable NSProgress *)progress;
- (nullable GAFontInstance *)instanceAtCoordinates:(NSDictionary<NSNumber *, NSNumber *> *)coordinates;
- (CTFontDescriptorRef)copyDescriptorWithCoordinates:(nullable NSDictionary<NSNumber *, NSNumber *> *)coordinates CF_RETURNS_RETAINED;
/// Rows own the preview font. Only identical initial sizes of the same instance share it.
- (NSFont *)previewFontForInstance:(nullable GAFontInstance *)instance size:(CGFloat)size;
/// Documents opening concurrently share this data until the last one releases it.
- (GAFontFaceData *)faceDataForFont:(CTFontRef)font;
@end

NS_ASSUME_NONNULL_END
