#import <AppKit/AppKit.h>

FOUNDATION_EXPORT BOOL GACanCascadeFromWindow(NSWindow * _Nonnull window, NSScreen * _Nullable screen);
FOUNDATION_EXPORT void GAPlaceFontWindow(NSWindow * _Nonnull window, NSScreen * _Nullable screen,
                                         NSWindow * _Nullable previous, NSRectEdge edge);
FOUNDATION_EXPORT BOOL GACanPasteFontURLs(NSPasteboard * _Nonnull board);
FOUNDATION_EXPORT NSArray<NSURL *> * _Nonnull GAFontURLsFromPasteboard(NSPasteboard * _Nonnull board);

/// A drop from Finder is one request, even if it contains several files and folders.
@interface GAFontDropWindow : NSWindow <NSDraggingDestination>
- (nonnull instancetype)initWithContentSize:(NSSize)size
                              draggedTypes:(NSArray<NSPasteboardType> * _Nonnull)types;
@property (nonatomic, copy, nullable) void (^onFontDrop)(NSArray<NSURL *> * _Nonnull urls);
@end
