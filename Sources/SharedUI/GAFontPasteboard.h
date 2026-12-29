#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

@class GAFontChoice;

/// Local rows carry the source file for drops into other apps.
FOUNDATION_EXPORT NSPasteboardType const GACollectionDragType;

NS_INLINE BOOL GAIsLocalCollectionDrag(id<NSDraggingInfo> info) {
    return info.draggingSource && [info.draggingPasteboard.types containsObject:GACollectionDragType];
}

FOUNDATION_EXPORT BOOL GACanPasteFontURLs(NSPasteboard *board);
FOUNDATION_EXPORT NSArray<NSURL *> *GAFontURLsFromPasteboard(NSPasteboard *board);

/// Copies keep every occurrence in the app and expose one item per file to Finder.
FOUNDATION_EXPORT BOOL GACopyFontChoice(GAFontChoice * _Nullable choice);
FOUNDATION_EXPORT BOOL GACopyFontChoices(NSArray<GAFontChoice *> *choices);
FOUNDATION_EXPORT NSArray<GAFontChoice *> * _Nullable GAChoicesOnPasteboard(NSPasteboard *board);
FOUNDATION_EXPORT NSPasteboardItem * _Nullable GAFontFileItem(GAFontChoice *choice, BOOL includeName);

NS_ASSUME_NONNULL_END
