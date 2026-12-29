#import <AppKit/AppKit.h>

/// A drop from Finder is one request, even if it contains several files and folders.
@interface GAFontDropWindow : NSWindow <NSDraggingDestination>
- (nonnull instancetype)initWithContentSize:(NSSize)size
                              draggedTypes:(NSArray<NSPasteboardType> * _Nonnull)types;
/// Place the sized window after the last one created on this display, or after its original for ⌘D.
- (void)placeOnScreen:(nullable NSScreen *)screen duplicating:(nullable NSWindow *)source;
@property (nonatomic, copy, nullable) void (^onFontDrop)(NSArray<NSURL *> * _Nonnull urls);
@end
