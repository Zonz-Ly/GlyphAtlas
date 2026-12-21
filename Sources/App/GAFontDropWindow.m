#import "GAFontDropWindow.h"
#import "Font/GAFontBatch.h"

NSArray<NSURL *> *GAFontURLsFromPasteboard(NSPasteboard *board) {
    NSArray *urls = [board readObjectsForClasses:@[NSURL.class]
                                        options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
    NSMutableArray *fonts = [NSMutableArray array];
    for (NSURL *url in urls) {
        if (GAFontURLIsFont(url) || GAIsFontFolder(url)) [fonts addObject:url];
    }
    return fonts;
}

@implementation GAFontDropWindow
- (instancetype)initWithContentRect:(NSRect)rect styleMask:(NSWindowStyleMask)style
                           backing:(NSBackingStoreType)backing defer:(BOOL)flag {
    if ((self = [super initWithContentRect:rect styleMask:style backing:backing defer:flag]))
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    return self;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return GAFontURLsFromPasteboard(sender.draggingPasteboard).count ? NSDragOperationCopy : NSDragOperationNone;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray<NSURL *> *urls = GAFontURLsFromPasteboard(sender.draggingPasteboard);
    if (!urls.count || !self.onFontDrop) return NO;
    self.onFontDrop(urls);
    return YES;
}
@end
