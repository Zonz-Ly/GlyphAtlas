#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Shared by open windows and their undo histories. Once removal is observed,
/// the object retains its last title and releases its descriptors.
@interface GAFontBookCollection : NSObject
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, copy, readonly, nullable) NSArray<NSFontDescriptor *> *descriptors;
@end

@interface GAFontBookCollections : NSObject
- (instancetype)initWithUpdate:(dispatch_block_t)update;
@property (nonatomic, copy, readonly, nullable) NSArray<NSString *> *names;
@property (nonatomic, copy, readonly, nullable) NSArray<NSNumber *> *counts;
- (nullable GAFontBookCollection *)collectionNamed:(NSString *)name;
@end

NS_ASSUME_NONNULL_END
