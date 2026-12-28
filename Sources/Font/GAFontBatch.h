#import "GAFontResource.h"

NS_ASSUME_NONNULL_BEGIN
@class NSFontCollection;

/// Accept dropped or pasted fonts and folders, resolving Finder aliases first.
FOUNDATION_EXPORT NSURL * _Nullable GAFontSourceURL(NSURL *url);

/// A file, collection member and, for variable fonts, a fixed set of coordinates.
@interface GAFontChoice : NSObject
- (instancetype)initWithURL:(NSURL *)url reference:(nullable NSURL *)fileReference
                   resource:(GAFontResource *)resource instance:(nullable GAFontInstance *)instance;
@property (nonatomic, readonly) NSURL *url;
/// Follow moves and preserve working links. A lost file reference has no current destination.
@property (nonatomic, readonly, nullable) NSURL *trackedURL;
/// Previews and saved collections also keep a path for unavailable files.
@property (nonatomic, readonly) NSURL *currentURL;
/// Share resolutions for one batch without merging distinct working symlinks.
- (NSURL *)currentURLUsingCache:(NSMutableDictionary *)locations;
@property (nonatomic, readonly, nullable) NSURL *fileReference;
@property (nonatomic, readonly) GAFontResource *resource;
@property (nonatomic, readonly, nullable) GAFontInstance *instance;
@property (nonatomic, readonly) NSString *title;
@property (nonatomic, readonly) NSDictionary *reference;
- (CTFontDescriptorRef)copyDescriptor CF_RETURNS_RETAINED;
@end

/// Index choices by the complete file, face and variation reference.
FOUNDATION_EXPORT NSMutableDictionary<NSDictionary *, GAFontChoice *> *GAFontChoiceIndex(void);

typedef NS_ENUM(NSInteger, GAFontBatchFailure) {
    GAFontBatchNoFailure,
    GAFontBatchSingleFileFailure,
    GAFontBatchEmptyFolder,
    GAFontBatchLoadFailure,
};

@interface GAFontBatch : NSObject
@property (nonatomic, readonly) NSArray<GAFontChoice *> *choices;
/// Original number of requested occurrences when restoring a collection.
@property (nonatomic, readonly) NSUInteger referenceCount;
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
