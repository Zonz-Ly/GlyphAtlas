#import <AppKit/AppKit.h>
#import "Font/GAFontBatch.h"

NS_ASSUME_NONNULL_BEGIN

/// Copies keep every occurrence in the app and expose one item per file to Finder.
FOUNDATION_EXPORT BOOL GACopyComparisonChoice(GAFontChoice * _Nullable choice);
FOUNDATION_EXPORT BOOL GACopyComparisonChoices(NSArray<GAFontChoice *> *choices);
FOUNDATION_EXPORT NSArray<GAFontChoice *> * _Nullable GAChoicesOnPasteboard(NSPasteboard *board);
FOUNDATION_EXPORT NSPasteboardItem * _Nullable GAComparisonFileItem(GAFontChoice *choice, BOOL includeName);

NS_ASSUME_NONNULL_END
