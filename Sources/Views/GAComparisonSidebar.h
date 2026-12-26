#import "GAInputSidebarController.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, GAComparisonListAction) {
    GAListSwitch, GAListOpenWindow, GAListRename, GAListDuplicate, GAListDelete
};

@interface GAComparisonSidebar : GAInputSidebarController
@property (nonatomic, weak) id<NSSearchFieldDelegate> inputDelegate;
@property (nonatomic, copy) void (^renameList)(NSString *name, NSString *newName);
@property (nonatomic, readonly, nullable) NSString *selectedName;
@property (nonatomic, readonly, nullable) NSString *renamingName;
@property (nonatomic, readonly) BOOL namingNewList;
- (void)beginRenaming:(NSString *)name;
- (void)beginSavingWithName:(NSString *)name count:(NSUInteger)count
                completion:(void (^)(NSString * _Nullable name))completion;
- (BOOL)commitRenamingForSave;
- (void)navigateForward:(BOOL)forward toEdge:(BOOL)edge;
@property (nonatomic, copy) void (^performAction)(GAComparisonListAction action, NSString *name);
- (void)reloadNames:(NSArray<NSString *> *)names counts:(NSArray<NSNumber *> *)counts;
- (void)selectName:(nullable NSString *)name editedName:(nullable NSString *)editedName;
@end

NS_ASSUME_NONNULL_END
