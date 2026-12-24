#import "GAFontDropWindow.h"
#import "Font/GAFontBatch.h"
#import "Views/GAAppKit.h"

BOOL GACanCascadeFromWindow(NSWindow *window, NSScreen *screen) {
    return window.isVisible && !window.miniaturized && !(window.styleMask & NSWindowStyleMaskFullScreen) &&
           (!screen || [window.screen isEqual:screen]);
}

void GAPlaceFontWindow(NSWindow *window, NSScreen *screen, NSWindow *previous, NSRectEdge edge) {
    const CGFloat offset = 24;
    NSRect frame = window.frame;
    if (previous) {
        // Comparisons align their top edges. Font windows align their bottom edges.
        frame.origin.x = NSMinX(previous.frame) + offset;
        frame.origin.y = (edge == NSMaxYEdge ? NSMaxY(previous.frame) - NSHeight(frame)
                                             : NSMinY(previous.frame)) - offset;
    }
    NSRect area = screen ? screen.visibleFrame : NSZeroRect;
    if (!NSIsEmptyRect(area) && !NSContainsRect(area, frame)) {
        frame.size.width = MIN(NSWidth(frame), NSWidth(area));
        frame.size.height = MIN(NSHeight(frame), NSHeight(area));
        if (previous) {
            frame.origin.x = MIN(NSMinX(area) + offset, NSMaxX(area) - NSWidth(frame));
            frame.origin.y = MAX(NSMinY(area), NSMaxY(area) - offset - NSHeight(frame));
        } else {
            // AppKit may have centered the first window on a different display.
            frame.origin.x = floor(NSMidX(area) - NSWidth(frame) / 2);
            frame.origin.y = floor(NSMidY(area) - NSHeight(frame) / 2);
        }
    }
    if (!NSEqualRects(frame, window.frame)) [window setFrame:frame display:NO];
}

NSArray<NSURL *> *GAFontURLsFromPasteboard(NSPasteboard *board) {
    NSArray *urls = [board readObjectsForClasses:@[NSURL.class]
                                        options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
    NSMutableArray *fonts = [NSMutableArray array];
    for (NSURL *url in urls) {
        if (GAFontURLIsFont(url) || GAIsFontFolder(url)) [fonts addObject:url];
    }
    return fonts;
}

// Local comparison rows have their own destinations. Never reimport the entire
// TTC or VF from the file URL supplied for other applications.
static NSArray<NSURL *> *GAFontURLsFromDrop(id<NSDraggingInfo> sender) {
    return GAIsLocalComparisonDrag(sender) ? @[] : GAFontURLsFromPasteboard(sender.draggingPasteboard);
}

@implementation GAFontDropWindow
- (instancetype)initWithContentRect:(NSRect)rect styleMask:(NSWindowStyleMask)style
                           backing:(NSBackingStoreType)backing defer:(BOOL)flag {
    if ((self = [super initWithContentRect:rect styleMask:style backing:backing defer:flag]))
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    return self;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return GAFontURLsFromDrop(sender).count ? NSDragOperationCopy : NSDragOperationNone;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray<NSURL *> *urls = GAFontURLsFromDrop(sender);
    if (!urls.count || !self.onFontDrop) return NO;
    self.onFontDrop(urls);
    return YES;
}
@end
