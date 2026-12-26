#import "Views/GAInput.h"
#import "Views/GAPreviewColors.h"

NS_ASSUME_NONNULL_BEGIN

/// Actions shared by font and comparison windows in the application menus.
@protocol GAWindowContent <GASavedTextTarget, GAPreviewColorTarget>
@property (nonatomic, readonly, getter=isSidebarHidden) BOOL sidebarHidden;
@property (nonatomic) NSTextAlignment textAlignment;
@property (nonatomic) BOOL underlined;
@property (nonatomic) BOOL struckThrough;
@property (nonatomic) BOOL outlined;
- (void)toggleSidebar;
- (void)zoomIn;
- (void)zoomOut;
- (void)resetZoom;
- (void)saveOpeningSettings;
+ (void)restoreOpeningSettings;
@end

NS_ASSUME_NONNULL_END
