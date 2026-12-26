#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@class GAComparisonMember, GAComparisonSample, GAFontBatch, GAFontChoice, GASavedComparison;

typedef NS_ENUM(NSInteger, GAComparisonChange) {
    GAComparisonAddFonts,
    GAComparisonRemoveFont,
    GAComparisonUnpin,
    GAComparisonMoveFont,
    GAComparisonPlacePin,
    GAComparisonCopyFont,
    GAComparisonSwitchList,
};

/// A drop targets the following row. Paste After targets the clicked occurrence.
@interface GAComparisonInsertion : NSObject
- (nullable instancetype)initAtRow:(NSUInteger)row inDisplay:(NSArray<GAComparisonSample *> *)rows
                             pinned:(nullable GAComparisonSample *)pin pasteAfter:(BOOL)pasteAfter;
- (void)replacePin:(GAComparisonSample *)pin withSample:(GAComparisonSample *)row;
@end

/// A read is applied once. Undo records its resulting membership, never the request.
@interface GAComparisonLoad : NSObject
- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices savedList:(nullable GASavedComparison *)list
                             at:(nullable GAComparisonInsertion *)gap;
- (instancetype)initWithRead:(GAFontBatch * _Nullable (^)(NSProgress *))read
                   savedList:(nullable GASavedComparison *)list at:(nullable GAComparisonInsertion *)gap
                  completion:(void (^)(GAFontBatch *))completion;
@property (nonatomic, readonly) GAComparisonChange change;
@property (nonatomic, readonly, nullable) GASavedComparison *savedList;
@property (nonatomic, readonly, nullable) GAComparisonInsertion *insertion;
@property (nonatomic, readonly, nullable) NSArray<GAComparisonSample *> *samples;
@property (nonatomic) BOOL preservePosition;
/// A successful switch leaves outstanding work attached to its original list.
@property (nonatomic, strong, nullable) GASavedComparison *destination;
@property (nonatomic, strong, nullable) GAComparisonMember *destinationPin;
@property (nonatomic, readonly) BOOL failed;
- (NSArray<GAComparisonSample *> *)insertingInto:(NSArray<GAComparisonSample *> *)samples
                                         pinned:(nullable GAComparisonMember *)pin
                                        pending:(NSArray<GAComparisonLoad *> *)pending;
- (void)startWithCompletion:(dispatch_block_t)ready;
- (void)cancel;
- (void)finishReportingErrors:(BOOL)report;
@end
NS_ASSUME_NONNULL_END
