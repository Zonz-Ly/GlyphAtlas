#import "GAFontDropWindow.h"
#import "Font/GAFontBatch.h"

@implementation GAFontDropWindow
- (instancetype)initWithContentRect:(NSRect)rect styleMask:(NSWindowStyleMask)style
                           backing:(NSBackingStoreType)backing defer:(BOOL)flag {
    if ((self = [super initWithContentRect:rect styleMask:style backing:backing defer:flag]))
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    return self;
}

- (NSArray<NSURL *> *)fontURLsFromPasteboard:(NSPasteboard *)board {
    NSArray *urls = [board readObjectsForClasses:@[NSURL.class]
                                        options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
    NSMutableArray *fonts = [NSMutableArray array];
    for (NSURL *url in urls) {
        if (GAFontURLIsFont(url) || GAIsFontFolder(url)) [fonts addObject:url];
    }
    return fonts;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return [self fontURLsFromPasteboard:sender.draggingPasteboard].count ? NSDragOperationCopy : NSDragOperationNone;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray<NSURL *> *urls = [self fontURLsFromPasteboard:sender.draggingPasteboard];
    if (!urls.count || !self.onFontDrop) return NO;
    self.onFontDrop(urls);
    return YES;
}
@end
