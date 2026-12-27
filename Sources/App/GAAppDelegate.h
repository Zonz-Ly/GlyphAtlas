#import <AppKit/AppKit.h>

FOUNDATION_EXPORT void GAApplyMenuItemImages(NSMenu *menu);
FOUNDATION_EXPORT NSMenuItem *GAAddVerticalLayoutItem(NSMenu *menu, id target);

@interface GAAppDelegate : NSObject <NSApplicationDelegate>
- (void)newCollection:(id)sender;
- (void)saveCurrentCollection:(id)sender;
- (NSMenu *)viewMenuForContextInView:(NSView *)view;
- (void)addTextAlignmentToMenu:(NSMenu *)menu forView:(NSView *)view;
- (NSMenuItem *)savedTextMenuItemForWindow:(NSWindow *)window;
@end
