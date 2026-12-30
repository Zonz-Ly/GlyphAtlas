#import "GACollectionWindowController.h"
#import "GACollectionPreview.h"
#import "SharedUI/GAFontDropWindow.h"

NS_ASSUME_NONNULL_BEGIN

@interface GACollectionPreviewList : GAInputPreviewList <NSGestureRecognizerDelegate>
+ (instancetype)listWithFrame:(NSRect)frame;
@property (nonatomic, weak, nullable) GACollectionSample *repeatDeleteTarget;
@property (nonatomic, weak, nullable) GACollectionWindowController *owner;
- (nullable GACollectionSample *)sampleAtPath:(nullable NSIndexPath *)path;
- (nullable NSIndexPath *)pathForSample:(nullable GACollectionSample *)sample;
- (BOOL)containsPreviewPoint:(NSPoint)windowPoint;
- (void)installListGestures;
- (BOOL)hasTouchPress;
- (nullable NSPasteboardItem *)dragWriterAtPath:(NSIndexPath *)path;
@end

@interface GACollectionFlow : NSCollectionViewFlowLayout
@property (nonatomic, weak, nullable) GACollectionWindowController *owner;
@end

@interface GACollectionClipView : NSClipView
@end

@interface GACollectionWindow : GAFontDropWindow
@end

@interface GACollectionSeparators : NSView
@property (nonatomic, weak, nullable) GACollectionWindowController *owner;
@end

@interface GACollectionToolbarLine : NSView
@property (nonatomic, weak, nullable) GACollectionWindowController *owner;
@end

@interface GACollectionInputEditor : GAGlyphInputEditor
@end

// Private interface between the AppKit views and their window controller.
@interface GACollectionWindowController () <NSUserInterfaceValidations>
@property (nonatomic, copy) NSArray<GACollectionSample *> *displaySamples;
@property (nonatomic, nullable) GACollectionSample *pinnedSample;
@property (nonatomic, nullable) GACollectionSample *comparisonSample;
@property (nonatomic) GACollectionPreviewList *list;
@property (nonatomic) NSCollectionViewFlowLayout *flow;
@property (nonatomic) NSMenu *collectionsMenu;
@property (nonatomic, readonly, nullable) NSToolbarItem *addToolbarItem;
@property (nonatomic, copy) NSString *inputText;
@property (nonatomic) NSUInteger loadDeferrals;
@property (nonatomic, copy, nullable) NSIndexSet *dragSources;
@property (nonatomic, nullable) GACollectionSample *draggedSample;
@property (nonatomic) BOOL dragLeftPin;
@property (nonatomic) NSDragOperation preparedDrop;
@property (nonatomic) NSRect insertionLine;

- (nullable GACollectionInsertion *)dropInsertion;
- (nullable GACollectionInsertion *)insertionAtRow:(NSUInteger)row pasteAfter:(BOOL)pasteAfter;
- (void)insertChoices:(NSArray<GAFontChoice *> *)choices at:(nullable GACollectionInsertion *)gap;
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
- (nullable GACollectionSample *)visibleSelection;
- (void)selectPathForBrowsing:(nullable NSIndexPath *)path;
- (void)openSampleAtPath:(nullable NSIndexPath *)path hit:(nullable GAGlyphLayoutRun *)hit;
- (nullable GACollectionSample *)removeSample:(GACollectionSample *)sample forward:(BOOL)forward;
- (GACollectionPin)pinForSample:(GACollectionSample *)sample;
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
- (BOOL)pasteFontsFromPasteboard:(NSPasteboard *)board at:(nullable GACollectionInsertion *)gap;
- (BOOL)appendTextFromPasteboard:(NSPasteboard *)board;
@end

NS_ASSUME_NONNULL_END
