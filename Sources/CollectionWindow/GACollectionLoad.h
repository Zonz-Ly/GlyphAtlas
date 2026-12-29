#import "GAFontCollection.h"

NS_ASSUME_NONNULL_BEGIN
@class GAFontBatch;

/// A drop targets the following row. Paste After targets the clicked occurrence.
@interface GACollectionInsertion : NSObject
- (nullable instancetype)initAtRow:(NSUInteger)row inDisplay:(NSArray<GACollectionSample *> *)rows
                             pinned:(nullable GACollectionSample *)pin pasteAfter:(BOOL)pasteAfter;
- (void)replacePin:(GACollectionSample *)pin withSample:(GACollectionSample *)row;
@end

/// A read is applied once. Undo records its resulting membership, never the request.
@interface GACollectionLoad : NSObject
- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices savedCollection:(nullable GAFontCollection *)collection
                             at:(nullable GACollectionInsertion *)gap;
- (instancetype)initWithRead:(GAFontBatch * _Nullable (^)(NSProgress *))read
             savedCollection:(nullable GAFontCollection *)collection at:(nullable GACollectionInsertion *)gap
                  completion:(void (^)(GAFontBatch *))completion;
@property (nonatomic, readonly) GACollectionChange change;
@property (nonatomic, readonly, nullable) GAFontCollection *savedCollection;
@property (nonatomic, readonly, nullable) GACollectionInsertion *insertion;
@property (nonatomic, readonly, nullable) NSArray<GACollectionSample *> *samples;
@property (nonatomic) BOOL preservePosition;
/// A successful switch leaves outstanding work attached to its original collection.
@property (nonatomic, strong, nullable) GAFontCollection *destination;
@property (nonatomic, strong, nullable) GAFontCollectionMember *destinationPin;
@property (nonatomic, strong, nullable) GACollectionHistory *pendingReturn;
@property (nonatomic, readonly) BOOL failed;
- (NSArray<GACollectionSample *> *)insertingInto:(NSArray<GACollectionSample *> *)samples
                                        pending:(NSArray<GACollectionLoad *> *)pending
                              currentCollection:(GAFontCollection *)current
                                         pinned:(nullable GAFontCollectionMember *)pin;
- (void)startWithCompletion:(dispatch_block_t)ready;
- (void)cancel;
- (void)finishReportingErrors:(BOOL)report;
@end
NS_ASSUME_NONNULL_END
