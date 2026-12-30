#import "GAGlyphTextLayout.h"
#import "GAInput.h"
#import "GAPreviewColors.h"
#import "GAPreviewZoom.h"

NS_ASSUME_NONNULL_BEGIN

@class GAFontBookCopy, GAPreviewWindowController;
typedef void (^GAPreviewWindowAction)(__kindof GAPreviewWindowController *owner);

/// Actions shared by font and collection windows in the application menus.
@protocol GAWindowContent <GASavedTextTarget, GAInputPasteTarget>
@property (nonatomic, readonly) BOOL hasFonts;
/// A source file can be available before the preview has a usable font instance.
@property (nonatomic, readonly) BOOL canCopyFonts;
- (void)copyFontsToPasteboard;
@property (nonatomic, readonly) BOOL canCopyToFontBook;
- (void)addFilesToCopy:(GAFontBookCopy *)copy;
@property (nonatomic, readonly, getter=isSidebarHidden) BOOL sidebarHidden;
- (void)toggleSidebar;
@property (nonatomic, readonly) BOOL supportsTextLayout;
@property (nonatomic, readonly) BOOL vertical;
- (void)toggleWritingDirection:(nullable id)sender;
/// Menu validation and execution use the same step and limits.
- (BOOL)stepZoom:(GAZoomTarget)target increasing:(BOOL)increasing apply:(BOOL)apply;
- (void)resetZoom;
- (void)saveOpeningSettings;
+ (void)restoreOpeningSettings;
@end

/// Owns the preview state shared by both kinds of window.
@interface GAPreviewWindowController : NSWindowController <NSWindowDelegate, NSToolbarDelegate>
/// A nil source uses the shared defaults. An empty source explicitly follows the system.
- (instancetype)initWithWindow:(NSWindow *)window colors:(nullable GAPreviewColorRepresentation *)colors;
@property (nonatomic, readonly) GAPreviewColors *previewColors;
- (void)applyPreviewColorRepresentation:(GAPreviewColorRepresentation *)representation;
- (void)setPreviewColor:(nullable NSColor *)color forRole:(GAPreviewColorRole)role;
- (void)previewColorsDidChange;
- (void)previewBackgroundDidChange;

/// Save or reset this window type's layout together with the shared palette.
- (void)saveOpeningLayoutForKey:(NSString *)key
                      snapshot:(NSDictionary *(^)(__kindof GAPreviewWindowController *owner))snapshot;
+ (void)restoreOpeningLayoutForKey:(NSString *)key;

/// Size to save as the opening default, including when the window is full screen.
@property (nonatomic, readonly) NSSize windowedSize;
@property (nonatomic, readonly) BOOL fullScreenLayout;
- (void)updateToolbarClearance;

/// AppKit can resize the whole window while the sidebar moves.
@property (nonatomic, readonly) BOOL sidebarTransition;
- (void)beginSidebarTransition;
- (void)finishSidebarTransition:(dispatch_block_t)restoreFocus;
- (void)afterSidebarTransition:(GAPreviewWindowAction)action;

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
