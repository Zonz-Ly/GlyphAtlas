#import <Foundation/Foundation.h>
#import "GAComparisonHistory.h"
#import "GAComparisonLoad.h"

NS_ASSUME_NONNULL_BEGIN
@class GAComparisonWindowController, GAComparisonMember;

/// One live identity per saved list, shared by windows, in-flight reads and history.
/// Closing the last user releases the cached fonts. Deleting retires this identity.
@interface GASavedComparison : NSObject
- (instancetype)initWithSamples:(NSArray<GAComparisonSample *> *)samples;
- (void)nameTemporaryList:(NSString *)name snapshot:(NSDictionary *)snapshot;
- (instancetype)initWithName:(NSString *)name snapshot:(NSDictionary *)snapshot;
@property (nonatomic, copy, readonly, nullable) NSString *name;
@property (nonatomic, copy, readonly) NSDictionary *snapshot;
@property (nonatomic, readonly, getter=isEmpty) BOOL empty;
@property (nonatomic, readonly, getter=isDeleted) BOOL deleted;
@property (nonatomic, readonly) GAComparisonHistory *history;
@property (nonatomic, readonly) NSHashTable<GAComparisonWindowController *> *windows;
@property (nonatomic, copy, nullable) void (^persist)(GASavedComparison *list);
@property (nonatomic, readonly, nullable) GAComparisonMember *savedPin;
@property (nonatomic, readonly, nullable) NSArray<GAComparisonMember *> *members;
- (void)renameTo:(NSString *)name numbered:(BOOL)numbered;
- (void)detach;
- (void)loadIfNeeded:(NSArray<GAComparisonSample *> *)samples;
- (void)recordChange:(GAComparisonChange)change action:(NSString *)action inWindow:(nullable GAComparisonWindowController *)owner;
- (void)commitRows:(NSArray<GAComparisonSample *> *)samples from:(GAComparisonWindowController *)owner adopting:(BOOL)adopt;
- (void)savePreview:(NSDictionary *)preview pin:(nullable GAComparisonMember *)pin
               from:(GAComparisonWindowController *)owner;
- (void)updateImport:(NSDictionary *)snapshot choices:(NSArray<GAFontChoice *> *)choices;
@property (nonatomic, readonly, nullable) NSString *importSource;
- (void)forgetImport;
@end

NS_ASSUME_NONNULL_END
