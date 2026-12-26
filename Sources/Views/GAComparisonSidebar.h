#import "GAInputSidebarController.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, GAComparisonListAction) {
    GAListSwitch, GAListOpenWindow, GAListRename, GAListDuplicate, GAListDelete
};

@interface GAComparisonSidebar : GAInputSidebarController
@property (nonatomic, weak) id<NSSearchFieldDelegate> inputDelegate;
@property (nonatomic, copy) void (^renameList)(NSString *name, NSString *newName);
@property (nonatomic, readonly, nullable) NSString *selectedName;
@property (nonatomic, readonly) BOOL selectedCollection;
- (void)beginRenaming:(NSString *)name;
- (BOOL)commitRenamingForSave;
- (void)navigateForward:(BOOL)forward toEdge:(BOOL)edge;
@property (nonatomic, copy) void (^performAction)(GAComparisonListAction action, NSString *name);
@property (nonatomic, copy) void (^openCollection)(NSString *name, BOOL separate);
- (void)reloadNames:(NSArray<NSString *> *)names counts:(NSArray<NSNumber *> *)counts;
- (void)reloadCollectionNames:(NSArray<NSString *> *)names counts:(NSArray<NSNumber *> *)counts;
- (void)selectName:(nullable NSString *)name collection:(BOOL)collection
        editedName:(nullable NSString *)editedName editedCollection:(BOOL)editedCollection;
@end

NS_ASSUME_NONNULL_END
