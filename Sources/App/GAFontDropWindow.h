#import <AppKit/AppKit.h>

FOUNDATION_EXPORT NSArray<NSURL *> * _Nonnull GAFontURLsFromPasteboard(NSPasteboard * _Nonnull board);

/// A drop from Finder is one request, even if it contains several files and folders.
@interface GAFontDropWindow : NSWindow <NSDraggingDestination>
@property (nonatomic, copy, nullable) void (^onFontDrop)(NSArray<NSURL *> * _Nonnull urls);
@end
