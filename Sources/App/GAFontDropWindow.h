#import <AppKit/AppKit.h>

/// A drop from Finder is one request, even if it contains several files and folders.
@interface GAFontDropWindow : NSWindow <NSDraggingDestination>
@property (nonatomic, copy, nullable) void (^onFontDrop)(NSArray<NSURL *> * _Nonnull urls);
@end
