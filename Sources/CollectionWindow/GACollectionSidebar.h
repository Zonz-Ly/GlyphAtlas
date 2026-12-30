#import "SharedUI/GAInputSidebarController.h"

NS_ASSUME_NONNULL_BEGIN

@class GAFontCollection;

typedef NS_ENUM(NSInteger, GACollectionAction) {
    GACollectionSwitch, GACollectionOpenWindow, GACollectionRename, GACollectionDuplicate, GACollectionDelete
};

@protocol GACollectionSidebarDelegate <NSSearchFieldDelegate>
- (void)syncSidebarSelection;
@end

@interface GACollectionSidebar : GAInputSidebarController
@property (nonatomic, weak) id<GACollectionSidebarDelegate> delegate;
@property (nonatomic, copy) GAFontCollection * _Nullable (^collectionNamed)(NSString *name);
@property (nonatomic, copy) void (^renameCollection)(NSString *name, NSString *newName);
@property (nonatomic, readonly, nullable) NSString *selectedName;
@property (nonatomic, readonly, nullable) NSString *renamingName;
@property (nonatomic, readonly) BOOL namingNewCollection;
- (void)beginRenaming:(NSString *)name;
- (void)beginSavingWithName:(NSString *)name count:(NSUInteger)count
                completion:(void (^)(NSString * _Nullable name))completion;
- (BOOL)commitRenamingForSave;
- (void)navigateForward:(BOOL)forward toEdge:(BOOL)edge;
@property (nonatomic, copy) void (^performAction)(GACollectionAction action, NSString *name);
- (void)reloadNames:(NSArray<NSString *> *)names counts:(NSArray<NSNumber *> *)counts;
- (void)selectName:(nullable NSString *)name;
@end

NS_ASSUME_NONNULL_END
