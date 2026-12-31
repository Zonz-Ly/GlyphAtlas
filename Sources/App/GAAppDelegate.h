#import <AppKit/AppKit.h>

@interface GAContextViewMenu : NSMenu
@property (nonatomic, weak) NSView *contextView;
@end

@interface GAAppDelegate : NSObject <NSApplicationDelegate>
- (void)newCollection:(id)sender;
- (void)saveCurrentCollection:(id)sender;
- (NSMenu *)viewMenuForContextInView:(NSView *)view;
- (void)finishCollectionContextMenu:(GAContextViewMenu *)menu;
- (NSMenuItem *)savedTextMenuItemForWindow:(NSWindow *)window;
@end
