#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@class GAComparisonSample, GAFontBatch, GAFontChoice, GASavedComparison;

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
- (NSUInteger)indexInSamples:(NSArray<GAComparisonSample *> *)samples pinned:(nullable GAComparisonSample *)pin;
- (void)replacePin:(GAComparisonSample *)pin withSample:(GAComparisonSample *)row;
- (void)noteEarlierRows:(NSArray<GAComparisonSample *> *)rows;
@end

/// A request survives an interrupted read. Once ready, every history entry
/// shares the same rows, including repeated occurrences of one font.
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
@property (nonatomic) BOOL recorded;
- (BOOL)failed;
- (void)startOnQueue:(dispatch_queue_t)queue ready:(dispatch_block_t)ready;
- (void)interrupt;
- (void)finish;
@end
NS_ASSUME_NONNULL_END
