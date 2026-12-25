#import "Views/GAInput.h"
#import "Views/GAPreviewColors.h"

NS_ASSUME_NONNULL_BEGIN

/// Actions shared by font and comparison windows in the application menus.
@protocol GAWindowContent <GASavedTextTarget, GAPreviewColorTarget>
@property (nonatomic, readonly, getter=isSidebarHidden) BOOL sidebarHidden;
- (void)toggleSidebar;
- (void)zoomIn;
- (void)zoomOut;
- (void)resetZoom;
- (void)saveOpeningSettings;
+ (void)restoreOpeningSettings;
@end

NS_ASSUME_NONNULL_END
