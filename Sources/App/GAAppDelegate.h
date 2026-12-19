#import <AppKit/AppKit.h>

FOUNDATION_EXPORT void GAApplyMenuItemImages(NSMenu *menu);
FOUNDATION_EXPORT NSMenuItem *GAAddVerticalLayoutItem(NSMenu *menu, id target);

@interface GAAppDelegate : NSObject <NSApplicationDelegate>
- (NSMenu *)viewMenuForContextInView:(NSView *)view;
- (NSMenuItem *)savedTextMenuItemForWindow:(NSWindow *)window;
@end
