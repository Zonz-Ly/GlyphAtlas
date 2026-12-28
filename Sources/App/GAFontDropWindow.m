#import "GAFontDropWindow.h"
#import "Font/GAFontBatch.h"
#import "Views/GAAppKit.h"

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

@implementation GAFontDropWindow {
    NSUInteger _creationOrder;
}

- (instancetype)initWithContentSize:(NSSize)size draggedTypes:(NSArray<NSPasteboardType> *)types {
    NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
        NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView;
    if ((self = [super initWithContentRect:(NSRect){NSZeroPoint, size} styleMask:style
                                 backing:NSBackingStoreBuffered defer:NO])) {
        static NSUInteger sequence;
        _creationOrder = ++sequence;
        [self registerForDraggedTypes:types];
        self.restorable = NO;
        self.autorecalculatesKeyViewLoop = YES;
        self.titleVisibility = NSWindowTitleHidden;
        self.tabbingMode = NSWindowTabbingModeDisallowed;
    }
    return self;
}

// AppKit's front-to-back order changes on activation. Both window types keep their creation order.
- (NSWindow *)latestWindowOnScreen:(NSScreen *)screen {
    GAFontDropWindow *latest = nil;
    for (GAFontDropWindow *window in NSApp.windows) {
        if (window == self || ![window isKindOfClass:GAFontDropWindow.class]) continue;
        if (latest && window->_creationOrder <= latest->_creationOrder) continue;
        if (!window.isVisible || window.miniaturized || (window.styleMask & NSWindowStyleMaskFullScreen)) continue;
        if ([window.screen isEqual:screen]) latest = window;
    }
    return latest;
}

- (void)placeOnScreen:(NSScreen *)screen duplicating:(NSWindow *)source {
    const CGFloat offset = 24;
    screen = screen ?: NSScreen.mainScreen;
    NSWindow *previous = source ?: [self latestWindowOnScreen:screen];
    if (!previous) [self center];
    NSRect frame = self.frame;
    if (previous) {
        frame.origin.x = NSMinX(previous.frame) + offset;
        frame.origin.y = NSMaxY(previous.frame) - offset - NSHeight(frame);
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
    if (!NSEqualRects(frame, self.frame)) [self setFrame:frame display:NO];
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
