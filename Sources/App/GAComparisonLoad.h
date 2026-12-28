#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@class GAFontCollectionMember, GAComparisonSample, GAFontBatch, GAFontChoice, GAFontCollection, GAComparisonHistory;

typedef NS_ENUM(NSInteger, GAComparisonChange) {
    GAComparisonAddFonts,
    GAComparisonRemoveFont,
    GAComparisonUnpin,
    GAComparisonMoveFont,
    GAComparisonPlacePin,
    GAComparisonCopyFont,
    GAComparisonSwitchCollection,
};

/// A drop targets the following row. Paste After targets the clicked occurrence.
@interface GAComparisonInsertion : NSObject
- (nullable instancetype)initAtRow:(NSUInteger)row inDisplay:(NSArray<GAComparisonSample *> *)rows
                             pinned:(nullable GAComparisonSample *)pin pasteAfter:(BOOL)pasteAfter;
- (void)replacePin:(GAComparisonSample *)pin withSample:(GAComparisonSample *)row;
@end

/// A read is applied once. Undo records its resulting membership, never the request.
@interface GAComparisonLoad : NSObject
- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices savedCollection:(nullable GAFontCollection *)collection
                             at:(nullable GAComparisonInsertion *)gap;
- (instancetype)initWithRead:(GAFontBatch * _Nullable (^)(NSProgress *))read
             savedCollection:(nullable GAFontCollection *)collection at:(nullable GAComparisonInsertion *)gap
                  completion:(void (^)(GAFontBatch *))completion;
@property (nonatomic, readonly) GAComparisonChange change;
@property (nonatomic, readonly, nullable) GAFontCollection *savedCollection;
@property (nonatomic, readonly, nullable) GAComparisonInsertion *insertion;
@property (nonatomic, readonly, nullable) NSArray<GAComparisonSample *> *samples;
@property (nonatomic) BOOL preservePosition;
/// A successful switch leaves outstanding work attached to its original collection.
@property (nonatomic, strong, nullable) GAFontCollection *destination;
@property (nonatomic, strong, nullable) GAFontCollectionMember *destinationPin;
@property (nonatomic, strong, nullable) GAComparisonHistory *pendingReturn;
@property (nonatomic, readonly) BOOL failed;
- (NSArray<GAComparisonSample *> *)insertingInto:(NSArray<GAComparisonSample *> *)samples
                                        pending:(NSArray<GAComparisonLoad *> *)pending
                              currentCollection:(GAFontCollection *)current
                                         pinned:(nullable GAFontCollectionMember *)pin;
- (void)startWithCompletion:(dispatch_block_t)ready;
- (void)cancel;
- (void)finishReportingErrors:(BOOL)report;
@end
NS_ASSUME_NONNULL_END
