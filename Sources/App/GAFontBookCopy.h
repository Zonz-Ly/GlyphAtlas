#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// One snapshot of the original files, in comparison list order.
@interface GAFontBookCopy : NSObject
- (instancetype)initWithDirectory:(NSURL *)directory allUsers:(BOOL)allUsers;
- (void)addFile:(NSURL *)url reference:(nullable NSURL *)reference;
- (void)beginForWindow:(NSWindow *)window completion:(dispatch_block_t)completion;
- (void)cancel;
@end

NS_ASSUME_NONNULL_END
