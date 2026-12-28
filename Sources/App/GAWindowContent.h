#import "Views/GAGlyphTextLayout.h"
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

/// Both previews follow the destination layout throughout a full-screen transition.
@interface GAPreviewWindowController : NSWindowController <NSWindowDelegate>
/// Size to save as the opening default, including when the window is full screen.
@property (nonatomic, readonly) NSSize windowedSize;
@property (nonatomic, readonly) BOOL fullScreenLayout;
- (void)updateToolbarClearance;

@property (nonatomic) NSTextAlignment textAlignment;
@property (nonatomic) GATextDecorations textDecorations;
/// Interactive changes refresh the preview once. Bulk loads defer to the caller's layout.
- (void)textStyleDidChange;
/// Load all attributes together, before the subclass lays out the text.
- (void)loadTextStyle:(nullable NSDictionary *)settings defaults:(nullable NSDictionary *)defaults;
- (NSMutableDictionary *)textSettingsForVertical:(BOOL)vertical;
@end

/// Direction is needed before creating a collection window and before rotating its rows.
FOUNDATION_EXPORT BOOL GAPreviewVertical(NSDictionary * _Nullable settings, NSDictionary * _Nullable defaults);

typedef GAPreviewWindowController<GAWindowContent> GAContentWindowController;

NS_ASSUME_NONNULL_END
