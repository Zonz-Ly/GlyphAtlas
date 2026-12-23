#import "GAFontResource.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT BOOL GAIsFontFolder(NSURL *url);
/// Shortest suffix that identifies each file among the supplied paths.
FOUNDATION_EXPORT NSDictionary<NSString *, NSString *> *GAFontPathLabels(NSSet<NSString *> *paths);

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

@interface GAFontBatch : NSObject
@property (nonatomic, readonly) NSArray<GAFontChoice *> *choices;
@property (nonatomic, readonly) NSArray<NSString *> *failures;
/// Entries in failures that were fully scanned but contained no supported fonts.
@property (nonatomic, readonly) NSIndexSet *emptyFolderIndexes;
@property (nonatomic, readonly) BOOL compare;
+ (nullable instancetype)readURLs:(NSArray<NSURL *> *)urls progress:(nullable NSProgress *)progress;
+ (nullable instancetype)restoreReferences:(NSArray<NSDictionary *> *)references progress:(nullable NSProgress *)progress;
@end

NS_ASSUME_NONNULL_END
