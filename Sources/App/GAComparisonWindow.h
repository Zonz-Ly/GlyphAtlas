#import "GAComparisonWindowController.h"
#import "GAFontDropWindow.h"
#import "Views/GAComparisonPreview.h"

NS_ASSUME_NONNULL_BEGIN

@interface GAComparisonList : GAInputPreviewList <NSGestureRecognizerDelegate>
@property (nonatomic, weak, nullable) GAComparisonSample *repeatDeleteTarget;
@property (nonatomic, weak, nullable) GAComparisonWindowController *owner;
- (nullable GAComparisonSample *)sampleAtPath:(nullable NSIndexPath *)path;
- (BOOL)containsPreviewPoint:(NSPoint)windowPoint;
- (void)installListGestures;
@end

@interface GAComparisonFlow : NSCollectionViewFlowLayout
@property (nonatomic, weak, nullable) GAComparisonWindowController *owner;
@end

@interface GAComparisonClipView : NSClipView
@end

@interface GAComparisonWindow : GAFontDropWindow
@end

@interface GAComparisonSeparators : NSView
@property (nonatomic, weak, nullable) GAComparisonWindowController *owner;
@end

@interface GAComparisonToolbarLine : NSView
@property (nonatomic, weak, nullable) GAComparisonWindowController *owner;
@end

@interface GAComparisonInputEditor : GAGlyphInputEditor
@end

// Private interface between the AppKit views and their window controller.
@interface GAComparisonWindowController () <NSUserInterfaceValidations>
@property (nonatomic, copy) NSArray<GAComparisonSample *> *displaySamples;
@property (nonatomic, strong, nullable) GAComparisonSample *pinnedSample;
@property (nonatomic, strong, nullable) GAComparisonSample *comparisonSample;
@property (nonatomic, strong) GAComparisonList *list;
@property (nonatomic, strong) NSCollectionViewFlowLayout *flow;
@property (nonatomic, strong) NSMenu *collectionsMenu;
@property (nonatomic, readonly, nullable) NSToolbarItem *addToolbarItem;
@property (nonatomic, copy) NSString *inputText;
@property (nonatomic) NSUInteger loadDeferrals;
@property (nonatomic, copy, nullable) NSIndexSet *dragSources;
@property (nonatomic, strong, nullable) GAComparisonSample *draggedSample;
@property (nonatomic) BOOL dragLeftPin;
@property (nonatomic) NSDragOperation preparedDrop;
@property (nonatomic) NSRect insertionLine;

- (nullable GAComparisonInsertion *)dropInsertion;
- (nullable GAComparisonInsertion *)insertionAtRow:(NSUInteger)row pasteAfter:(BOOL)pasteAfter;
- (void)insertChoices:(NSArray<GAFontChoice *> *)choices at:(nullable GAComparisonInsertion *)gap;
- (void)noteBrowsing;
- (void)noteScrollFromOrigin:(NSPoint)origin;

- (void)beginRowDrag:(NSIndexPath *)path;
- (BOOL)updateDragSourceForShift;
- (NSDragOperation)updateLocalDrag:(id<NSDraggingInfo>)info;
- (void)restoreDragPreview;
- (void)scrollOverPinAtLocation:(NSPoint)location;
- (void)updateInsertionLine:(nullable id<NSDraggingInfo>)info;
- (void)prepareLanding:(id<NSDraggingInfo>)info;

- (BOOL)prepareItemSizeForViewport:(NSSize)viewport;
- (void)updateItemSizeForViewport:(NSSize)viewport;
- (nullable NSIndexPath *)previewAtPoint:(NSPoint)point sourceIndex:(NSUInteger * _Nullable)sourceIndex;
- (nullable GAComparisonSample *)visibleSelection;
- (void)selectPathForBrowsing:(nullable NSIndexPath *)path;
- (void)openSampleAtPath:(nullable NSIndexPath *)path hit:(nullable GAGlyphLayoutRun *)hit;
- (nullable GAComparisonSample *)removeSample:(GAComparisonSample *)sample forward:(BOOL)forward;
- (GAComparisonPin)pinForSample:(GAComparisonSample *)sample;
- (void)pinSample:(NSMenuItem *)item;
- (void)compareAtPoint:(NSPoint)point;
- (void)endComparison;
- (NSRect)visibleContent;
- (NSRect)viewport;
- (BOOL)scrollForEvent:(NSEvent *)event fromPreview:(BOOL)preview;
- (NSUInteger)oppositeIndex:(NSUInteger)index;

- (BOOL)focusList;
- (void)delete:(nullable id)sender;
- (NSUInteger)latestSwitchIndex;
- (void)resumeFontLoads;
- (BOOL)canPasteIncludingText:(BOOL)includeText;
- (BOOL)pasteFontsFromPasteboard:(NSPasteboard *)board at:(nullable GAComparisonInsertion *)gap;
- (BOOL)appendTextFromPasteboard:(NSPasteboard *)board;
@end

NS_ASSUME_NONNULL_END
