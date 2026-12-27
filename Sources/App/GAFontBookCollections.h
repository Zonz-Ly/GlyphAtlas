#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@class GAFontBatch;

@interface GAFontBookCollections : NSObject
+ (NSArray<NSString *> *)collectionNames;
+ (nullable GAFontBatch *)readCollectionNamed:(NSString *)name progress:(nullable NSProgress *)progress;
@end

NS_ASSUME_NONNULL_END
