#import "GAFontResource.h"

NS_ASSUME_NONNULL_BEGIN
@class NSFontCollection;

FOUNDATION_EXPORT BOOL GAIsFontFolder(NSURL *url);
/// Resolve Finder aliases without prompting or mounting a volume. Other URLs are unchanged.
FOUNDATION_EXPORT NSURL * _Nullable GAResolveFontInputURL(NSURL *url);

/// A file, collection member and, for variable fonts, a fixed set of coordinates.
@interface GAFontChoice : NSObject
- (instancetype)initWithURL:(NSURL *)url reference:(nullable NSURL *)fileReference
                   resource:(GAFontResource *)resource instance:(nullable GAFontInstance *)instance;
@property (nonatomic, readonly) NSURL *url;
/// Resolve moves while preserving the original path for working links and unavailable files.
@property (nonatomic, readonly) NSURL *currentURL;
@property (nonatomic, readonly, nullable) NSURL *fileReference;
@property (nonatomic, readonly) GAFontResource *resource;
@property (nonatomic, readonly, nullable) GAFontInstance *instance;
@property (nonatomic, readonly) NSString *title;
@property (nonatomic, readonly) NSDictionary *reference;
- (CTFontDescriptorRef)copyDescriptor CF_RETURNS_RETAINED;
@end

typedef NS_ENUM(NSInteger, GAFontBatchFailure) {
    GAFontBatchNoFailure,
    GAFontBatchSingleFileFailure,
    GAFontBatchEmptyFolder,
    GAFontBatchLoadFailure,
};

@interface GAFontBatch : NSObject
@property (nonatomic, readonly) NSArray<GAFontChoice *> *choices;
/// The single requested file or folder, after resolving a Finder alias.
@property (nonatomic, readonly, nullable) NSURL *sourceURL;
@property (nonatomic, readonly) GAFontBatchFailure failure;
@property (nonatomic, readonly) BOOL compare;
+ (nullable instancetype)readURLs:(NSArray<NSURL *> *)urls progress:(nullable NSProgress *)progress;
+ (nullable instancetype)restoreReferences:(NSArray<NSDictionary *> *)references progress:(nullable NSProgress *)progress;
/// Resolve only the members matched by Font Book, in system order.
+ (nullable instancetype)readCollection:(NSFontCollection *)collection progress:(nullable NSProgress *)progress;
@end

NS_ASSUME_NONNULL_END
