#import <AppKit/AppKit.h>

@class GAFontChoice, GAFontWindowController;

@interface GAContextViewMenu : NSMenu
@property (nonatomic, weak) NSView *contextView;
@end

@interface GAAppDelegate : NSObject <NSApplicationDelegate>
- (void)openCollectionFromFontWindow:(GAFontWindowController *)source addingFonts:(NSArray<GAFontChoice *> *)fonts;
- (void)newCollection:(id)sender;
- (void)saveCurrentCollection:(id)sender;
- (NSMenu *)viewMenuForContextInView:(NSView *)view;
- (void)finishCollectionContextMenu:(GAContextViewMenu *)menu;
- (void)updateMenuImages:(NSMenu *)menu;
- (NSMenuItem *)savedTextMenuItemForWindow:(NSWindow *)window;
@end
