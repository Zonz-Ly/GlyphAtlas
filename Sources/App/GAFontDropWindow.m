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

static NSURL *GAFontSourceURL(NSURL *url) {
    NSURL *source = GAResolveFontInputURL(url);
    return source && (GAFontURLIsFont(source) || GAIsFontFolder(source)) ? source : nil;
}

BOOL GACanPasteFontURLs(NSPasteboard *board) {
    static NSDictionary *options;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray *sources = [GAFontContentTypes() arrayByAddingObject:UTTypeDirectory];
        options = @{NSPasteboardURLReadingFileURLsOnlyKey: @YES,
                    NSPasteboardURLReadingContentsConformToTypesKey: [sources valueForKey:@"identifier"]};
    });
    if ([board canReadObjectForClasses:@[NSURL.class] options:options]) return YES;
    // An alias alone says nothing about the target's type.
    NSArray *aliases = [board readObjectsForClasses:@[NSURL.class] options:@{
        NSPasteboardURLReadingFileURLsOnlyKey: @YES,
        NSPasteboardURLReadingContentsConformToTypesKey: @[UTTypeAliasFile.identifier]}];
    for (NSURL *url in aliases) if (GAFontSourceURL(url)) return YES;
    return NO;
}

NSArray<NSURL *> *GAFontURLsFromPasteboard(NSPasteboard *board) {
    NSArray *urls = [board readObjectsForClasses:@[NSURL.class]
                                        options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
    NSMutableArray *fonts = [NSMutableArray array];
    for (NSURL *url in urls) {
        NSURL *source = GAFontSourceURL(url);
        if (source) [fonts addObject:source];
    }
    return fonts;
}

@implementation GAFontDropWindow
- (instancetype)initWithContentSize:(NSSize)size draggedTypes:(NSArray<NSPasteboardType> *)types {
    NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
        NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView;
    if ((self = [super initWithContentRect:(NSRect){NSZeroPoint, size} styleMask:style
                                 backing:NSBackingStoreBuffered defer:NO])) {
        [self registerForDraggedTypes:types];
        self.autorecalculatesKeyViewLoop = YES;
        self.titleVisibility = NSWindowTitleHidden;
        self.tabbingMode = NSWindowTabbingModeDisallowed;
    }
    return self;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    // Local rows carry the entire TTC or VF for other apps only. For Finder
    // drags, stop at the first usable URL and collect the full batch on drop.
    if (GAIsLocalComparisonDrag(sender)) return NSDragOperationNone;
    __block BOOL accepted = NO;
    [sender enumerateDraggingItemsWithOptions:0 forView:nil classes:@[NSURL.class]
        searchOptions:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}
        usingBlock:^(NSDraggingItem *item, __unused NSInteger index, BOOL *stop) {
            accepted = GAFontSourceURL(item.item) != nil;
            *stop = accepted;
        }];
    return accepted ? NSDragOperationCopy : NSDragOperationNone;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    if (!self.onFontDrop || GAIsLocalComparisonDrag(sender)) return NO;
    NSArray<NSURL *> *urls = GAFontURLsFromPasteboard(sender.draggingPasteboard);
    if (!urls.count) return NO;
    self.onFontDrop(urls);
    return YES;
}
@end
