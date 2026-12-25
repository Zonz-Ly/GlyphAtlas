#import "GAComparisonWindowController.h"
#import "GAFontBookCopy.h"
#import "GAFontDropWindow.h"
#import "GAAppDelegate.h"
#import "Views/GAComparisonPreview.h"
#import "Views/GAAppKit.h"
#import "Views/GABoundingBoxView.h"
#import "Views/GAGlyphInteraction.h"
#import "Views/GAGlyphList.h"
#import "Views/GAScrollSupport.h"
#import <QuartzCore/QuartzCore.h>

static NSPasteboardType const GAComparisonCopyType = @"com.zonz.GlyphAtlas.comparison-choice";
static NSString *const GAComparisonAdd = @"GAComparisonAdd";
static NSString *const GAComparisonInput = @"GAComparisonInput";
static NSString *const GAComparisonDefaults = @"GAComparisonDefaults";
static const CGFloat GADefaultPreviewDepth = 72;

typedef struct {
    CGFloat position; // Fractional row in reading order.
    CGFloat fraction; // Leading edge, center or trailing edge of the scrolling area.
} GAComparisonAnchor;

typedef NS_ENUM(NSInteger, GAComparisonChange) {
    GAComparisonAddFonts,
    GAComparisonRemoveFont,
    GAComparisonUnpin,
    GAComparisonMoveFont,
    GAComparisonPlacePin,
    GAComparisonCopyFont,
    GAComparisonSwitchList,
};

static CGFloat GAComparisonDepth(CGFloat depth) {
    return GAClampTextZoom(depth, GADefaultPreviewDepth);
}

@interface GAComparisonList : NSCollectionView <NSGestureRecognizerDelegate>
@property (nonatomic, strong) NSEvent *mouseDownEvent;
@property (nonatomic, weak) GAComparisonSample *mouseSample;
@property (nonatomic, weak) GAComparisonSample *touchSample;
@property (nonatomic, weak) GAComparisonSample *repeatDeleteTarget;
@property (nonatomic) unsigned short repeatDeleteKey;
@property (nonatomic) BOOL touchingBlank;
@property (nonatomic) NSPoint touchStart;
@property (nonatomic, strong) NSMenu *pressMenu;
@property (nonatomic) BOOL slidingInMenu;
@property (nonatomic, weak) GAComparisonWindowController *owner;
- (GAComparisonSample *)sampleAtPath:(NSIndexPath *)path;
- (BOOL)containsPreviewPoint:(NSPoint)windowPoint;
@end

static BOOL GAIsComparisonTransfer(id<NSDraggingInfo> info, NSWindow *destination) {
    NSView *source = info.draggingSource;
    return [source isKindOfClass:GAComparisonList.class] && source.window != destination;
}

// A drop targets the following row. Paste After targets the clicked occurrence.
@interface GAComparisonInsertion : NSObject
@property (nonatomic, strong) GAComparisonSample *following;
@property (nonatomic, strong) GAComparisonSample *preceding;
@property (nonatomic, strong) NSMutableOrderedSet<GAComparisonSample *> *earlierRows;
@property (nonatomic) BOOL pasteAfter;
- (NSUInteger)indexInSamples:(NSArray<GAComparisonSample *> *)samples pinned:(GAComparisonSample *)pin;
@end
@implementation GAComparisonInsertion
- (NSUInteger)indexInSamples:(NSArray<GAComparisonSample *> *)samples pinned:(GAComparisonSample *)pin {
    if (self.pasteAfter && self.preceding) {
        NSUInteger index;
        if (self.preceding == pin) {
            // The pin heads the display regardless of its slot in the saved order.
            index = samples.firstObject == pin ? 1 : 0;
        } else {
            index = [samples indexOfObjectIdenticalTo:self.preceding];
            if (index != NSNotFound) index++;
        }
        if (index != NSNotFound) {
            // Skip only earlier results that are still adjacent to the clicked row.
            while (index < samples.count && [self.earlierRows containsObject:samples[index]]) index++;
            return index;
        }
    }
    NSUInteger next = self.following ? [samples indexOfObjectIdenticalTo:self.following] : NSNotFound;
    if (next != NSNotFound) return next;
    // The following row and the tail of an earlier batch may both have been removed.
    for (GAComparisonSample *row in self.earlierRows.reverseObjectEnumerator) {
        NSUInteger prior = [samples indexOfObjectIdenticalTo:row];
        if (prior != NSNotFound) return prior + 1;
    }
    NSUInteger prior = self.preceding ? [samples indexOfObjectIdenticalTo:self.preceding] : NSNotFound;
    return prior != NSNotFound ? prior + 1 : samples.count;
}
@end

@implementation GASavedComparison
- (instancetype)initWithName:(NSString *)name snapshot:(NSDictionary *)snapshot {
    if ((self = [super init])) {
        _name = name.copy;
        _snapshot = snapshot.copy;
    }
    return self;
}
- (BOOL)isEmpty { return [self.snapshot[@"fonts"] count] == 0; }
- (void)renameTo:(NSString *)name {
    _name = name.copy;
    if (_snapshot[@"numberedTitle"]) {
        NSMutableDictionary *snapshot = _snapshot.mutableCopy;
        [snapshot removeObjectForKey:@"numberedTitle"];
        _snapshot = snapshot.copy;
    }
}
@end

// A request survives an interrupted read. Once ready, every history entry
// shares the same rows, including repeated occurrences of one font.
@interface GAComparisonLoad : NSObject
@property (nonatomic) GAComparisonChange change;
@property (nonatomic, strong) GASavedComparison *savedList;
@property (nonatomic, strong) GAComparisonInsertion *insertion;
@property (nonatomic, copy) GAFontBatch *(^read)(NSProgress *);
@property (nonatomic, strong) NSProgress *progress;
@property (nonatomic, strong) GAFontBatch *batch;
@property (nonatomic, copy) NSArray<GAComparisonSample *> *samples;
@property (nonatomic, copy) void (^completion)(GAFontBatch *);
@property (nonatomic) BOOL preservePosition;
@property (nonatomic) BOOL recorded;
- (BOOL)failed;
- (void)interrupt;
@end
@implementation GAComparisonLoad
// Zero restored rows are successful only for a deliberately empty saved list.
- (BOOL)failed { return self.samples && !self.samples.count && !self.savedList.empty; }
- (void)interrupt {
    [_progress cancel];
    _progress = nil;
}
@end

@interface GAComparisonWindowController () <NSWindowDelegate, NSToolbarDelegate,
    NSSearchFieldDelegate, NSCollectionViewDelegate, NSCollectionViewDataSource, NSUserInterfaceValidations>
@property (nonatomic, strong) NSMutableArray<GAComparisonSample *> *samples;
@property (nonatomic, strong) NSArray<GAComparisonSample *> *displaySamples;
@property (nonatomic, strong) GAComparisonSample *pinnedSample;
@property (nonatomic, strong) NSNumber *positionBeforePin;
@property (nonatomic, copy) NSString *sourceName;
@property (nonatomic, copy) NSString *duplicateTitle;
@property (nonatomic, copy) NSArray<GAComparisonSample *> *baseline;
@property (nonatomic, strong) GAComparisonSample *comparisonSample;
@property (nonatomic) NSUInteger comparisonIndex;
@property (nonatomic, strong) GAComparisonList *list;
@property (nonatomic, strong) GAPreviewColors *previewColors;
@property (nonatomic, strong) GAGlyphPreviewScrollView *scroll;
@property (nonatomic, strong) NSLayoutConstraint *pinnedScrollTop;
@property (nonatomic, strong) NSCollectionViewFlowLayout *flow;
@property (nonatomic, strong) NSTextField *input;
@property (nonatomic, strong) GAGlyphInputField *toolbarInput;
@property (nonatomic, strong) NSSplitViewController *split;
@property (nonatomic, strong) GAComparisonSidebar *sidebar;
@property (nonatomic) CGFloat sidebarWidth;
@property (nonatomic) BOOL sidebarTransition;

@property (nonatomic, strong) GAGlyphInputEditor *inputEditor;
@property (nonatomic, strong) NSLayoutConstraint *inputWidthLimit;
@property (nonatomic, strong) NSMenu *listsMenu;
@property (nonatomic, strong) GAComparisonTextView *measure;
@property (nonatomic) BOOL sizingOpeningBatch;
@property (nonatomic, copy) NSString *inputText;
@property (nonatomic) CGFloat depth;
@property (nonatomic) NSSize maximumItemSize;
@property (nonatomic) CGFloat pointSize;
@property (nonatomic) BOOL vertical;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, GAComparisonFit *> *fits;
@property (nonatomic, strong) GAComparisonFit *currentFit;
@property (nonatomic, strong) GAComparisonFit *otherDirectionFit;
@property (nonatomic, copy) void (^pendingPosition)(GAComparisonWindowController *);
@property (nonatomic, weak) GAComparisonSample *pendingSelection;
@property (nonatomic, strong) dispatch_queue_t fontReadQueue;
@property (nonatomic, strong) NSMutableArray<GAComparisonLoad *> *loads;
@property (nonatomic, weak) GAComparisonLoad *pendingSwitch;
@property (nonatomic, weak) GAComparisonLoad *appliedSwitch;
@property (nonatomic) NSUInteger loadDeferrals;
@property (nonatomic, copy) NSIndexSet *dragSources;
@property (nonatomic, strong) GAComparisonSample *draggedSample;
@property (nonatomic) BOOL dragLeftPin;
@property (nonatomic) NSDragOperation preparedDrop;
@property (nonatomic, copy) NSIndexSet *dragSlots;
@property (nonatomic, strong) NSMutableArray<GAComparisonSample *> *dragPreview;
@property (nonatomic) NSPoint dragLocation;
@property (nonatomic) CGFloat dragStartPosition;
@property (nonatomic) CFTimeInterval lastPinScroll;
@property (nonatomic) NSRect insertionLine;
@property (nonatomic, strong) GAComparisonSample *dropBefore;
@property (nonatomic, strong) NSMapTable<CALayer *, CABasicAnimation *> *pendingLandings;
- (GAComparisonInsertion *)dropInsertion;
- (nullable GAComparisonInsertion *)insertionAtRow:(NSUInteger)row pasteAfter:(BOOL)pasteAfter;
- (void)insertChoices:(NSArray<GAFontChoice *> *)choices at:(nullable GAComparisonInsertion *)gap;
- (void)noteBrowsing;
- (void)noteScrollFromOrigin:(NSPoint)origin;
- (void)beginRowDrag:(NSIndexPath *)path;
- (BOOL)updateDragSourceForShift;
- (NSDragOperation)updateLocalDrag:(id<NSDraggingInfo>)info;
- (void)restoreDragPreview;
- (void)scrollOverPinAtLocation:(NSPoint)location;
- (void)updateInsertionLine:(id<NSDraggingInfo>)info;
- (void)prepareLanding:(id<NSDraggingInfo>)info;
- (void)updateItemSizeForViewport:(NSSize)viewport;
- (NSIndexPath *)previewAtPoint:(NSPoint)point sourceIndex:(NSUInteger *)sourceIndex;
- (GAComparisonSample *)visibleSelection;
- (void)selectPathForBrowsing:(nullable NSIndexPath *)path;
- (void)openSampleAtPath:(NSIndexPath *)path hit:(GAGlyphLayoutRun *)hit;
- (GAComparisonSample *)removeSample:(GAComparisonSample *)sample forward:(BOOL)forward;
- (GAComparisonPin)pinForSample:(GAComparisonSample *)sample;
- (void)pinSample:(NSMenuItem *)item;
- (void)compareAtPoint:(NSPoint)point;
- (void)endComparison;
- (NSRect)visibleContent;
- (NSRect)viewport;
- (BOOL)scrollForEvent:(NSEvent *)event fromPreview:(BOOL)preview;
- (NSUInteger)oppositeIndex:(NSUInteger)index;
- (nullable GAGlyphInputEditor *)focusInputEditor;
- (NSUInteger)latestSwitchIndex;
- (CGFloat)currentSidebarWidth;
- (void)syncSidebarSelection;
- (void)resumeFontLoads;
- (BOOL)canPasteFontsFromPasteboard:(NSPasteboard *)board;
- (BOOL)pasteFontsFromPasteboard:(NSPasteboard *)board at:(nullable GAComparisonInsertion *)gap;
- (BOOL)appendTextFromPasteboard:(NSPasteboard *)board;
- (void)paste:(id)sender;
@end

// Keep the reference a real collection item, so it shares the text, zoom,
// keyboard and context-menu paths of every other sample.
@interface GAComparisonFlow : NSCollectionViewFlowLayout
@property (nonatomic, weak) GAComparisonWindowController *owner;
@end

@implementation GAComparisonFlow
- (BOOL)shouldInvalidateLayoutForBoundsChange:(NSRect)bounds {
    return self.owner.pinnedSample || [super shouldInvalidateLayoutForBoundsChange:bounds];
}

- (NSCollectionViewLayoutAttributes *)layoutAttributesForItemAtIndexPath:(NSIndexPath *)path {
    NSCollectionViewLayoutAttributes *item = [super layoutAttributesForItemAtIndexPath:path];
    GAComparisonWindowController *owner = self.owner;
    if (!item || !owner.pinnedSample || [owner oppositeIndex:path.item] != 0) return item;
    item = item.copy;
    NSRect frame = item.frame, visible = owner.visibleContent;
    if (owner.vertical) frame.origin.x = NSMaxX(visible) - frame.size.width;
    else frame.origin.y = NSMinY(visible);
    item.frame = frame;
    item.zIndex = 1;
    return item;
}

- (NSArray *)layoutAttributesForElementsInRect:(NSRect)rect {
    NSArray *items = [super layoutAttributesForElementsInRect:rect];
    if (!self.owner.pinnedSample) return items;
    NSIndexPath *path = [NSIndexPath indexPathForItem:[self.owner oppositeIndex:0] inSection:0];
    NSCollectionViewLayoutAttributes *pin = [self layoutAttributesForItemAtIndexPath:path];
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:items.count + 1];
    for (NSCollectionViewLayoutAttributes *item in items)
        if (![item.indexPath isEqual:path]) [result addObject:item];
    if (pin && NSIntersectsRect(pin.frame, rect)) [result addObject:pin];
    return result;
}
@end

@interface GAComparisonClipView : NSClipView
@end

@implementation GAComparisonClipView
- (void)setFrameSize:(NSSize)size {
    GAComparisonList *list = self.documentView;
    if (!list || NSEqualSizes(size, self.frame.size)) { [super setFrameSize:size]; return; }
    GAPreserveScrollPosition(self.enclosingScrollView, ^{
        // Fit the cross axis before AppKit validates it, then reflow at the new size.
        NSCollectionViewFlowLayout *flow = (id)list.collectionViewLayout;
        NSSize item = flow.itemSize;
        NSEdgeInsets insets = self.contentInsets;
        if (list.owner.vertical) item.height = MAX(1, floor(size.height - insets.top - insets.bottom));
        else item.width = MAX(1, floor(size.width - insets.left - insets.right));
        if (!NSEqualSizes(item, flow.itemSize)) flow.itemSize = item;
        [super setFrameSize:size];
        [list.owner updateItemSizeForViewport:size];
    });
}
@end

@interface GAComparisonWindow : GAFontDropWindow
@property (nonatomic) BOOL receivingCopy;
@end

@implementation GAComparisonWindow
- (NSDragOperation)textDropOperation:(id<NSDraggingInfo>)sender {
    // Finder also supplies names as strings. Never turn an unsupported file
    // or a comparison row into preview text.
    NSArray *types = sender.draggingPasteboard.types;
    if (![types containsObject:NSPasteboardTypeString] || [types containsObject:NSPasteboardTypeFileURL] ||
        [types containsObject:GAComparisonDragType] || !(sender.draggingSourceOperationMask & NSDragOperationCopy))
        return NSDragOperationNone;
    GAComparisonWindowController *owner = (id)self.windowController;
    return [owner.list containsPreviewPoint:sender.draggingLocation] ? NSDragOperationCopy : NSDragOperationNone;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if (!GAIsComparisonTransfer(sender, self) && [super draggingEntered:sender] != NSDragOperationCopy)
        return [self textDropOperation:sender];
    // Keep the destination stable through the drop, even without an insertion line.
    if (!self.receivingCopy) {
        self.receivingCopy = YES;
        GAComparisonWindowController *owner = (id)self.windowController;
        owner.loadDeferrals++;
    }
    return [self draggingUpdated:sender];
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    if (!self.receivingCopy) return [self textDropOperation:sender];
    if (GAIsComparisonTransfer(sender, self))
        [[(GAComparisonList *)sender.draggingSource owner] updateDragSourceForShift];
    GAComparisonWindowController *owner = (id)self.windowController;
    if (owner.latestSwitchIndex == NSNotFound) {
        [owner scrollOverPinAtLocation:sender.draggingLocation];
        [owner updateInsertionLine:sender];
    } else {
        // As with Paste, the old list cannot supply a position in the new one.
        [owner updateInsertionLine:nil];
    }
    return NSDragOperationCopy;
}

- (void)draggingExited:(id<NSDraggingInfo>)sender {
    if (!self.receivingCopy) return;
    self.receivingCopy = NO;
    GAComparisonWindowController *owner = (id)self.windowController;
    [owner updateInsertionLine:nil];
    [owner resumeFontLoads];
}

- (void)draggingEnded:(id<NSDraggingInfo>)sender {
    [self draggingExited:sender];
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSDragOperation operation = [self draggingUpdated:sender];
    if (!self.receivingCopy) {
        GAComparisonWindowController *owner = (id)self.windowController;
        return operation == NSDragOperationCopy && [owner appendTextFromPasteboard:sender.draggingPasteboard];
    }
    BOOL accepted;
    if (GAIsComparisonTransfer(sender, self)) {
        GAComparisonWindowController *owner = (id)self.windowController;
        GAFontChoice *choice = [(GAComparisonList *)sender.draggingSource owner].draggedSample.choice;
        accepted = choice != nil;
        if (choice) [owner insertChoices:@[choice] at:owner.dropInsertion];
    } else {
        accepted = [super performDragOperation:sender];
    }
    [self draggingExited:sender];
    return accepted;
}

- (void)sendEvent:(NSEvent *)event {
    GAComparisonWindowController *owner = (id)self.windowController;
    // As in the font window, route navigation before the focused view handles it.
    // Both the preview input and the inline name editor keep native editing keys.
    if (event.type == NSEventTypeKeyDown && !owner.sidebarHidden && ![self.firstResponder isKindOfClass:NSText.class]) {
        if (GAIsGlyphNavigationKey(event, NO)) {
            [owner.sidebar navigateForward:event.keyCode == 125
                                   toEdge:GAModifiersAre(event.modifierFlags, NSEventModifierFlagCommand)];
            return;
        }
        if (self.firstResponder != owner.list && [owner scrollForEvent:event fromPreview:NO]) return;
    }
    if (event.type == NSEventTypeLeftMouseDown || event.type == NSEventTypeRightMouseDown)
        [owner endComparison];
    if (GAEventIsContextClick(event)) {
        // Toolbar ancestors can consume a context click before it reaches the segment.
        NSView *add = nil;
        for (NSToolbarItem *item in self.toolbar.items)
            if ([item.itemIdentifier isEqual:GAComparisonAdd]) { add = item.view; break; }
        if (add.window == self && [add hitTest:[add.superview convertPoint:event.locationInWindow fromView:nil]]) {
            [NSMenu popUpContextMenu:owner.sidebarHidden ? owner.listsMenu : add.menu withEvent:event forView:add];
            return;
        }
        GAComparisonList *list = owner.list;
        if ([list containsPreviewPoint:event.locationInWindow]) {
            [NSMenu popUpContextMenu:[list menuForEvent:event] withEvent:event forView:list];
            return;
        }
    } else if (event.type == NSEventTypeLeftMouseDown && event.clickCount == 2) {
        // Resolve the clicked row before collection selection or drag tracking consumes the event.
        GAComparisonList *list = owner.list;
        NSPoint point = [list convertPoint:event.locationInWindow fromView:nil];
        NSUInteger sourceIndex;
        NSIndexPath *path = [owner previewAtPoint:point sourceIndex:&sourceIndex];
        if (path) {
            GAGlyphLayoutRun *hit = nil;
            if (sourceIndex != NSNotFound) {
                GAComparisonItem *item = (id)[list itemAtIndexPath:path];
                hit = [item glyphAtSourceIndex:sourceIndex text:owner.inputText];
            }
            [self makeFirstResponder:list];
            [owner openSampleAtPath:path hit:hit];
            return;
        }
    }
    [super sendEvent:event];
}
@end

// Draw separators behind the rows so they stay put during reordering.
@interface GAComparisonSeparators : NSView
@property (nonatomic, weak) GAComparisonWindowController *owner;
@end

@implementation GAComparisonSeparators
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    BOOL vertical = self.owner.vertical;
    CGFloat pixel = 1.0 / MAX(1, self.window.backingScaleFactor);
    NSInteger first = [self.owner oppositeIndex:0];
    [self.owner.previewColors.comparisonSeparatorColor setFill];
    for (NSCollectionViewLayoutAttributes *item in [self.owner.flow layoutAttributesForElementsInRect:dirtyRect]) {
        if (item.indexPath.item == first) {
            if (self.owner.pinnedSample) continue; // The pinned row draws its own trailing edge.
            GADrawComparisonSeparator(item.frame, vertical, YES, pixel);
        }
        GADrawComparisonSeparator(item.frame, vertical, NO, pixel);
    }
    if (!NSIsEmptyRect(self.owner.insertionLine)) {
        [NSColor.controlAccentColor setFill];
        NSRectFill(self.owner.insertionLine);
    }
}
@end

// Preserve exact instances and repeated rows even after the source window closes.
static NSArray<GAFontChoice *> *GACopiedChoices;
static NSInteger GACopiedChoicesChangeCount;

static NSPasteboardItem *GAComparisonFileItem(GAFontChoice *choice, BOOL includeName) {
    NSPasteboardItem *item = [NSPasteboardItem new];
    // A missing source must never expose a different file at the old path.
    NSError *error = nil;
    NSURL *file = GAResolveFontFileReference(choice.fileReference, choice.url, &error);
    if (file) {
        if (![item setString:file.absoluteString forType:NSPasteboardTypeFileURL]) return nil;
        if (includeName && ![item setString:file.lastPathComponent forType:NSPasteboardTypeString]) return nil;
    }
    return item;
}

static BOOL GACopyComparisonChoices(NSArray<GAFontChoice *> *choices) {
    if (!choices.count) return NO;
    // Finder needs one item per available file, in first-occurrence order.
    NSMutableSet<NSURL *> *files = [NSMutableSet set];
    NSMutableArray<NSPasteboardItem *> *items = [NSMutableArray array];
    for (GAFontChoice *choice in choices) {
        NSURL *reference = choice.fileReference;
        if (!reference || [files containsObject:reference]) continue;
        [files addObject:reference];
        NSPasteboardItem *item = GAComparisonFileItem(choice, YES);
        if (!item) return NO;
        if (item.types.count) [items addObject:item];
    }
    // Attach the private marker to a file when possible, never an extra Finder item.
    if (!items.count) [items addObject:[NSPasteboardItem new]];
    if (![items.firstObject setData:NSData.data forType:GAComparisonCopyType]) return NO;
    NSPasteboard *board = NSPasteboard.generalPasteboard;
    [board prepareForNewContentsWithOptions:NSPasteboardContentsCurrentHostOnly];
    GACopiedChoices = [board writeObjects:items] ? choices.copy : nil;
    GACopiedChoicesChangeCount = board.changeCount;
    return GACopiedChoices != nil;
}

BOOL GACopyComparisonChoice(GAFontChoice *choice) {
    return choice && GACopyComparisonChoices(@[choice]);
}

static NSArray<GAFontChoice *> *GAChoicesOnPasteboard(NSPasteboard *board) {
    if (GACopiedChoices && board.changeCount != GACopiedChoicesChangeCount) GACopiedChoices = nil;
    return GACopiedChoices;
}

// Limit font paste to this field editor. Text and IME composition stay native.
@interface GAComparisonInputEditor : GAGlyphInputEditor
@end

@implementation GAComparisonInputEditor
- (GAComparisonWindowController *)fontPasteTarget {
    return self.hasMarkedText ? nil : (GAComparisonWindowController *)self.window.windowController;
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(paste:) &&
        [self.fontPasteTarget canPasteFontsFromPasteboard:NSPasteboard.generalPasteboard]) return YES;
    return [super validateMenuItem:item];
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    if (item.action == @selector(paste:) &&
        [self.fontPasteTarget canPasteFontsFromPasteboard:NSPasteboard.generalPasteboard]) return YES;
    return [super validateUserInterfaceItem:item];
}

- (void)paste:(id)sender {
    if (![self.fontPasteTarget pasteFontsFromPasteboard:NSPasteboard.generalPasteboard at:nil]) [super paste:sender];
}
@end

@implementation GAComparisonList
- (BOOL)acceptsFirstResponder { return YES; }

- (GAComparisonSample *)sampleAtPath:(NSIndexPath *)path {
    return path ? self.owner.displaySamples[[self.owner oppositeIndex:path.item]] : nil;
}

- (BOOL)containsPreviewPoint:(NSPoint)windowPoint {
    // The clip still covers the blank area when the document is short or empty.
    NSClipView *clip = self.enclosingScrollView.contentView;
    return (!self.owner.sidebarHidden || NSPointInRect(windowPoint, self.window.contentLayoutRect)) &&
        NSPointInRect([clip convertPoint:windowPoint fromView:nil], clip.bounds);
}

- (void)installListGestures {
    NSClickGestureRecognizer *click = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(clickRow:)];
    GAWindowDragPressRecognizer *press = [[GAWindowDragPressRecognizer alloc] initWithTarget:self action:@selector(holdMouse:)];
    for (NSGestureRecognizer *gesture in @[click, press]) {
        gesture.allowedTouchTypes = 0;
        gesture.delaysPrimaryMouseButtonEvents = NO;
        gesture.delegate = self;
        [self addGestureRecognizer:gesture];
    }
    if (@available(macOS 27.0, *)) {
        GAGlyphPressRecognizer *touch = [[GAGlyphPressRecognizer alloc] initWithTarget:self action:@selector(holdRow:)];
        touch.glyphView = self;
        touch.buttonMask = 0;
        touch.allowedTouchTypes = NSTouchTypeMaskDirect;
        touch.cancellableByScrollGesture = YES;
        touch.delegate = self;
        // As in the main preview, leave AppKit's tap emulation on the document.
        [self.superview addGestureRecognizer:touch];
    }
}

- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldAttemptToRecognizeWithEvent:(NSEvent *)event {
    if (event.type != NSEventTypeLeftMouseDown) return YES;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    if ([gesture isKindOfClass:NSClickGestureRecognizer.class]) return NSPointInRect(point, self.owner.visibleContent);
    return [self.owner previewAtPoint:point sourceIndex:NULL] != nil;
}

- (void)clickRow:(NSClickGestureRecognizer *)click {
    NSPoint point = [self convertPoint:self.mouseDownEvent.locationInWindow fromView:nil];
    NSIndexPath *path = [self.owner previewAtPoint:point sourceIndex:NULL];
    [self.owner selectPathForBrowsing:path];
}

- (void)holdMouse:(NSPressGestureRecognizer *)press {
    if (press.state != NSGestureRecognizerStateBegan) return;
    [self dragSample:self.mouseSample atWindowPoint:self.mouseDownEvent.locationInWindow press:press];
}

- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldReceiveTouch:(NSTouch *)touch {
    self.touchStart = [touch locationInView:nil];
    if (![self containsPreviewPoint:self.touchStart]) return NO;
    NSIndexPath *path = [self.owner previewAtPoint:[touch locationInView:self] sourceIndex:NULL];
    self.touchSample = [self sampleAtPath:path];
    self.touchingBlank = path == nil;
    return YES;
}

- (void)holdRow:(NSPressGestureRecognizer *)press API_AVAILABLE(macos(27.0)) {
    if (press.state == NSGestureRecognizerStateBegan) {
        NSPoint point = [self convertPoint:self.touchStart fromView:nil];
        NSIndexPath *path = [self.owner previewAtPoint:point sourceIndex:NULL];
        if (self.touchingBlank != (path == nil) || self.touchSample != [self sampleAtPath:path]) return;
        [self.owner endComparison];
        self.slidingInMenu = NO;
        NSMenu *menu = [self menuAtPoint:point];
        self.pressMenu = menu;
        // Finish delivering Began before entering the menu's tracking loop.
        [NSRunLoop.mainRunLoop performInModes:@[NSDefaultRunLoopMode, NSEventTrackingRunLoopMode] block:^{
            if (self.pressMenu != menu) return;
            [menu popUpMenuPositioningItem:nil atLocation:point inView:self];
            if (self.pressMenu == menu) self.pressMenu = nil;
        }];
        return;
    }
    NSMenu *menu = self.pressMenu;
    if (!menu) return;
    if (press.state == NSGestureRecognizerStateCancelled) {
        [self dismissPressMenu];
        return;
    }
    if (press.state == NSGestureRecognizerStateEnded) {
        if (!self.slidingInMenu) return; // A stationary lift leaves the menu open.
        NSMenuItem *item = menu.highlightedItem;
        [self dismissPressMenu];
        if (item.enabled) [menu performActionForItemAtIndex:[menu indexOfItem:item]];
        return;
    }
    if (press.state != NSGestureRecognizerStateChanged) return;
    NSPoint point = [press locationInView:nil];
    NSPoint screen = [self.window convertPointToScreen:point];
    if (!self.slidingInMenu) {
        if (MAX(fabs(point.x - self.touchStart.x), fabs(point.y - self.touchStart.y)) < press.allowableMovement) return;
        // Use the actual menu bounds after AppKit has adjusted for screen edges.
        if (!NSPointInRect(screen, menu.accessibilityFrame)) {
            [self dismissPressMenu];
            if (self.touchSample) [self dragSample:self.touchSample atWindowPoint:self.touchStart press:press];
            return;
        }
        self.slidingInMenu = YES;
    }
    // The original touch still belongs to the press recognizer.
    NSMenuItem *hit = nil;
    for (NSMenuItem *item in menu.itemArray) {
        if (item.enabled && !item.isSeparatorItem && NSPointInRect(screen, item.accessibilityFrame)) {
            hit = item;
            break;
        }
    }
    if (hit != menu.highlightedItem) {
        menu.highlightedItem.accessibilitySelected = NO;
        hit.accessibilitySelected = YES;
    }
}

- (void)dismissPressMenu {
    NSMenu *menu = self.pressMenu;
    self.pressMenu = nil;
    [menu cancelTrackingWithoutAnimation];
}

- (void)dragSample:(GAComparisonSample *)sample atWindowPoint:(NSPoint)point press:(NSPressGestureRecognizer *)press {
    // A completed import can move or replace the row during the hold.
    NSIndexPath *path = [self.owner previewAtPoint:[self convertPoint:point fromView:nil] sourceIndex:NULL];
    if (!sample || sample != [self sampleAtPath:path] || self.owner.dragSources) return;
    NSCollectionViewItem *row = [self itemAtIndexPath:path];
    if (!row || !GAEndInputEditingOutsideWindow(self.window)) return;
    [self.window makeFirstResponder:self];
    // Space can start a comparison during the hold. Snapshot the row being dragged.
    [self.owner endComparison];
    if (sample == self.owner.pinnedSample) [self.owner noteBrowsing];
    else [self.owner selectPathForBrowsing:path];
    // A row drag offers the file, but no plain text for an input field to insert.
    NSPasteboardItem *writer = GAComparisonFileItem(sample.choice, NO);
    if (![writer setString:@(path.item).stringValue forType:GAComparisonDragType]) return;
    NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:writer];
    item.draggingFrame = [row.view convertRect:row.view.bounds toView:self];
    NSArray *components = row.draggingImageComponents;
    item.imageComponentsProvider = ^{ return components; };
    NSDraggingSession *session;
    if (@available(macOS 27.0, *))
        session = [self beginDraggingSessionWithItems:@[item] gesture:press source:self];
    else
        session = [self beginDraggingSessionWithItems:@[item] event:self.mouseDownEvent source:self];
    if (session) [self.owner beginRowDrag:path];
}

- (void)mouseDown:(NSEvent *)event {
    self.mouseDownEvent = event;
    if (!GAEndInputEditingOutsideWindow(self.window)) return;
    [self.window makeFirstResponder:self];
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    NSIndexPath *path = [self.owner previewAtPoint:point sourceIndex:NULL];
    self.mouseSample = [self sampleAtPath:path];
    if (self.mouseSample) return;
    // Blank space has no long press to hand off to window dragging.
    [self.window performWindowDragWithEvent:event];
}

// Keep AppKit's collection drag tracking for local operations. A row from
// another window uses the same insertion boundary as a Finder drop.
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if (GAIsComparisonTransfer(sender, self.window)) return [(GAComparisonWindow *)self.window draggingEntered:sender];
    return [super draggingEntered:sender];
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    if (GAIsComparisonTransfer(sender, self.window)) return [(GAComparisonWindow *)self.window draggingUpdated:sender];
    if (sender.draggingSource == self && self.owner.dragLeftPin)
        [self.owner scrollOverPinAtLocation:sender.draggingLocation];
    return [super draggingUpdated:sender];
}

- (BOOL)autoscroll:(NSEvent *)event {
    if (self.owner.dragSources && !self.owner.dragLeftPin) return NO;
    if ([(GAComparisonWindow *)self.window receivingCopy] && self.owner.latestSwitchIndex != NSNotFound) return NO;
    return [super autoscroll:event];
}

- (void)draggingExited:(id<NSDraggingInfo>)sender {
    if (GAIsComparisonTransfer(sender, self.window)) {
        [(GAComparisonWindow *)self.window draggingExited:sender];
        return;
    }
    [super draggingExited:sender];
    [self.owner restoreDragPreview];
    [self.owner updateInsertionLine:nil];
}

- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender {
    if (GAIsComparisonTransfer(sender, self.window)) return YES;
    if (sender.draggingSource != self) return [super prepareForDragOperation:sender];
    // Sample Shift at mouse-up, before AppKit begins its landing callbacks.
    self.owner.preparedDrop = [self.owner updateLocalDrag:sender];
    if (self.owner.preparedDrop == NSDragOperationNone) return NO;
    [self.owner prepareLanding:sender];
    if ([super prepareForDragOperation:sender]) return YES;
    self.owner.preparedDrop = NSDragOperationNone;
    [self.owner restoreDragPreview];
    return NO;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    if (GAIsComparisonTransfer(sender, self.window)) return [(GAComparisonWindow *)self.window performDragOperation:sender];
    return [super performDragOperation:sender];
}

- (void)draggingEnded:(id<NSDraggingInfo>)sender {
    if (GAIsComparisonTransfer(sender, self.window)) [(GAComparisonWindow *)self.window draggingEnded:sender];
    else if ([NSCollectionView instancesRespondToSelector:_cmd]) [super draggingEnded:sender];
}

- (void)keyDown:(NSEvent *)event {
    if (event.keyCode == 49 && GAModifiersAre(event.modifierFlags, 0)) {
        if (!event.isARepeat)
            [self.owner compareAtPoint:[self convertPoint:self.window.mouseLocationOutsideOfEventStream fromView:nil]];
        return;
    }
    if ([self.owner scrollForEvent:event fromPreview:YES]) return;
    [self.owner endComparison];
    if (GAIsGlyphDeletionKey(event)) {
        GAComparisonSample *sample = self.owner.visibleSelection;
        BOOL continuing = event.keyCode == self.repeatDeleteKey && sample == self.repeatDeleteTarget;
        self.repeatDeleteKey = event.keyCode;
        self.repeatDeleteTarget = sample && (!event.isARepeat || continuing)
            ? [self.owner removeSample:sample forward:event.keyCode == GAForwardDeleteKeyCode] : nil;
    } else if (GAIsGlyphActivationKey(event)) {
        if (!event.isARepeat && self.owner.visibleSelection)
            [self.owner openSampleAtPath:self.selectionIndexPaths.anyObject hit:nil];
    } else {
        [super keyDown:event];
    }
}

- (void)keyUp:(NSEvent *)event {
    if (event.keyCode == 49 && self.owner.comparisonSample) [self.owner endComparison];
    else [super keyUp:event];
}

- (BOOL)resignFirstResponder {
    self.repeatDeleteTarget = nil;
    [self.owner endComparison];
    return [super resignFirstResponder];
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    if (item.action == @selector(delete:) || item.action == @selector(copy:) || item.action == @selector(cut:))
        return self.owner.visibleSelection != nil;
    if (item.action == @selector(paste:)) return [self.owner validateUserInterfaceItem:item];
    return YES;
}

- (void)delete:(id)sender {
    GAComparisonSample *sample = self.owner.visibleSelection;
    if (sample) [self.owner removeSample:sample forward:YES];
}
- (void)removeClickedSample:(NSMenuItem *)item { [self.owner removeSample:item.representedObject forward:YES]; }
- (void)revealSample:(NSMenuItem *)item {
    GAFontChoice *choice = [item.representedObject choice];
    NSError *error;
    NSURL *source = GAResolveFontFileReference(choice.fileReference, choice.url, &error);
    if (source) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[source]];
    else [NSApp presentError:error];
}
- (void)copy:(id)sender { GACopyComparisonChoice(self.owner.visibleSelection.choice); }
- (void)copyClickedSample:(NSMenuItem *)item {
    GAComparisonSample *sample = item.representedObject;
    if ([self.owner.displaySamples containsObject:sample]) GACopyComparisonChoice(sample.choice);
}
- (void)pasteFonts:(NSMenuItem *)item {
    GAComparisonInsertion *gap = nil;
    if (item.representedObject) {
        NSUInteger row = [self.owner.displaySamples indexOfObjectIdenticalTo:item.representedObject];
        if (row == NSNotFound) return;
        gap = [self.owner insertionAtRow:row + 1 pasteAfter:YES];
    }
    [self.owner pasteFontsFromPasteboard:NSPasteboard.generalPasteboard at:gap];
}
- (void)cut:(id)sender {
    GAComparisonSample *sample = self.owner.visibleSelection;
    if (GACopyComparisonChoice(sample.choice)) [self.owner removeSample:sample forward:YES];
}
- (void)paste:(id)sender { [self.owner paste:sender]; }
- (void)selectAll:(id)sender { [[self.owner focusInputEditor] selectAll:sender]; }

- (void)scrollWheel:(NSEvent *)event {
    if (NSIsEmptyRect(self.owner.viewport)) return;
    NSPoint origin = self.enclosingScrollView.contentView.bounds.origin;
    [super scrollWheel:event];
    [self.owner noteScrollFromOrigin:origin];
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    return [self menuAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
}

- (NSMenu *)menuAtPoint:(NSPoint)point {
    NSIndexPath *path = [self.owner previewAtPoint:point sourceIndex:NULL];
    GAComparisonSample *sample = [self sampleAtPath:path];
    NSMenu *menu = [NSMenu new];
    GAComparisonPin state = sample ? [self.owner pinForSample:sample] : GAComparisonPinNone;
    if (path) {
        BOOL pinned = state != GAComparisonPinNone;
        NSString *title = pinned ? NSLocalizedString(@"Unpin", @"Unpin reference font")
                                 : NSLocalizedString(@"Pin", @"Pin reference font");
        NSMenuItem *pin = [menu addItemWithTitle:title action:@selector(pinSample:) keyEquivalent:@""];
        pin.target = self.owner;
        pin.representedObject = sample;
        if (pinned) pin.identifier = @"UnpinComparisonFont";
        NSMenuItem *copy = [menu addItemWithTitle:NSLocalizedString(@"Copy Font", @"Copy one comparison font")
            action:@selector(copyClickedSample:) keyEquivalent:@""];
        copy.target = self;
        copy.representedObject = sample;
    }
    if ([self.owner canPasteFontsFromPasteboard:NSPasteboard.generalPasteboard]) {
        // A queued switch can replace the displayed rows before the paste lands.
        GAComparisonSample *anchor = self.owner.latestSwitchIndex == NSNotFound ? sample : nil;
        NSString *title = anchor ? NSLocalizedString(@"Paste After", @"Paste fonts after this comparison row")
                                 : NSLocalizedString(@"Paste", @"Paste");
        NSMenuItem *paste = [menu addItemWithTitle:title action:@selector(pasteFonts:) keyEquivalent:@""];
        paste.target = self;
        paste.representedObject = anchor;
    }
    if (path) {
        if (state != GAComparisonPinTemporary) {
            NSMenuItem *remove = [menu addItemWithTitle:NSLocalizedString(@"Remove from List", @"Remove a font from the comparison only")
                action:@selector(removeClickedSample:) keyEquivalent:@""];
            remove.target = self;
            remove.representedObject = sample;
            remove.identifier = @"RemoveComparisonFont";
        }
        NSMenuItem *reveal = [menu addItemWithTitle:NSLocalizedString(@"Show in Finder", @"Reveal font file")
            action:@selector(revealSample:) keyEquivalent:@""];
        reveal.target = self;
        reveal.representedObject = sample;
    }
    if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *vertical = GAAddVerticalLayoutItem(menu, self.owner);
    vertical.representedObject = sample;
    vertical.state = self.owner.vertical ? NSControlStateValueOn : NSControlStateValueOff;
    GAApplyMenuItemImages(menu);
    return menu;
}
@end

static NSWindow *GAFrontComparisonWindow(NSScreen *screen) {
    for (NSWindow *candidate in NSApp.orderedWindows) {
        if ([candidate isKindOfClass:GAComparisonWindow.class] && GACanCascadeFromWindow(candidate, screen))
            return candidate;
    }
    return nil;
}

@implementation GAComparisonWindowController
- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices settings:(NSDictionary *)settings
                           menu:(NSMenu *)menu onScreen:(NSScreen *)screen {
    return [self initWithChoices:choices settings:settings menu:menu onScreen:screen duplicating:nil];
}

// Only advance a number we assigned. A font or list name can itself end in digits.
- (BOOL)hasNumberedTitle {
    return self.savedList ? [self.savedList.snapshot[@"numberedTitle"] boolValue] : self.duplicateTitle != nil;
}

- (NSString *)nextTitleAvoidingNames:(NSSet<NSString *> *)names {
    return [self.class nextTitle:self.window.title numbered:self.hasNumberedTitle avoidingNames:names];
}

+ (NSString *)nextTitle:(NSString *)base numbered:(BOOL)numbered avoidingNames:(NSSet<NSString *> *)names {
    NSUInteger number = 2;
    if (numbered) {
        NSRange suffix = [base rangeOfString:@" [0-9]+$" options:NSRegularExpressionSearch];
        if (suffix.location != NSNotFound) {
            number = (NSUInteger)[[base substringFromIndex:suffix.location + 1] integerValue] + 1;
            base = [base substringToIndex:suffix.location];
        }
    }
    for (;; number++) {
        NSString *title = [NSString stringWithFormat:@"%@ %lu", base, (unsigned long)number];
        if (![names containsObject:title]) return title;
    }
}

- (instancetype)initDuplicating:(GAComparisonWindowController *)source menu:(NSMenu *)menu
                 avoidingNames:(NSSet<NSString *> *)names {
    NSMutableDictionary *settings = [source previewSettings];
    settings[@"colors"] = source.previewColors.representation;
    settings[@"duplicateTitle"] = [source nextTitleAvoidingNames:names];
    return [self initWithChoices:nil settings:settings menu:menu onScreen:source.window.screen duplicating:source];
}

- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices settings:(NSDictionary *)settings
                           menu:(NSMenu *)menu onScreen:(NSScreen *)display duplicating:(GAComparisonWindowController *)source {
    NSDictionary *defaults = [NSUserDefaults.standardUserDefaults dictionaryForKey:GAComparisonDefaults];
    GASavedComparison *saved = settings[@"savedList"];
    NSDictionary *preview = saved.snapshot ?: settings;
    BOOL vertical = [(preview[@"vertical"] ?: defaults[@"vertical"]) boolValue];
    // Lay out at the final line length before trimming the stacking axis.
    NSWindow *previous = source.window ?: GAFrontComparisonWindow(display);
    NSSize size = source ? previous.frame.size : (vertical ? NSMakeSize(1000, 750) : NSMakeSize(750, 1000));
    BOOL hidden = source ? source.sidebarHidden : ![defaults[@"showSidebar"] boolValue];
    CGFloat width = source ? source.currentSidebarWidth : [defaults[@"sidebarWidth"] doubleValue];
    width = MIN(1000, MAX(200, width));
    CGFloat extra = hidden ? 0 : width + 1;
    if (!source) size.width += extra;
    display = display ?: previous.screen ?: NSScreen.mainScreen;
    NSRect screen = display.visibleFrame;
    if (!NSIsEmptyRect(screen)) {
        size.width = MIN(size.width, NSWidth(screen));
        size.height = MIN(size.height, NSHeight(screen));
    }
    NSRect frame = {NSZeroPoint, size};
    GAComparisonWindow *window = [[GAComparisonWindow alloc] initWithContentRect:frame
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                  NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
        backing:NSBackingStoreBuffered defer:NO];
    if (!(self = [super initWithWindow:window])) return nil;
    __weak typeof(self) weakSelf = self;
    window.onFontDrop = ^(NSArray<NSURL *> *urls) { [weakSelf addURLs:urls]; };
    [window registerForDraggedTypes:@[NSPasteboardTypeFileURL, GAComparisonDragType, NSPasteboardTypeString]];
    window.releasedWhenClosed = NO;
    window.autorecalculatesKeyViewLoop = YES;
    window.contentMinSize = NSMakeSize(GAMinimumPreviewDimension, GAMinimumPreviewDimension);
    window.titleVisibility = NSWindowTitleHidden;
    _sidebarHidden = hidden;
    _sidebarWidth = width;
    window.toolbarStyle = hidden || GAUsesMacOS26Layout()
        ? NSWindowToolbarStyleUnified : NSWindowToolbarStyleUnifiedCompact;
    window.tabbingMode = NSWindowTabbingModeDisallowed;
    _fontReadQueue = dispatch_queue_create("com.zonz.GlyphAtlas.comparison", DISPATCH_QUEUE_SERIAL);
    _loads = [NSMutableArray array];
    _listsMenu = menu;
    _displaySamples = @[];
    _sourceName = [settings[@"sourceName"] copy];
    _duplicateTitle = [settings[@"duplicateTitle"] copy];
    _depth = GAComparisonDepth([(preview[@"depth"] ?: defaults[@"depth"]) doubleValue] ?: GADefaultPreviewDepth);
    _vertical = vertical;
    [self updateToolbarAppearance];
    _previewColors = [[GAPreviewColors alloc] initWithRepresentation:settings[@"colors"]];
    _inputText = preview[@"text"] ?: @"";
    _pointSize = 36;
    _measure = [[GAComparisonTextView alloc] initWithTextKit2];
    _fits = [NSMutableDictionary dictionary];

    _sidebar = [GAComparisonSidebar new];
    _sidebar.inputDelegate = self;
    // AppKit uses the sidebar's initial frame for the first expansion from a collapsed state.
    [_sidebar.view setFrameSize:NSMakeSize(width, NSHeight(_sidebar.view.frame))];
    NSViewController *detail = [NSViewController new];
    detail.view = [[NSView alloc] initWithFrame:window.contentView.bounds];
    _split = GAInputSidebarSplit(_sidebar, detail, hidden);
    NSSplitViewItem *sidebarItem = _split.splitViewItems.firstObject;
    _split.splitViewItems.lastObject.minimumThickness = GAMinimumPreviewDimension;
    window.contentViewController = _split;
    [window setFrame:frame display:NO];
    _toolbarInput = [GAGlyphInputField toolbarInputWithDelegate:self];
    _input = hidden ? _toolbarInput : _sidebar.sidebarInputField;
    _inputWidthLimit = [_toolbarInput.widthAnchor constraintLessThanOrEqualToConstant:NSWidth(window.frame)];
    _inputWidthLimit.active = YES;
    _inputEditor = [[GAComparisonInputEditor alloc] initWithTextKit2];
    _inputEditor.fieldEditor = YES;
    _inputEditor.allowsUndo = YES;
    _inputEditor.inputUndoManager = window.undoManager;
    _input.attributedStringValue = GAFieldTextFromModelText([[NSAttributedString alloc] initWithString:_inputText],
        _input.font, NSColor.controlTextColor);
    _inputEditor.textStorage.attributedString = _input.attributedStringValue;
    for (NSNotificationName name in @[NSUndoManagerDidUndoChangeNotification, NSUndoManagerDidRedoChangeNotification])
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(undoDidChange:)
            name:name object:window.undoManager];
    window.delegate = self;
    NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:NSUUID.UUID.UUIDString];
    toolbar.delegate = self;
    toolbar.displayMode = NSToolbarDisplayModeIconOnly;
    if (@available(macOS 15.0, *)) toolbar.allowsDisplayModeCustomization = NO;
    window.toolbar = toolbar;
    if (@available(macOS 26.0, *)) [_sidebar enableScrollEdgeEffectForSplitViewItem:sidebarItem];
    GAUpdateSidebarInsets(_split, hidden);
    [_sidebar prepareInputLayout];
    _sidebar.sidebarInputField.editable = !hidden;
    _sidebar.sidebarInputField.selectable = !hidden;
    [window.contentView.superview layoutSubtreeIfNeeded];
    if (!hidden) [_split.splitView setPosition:width ofDividerAtIndex:0];

    _scroll = [[GAGlyphPreviewScrollView alloc] initWithFrame:window.contentView.bounds];
    _scroll.contentView = [[GAComparisonClipView alloc] initWithFrame:_scroll.bounds];
    _scroll.translatesAutoresizingMaskIntoConstraints = NO;
    _scroll.automaticallyAdjustsContentInsets = hidden;
    _scroll.drawsBackground = NO;
    GAComparisonFlow *flow = [GAComparisonFlow new];
    flow.owner = self;
    _flow = flow;
    _flow.minimumLineSpacing = 0;
    _flow.minimumInteritemSpacing = 0;
    _list = [[GAComparisonList alloc] initWithFrame:_scroll.contentView.bounds];
    _list.owner = self;
    _list.collectionViewLayout = _flow;
    [self updatePreviewBackground];
    GAComparisonSeparators *separators = [GAComparisonSeparators new];
    separators.owner = self;
    _list.backgroundViewScrollsWithContent = YES;
    _list.backgroundView = separators;
    _list.selectable = YES;
    _list.allowsEmptySelection = YES;
    _list.allowsMultipleSelection = NO;
    [_list registerClass:GAComparisonItem.class forItemWithIdentifier:@"Sample"];
    [_list registerForDraggedTypes:@[GAComparisonDragType]];
    [_list setDraggingSourceOperationMask:NSDragOperationMove | NSDragOperationCopy forLocal:YES];
    [_list setDraggingSourceOperationMask:NSDragOperationCopy forLocal:NO];
    _list.dataSource = self;
    _list.delegate = self;
    _scroll.documentView = _list;
    [_list installListGestures];
    GAMagnificationGestureRecognizer *pinch = [[GAMagnificationGestureRecognizer alloc]
        initWithTarget:self action:@selector(magnify:)];
    pinch.allowedTouchTypes = NSTouchTypeMaskDirect;
    [_scroll addGestureRecognizer:pinch];
    NSView *content = detail.view;
    [content addSubview:_scroll];
    NSLayoutConstraint *fullTop = [_scroll.topAnchor constraintEqualToAnchor:content.topAnchor];
    fullTop.priority = NSLayoutPriorityDefaultHigh;
    _pinnedScrollTop = [_scroll.topAnchor constraintEqualToAnchor:[window.contentLayoutGuide topAnchor]];
    [NSLayoutConstraint activateConstraints:@[
        fullTop, [_scroll.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [_scroll.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [_scroll.bottomAnchor constraintEqualToAnchor:content.bottomAnchor]
    ]];
    // Resolve the native toolbar inset before laying out a restored vertical list.
    [window.contentView.superview layoutSubtreeIfNeeded];
    _scroll.contentView.postsBoundsChangedNotifications = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(clipBoundsDidChange:)
        name:NSViewBoundsDidChangeNotification object:_scroll.contentView];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(didLiveScroll:)
        name:NSScrollViewDidLiveScrollNotification object:_scroll];
    [self updateDirection];
    // A batch that reaches the cap even at minimum depth can keep yielding
    // during measurement. Smaller batches need the final fit before display.
    CGFloat limit = vertical ? MIN(1000, size.width) : size.height;
    // Balance the toolbar with equal space below the rows at opening only.
    CGFloat toolbarHeight = NSHeight(window.frame) - NSHeight(window.contentLayoutRect);
    CGFloat stackInsets = vertical || !hidden ? 0 : 2 * toolbarHeight;
    CGFloat minimum = [GAComparisonItem itemSizeForLength:0 depth:1 vertical:NO].height;
    _sizingOpeningBatch = !source && minimum * choices.count + stackInsets < limit;
    if (source) [self duplicateRowsFrom:source];
    else [self openSamples:[self samplesForChoices:choices] savedList:saved restorePin:YES];
    if (_sizingOpeningBatch) {
        _sizingOpeningBatch = NO;
        CGFloat row = vertical ? _flow.itemSize.width : _flow.itemSize.height;
        CGFloat stack = MIN(limit, MAX(GAMinimumPreviewDimension, row * choices.count + stackInsets));
        if (vertical) size.width = MIN(size.width, stack + extra);
        else size.height = stack;
        frame.size = size;
        [window setFrame:frame display:NO];
        [window.contentView.superview layoutSubtreeIfNeeded];
    }
    [self updateToolbarAppearance];
    window.initialFirstResponder = _input;
    if (!previous) [window center];
    GAPlaceFontWindow(window, display, previous, NSMaxYEdge);
    return self;
}

#pragma mark - Saved comparisons sidebar

- (CGFloat)currentSidebarWidth {
    return self.sidebarHidden || self.sidebarTransition ? self.sidebarWidth : NSWidth(self.sidebar.view.frame);
}

- (void)reloadListNames:(NSArray<NSString *> *)names lists:(NSDictionary *)lists {
    [self.sidebar reloadNames:names lists:lists];
    if (self.savedList && ![self.window.title isEqual:self.savedList.name])
        [self useSavedList:self.savedList baseline:self.baseline];
    [self syncSidebarSelection];
}

- (void)syncSidebarSelection {
    NSUInteger pending = self.latestSwitchIndex;
    NSString *name = pending == NSNotFound ? self.savedList.name : self.loads[pending].savedList.name;
    [self.sidebar selectName:name editedName:self.listEdited ? self.savedList.name : nil];
}

- (void)toggleSidebar {
    if (self.sidebarTransition || self.dragSources) return;
    NSWindow *window = self.window;
    BOOL hidden = !self.sidebarHidden;
    BOOL editing = self.input.currentEditor != nil;
    NSRange range = editing ? self.inputEditor.selectedRange : NSMakeRange(NSNotFound, 0);
    BOOL leavingTable = hidden && (window.firstResponder == self.sidebar.tableView ||
        (!editing && [window.firstResponder isKindOfClass:NSText.class]));
    if ((editing || leavingTable) && ![window makeFirstResponder:nil]) return;
    [self endComparison];
    NSSplitViewItem *item = self.split.splitViewItems.firstObject;
    if (hidden) {
        self.sidebarWidth = self.currentSidebarWidth;
        [self.sidebar setSidebarContentTopPinned:YES];
    }
    self.sidebarTransition = YES;
    _sidebarHidden = hidden;
    self.input.editable = NO;
    self.input.selectable = NO;
    self.input = hidden ? self.toolbarInput : self.sidebar.sidebarInputField;
    self.input.editable = YES;
    self.input.selectable = YES;
    self.input.attributedStringValue = self.inputEditor.textStorage;
    window.toolbarStyle = hidden || GAUsesMacOS26Layout()
        ? NSWindowToolbarStyleUnified : NSWindowToolbarStyleUnifiedCompact;
    GAUpdateSidebarInsets(self.split, hidden);
    if (!hidden) [self.sidebar setSidebarContentTopPinned:NO];
    NSToolbar *toolbar = window.toolbar;
    while (toolbar.items.count) [toolbar removeItemAtIndex:toolbar.items.count - 1];
    for (NSString *identifier in [self toolbarDefaultItemIdentifiers:toolbar])
        [toolbar insertItemWithItemIdentifier:identifier atIndex:toolbar.items.count];
    window.initialFirstResponder = self.input;

    GAPreserveScrollPosition(self.scroll, ^{
        if (hidden && self.vertical) {
            // AppKit validates column height as soon as the toolbar inset returns.
            [window.contentView.superview layoutSubtreeIfNeeded];
            NSRect content = [self.scroll convertRect:window.contentLayoutRect fromView:nil];
            CGFloat height = NSHeight(NSIntersectionRect(self.scroll.contentView.frame, content));
            self.flow.itemSize = NSMakeSize(self.flow.itemSize.width, MAX(1, floor(height)));
        }
        self.scroll.automaticallyAdjustsContentInsets = hidden;
        if (!hidden) self.scroll.contentInsets = NSEdgeInsetsZero;
        [self setToolbarJoined:self.pinnedSample && !self.vertical];
        [self.scroll tile];
        [window.contentView.superview layoutSubtreeIfNeeded];
    });
    [self updateToolbarAppearance];
    void (^finish)(void) = ^{
        if (!hidden) {
            [self.sidebar prepareInputLayout];
            NSInteger row = self.sidebar.tableView.selectedRow;
            if (row >= 0) [self.sidebar.tableView scrollRowToVisible:row];
        }
        self.sidebarTransition = NO;
        [window.contentView.superview layoutSubtreeIfNeeded];
        // A click or keyboard command during the transition owns the new focus and selection.
        BOOL hiddenTable = hidden && window.firstResponder == self.sidebar.tableView;
        if (window.firstResponder != window && !hiddenTable) return;
        if (editing && [window makeFirstResponder:self.input]) {
            NSUInteger start = MIN(range.location, self.inputEditor.string.length);
            self.inputEditor.selectedRange = NSMakeRange(start, MIN(range.length, self.inputEditor.string.length - start));
        } else if (leavingTable || hiddenTable) [window makeFirstResponder:self.list];
    };
    if (window.isVisible && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
        [NSAnimationContext runAnimationGroup:^(__unused NSAnimationContext *context) {
            item.animator.collapsed = hidden;
        } completionHandler:finish];
    } else {
        item.collapsed = hidden;
        finish();
    }
}

- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar {
    return self.sidebarHidden ? @[GAComparisonAdd, GAComparisonInput, NSToolbarFlexibleSpaceItemIdentifier]
        : @[NSToolbarFlexibleSpaceItemIdentifier, GAComparisonAdd, NSToolbarSidebarTrackingSeparatorItemIdentifier];
}
- (NSSet *)toolbarImmovableItemIdentifiers:(NSToolbar *)toolbar {
    return [NSSet setWithArray:[self toolbarAllowedItemIdentifiers:toolbar]];
}
- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar {
    return @[GAComparisonAdd, GAComparisonInput, NSToolbarFlexibleSpaceItemIdentifier,
             NSToolbarSidebarTrackingSeparatorItemIdentifier];
}

- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSString *)identifier
    willBeInsertedIntoToolbar:(BOOL)insert {
    NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:identifier];
    if ([identifier isEqual:GAComparisonAdd]) {
        NSString *addFonts = NSLocalizedString(@"Add Fonts…", @"Add fonts to comparison");
        item.label = self.sidebarHidden ? addFonts : NSLocalizedString(@"New List", @"Create an empty comparison");
        NSImage *image = [NSImage imageWithSystemSymbolName:@"plus" accessibilityDescription:item.label];
        if (!self.sidebarHidden) {
            NSButton *button = [NSButton buttonWithImage:image target:self action:@selector(newList:)];
            button.bordered = NO;
            button.accessibilityLabel = item.label;
            button.toolTip = item.label;
            NSMenu *menu = [NSMenu new];
            [menu addItemWithTitle:addFonts action:@selector(chooseFonts:) keyEquivalent:@""].target = self;
            button.menu = menu;
            NSPressGestureRecognizer *press = [[NSPressGestureRecognizer alloc]
                initWithTarget:self action:@selector(showAddMenu:)];
            press.delaysPrimaryMouseButtonEvents = YES;
            [button addGestureRecognizer:press];
            item.bordered = NO;
            item.view = button;
            return item;
        }
        NSSegmentedControl *add = [NSSegmentedControl segmentedControlWithImages:@[image]
            trackingMode:NSSegmentSwitchTrackingMomentary target:self action:@selector(chooseFonts:)];
        [add setMenu:self.listsMenu forSegment:0];
        [add setShowsMenuIndicator:NO forSegment:0];
        add.toolTip = item.label;
        add.accessibilityLabel = item.label;
        item.view = add;
    } else if ([identifier isEqual:GAComparisonInput]) {
        item.label = GAInputPlaceholder();
        item.view = self.toolbarInput;
        if (@available(macOS 26.0, *)) item.bordered = YES;
        item.visibilityPriority = NSToolbarItemVisibilityPriorityHigh;
    } else return nil;
    return item;
}

- (void)newList:(NSButton *)sender {
    if (!GAEndInputEditingOutsideWindow(self.window) || ![self.window makeFirstResponder:self.sidebar.tableView]) return;
    NSMutableDictionary *snapshot = [self previewSettings];
    snapshot[@"fonts"] = @[];
    self.createList(snapshot);
}

- (void)showAddMenu:(NSPressGestureRecognizer *)press {
    if (press.state != NSGestureRecognizerStateBegan) return;
    NSView *button = press.view;
    NSPoint point = NSMakePoint(NSMinX(button.bounds), button.isFlipped ? NSMaxY(button.bounds) : NSMinY(button.bounds));
    [button.menu popUpMenuPositioningItem:nil atLocation:point inView:button];
}

- (void)chooseFonts:(id)sender { [self addURLs:nil]; }
- (void)addURLs:(NSArray<NSURL *> *)urls { if (self.addFonts) self.addFonts(urls, urls ? self.dropInsertion : nil); }

- (BOOL)hasFonts { return self.displaySamples.count > 0; }
- (BOOL)canCopyFonts { return self.samples.count > 0 && !self.loads.count; }

- (void)copyFontsToPasteboard {
    if (!self.canCopyFonts) return;
    NSMutableArray *choices = [NSMutableArray arrayWithCapacity:self.samples.count];
    for (GAComparisonSample *sample in self.samples) [choices addObject:sample.choice];
    GACopyComparisonChoices(choices);
}

- (void)addFilesToCopy:(GAFontBookCopy *)copy {
    for (GAComparisonSample *sample in self.samples)
        [copy addFile:sample.choice.url reference:sample.choice.fileReference];
}

- (BOOL)canSaveList { return self.samples.count > 0 && self.latestSwitchIndex == NSNotFound; }
- (BOOL)hasMissingListFonts { return self.baseline.count < [self.savedList.snapshot[@"fonts"] count]; }

// The name and original order belong to this window, independent of other saved lists.
- (void)useSavedList:(GASavedComparison *)list baseline:(NSArray<GAComparisonSample *> *)samples {
    _savedList = list;
    self.baseline = samples;
    // A family or folder is only a suggested name, never a save destination.
    NSString *title = list.name ?: self.sourceName;
    NSString *placeholder = title ?: GAInputPlaceholder();
    self.toolbarInput.placeholderString = placeholder;
    self.sidebar.sidebarInputField.placeholderString = placeholder;
    if (!title) title = self.duplicateTitle;
    if (!title && samples.count) {
        title = [NSString localizedStringWithFormat:
            NSLocalizedString(@"%@ (%lu)", @"First font and item count of an unnamed comparison"),
            samples.firstObject.choice.title, (unsigned long)samples.count];
    }
    self.window.title = title ?: NSLocalizedString(@"Font Comparison", @"Comparison window");
}

- (void)didSaveList:(GASavedComparison *)list {
    // Saving in place can leave the editor in the middle of a typing group.
    [self.inputEditor breakUndoCoalescing];
    [self useSavedList:list baseline:self.samples];
    [self updateListEdited];
}

- (NSArray<NSDictionary *> *)fontReferences {
    [self refreshFileLocations];
    NSMutableArray *refs = [NSMutableArray array];
    for (GAComparisonSample *sample in self.samples) [refs addObject:sample.choice.reference];
    return refs;
}

- (void)refreshFileLocations {
    if (![GAComparisonSample refreshFileLocations:self.displaySamples]) return;
    [GAComparisonSample updateSourceLabels:self.displaySamples];
    [self updateVisibleItemsRefreshingText:YES];
}

- (NSMutableDictionary *)previewSettings {
    return [@{@"vertical":@(self.vertical), @"depth":@(self.depth), @"text":self.inputText} mutableCopy];
}

- (NSDictionary *)snapshotForName:(NSString *)name numberedSuggestion:(NSString *)suggestion {
    NSMutableDictionary *snapshot = [self previewSettings];
    if ([name isEqualToString:suggestion] || (self.hasNumberedTitle && [name isEqualToString:self.window.title]))
        snapshot[@"numberedTitle"] = @YES;
    snapshot[@"fonts"] = self.fontReferences;
    if (self.pinnedSample) {
        NSUInteger index = [self.samples indexOfObjectIdenticalTo:self.pinnedSample];
        if (index != NSNotFound) snapshot[@"pinnedIndex"] = @(index);
    }
    return snapshot;
}

- (void)saveOpeningSettings {
    [NSUserDefaults.standardUserDefaults setObject:@{@"depth":@(self.depth), @"vertical":@(self.vertical),
        @"showSidebar":@(!self.sidebarHidden), @"sidebarWidth":@(self.currentSidebarWidth)}
                                            forKey:GAComparisonDefaults];
}

+ (void)restoreOpeningSettings {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:GAComparisonDefaults];
}

- (void)updatePreviewBackground {
    NSColor *color = [self.previewColors colorForRole:GAPreviewColorBackground];
    self.window.backgroundColor = color;
    self.list.backgroundColors = @[color];
}

- (void)refreshColors {
    [self updatePreviewBackground];
    self.list.backgroundView.needsDisplay = YES;
    for (GAComparisonItem *item in self.list.visibleItems) [item refreshColors:self.previewColors];
}

- (void)applyPreviewColorRepresentation:(NSDictionary *)representation {
    self.previewColors = [[GAPreviewColors alloc] initWithRepresentation:representation];
    [self refreshColors];
}

- (void)setPreviewColor:(NSColor *)color forRole:(GAPreviewColorRole)role {
    [self.previewColors setColor:color forRole:role];
    if (role != GAPreviewColorBackground) {
        [self refreshColors];
        return;
    }
    [self updatePreviewBackground];
    // Only the reference paints an opaque background over the scrolling rows.
    if (self.pinnedSample) {
        NSIndexPath *path = [NSIndexPath indexPathForItem:[self oppositeIndex:0] inSection:0];
        [self.list itemAtIndexPath:path].view.needsDisplay = YES;
    }
}

// Model order is stable across orientations. Only the physical columns reverse.
- (NSUInteger)oppositeIndex:(NSUInteger)index {
    return self.vertical && index < self.displaySamples.count ? self.displaySamples.count - 1 - index : index;
}

- (NSUInteger)selectedSample {
    return [self oppositeIndex:self.list.selectionIndexes.firstIndex];
}

- (GAComparisonSample *)selectedRow {
    NSUInteger index = self.selectedSample;
    return index < self.displaySamples.count ? self.displaySamples[index] : nil;
}

// A path may now hold a different file. Prefer the live file identity for
// in-memory matches, keeping the saved path format for reopening lists.
static BOOL GASameComparisonFile(GAFontChoice *a, GAFontChoice *b) {
    if (a.fileReference && b.fileReference) return [a.fileReference isEqual:b.fileReference];
    return [a.url.path isEqual:b.url.path];
}

static BOOL GASameComparisonChoice(GAFontChoice *a, GAFontChoice *b) {
    return GASameComparisonFile(a, b) &&
           [a.reference[@"face"] isEqual:b.reference[@"face"]] &&
           [a.reference[@"axes"] isEqual:b.reference[@"axes"]];
}

- (void)updateListEdited {
    NSArray<GAComparisonSample *> *rows = self.samples, *original = self.baseline;
    BOOL edited = rows.count != original.count;
    for (NSUInteger i = 0; !edited && i < rows.count; i++) {
        if (rows[i] != original[i]) edited = !GASameComparisonChoice(rows[i].choice, original[i].choice);
    }
    _listEdited = edited;
    [self syncSidebarSelection];
    // Empty lists still differ from their source, but cannot be saved.
    BOOL showDot = edited && rows.count;
    if (self.window.documentEdited != showDot) self.window.documentEdited = showDot;
}

// Only an exact row belongs to the list. A carried pin can coexist with
// an explicit Shift-copy of the same face and instance.
- (NSArray *)rowsForDisplay {
    if (!self.pinnedSample) return self.samples;
    NSUInteger index = [self.samples indexOfObjectIdenticalTo:self.pinnedSample];
    if (index == 0) return self.samples;
    NSMutableArray *rows = self.samples.mutableCopy;
    if (index != NSNotFound) [rows removeObjectAtIndex:index];
    [rows insertObject:self.pinnedSample atIndex:0];
    return rows;
}

- (GAComparisonPin)pinForSample:(GAComparisonSample *)sample {
    if (sample != self.pinnedSample) return GAComparisonPinNone;
    // Only a reference carried over from another list adds a display row.
    return self.displaySamples.count > self.samples.count ? GAComparisonPinTemporary : GAComparisonPinInList;
}

- (void)reloadDisplayKeepingComparison:(BOOL)keep pathsChanged:(BOOL)pathsChanged {
    if (!keep) [self endComparison];
    self.list.selectionIndexes = NSIndexSet.indexSet;
    NSArray *previous = self.displaySamples;
    self.displaySamples = [self rowsForDisplay];
    // Reordering the same rows doesn't change their labels or common size.
    BOOL reordered = previous.count == self.displaySamples.count &&
        [[NSSet setWithArray:previous] isEqualToSet:[NSSet setWithArray:self.displaySamples]];
    if (!reordered || pathsChanged) [GAComparisonSample updateSourceLabels:self.displaySamples];
    [self updateColumnInset:self.scroll.contentSize.width];
    [self.list reloadData];
    [self setToolbarJoined:self.pinnedSample && !self.vertical];
    self.list.backgroundView.needsDisplay = YES;
    if (!reordered) [self fitText];
    [self updateItemSizeForViewport:self.scroll.contentSize];
}

- (void)selectSample:(GAComparisonSample *)selection restoringPosition:(CGFloat)position {
    NSUInteger index = selection ? [self.displaySamples indexOfObjectIdenticalTo:selection] : NSNotFound;
    if (index != NSNotFound)
        self.list.selectionIndexes = [NSIndexSet indexSetWithIndex:[self oppositeIndex:index]];
    if (isfinite(position)) {
        [self restoreReadingPosition:position atFraction:0.5];
    } else if (index != NSNotFound && selection != self.pinnedSample) {
        [self revealSelection];
        // A later batch may change the row height after the initial reveal.
        if ([self awaitingFinalFit]) self.pendingSelection = selection;
    }
}

- (void)showReferenceInItem:(GAComparisonItem *)item {
    if (item.representedObject == self.comparisonSample) return;
    [item showReference:self.comparisonSample text:self.inputText pointSize:self.pointSize
          atSourceIndex:self.comparisonIndex];
}

- (NSIndexPath *)previewAtPoint:(NSPoint)point sourceIndex:(NSUInteger *)sourceIndex {
    if (sourceIndex) *sourceIndex = NSNotFound;
    if (!NSPointInRect(point, self.visibleContent)) return nil;
    NSIndexPath *path = [self.list indexPathForItemAtPoint:point];
    if (!path || !sourceIndex || !self.inputText.length) return path;
    GAComparisonItem *item = (id)[self.list itemAtIndexPath:path];
    if (!item) return nil;
    NSPoint local = [item.view convertPoint:point fromView:self.list];
    *sourceIndex = [item sourceIndexAtPoint:local text:self.inputText];
    return path;
}

- (void)compareAtPoint:(NSPoint)point {
    if (self.dragSources || self.comparisonSample) return;
    NSUInteger sourceIndex;
    NSIndexPath *path = [self previewAtPoint:point sourceIndex:&sourceIndex];
    if (!path) return;
    // A pending addition should respect this position even after Space is released.
    [self noteBrowsing];
    // Keep the exact occurrence under the pointer even if it scrolls out of view.
    self.comparisonSample = self.pinnedSample ?: [self.list sampleAtPath:path];
    self.comparisonIndex = sourceIndex;
    // Include the row beneath the pin. Scrolling can expose it without reuse.
    for (GAComparisonItem *item in self.list.visibleItems) [self showReferenceInItem:item];
}

- (void)endComparison {
    if (!self.comparisonSample) return;
    self.comparisonSample = nil;
    for (GAComparisonItem *item in self.list.visibleItems) [item hideReference];
}

- (void)pinSample:(NSMenuItem *)item {
    GAComparisonSample *sample = item.representedObject;
    if (![self.displaySamples containsObject:sample]) return;
    // A context click can leave the toolbar editor focused. Let Space work
    // immediately after pinning without also moving focus on unpin.
    if (sample != self.pinnedSample && ![self.window makeFirstResponder:self.list]) return;
    [self noteBrowsing];
    self.pendingSwitch = nil;
    if (sample == self.pinnedSample) {
        GAComparisonSample *selection = self.selectedRow;
        if (selection == sample) selection = nil;
        if ([self pinForSample:sample] == GAComparisonPinTemporary) {
            [self removeSample:sample selecting:selection];
            return;
        }
        [self recordListChange:GAComparisonUnpin];
        CGFloat position = [self positionAfterUnpinning:[self readingPositionAtFraction:0.5]];
        self.pinnedSample = nil;
        self.positionBeforePin = nil;
        [self reloadDisplayKeepingComparison:NO pathsChanged:NO];
        [self selectSample:selection restoringPosition:position];
        return;
    }
    // Replacing a carried reference also removes it from this window.
    if (self.pinnedSample && [self pinForSample:self.pinnedSample] == GAComparisonPinTemporary)
        [self recordListChange:GAComparisonUnpin];
    CGFloat position = [self readingPositionAtFraction:0.5];
    CGFloat unpinned = [self positionAfterUnpinning:position];
    GAComparisonSample *anchor = [self sampleAtReadingPosition:position];
    self.pinnedSample = sample;
    [self reloadDisplayKeepingComparison:NO pathsChanged:NO];
    if (anchor && anchor != sample)
        [self restoreReadingPosition:[self positionForSample:anchor previousPosition:position] atFraction:0.5];
    else [self.list layoutSubtreeIfNeeded];
    self.positionBeforePin = @(unpinned);
}

- (CGFloat)positionAfterUnpinning:(CGFloat)position {
    if (self.positionBeforePin) return self.positionBeforePin.doubleValue;
    // Returning the pin to its original slot shifts only the rows before it.
    if (self.pinnedSample) {
        NSUInteger slot = [self.samples indexOfObjectIdenticalTo:self.pinnedSample];
        if (slot == NSNotFound || floor(position) <= slot) position -= 1;
    }
    return position;
}

- (NSArray *)samplesForChoices:(NSArray<GAFontChoice *> *)choices {
    NSMutableArray *samples = [NSMutableArray arrayWithCapacity:choices.count];
    for (GAFontChoice *choice in choices)
        [samples addObject:[[GAComparisonSample alloc] initWithChoice:choice]];
    return samples;
}

// An import and its undo/redo can swap the row behind the same visible pin.
// Only transfer references to that exact occurrence, never to another copy.
- (void)replacePinWithSample:(GAComparisonSample *)row {
    GAComparisonSample *pin = self.pinnedSample;
    if (pin && row && pin != row) {
        if (self.comparisonSample == pin) self.comparisonSample = row;
        for (GAComparisonLoad *pending in self.loads) {
            GAComparisonInsertion *gap = pending.insertion;
            if (gap.pasteAfter && gap.preceding == pin) gap.preceding = row;
        }
    }
    self.pinnedSample = row;
}

- (void)loadSamples:(NSArray *)samples keepingComparison:(BOOL)keep matchingPinIn:(NSArray *)incoming {
    self.positionBeforePin = nil;
    self.samples = samples.mutableCopy;
    // Resolve old and incoming rows together at commit time, including a
    // reference carried from another list and rows retained only by undo.
    GAComparisonSample *pin = self.pinnedSample;
    BOOL carried = pin && ![samples containsObject:pin];
    BOOL moved = [GAComparisonSample refreshFileLocations:carried
        ? [samples arrayByAddingObject:pin] : samples];
    // A regular import can adopt a temporary reference. Reordering, copying
    // and restoring a snapshot preserve the distinction between identical rows.
    if (carried) {
        for (GAComparisonSample *row in incoming) {
            if (!GASameComparisonChoice(row.choice, pin.choice)) continue;
            [self replacePinWithSample:row];
            break;
        }
    }
    [self reloadDisplayKeepingComparison:keep pathsChanged:moved];
    [self updateListEdited];
}

- (void)duplicateRowsFrom:(GAComparisonWindowController *)source {
    // Share immutable choices only. A repeated choice can be pinned at any occurrence.
    NSMutableArray *rows = [NSMutableArray arrayWithCapacity:source.samples.count];
    for (GAComparisonSample *sample in source.samples) {
        GAComparisonSample *row = [[GAComparisonSample alloc] initWithChoice:sample.choice];
        [rows addObject:row];
        if (sample == source.pinnedSample) self.pinnedSample = row;
    }
    // A carried reference stays outside the saved order, even when it is the only row.
    if (source.pinnedSample && !self.pinnedSample)
        self.pinnedSample = [[GAComparisonSample alloc] initWithChoice:source.pinnedSample.choice];
    [self useSavedList:nil baseline:rows];
    [self loadSamples:rows keepingComparison:NO matchingPinIn:nil];
    [self restoreReadingPosition:[source readingPositionAtFraction:0] atFraction:0];
}

- (void)openSamples:(NSArray *)samples savedList:(GASavedComparison *)list restorePin:(BOOL)restore {
    [self useSavedList:list baseline:samples];
    NSNumber *pin = restore ? list.snapshot[@"pinnedIndex"] : nil;
    NSArray *refs = list.snapshot[@"fonts"];
    if (pin && pin.unsignedIntegerValue < refs.count) {
        // Identify the saved occurrence before loadSamples resolves moved files.
        // Missing fonts can shift indices and duplicates must stay distinct.
        NSUInteger index = pin.unsignedIntegerValue, skip = 0;
        NSDictionary *reference = refs[index];
        for (NSUInteger i = 0; i < index; i++)
            if ([refs[i] isEqual:reference]) skip++;
        for (GAComparisonSample *sample in samples) {
            if (![sample.choice.reference isEqual:reference]) continue;
            if (skip) { skip--; continue; }
            self.pinnedSample = sample;
            break;
        }
    }
    [self loadSamples:samples keepingComparison:NO matchingPinIn:samples];
    [self revealFirstUnpinnedSample];
}

- (void)revealFirstUnpinnedSample {
    // Revealing the always-visible pin would leave the previous list scrolled.
    NSUInteger first = self.pinnedSample ? 1 : 0;
    if (first >= self.displaySamples.count) return;
    self.list.selectionIndexes = [NSIndexSet indexSetWithIndex:[self oppositeIndex:first]];
    [self restoreReadingPosition:first atFraction:0];
}

// Only interrupted work already in the undo history travels with a snapshot.
// Fresh requests made after it must keep their own place in the queue.
- (NSArray<GAComparisonLoad *> *)recordedLoads {
    NSMutableArray *recorded = [NSMutableArray array];
    for (GAComparisonLoad *load in self.loads)
        if (load.recorded) [recorded addObject:load];
    return recorded;
}

- (GAComparisonLoad *)restoreRecordedLoads:(NSArray<GAComparisonLoad *> *)loads {
    // An edit recorded while a switch was pending can outlive that switch.
    // Restore its rows directly. Reopening it would undo a later Save or Save As.
    GAComparisonLoad *applied = self.appliedSwitch;
    NSUInteger match = applied ? [loads indexOfObjectIdenticalTo:applied] : NSNotFound;
    if (match != NSNotFound)
        loads = [loads subarrayWithRange:NSMakeRange(match + 1, loads.count - match - 1)];
    NSArray *previous = self.recordedLoads;
    for (GAComparisonLoad *load in previous)
        if (![loads containsObject:load]) [load interrupt];
    [self.loads removeObjectsInArray:previous];
    NSUInteger index = 0;
    for (GAComparisonLoad *load in loads) {
        // A later replay may have established that this request failed entirely.
        if (load.failed) continue;
        [self.loads insertObject:load atIndex:index++];
    }
    return match == NSNotFound ? nil : applied;
}

- (void)recordListChange:(GAComparisonChange)change {
    // Only a new edit breaks a sequence of switches. Queued work did so at enqueue time.
    self.pendingSwitch = nil;
    [self recordListChange:change deferred:nil];
}

// Keep the existing samples alive for undo, including duplicate rows and missing files.
- (void)recordListChange:(GAComparisonChange)change deferred:(GAComparisonLoad *)deferred {
    NSString *action;
    switch (change) {
        case GAComparisonCopyFont:
        case GAComparisonAddFonts: action = NSLocalizedString(@"Add Fonts", @"Undo adding comparison fonts"); break;
        case GAComparisonRemoveFont: action = NSLocalizedString(@"Remove from List", @"Remove a font from the comparison only"); break;
        case GAComparisonUnpin: action = NSLocalizedString(@"Unpin", @"Unpin reference font"); break;
        case GAComparisonPlacePin:
        case GAComparisonMoveFont: action = NSLocalizedString(@"Move Font", @"Undo moving a comparison font"); break;
        case GAComparisonSwitchList: action = NSLocalizedString(@"Switch List", @"Undo switching comparison lists"); break;
    }
    NSArray *rows = self.samples.copy;
    NSArray *loads = self.recordedLoads;
    // AppKit has already moved the selection to the drop slot, but displaySamples
    // still has the original order until the move is committed.
    BOOL dragging = self.draggedSample && (change == GAComparisonMoveFont ||
        change == GAComparisonPlacePin || change == GAComparisonCopyFont);
    GAComparisonSample *selection = dragging && self.draggedSample != self.pinnedSample
        ? self.draggedSample : self.selectedRow;
    GAComparisonSample *pin = self.pinnedSample;
    // Unpinning again immediately after Undo should return to the same place.
    NSNumber *positionBeforePin = change == GAComparisonUnpin ? self.positionBeforePin : nil;
    BOOL switching = change == GAComparisonSwitchList;
    // Redo of a switch undone mid-read only queues it again. Its old source
    // may have been saved under a different name before the retry.
    BOOL restoreSource = switching && !(deferred && [loads containsObject:deferred]);
    __weak GAComparisonLoad *appliedSwitch = restoreSource ? self.appliedSwitch : nil;
    GASavedComparison *list = restoreSource ? self.savedList : nil;
    NSArray *baseline = restoreSource ? self.baseline : nil;
    // Edge scrolling may have moved the list by the time a drop is accepted.
    CGFloat position = dragging ? self.dragStartPosition : [self readingPositionAtFraction:0.5];
    GAComparisonSample *anchor = [self sampleAtReadingPosition:position];
    [self.inputEditor breakUndoCoalescing];
    __weak typeof(self) weakSelf = self;
    void (^restore)(id) = ^(__unused id sender) {
        GAComparisonWindowController *target = weakSelf;
        [target noteBrowsing];
        target.pendingSwitch = nil;
        [target recordListChange:change deferred:deferred];
        GAComparisonLoad *resolved = [target restoreRecordedLoads:loads];
        if (restoreSource && !resolved) {
            target.appliedSwitch = appliedSwitch;
            [target useSavedList:list baseline:baseline];
        }
        NSArray *samples = resolved.samples ?: rows;
        // Pinning is a viewing choice. Only restore it when the edit itself
        // changed the reference, or when restoring a different list.
        GAComparisonSample *current = target.pinnedSample;
        if (switching || change == GAComparisonUnpin || change == GAComparisonPlacePin) {
            target.pinnedSample = pin;
        } else if (current && [target.samples containsObject:current] && ![samples containsObject:current]) {
            // Undoing an addition can turn an in-list reference back into a temporary one.
            [target replacePinWithSample:GASameComparisonChoice(pin.choice, current.choice) ? pin : nil];
        } else if (pin && [samples containsObject:pin] && ![target.samples containsObject:pin] &&
                   (!current || (![target.samples containsObject:current] && GASameComparisonChoice(pin.choice, current.choice)))) {
            // Redo must adopt the original occurrence even if a Shift-copy precedes it.
            [target replacePinWithSample:pin];
        }
        BOOL matchPin = resolved || (target.pinnedSample != pin && change != GAComparisonCopyFont);
        [target loadSamples:samples keepingComparison:NO matchingPinIn:matchPin ? samples : nil];
        if (resolved) {
            // The captured selection and scroll position belonged to the previous list.
            [target revealFirstUnpinnedSample];
            return;
        }
        // A later pin can shift the restored row. If it is itself pinned, keep the old position.
        CGFloat restored = pin != target.pinnedSample && anchor && anchor != target.pinnedSample
            ? [target positionForSample:anchor previousPosition:position] : position;
        // Restore an explicitly selected pin, never promote a later pin to a keyboard target.
        BOOL newlyPinned = selection == target.pinnedSample && selection != pin;
        [target selectSample:newlyPinned ? nil : selection restoringPosition:restored];
        if (positionBeforePin) target.positionBeforePin = positionBeforePin;
    };
    // A drop and several completed reads may all commit in the same event.
    // Give each its own top-level group, leaving undo/redo and nested edits alone.
    NSUndoManager *manager = self.window.undoManager;
    BOOL isolate = manager.undoRegistrationEnabled && manager.groupsByEvent && manager.groupingLevel == 0;
    if (isolate) {
        manager.groupsByEvent = NO;
        [manager beginUndoGrouping];
    }
    @try {
        // A failed retry can remove just its own step without disturbing redo.
        [manager registerUndoWithTarget:deferred ?: (id)self handler:restore];
        [manager setActionName:action];
    } @finally {
        if (isolate) {
            [manager endUndoGrouping];
            manager.groupsByEvent = YES;
        }
    }
}

- (GAComparisonInsertion *)dropInsertion {
    if (!self.dropBefore) return nil;
    return [self insertionAtRow:[self.displaySamples indexOfObjectIdenticalTo:self.dropBefore] pasteAfter:NO];
}

- (GAComparisonInsertion *)insertionAtRow:(NSUInteger)row pasteAfter:(BOOL)pasteAfter {
    if (row > self.displaySamples.count) return nil;
    GAComparisonInsertion *gap = [GAComparisonInsertion new];
    if (row < self.displaySamples.count) gap.following = self.displaySamples[row];
    // Only Paste After targets the pin. A drop before the first row follows that row.
    if (row && (pasteAfter || row > 1 || !self.pinnedSample)) gap.preceding = self.displaySamples[row - 1];
    gap.pasteAfter = pasteAfter;
    return gap;
}

- (void)insertChoices:(NSArray<GAFontChoice *> *)choices at:(GAComparisonInsertion *)gap {
    self.pendingSwitch = nil;
    GAComparisonLoad *load = [GAComparisonLoad new];
    load.change = GAComparisonCopyFont;
    load.samples = [self samplesForChoices:choices];
    load.insertion = gap;
    [self.loads addObject:load];
    [self applyReadyLoads];
}

- (void)insertLoadedSamples:(GAComparisonLoad *)load {
    NSArray<GAComparisonSample *> *added = load.samples;
    GAComparisonInsertion *gap = load.insertion;
    NSUInteger index = gap ? [gap indexInSamples:self.samples pinned:self.pinnedSample] : self.samples.count;
    // Compare actual slots before inserting. An ordinary append and Paste After
    // the last row can share a slot even though only the latter has an anchor.
    for (GAComparisonLoad *pending in self.loads) {
        GAComparisonInsertion *other = pending.insertion;
        if (!other || [other indexInSamples:self.samples pinned:self.pinnedSample] != index) continue;
        if (!other.earlierRows) other.earlierRows = [NSMutableOrderedSet orderedSet];
        [other.earlierRows addObjectsFromArray:added];
    }
    NSMutableArray *samples = self.samples.mutableCopy;
    [samples insertObjects:added
                 atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(index, added.count)]];
    CGFloat position = [self readingPositionAtFraction:0.5];
    GAComparisonSample *previous = self.selectedRow;
    BOOL selectedPin = previous && previous == self.pinnedSample;
    // Follow the same occurrence after browsing or while holding Space,
    // even when the new rows are inserted ahead of it.
    BOOL comparing = self.comparisonSample != nil;
    BOOL preserve = load.preservePosition || comparing;
    GAComparisonSample *anchor = preserve ? [self sampleAtReadingPosition:position] : nil;
    // Explicit copies keep their own slot even beside an identical temporary pin.
    [self loadSamples:samples keepingComparison:comparing
        matchingPinIn:load.change == GAComparisonAddFonts ? added : nil];
    if (selectedPin) previous = self.pinnedSample;
    if (preserve) {
        if (anchor) position = [self positionForSample:anchor previousPosition:position];
        [self selectSample:previous restoringPosition:position];
        return;
    }
    // Matching a temporary pin can absorb one of the new rows.
    GAComparisonSample *first = added.firstObject;
    if (first == self.pinnedSample) first = added.count > 1 ? added[1] : nil;
    if (first && !NSIsEmptyRect(self.viewport)) position = NAN;
    [self selectSample:first ?: previous restoringPosition:position];
}

- (void)noteBrowsing {
    // Only requests already waiting yield to the user's new position. A
    // programmatic reveal or layout pass never marks subsequent additions.
    // Undo can put an older unmarked request ahead of a marked one.
    for (GAComparisonLoad *load in self.loads) load.preservePosition = YES;
    self.pendingSelection = nil;
}

- (void)selectPathForBrowsing:(NSIndexPath *)path {
    // A click, drag or Return confirms a target even when it hasn't changed.
    [self noteBrowsing];
    if (path && [self.list.selectionIndexPaths containsObject:path]) return;
    self.list.selectionIndexPaths = path ? [NSSet setWithObject:path] : NSSet.set;
}

- (NSRect)contentRectAtPath:(NSIndexPath *)path {
    NSCollectionViewLayoutAttributes *item = [self.flow layoutAttributesForItemAtIndexPath:path];
    return item ? [GAComparisonItem contentRectForFrame:item.frame vertical:self.vertical] : NSZeroRect;
}

- (GAComparisonSample *)visibleSelection {
    GAComparisonSample *sample = self.selectedRow;
    if (!sample) return nil;
    NSIndexPath *path = self.list.selectionIndexPaths.anyObject;
    NSRect visible = sample == self.pinnedSample ? self.visibleContent : self.viewport;
    return NSIntersectsRect(visible, [self contentRectAtPath:path]) ? sample : nil;
}

- (void)openSampleAtPath:(NSIndexPath *)path hit:(GAGlyphLayoutRun *)hit {
    GAComparisonSample *sample = [self.list sampleAtPath:path];
    if (!sample) return;
    [self selectPathForBrowsing:path];
    if (![sample.choice.currentURL.path isEqual:sample.choice.url.path]) [self refreshFileLocations];
    self.openChoice(sample.choice, self.inputText, hit);
}

- (GAComparisonSample *)removeSample:(GAComparisonSample *)sample forward:(BOOL)forward {
    NSUInteger row = [self.displaySamples indexOfObjectIdenticalTo:sample];
    if (row == NSNotFound) return nil;
    [self noteBrowsing];
    // Follow reading order, skipping the pinned reference even at the end.
    GAComparisonSample *previous = row > (self.pinnedSample ? 1 : 0) ? self.displaySamples[row - 1] : nil;
    GAComparisonSample *next = row + 1 < self.displaySamples.count ? self.displaySamples[row + 1] : nil;
    BOOL removingPin = sample == self.pinnedSample;
    // The fallback is selectable on a fresh press, never by auto-repeat.
    GAComparisonSample *successor = forward ? next : previous;
    [self removeSample:sample selecting:successor ?: (previous ?: next)];
    // Removing the pin preserves the reading position, even far from the first row.
    if (removingPin && next) {
        if (!self.visibleSelection) self.list.selectionIndexes = NSIndexSet.indexSet;
        else if (self.pendingPosition) self.pendingSelection = next;
    }
    return successor;
}

- (void)removeSample:(GAComparisonSample *)sample selecting:(GAComparisonSample *)selection {
    if (self.dragSources) [self finishReordering:NO];
    [self recordListChange:[self pinForSample:sample] == GAComparisonPinTemporary
        ? GAComparisonUnpin : GAComparisonRemoveFont];
    CGFloat position = NAN;
    if (sample == self.pinnedSample) {
        // The pin occupies display index zero regardless of its saved position.
        position = [self readingPositionAtFraction:0.5] - 1;
        self.pinnedSample = nil;
    }
    NSMutableArray *samples = self.samples.mutableCopy;
    [samples removeObjectIdenticalTo:sample];
    [self loadSamples:samples keepingComparison:NO matchingPinIn:nil];
    [self selectSample:selection restoringPosition:position];
}

- (void)revealSelection {
    NSIndexPath *path = self.list.selectionIndexPaths.anyObject;
    if (!path) return;
    [self.list layoutSubtreeIfNeeded];
    NSRect visible = self.viewport;
    if (NSIsEmptyRect(visible)) return;
    NSRect content = [self contentRectAtPath:path];
    if (NSIsEmptyRect(content)) return;
    // Stop as soon as the content fits, or fills the viewport at large zoom.
    CGFloat start = self.vertical ? NSMinX(content) - NSMinX(visible) : NSMinY(content) - NSMinY(visible);
    CGFloat end = self.vertical ? NSMaxX(content) - NSMaxX(visible) : NSMaxY(content) - NSMaxY(visible);
    if (start * end <= 0) return;
    CGFloat shift = fabs(start) < fabs(end) ? start : end;
    NSRect bounds = self.scroll.contentView.bounds;
    if (self.vertical) bounds.origin.x += shift;
    else bounds.origin.y += shift;
    GAScrollToProposedBounds(self.scroll, bounds);
}

// Exclude the part of the collection that scrolls under the toolbar.
- (NSRect)visibleContent {
    if (!self.sidebarHidden) return self.list.visibleRect;
    return NSIntersectionRect(self.list.visibleRect, [self.list convertRect:self.window.contentLayoutRect fromView:nil]);
}

- (NSRect)viewport {
    NSRect visible = self.visibleContent;
    if (!self.pinnedSample) return visible;
    // A large reference can cover the entire scrollable area.
    NSRect pin, remainder;
    NSDivideRect(visible, &pin, &remainder, self.vertical ? self.flow.itemSize.width : self.flow.itemSize.height,
                 self.vertical ? NSMaxXEdge : NSMinYEdge);
    return remainder;
}

- (NSIndexSet *)fullyVisibleSamples {
    NSRect rect = self.viewport;
    NSMutableIndexSet *rows = [NSMutableIndexSet indexSet];
    for (NSCollectionViewLayoutAttributes *item in [self.flow layoutAttributesForElementsInRect:rect]) {
        NSRect content = [GAComparisonItem contentRectForFrame:item.frame vertical:self.vertical];
        if (NSContainsRect(rect, content)) [rows addIndex:[self oppositeIndex:item.indexPath.item]];
    }
    return rows;
}

// AppKit reports live scrolling separately from layout and programmatic jumps.
- (void)didLiveScroll:(NSNotification *)notification {
    [self noteBrowsing];
}

// Also cover discrete wheel events, keyboard commands and drag scrolling.
- (void)noteScrollFromOrigin:(NSPoint)origin {
    if (!NSEqualPoints(origin, self.scroll.contentView.bounds.origin)) [self noteBrowsing];
}

// Group consecutive occurrences in display order. The pin never participates.
- (void)scrollToSourceForward:(BOOL)forward {
    NSArray<GAComparisonSample *> *rows = self.displaySamples;
    NSUInteger first = self.pinnedSample ? 1 : 0;
    if (first >= rows.count) return;
    CGFloat position = [self readingPositionAtFraction:0];
    if (!isfinite(position)) return;
    // Allow for pixel rounding at a boundary restored by the previous jump.
    CGFloat step = self.vertical ? self.flow.itemSize.width : self.flow.itemSize.height;
    CGFloat tolerance = 0.5 / step;
    NSUInteger index = MIN(rows.count - 1, MAX((CGFloat)first, floor(position + tolerance)));
    // Skip a row only when its content has entirely passed the leading edge.
    if (index + 1 < rows.count) {
        NSIndexPath *path = [NSIndexPath indexPathForItem:[self oppositeIndex:index] inSection:0];
        NSRect content = [self contentRectAtPath:path];
        NSRect visible = self.viewport;
        BOOL passed = self.vertical ? NSMinX(content) >= NSMaxX(visible) : NSMaxY(content) <= NSMinY(visible);
        if (!NSIsEmptyRect(content) && passed) index++;
    }
    BOOL clippedTail = NO;
    if (forward || (position > index + tolerance && [self readingPositionAtFraction:1] >= rows.count - tolerance)) {
        GAFontChoice *current = rows[index].choice;
        NSUInteger next = index + 1;
        while (next < rows.count && GASameComparisonFile(rows[next].choice, current)) next++;
        if (forward) {
            if (next < rows.count) [self restoreReadingPosition:next atFraction:0];
            return;
        }
        // A short last group couldn't reach the leading edge. Go back to the
        // first row of the group still partly visible above it, not past it.
        clippedTail = next < rows.count;
    }
    // The preceding row belongs to this group unless we're already at its start.
    if (!clippedTail && index > first) index--;
    GAFontChoice *target = rows[index].choice;
    while (index > first && GASameComparisonFile(rows[index - 1].choice, target)) index--;
    [self restoreReadingPosition:index atFraction:0];
}

// Navigation moves the viewport without changing the implicit keyboard target.
- (BOOL)scrollForEvent:(NSEvent *)event fromPreview:(BOOL)preview {
    // With the sidebar open, Up/Down belong to saved lists and Left/Right
    // always browse files. Option continues to work along either axis.
    BOOL horizontalKey = event.keyCode == 123 || event.keyCode == 124;
    BOOL verticalKey = event.keyCode == 125 || event.keyCode == 126;
    BOOL group = (horizontalKey || verticalKey) && GAModifiersAre(event.modifierFlags, NSEventModifierFlagOption);
    if (GAModifiersAre(event.modifierFlags, 0)) group = self.sidebarHidden && self.vertical ? verticalKey : horizontalKey;
    SEL command = group ? NULL : GAPreviewCommandForEvent(event);
    BOOL start = command == @selector(moveToBeginningOfDocument:);
    BOOL end = command == @selector(moveToEndOfDocument:);
    BOOL page = command == @selector(pageUp:) || command == @selector(pageDown:);
    if (!preview && !group && !page) return NO;
    BOOL sideways = command == @selector(moveLeft:) || command == @selector(moveRight:);
    if (!group && !start && !end && !page && !sideways && command != @selector(moveUp:) && command != @selector(moveDown:))
        return NO;
    if (!self.displaySamples.count || (sideways && !self.vertical) || NSIsEmptyRect(self.viewport)) return YES;
    [self.scroll layoutSubtreeIfNeeded];
    NSRect bounds = self.scroll.contentView.bounds;
    NSPoint origin = bounds.origin;
    if (group) {
        BOOL forward = verticalKey ? event.keyCode == 125 : event.keyCode == (self.vertical ? 123 : 124);
        [self scrollToSourceForward:forward];
        [self noteScrollFromOrigin:origin];
        return YES;
    }
    if (start || end) {
        NSRect limits = GAScrollPositionLimits(self.scroll);
        if (self.vertical) bounds.origin.x = start ? NSMaxX(limits) : NSMinX(limits);
        else bounds.origin.y = start ? NSMinY(limits) : NSMaxY(limits);
    } else {
        CGFloat step = self.vertical ? self.flow.itemSize.width : self.flow.itemSize.height;
        if (page) step *= MAX(1, self.fullyVisibleSamples.count);
        BOOL forward = command == @selector(moveDown:) || command == @selector(moveLeft:) || command == @selector(pageDown:);
        if (self.vertical) bounds.origin.x += forward ? -step : step;
        else bounds.origin.y += forward ? step : -step;
    }
    GAScrollToProposedBounds(self.scroll, bounds);
    [self noteScrollFromOrigin:origin];
    return YES;
}

// Fractional row in reading order, measured in the scrollable part only.
// Zero tracks the edge beside the pin, one half tracks the viewport center.
- (CGFloat)readingPositionAtFraction:(CGFloat)fraction {
    NSRect rect = self.visibleContent;
    if (!self.displaySamples.count || NSIsEmptyRect(rect)) return NAN;
    CGFloat start = [self positionInList:NSMakePoint(NSMaxX(rect), NSMinY(rect))];
    if (self.vertical) start = self.displaySamples.count - start;
    CGFloat span = self.vertical ? NSWidth(rect) / self.flow.itemSize.width : NSHeight(rect) / self.flow.itemSize.height;
    // When the pin fills the window, keep the reading position at its far edge.
    CGFloat pin = self.pinnedSample ? 1 : 0;
    return start + pin + fraction * MAX(0, span - pin);
}

// Keep either edge in place across reflow. When everything fits, prefer the
// beginning. In the middle, keep the same font and offset under the center.
- (GAComparisonAnchor)readingAnchor {
    CGFloat first = self.pinnedSample ? 1 : 0;
    CGFloat last = self.displaySamples.count;
    CGFloat step = self.vertical ? self.flow.itemSize.width : self.flow.itemSize.height;
    CGFloat tolerance = 0.5 / MAX(1, step);
    CGFloat start = [self readingPositionAtFraction:0];
    if (start <= first + tolerance) return (GAComparisonAnchor){first, 0};
    CGFloat end = [self readingPositionAtFraction:1];
    if (end >= last - tolerance) return (GAComparisonAnchor){last, 1};
    return (GAComparisonAnchor){(start + end) * 0.5, 0.5};
}

// A pin can change the display order. Follow the exact occurrence among duplicates.
- (GAComparisonSample *)sampleAtReadingPosition:(CGFloat)position {
    return position >= (self.pinnedSample ? 1 : 0) && position < self.displaySamples.count
        ? self.displaySamples[(NSUInteger)position] : nil;
}

- (CGFloat)positionForSample:(GAComparisonSample *)sample previousPosition:(CGFloat)position {
    NSUInteger index = [self.displaySamples indexOfObjectIdenticalTo:sample];
    return index == NSNotFound ? position : index + (position - floor(position));
}

- (void)restoreReadingPosition:(CGFloat)position atFraction:(CGFloat)fraction {
    if (!isfinite(position)) return;
    [self.list layoutSubtreeIfNeeded];
    CGFloat current = [self readingPositionAtFraction:fraction];
    if (!isfinite(current)) return;
    NSRect bounds = self.scroll.contentView.bounds;
    if (self.vertical) bounds.origin.x += (current - position) * self.flow.itemSize.width;
    else bounds.origin.y += (position - current) * self.flow.itemSize.height;
    GAScrollToProposedBounds(self.scroll, bounds);
    // A large batch can publish a provisional size before its final measurement.
    if ([self awaitingFinalFit]) {
        self.pendingPosition = ^(GAComparisonWindowController *target) {
            [target restoreReadingPosition:position atFraction:fraction];
        };
        self.pendingSelection = nil;
    }
}

- (BOOL)awaitingFinalFit {
    return self.currentFit && !self.fits[@(round(self.depth))];
}

- (NSUInteger)centralSample {
    NSRect rect = self.viewport;
    if (!self.displaySamples.count || NSIsEmptyRect(rect)) return NSNotFound;
    NSPoint center = NSMakePoint(NSMidX(rect), NSMidY(rect));
    // A short list can put the center in blank space below or to the left.
    CGFloat position = [self positionInList:center];
    return [self oppositeIndex:MIN(self.displaySamples.count - 1, (NSUInteger)MAX(0, position))];
}

- (void)selectVisibleSample {
    NSIndexSet *rows = self.fullyVisibleSamples;
    NSUInteger row = self.selectedSample;
    if (![rows containsIndex:row]) row = rows.firstIndex;
    if (row == NSNotFound) row = self.centralSample;
    if (row == NSNotFound || (self.pinnedSample && row == 0)) return;
    [self selectPathForBrowsing:[NSIndexPath indexPathForItem:[self oppositeIndex:row] inSection:0]];
}

#pragma mark - Input

- (NSText *)windowWillReturnFieldEditor:(NSWindow *)sender toObject:(id)client {
    return client == self.input ? self.inputEditor : nil;
}

- (BOOL)canUseSavedText { return YES; }

- (GAGlyphInputEditor *)focusInputEditor {
    if (!GAEndInputEditingOutsideWindow(self.window)) return nil;
    if (!self.window.isKeyWindow) [self.window makeKeyAndOrderFront:nil];
    if (!self.input.currentEditor && ![self.window makeFirstResponder:self.input]) return nil;
    [self prepareInputEditor];
    return (GAGlyphInputEditor *)self.input.currentEditor;
}

- (void)applyInputText:(NSString *)text append:(BOOL)append {
    [[self focusInputEditor] insertTextAsSeparateEdit:text append:append];
}

- (BOOL)canPasteFontsFromPasteboard:(NSPasteboard *)board {
    if (GAChoicesOnPasteboard(board)) return YES;
    if (!self.addFonts || ![board.types containsObject:NSPasteboardTypeFileURL]) return NO;
    NSArray *types = [GAFontContentTypes() arrayByAddingObject:UTTypeDirectory];
    return [board canReadObjectForClasses:@[NSURL.class] options:@{
        NSPasteboardURLReadingFileURLsOnlyKey: @YES,
        NSPasteboardURLReadingContentsConformToTypesKey: [types valueForKey:@"identifier"]
    }];
}

- (BOOL)pasteFontsFromPasteboard:(NSPasteboard *)board at:(GAComparisonInsertion *)gap {
    NSArray<GAFontChoice *> *choices = GAChoicesOnPasteboard(board);
    if (choices) {
        [self insertChoices:choices at:gap];
        return YES;
    }
    if (!self.addFonts || ![board.types containsObject:NSPasteboardTypeFileURL]) return NO;
    NSArray *urls = GAFontURLsFromPasteboard(board);
    if (!urls.count) return NO;
    self.addFonts(urls, gap);
    return YES;
}

// The saved-list table also reaches this controller through the responder chain.
- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    if (item.action == @selector(paste:)) {
        NSPasteboard *board = NSPasteboard.generalPasteboard;
        return [self canPasteFontsFromPasteboard:board] ||
            (![board.types containsObject:NSPasteboardTypeFileURL] && [board.types containsObject:NSPasteboardTypeString]);
    }
    return YES;
}

- (void)paste:(id)sender {
    NSPasteboard *board = NSPasteboard.generalPasteboard;
    if ([self pasteFontsFromPasteboard:board at:nil]) return;
    // The list should never append Finder's fallback file names as text.
    if ([board.types containsObject:NSPasteboardTypeFileURL]) {
        NSBeep();
        return;
    }
    [self appendTextFromPasteboard:board];
}

- (BOOL)appendTextFromPasteboard:(NSPasteboard *)board {
    NSString *text = [board stringForType:NSPasteboardTypeString];
    if (!text.length) return NO;
    GAGlyphInputEditor *editor = [self focusInputEditor];
    if (!editor) return NO;
    [editor insertTextAsSeparateEdit:GANormalizeInputLineBreaks(text) append:YES];
    return YES;
}

- (void)prepareInputEditor {
    self.inputEditor.richText = NO;
    self.inputEditor.usesFontPanel = NO;
    self.inputEditor.typingAttributes = GAInputTextAttributes(self.input.font, NSColor.controlTextColor);
}

- (void)controlTextDidBeginEditing:(NSNotification *)notification {
    [self prepareInputEditor];
}

- (void)undoDidChange:(NSNotification *)notification {
    if (!self.input.currentEditor) self.input.attributedStringValue = self.inputEditor.textStorage;
    [self updateInputText];
    [self applyReadyLoads];
}

- (void)updateInputText {
    // List edits can be undone while the field editor is still composing.
    if (self.inputEditor.hasMarkedText) return;
    NSString *text = GAModelStringFromFieldText(self.inputEditor.textStorage);
    if ([self.inputText isEqual:text]) return;
    self.pendingSwitch = nil;
    [self endComparison];
    GAComparisonAnchor anchor = self.readingAnchor;
    self.inputText = text;
    [self fitText];
    [self restoreReadingPosition:anchor.position atFraction:anchor.fraction];
}

- (void)controlTextDidChange:(NSNotification *)notification {
    [self updateInputText];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command {
    if (textView.hasMarkedText) return NO;
    if (command == @selector(insertTab:) || command == @selector(insertBacktab:)) {
        NSString *next = GANextSavedText(self.inputText, command == @selector(insertBacktab:));
        if (next) [self applyInputText:next append:NO];
        return YES;
    }
    if (command == @selector(insertNewlineIgnoringFieldEditor:)) {
        [textView insertText:@"\n" replacementRange:textView.selectedRange];
        return YES;
    }
    if (command != @selector(insertNewline:) && command != @selector(cancelOperation:)) return NO;
    if (!self.sidebarHidden) {
        [self.window makeFirstResponder:self.sidebar.tableView];
        return YES;
    }
    [self.window makeFirstResponder:self.list];
    if (command != @selector(cancelOperation:)) [self selectVisibleSample];
    return YES;
}

#pragma mark - Preview layout

- (void)windowDidBecomeKey:(NSNotification *)notification {
    [self refreshFileLocations];
}
- (void)windowDidResignKey:(NSNotification *)notification {
    self.list.repeatDeleteTarget = nil;
    [self endComparison];
}
- (void)windowWillClose:(NSNotification *)notification {
    for (GAComparisonLoad *load in self.loads) [load interrupt];
    [self.loads removeAllObjects];
    [self endComparison];
    self.currentFit = nil;
}
- (void)clipBoundsDidChange:(NSNotification *)notification {
    self.pendingPosition = nil;
    self.pendingSelection = nil;
    self.positionBeforePin = nil;
    if (self.vertical) [self updateItemSizeForViewport:self.scroll.contentSize];
    // Edge scrolling can move rows beneath a stationary pointer.
    if (self.dragPreview && !self.pendingLandings) [self updateDragSlots];
    [self updateToolbarAppearance];
}

// A pinned row and the toolbar share a stationary background. Keep the
// scrolling document below the toolbar, including during elastic scrolling.
- (void)setToolbarJoined:(BOOL)joined {
    joined = joined && self.sidebarHidden;
    if (self.pinnedScrollTop.active == joined) return;
    self.pinnedScrollTop.active = joined;
    [self.window.contentView.superview layoutSubtreeIfNeeded];
    [self updateToolbarAppearance];
}

- (void)updateToolbarAppearance {
    if (!self.sidebarHidden) {
        GASetToolbarSeparatorStyle(self.window, NSTitlebarSeparatorStyleNone);
        return;
    }
    if (self.vertical) {
        GASetToolbarSeparatorStyle(self.window, NSTitlebarSeparatorStyleLine);
        return;
    }
    NSClipView *clip = self.scroll.contentView;
    // The comparison list is flipped. Use the same constrained top edge as
    // the glyph table, so elastic scrolling cannot trigger the separator.
    BOOL overlap = clip && !self.pinnedSample &&
        NSMinY([clip constrainBoundsRect:clip.bounds]) - NSMinY(GAScrollPositionLimits(self.scroll)) > 0.5;
    GASetToolbarSeparatorStyle(self.window, overlap ? NSTitlebarSeparatorStyleAutomatic : NSTitlebarSeparatorStyleNone);
}

- (void)windowDidResize:(NSNotification *)notification {
    self.inputWidthLimit.constant = NSWidth(self.window.frame);
    [self updateItemSizeForViewport:self.scroll.contentSize];
}
- (void)zoomIn { [self resizeToDepth:self.depth * GAGlyphZoomStep]; }
- (void)zoomOut { [self resizeToDepth:self.depth / GAGlyphZoomStep]; }
- (void)resetZoom { [self resizeToDepth:GADefaultPreviewDepth]; }

- (void)magnify:(GAMagnificationGestureRecognizer *)pinch {
    if (pinch.state != NSGestureRecognizerStateBegan && pinch.state != NSGestureRecognizerStateChanged) return;
    [self resizeToDepth:self.depth * [pinch consumeScaleWithTrackpadSensitivity:0.8]];
}

- (BOOL)canZoomBy:(CGFloat)factor {
    return fabs(GAComparisonDepth(self.depth * factor) - self.depth) >= 1e-9;
}

- (void)resizeToDepth:(CGFloat)depth {
    depth = GAComparisonDepth(depth);
    CGFloat previous = self.depth;
    if (fabs(depth - previous) < 1e-9) return;
    if (self.displaySamples.count) [self noteBrowsing];
    // Each provisional and final layout preserves the scroll ratio. A pending
    // row anchor from before the zoom must not override it when fitting ends.
    self.pendingPosition = nil;
    self.depth = depth;
    if (round(previous) == round(depth)) {
        // The point-size cap can change before the available area rounds up.
        if (self.fits[@(round(depth))]) [self fitDepth];
    } else [self updateItemSizeForViewport:self.scroll.contentSize];
}

- (CGFloat)maximumPointSize {
    return self.depth * 0.6;
}

- (void)toggleWritingDirection:(id)sender {
    if (self.displaySamples.count) [self noteBrowsing];
    [self endComparison];
    GAComparisonAnchor anchor = self.readingAnchor;
    id clicked = [sender isKindOfClass:NSMenuItem.class] ? [sender representedObject] : nil;
    NSUInteger row = clicked && clicked != self.pinnedSample ? [self.displaySamples indexOfObjectIdenticalTo:clicked] : NSNotFound;
    NSUInteger selected = self.selectedSample;
    GAComparisonFit *previous = self.fits[@(round(self.depth))];
    // Restore the full-height clip while rows still run horizontally. The
    // native top inset settles after the resize, before we size columns.
    if (!self.vertical) [self setToolbarJoined:NO];
    self.vertical = !self.vertical;
    self.currentFit = nil;
    [self updateDirection];
    self.otherDirectionFit = previous;
    [self.list reloadData];
    if (selected < self.displaySamples.count) self.list.selectionIndexes = [NSIndexSet indexSetWithIndex:[self oppositeIndex:selected]];
    // Only a context click on a scrolling row requests its midpoint.
    if (row != NSNotFound && !NSIsEmptyRect(self.viewport)) anchor = (GAComparisonAnchor){row + 0.5, 0.5};
    [self restoreReadingPosition:anchor.position atFraction:anchor.fraction];
    [self updateToolbarAppearance];
}

- (void)updateDirection {
    self.scroll.scrollsHorizontally = self.vertical;
    self.scroll.hasHorizontalScroller = self.vertical;
    self.scroll.hasVerticalScroller = !self.vertical;
    self.flow.scrollDirection = self.vertical ? NSCollectionViewScrollDirectionHorizontal : NSCollectionViewScrollDirectionVertical;
    [self setToolbarJoined:self.pinnedSample && !self.vertical];
    [self.scroll tile];
    [self updateItemSizeForViewport:self.scroll.contentSize];
}

- (void)updateColumnInset:(CGFloat)width {
    CGFloat gap = self.vertical ? MAX(0, floor(width) - self.flow.itemSize.width * self.displaySamples.count) : 0;
    if (gap != self.flow.sectionInset.left) {
        self.flow.sectionInset = NSEdgeInsetsMake(0, gap, 0, 0);
        self.list.backgroundView.needsDisplay = YES;
    }
}

- (void)updateItemSizeForViewport:(NSSize)viewport {
    NSEdgeInsets insets = self.scroll.contentInsets;
    viewport.height -= insets.top + insets.bottom;
    viewport.width -= insets.left + insets.right;
    CGFloat length = floor(self.vertical ? viewport.height : viewport.width);
    if (length < 1) return;
    NSSize size = [GAComparisonItem itemSizeForLength:length depth:round(self.depth) vertical:self.vertical];
    NSSize old = self.maximumItemSize;
    if (NSEqualSizes(old, size) && (self.currentFit || !self.displaySamples.count)) {
        [self updateColumnInset:viewport.width];
        return;
    }
    // The space used for fitting must not shrink with the displayed rows.
    self.maximumItemSize = size;
    if (self.currentFit) {
        if (self.vertical) size.width = self.flow.itemSize.width;
        else size.height = self.flow.itemSize.height;
    }
    self.flow.itemSize = size;
    [self updateColumnInset:viewport.width];
    [self.flow invalidateLayout];
    self.list.backgroundView.needsDisplay = YES;
    BOOL sameLength = self.vertical ? old.height == size.height : old.width == size.width;
    // Recheck the previous limiting fonts first even when line length changes.
    // Otherwise the first batch can make text grow while the window shrinks.
    if (!self.currentFit || !sameLength) [self.fits removeAllObjects];
    [self fitDepth];
}

- (void)fitText {
    [self.fits removeAllObjects];
    self.otherDirectionFit = nil;
    [self fitDepth];
}

- (NSArray<GAComparisonSample *> *)initialSamples {
    // Remeasure up to three surviving rows. Never carry their old size limits
    // into a new layout or let a removed font constrain the remaining rows.
    NSMutableArray *first = [NSMutableArray arrayWithCapacity:3];
    for (GAComparisonSample *sample in self.currentFit.limitingSamples)
        if ([self.displaySamples indexOfObjectIdenticalTo:sample] != NSNotFound) [first addObject:sample];
    if (first.count) return first;

    // Width variants may be grouped at the end of a large VF.
    NSMutableArray<GAComparisonSample *> *wide = [NSMutableArray array];
    CGFloat maxWidth = 0;
    for (GAComparisonSample *sample in self.displaySamples) {
        CGFloat width = [sample.choice.instance.coordinates[@((uint32_t)'wdth')] doubleValue];
        if (width <= 0 || width < maxWidth) continue;
        if (width > maxWidth) {
            maxWidth = width;
            [wide removeAllObjects];
        }
        [wide addObject:sample];
    }
    if (!wide.count) return @[];
    GAComparisonSample *largest = wide.firstObject;
    CGFloat maximum = 0;
    NSDictionary *attributes = @{NSFontAttributeName:[NSFont systemFontOfSize:self.maximumPointSize]};
    for (GAComparisonSample *sample in wide) {
        CGFloat value = self.inputText.length
            ? [sample.choice.instance.coordinates[@((uint32_t)'wght')] doubleValue]
            : [sample.choice.title sizeWithAttributes:attributes].width;
        if (value > maximum) {
            maximum = value;
            largest = sample;
        }
    }
    return [NSOrderedSet orderedSetWithArray:@[largest, wide.firstObject, wide.lastObject]].array;
}

// Only depth changes while zooming. Reuse completed measurements, or start
// with the fonts that constrained the last size before checking the whole list.
- (void)fitDepth {
    self.pendingPosition = nil;
    self.pendingSelection = nil;
    if (!self.displaySamples.count) {
        self.currentFit = nil;
        return;
    }
    NSSize area = [GAComparisonItem previewAreaForSize:self.maximumItemSize vertical:self.vertical];
    NSNumber *depth = @(self.vertical ? area.width : area.height);
    if ([self.otherDirectionFit matchesArea:area vertical:self.vertical])
        self.fits[depth] = self.otherDirectionFit;
    GAComparisonFit *cached = self.fits[depth];
    if (cached) {
        self.currentFit = cached;
        if (cached.measuredPointSize == MIN(self.maximumPointSize, cached.pointSize)) {
            [self showCurrentFitRefreshingLayout:YES];
        } else {
            [self.fits removeObjectForKey:depth];
            [self measureSamples:self.displaySamples.copy from:0 skipping:nil fit:cached depth:depth];
        }
        return;
    }
    NSArray *first = self.initialSamples;
    GAComparisonFit *fit = [[GAComparisonFit alloc] initWithArea:area vertical:self.vertical];
    self.currentFit = fit;
    for (GAComparisonSample *sample in first) [fit includeSample:sample text:self.inputText usingView:self.measure];
    // The snapshot also keeps a reorder during a measurement from skipping a font.
    [self measureSamples:self.displaySamples.copy from:0 skipping:first fit:fit depth:depth];
}

- (void)measureSamples:(NSArray<GAComparisonSample *> *)samples from:(NSUInteger)start
              skipping:(NSArray *)first fit:(GAComparisonFit *)fit depth:(NSNumber *)depth {
    if (self.currentFit != fit) return;
    // On the second pass no fonts are skipped. A font that didn't limit the
    // type size may still take the most lines at the final shared size.
    BOOL fitting = first != nil;
    BOOL needsPreview = start == 0 && fit.measuredPointSize == 0;
    CGFloat size = MIN(self.maximumPointSize, fit.pointSize);
    if (!fitting && fit.measuredPointSize != size) start = 0;
    CFTimeInterval deadline = self.sizingOpeningBatch ? INFINITY : CACurrentMediaTime() + 0.006;
    for (NSUInteger i = start; i < samples.count; i++) {
        GAComparisonSample *sample = samples[i];
        @autoreleasepool {
            if (fitting) {
                if ([first containsObject:sample]) continue;
                [fit includeSample:sample text:self.inputText usingView:self.measure];
            } else {
                [fit measureDepthOfSample:sample text:self.inputText pointSize:size usingView:self.measure];
                if (fit.usedDepth >= depth.doubleValue) break;
            }
        }
        if (CACurrentMediaTime() >= deadline && i+1 < samples.count) {
            // Publish once on the first yield. The second pass can begin with
            // much shorter lines than the ones that determined the shared size.
            if (needsPreview) {
                CGFloat previewSize = MIN(self.maximumPointSize, fit.pointSize);
                for (GAComparisonSample *candidate in [fit.limitingSamples arrayByAddingObject:sample])
                    [fit measureDepthOfSample:candidate text:self.inputText pointSize:previewSize usingView:self.measure];
                [self showCurrentFitRefreshingLayout:YES];
            }
            __weak typeof(self) weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf measureSamples:samples from:i+1 skipping:first fit:fit depth:depth];
            });
            return;
        }
    }
    if (fitting) {
        [self measureSamples:samples from:0 skipping:nil fit:fit depth:depth];
        return;
    }
    self.fits[depth] = fit;
    void (^restorePosition)(GAComparisonWindowController *) = self.pendingPosition;
    GAComparisonSample *selection = self.pendingSelection;
    self.pendingPosition = nil;
    self.pendingSelection = nil;
    [self showCurrentFitRefreshingLayout:needsPreview];
    if (restorePosition) restorePosition(self);
    if (selection && selection == self.selectedRow) {
        // With a preserved position, the successor must remain visible without scrolling.
        if (!restorePosition) [self revealSelection];
        else if (!self.visibleSelection) self.list.selectionIndexes = NSIndexSet.indexSet;
    }
}

- (void)showCurrentFitRefreshingLayout:(BOOL)refresh {
    GAComparisonFit *fit = self.currentFit;
    CGFloat length = self.vertical ? self.maximumItemSize.height : self.maximumItemSize.width;
    CGFloat depth = MAX(1, MIN(round(self.depth), fit.usedDepth));
    NSSize size = [GAComparisonItem itemSizeForLength:length depth:depth vertical:self.vertical];
    BOOL resized = !NSEqualSizes(size, self.flow.itemSize);
    if (!refresh && !resized && self.pointSize == fit.measuredPointSize) return;
    self.pointSize = fit.measuredPointSize;
    if (resized) {
        GAPreserveScrollPosition(self.scroll, ^{
            self.flow.itemSize = size;
            [self updateColumnInset:self.scroll.contentSize.width];
            [self.flow invalidateLayout];
            self.list.backgroundView.needsDisplay = YES;
        });
    }
    [self updateVisibleItemsRefreshingText:YES];
}

- (void)updateVisibleItemsRefreshingText:(BOOL)refresh {
    for (NSIndexPath *path in self.list.indexPathsForVisibleItems) {
        if ((NSUInteger)path.item >= self.displaySamples.count) continue;
        GAComparisonItem *item = (id)[self.list itemAtIndexPath:path];
        [self configureItem:item index:path.item refresh:refresh];
    }
}

- (void)configureItem:(GAComparisonItem *)item index:(NSUInteger)index refresh:(BOOL)refresh {
    GAComparisonSample *sample = (self.dragPreview ?: self.displaySamples)[[self oppositeIndex:index]];
    // AppKit can retain a row at its old index after a move across the viewport.
    if (refresh || item.representedObject != sample) {
        [item showSample:sample text:self.inputText vertical:self.vertical pointSize:self.pointSize
                    size:self.flow.itemSize colors:self.previewColors pin:[self pinForSample:sample]];
        if (self.comparisonSample) [self showReferenceInItem:item];
    }
    [item setDragHidden:!self.pendingLandings && [self.dragSlots containsIndex:index] lifting:NO];
}

- (NSInteger)collectionView:(NSCollectionView *)view numberOfItemsInSection:(NSInteger)section {
    return self.displaySamples.count;
}

- (NSCollectionViewItem *)collectionView:(NSCollectionView *)view itemForRepresentedObjectAtIndexPath:(NSIndexPath *)path {
    GAComparisonItem *item = [view makeItemWithIdentifier:@"Sample" forIndexPath:path];
    [self configureItem:item index:path.item refresh:YES];
    return item;
}

#pragma mark - Background reads

- (void)enqueueFontRead:(GAFontBatch *(^)(NSProgress *))read
              savedList:(GASavedComparison *)list at:(GAComparisonInsertion *)insertion
             completion:(void (^)(GAFontBatch *))completion {
    GAComparisonLoad *load = [GAComparisonLoad new];
    // Paste After keeps every imported row, even when the clicked pin has no saved slot.
    if (list) load.change = GAComparisonSwitchList;
    else load.change = insertion.pasteAfter ? GAComparisonCopyFont : GAComparisonAddFonts;
    // An empty list can commit immediately through normal switch and undo handling.
    if (list.empty) load.samples = @[];
    else load.read = read;
    load.savedList = list;
    load.insertion = insertion;
    load.completion = completion;
    // Only consecutive switches with no intervening edit supersede each other.
    if (list && self.pendingSwitch) {
        [self.pendingSwitch interrupt];
        [self.loads removeObjectIdenticalTo:self.pendingSwitch];
    }
    self.pendingSwitch = list ? load : nil;
    [self.loads addObject:load];
    if (list) [self syncSidebarSelection];
    [self applyReadyLoads];
}

- (void)startReading:(GAComparisonLoad *)load {
    if (load.progress) return;
    NSProgress *attempt = [NSProgress discreteProgressWithTotalUnitCount:-1];
    load.progress = attempt;
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.fontReadQueue, ^{
        if (attempt.cancelled) return;
        // A completed batch may still be waiting for its main-thread callback
        // when interrupted. The serial reader can reuse it on the next attempt.
        if (!load.batch) {
            GAFontBatch *batch = load.read(attempt);
            if (attempt.cancelled) return;
            load.batch = batch;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            GAComparisonWindowController *owner = weakSelf;
            if (!owner || load.progress != attempt) return;
            load.progress = nil;
            load.samples = [owner samplesForChoices:load.batch.choices];
            load.read = nil;
            [owner applyReadyLoads];
        });
    });
}

- (void)commitLoad:(GAComparisonLoad *)load atIndex:(NSUInteger)index {
    // Reserve a separate undo step for each earlier request. The switch's
    // snapshot includes these steps, so finishing a replay never registers an
    // edit on top of a user's redo stack.
    if (!load.recorded) {
        for (NSUInteger i = 0; i < index; i++) {
            GAComparisonLoad *older = self.loads[i];
            if (older.recorded || older.failed) continue;
            [self recordListChange:older.change deferred:older];
            older.recorded = YES;
        }
        [self recordListChange:load.change deferred:nil];
    }
    [self.loads removeObjectsInRange:NSMakeRange(0, index + 1)];
    if (load.change == GAComparisonSwitchList) {
        self.appliedSwitch = load.recorded ? load : nil;
        [self openSamples:load.samples savedList:load.savedList restorePin:NO];
    } else {
        [self insertLoadedSamples:load];
    }
}

// pendingSwitch only tracks switches that a subsequent switch may cancel.
- (NSUInteger)latestSwitchIndex {
    for (NSUInteger i = self.loads.count; i > 0; i--)
        if (self.loads[i - 1].change == GAComparisonSwitchList) return i - 1;
    return NSNotFound;
}

- (void)applyReadyLoads {
    while (self.loads.count) {
        // Prioritize the newest switch. If it fails, the original queue is
        // still intact, including any additions requested after the switch.
        NSUInteger index = self.latestSwitchIndex;
        if (index == NSNotFound) index = 0;
        // A restored switch must also preempt an in-flight retry.
        for (NSUInteger i = 0; i < index; i++) [self.loads[i] interrupt];
        if (self.loadDeferrals) {
            // A drag or sheet defers presentation, not the background reads.
            for (NSUInteger i = index; i < self.loads.count; i++)
                if (!self.loads[i].samples) [self startReading:self.loads[i]];
            return;
        }
        GAComparisonLoad *load = self.loads[index];
        if (!load.samples) {
            [self startReading:load];
            return;
        }
        if (load == self.pendingSwitch) self.pendingSwitch = nil;
        if (!load.failed) {
            [self commitLoad:load atIndex:index];
        } else {
            [self.loads removeObjectAtIndex:index];
            if (load.savedList) [self syncSidebarSelection];
            if (load.recorded) [self.window.undoManager removeAllActionsWithTarget:load];
        }
        // Report failures and update Open Recent only on the first application.
        if (load.completion && load.batch) load.completion(load.batch);
        load.completion = nil;
        load.batch = nil;
    }
}

- (void)resumeFontLoads {
    self.loadDeferrals--;
    [self applyReadyLoads];
}

- (void)presentSaveSheet:(NSAlert *)alert completion:(void (^)(NSModalResponse))completion {
    self.loadDeferrals++;
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        // The naming sheet can open a replacement sheet in its completion.
        completion(response);
        [self resumeFontLoads];
    }];
}

#pragma mark - Reordering

- (void)beginRowDrag:(NSIndexPath *)path {
    self.loadDeferrals++;
    self.dragStartPosition = [self readingPositionAtFraction:0.5];
    self.dragSources = [NSIndexSet indexSetWithIndex:path.item];
    self.draggedSample = self.displaySamples[[self oppositeIndex:path.item]];
    self.dragLeftPin = self.draggedSample != self.pinnedSample;
    self.lastPinScroll = 0;
}

- (BOOL)updateDragSourceForShift {
    BOOL copy = (NSEvent.modifierFlags & NSEventModifierFlagShift) != 0;
    if (!self.dragSources || self.preparedDrop) return copy;
    if (copy && self.dragSlots) {
        // Shift can be pressed after the collection has already made room.
        [self restoreDragPreview];
        self.dragSlots = nil;
        [self updateVisibleItemsRefreshingText:NO];
    } else if (!copy && !self.dragSlots) {
        // Wait for AppKit's first drag update before lifting either kind of row.
        self.dragSlots = self.dragSources;
        NSIndexPath *path = [NSIndexPath indexPathForItem:self.dragSources.firstIndex inSection:0];
        GAComparisonItem *item = (id)[self.list itemAtIndexPath:path];
        [item setDragHidden:YES lifting:YES];
    }
    return copy;
}

// Move empty slots, never a second copy of the glyphs riding under the pointer.
// The saved order stays unchanged until the drop is accepted.
- (void)moveDragSlotsTo:(NSIndexSet *)slots {
    NSIndexSet *old = self.dragSlots;
    if ([old isEqualToIndexSet:slots]) return;
    NSCollectionView *view = self.list;
    NSCollectionView *updates = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ? view : view.animator;
    [updates performBatchUpdates:^{
        NSUInteger from = [self oppositeIndex:old.firstIndex];
        NSUInteger to = [self oppositeIndex:slots.firstIndex];
        GAComparisonSample *moving = self.dragPreview[from];
        [self.dragPreview removeObjectAtIndex:from];
        [self.dragPreview insertObject:moving atIndex:to];
        self.dragSlots = slots;
        [view moveItemAtIndexPath:[NSIndexPath indexPathForItem:old.firstIndex inSection:0]
                      toIndexPath:[NSIndexPath indexPathForItem:slots.firstIndex inSection:0]];
    } completionHandler:nil];
    [self updateVisibleItemsRefreshingText:NO];
}

- (CGFloat)positionInList:(NSPoint)point {
    return self.vertical ? (point.x - self.flow.sectionInset.left) / self.flow.itemSize.width
                         : point.y / self.flow.itemSize.height;
}

- (NSUInteger)insertionSlotAtPoint:(NSPoint)point {
    // A drag above the scrolling rows targets their leading edge, even when
    // the reference covers several different insertion slots during scrolling.
    if (self.pinnedSample) {
        if (self.vertical) point.x = MIN(point.x, NSMaxX(self.viewport));
        else point.y = MAX(point.y, NSMinY(self.viewport));
    }
    return MIN((NSInteger)self.displaySamples.count, MAX(0, lround([self positionInList:point])));
}

- (void)scrollOverPinAtLocation:(NSPoint)location {
    if (!self.pinnedSample) return;
    NSPoint point = [self.list convertPoint:location fromView:nil];
    NSRect viewport = self.viewport;
    if (NSIsEmptyRect(viewport) || !NSPointInRect(point, self.visibleContent) || NSPointInRect(point, viewport)) {
        self.lastPinScroll = 0;
        return;
    }
    // AppKit sends periodic draggingUpdated: calls even when the pointer rests.
    // Limit elapsed time so a pause in delivery cannot jump several rows.
    CFTimeInterval now = CACurrentMediaTime();
    CGFloat distance = 120 * MIN(0.05, now - self.lastPinScroll);
    if (distance < 1) return;
    self.lastPinScroll = now;
    NSRect bounds = self.scroll.contentView.bounds;
    NSPoint origin = bounds.origin;
    if (self.vertical) bounds.origin.x += distance;
    else bounds.origin.y -= distance;
    GAScrollToProposedBounds(self.scroll, bounds);
    [self noteScrollFromOrigin:origin];
}

- (void)updateInsertionLine:(id<NSDraggingInfo>)info {
    NSRect line = NSZeroRect;
    self.dropBefore = nil;
    if (info && self.displaySamples.count && !NSIsEmptyRect(self.viewport) &&
        [self.list containsPreviewPoint:info.draggingLocation]) {
        NSPoint point = [self.list convertPoint:info.draggingLocation fromView:nil];
        if (NSPointInRect(point, self.visibleContent)) {
            // The trailing blank area belongs to the last insertion boundary.
            NSUInteger slot = [self insertionSlotAtPoint:point];
            NSUInteger index = self.vertical ? self.displaySamples.count - slot : slot;
            if (index < self.displaySamples.count) self.dropBefore = self.displaySamples[index];
            NSSize size = self.flow.itemSize;
            // Draw the first and last boundary inside the list as well.
            CGFloat edge = slot == 0 ? 0 : slot == self.displaySamples.count ? 2 : 1;
            line = self.vertical
                ? NSMakeRect(self.flow.sectionInset.left + slot * size.width - edge, 0, 2, size.height)
                : NSMakeRect(0, slot * size.height - edge, size.width, 2);
        }
    }
    if (NSEqualRects(line, self.insertionLine)) return;
    [self.list.backgroundView setNeedsDisplayInRect:self.insertionLine];
    self.insertionLine = line;
    [self.list.backgroundView setNeedsDisplayInRect:line];
}

- (void)updateDragSlots {
    NSPoint point = [self.list convertPoint:self.dragLocation fromView:nil];
    // Always hit-test against the original slots, even while neighbors are moving.
    NSUInteger insertion = [self insertionSlotAtPoint:point];
    if (insertion > self.dragSources.firstIndex) insertion--;
    if (self.pinnedSample) insertion = self.vertical ? MIN(insertion, self.displaySamples.count - 2) : MAX(insertion, 1);
    [self moveDragSlotsTo:[NSIndexSet indexSetWithIndex:insertion]];
}

- (void)restoreDragPreview {
    if (!self.dragPreview) return;
    [self finishLanding:NO];
    [self moveDragSlotsTo:self.dragSources];
    self.dragPreview = nil;
}

- (NSDragOperation)updateLocalDrag:(id<NSDraggingInfo>)info {
    if (!self.dragSources || info.draggingSource != self.list) return NSDragOperationNone;
    if (self.preparedDrop) return self.preparedDrop;
    BOOL pin = self.draggedSample == self.pinnedSample;
    BOOL copy = [self updateDragSourceForShift];
    if (pin || copy) {
        NSPoint point = [self.list convertPoint:info.draggingLocation fromView:nil];
        if (pin && !NSPointInRect(point, self.viewport)) {
            [self updateInsertionLine:nil];
            return NSDragOperationNone;
        }
        self.dragLeftPin = YES;
        [self updateInsertionLine:info];
        if (NSIsEmptyRect(self.insertionLine)) return NSDragOperationNone;
        return copy ? NSDragOperationCopy : NSDragOperationMove;
    }
    [self updateInsertionLine:nil];
    if (!self.dragPreview) self.dragPreview = [self.displaySamples mutableCopy];
    self.dragLocation = info.draggingLocation;
    [self updateDragSlots];
    return NSDragOperationMove;
}

- (NSDragOperation)collectionView:(NSCollectionView *)view validateDrop:(id<NSDraggingInfo>)info
                proposedIndexPath:(NSIndexPath **)path dropOperation:(NSCollectionViewDropOperation *)operation {
    NSDragOperation result = [self updateLocalDrag:info];
    if (result == NSDragOperationNone) return result;
    *path = [NSIndexPath indexPathForItem:(self.dragSlots ?: self.dragSources).firstIndex inSection:0];
    *operation = NSCollectionViewDropOn;
    info.draggingFormation = NSDraggingFormationNone;
    // Only the actual row animates after release.
    info.animatesToDestination = NO;
    return result;
}

// Pin the actual row under its drag image before AppKit removes the image.
// The position animation replaces any unfinished slot move, leaving layout intact.
- (void)prepareRow:(NSView *)row atReleasePoint:(NSPoint)release {
    CALayer *layer = row.layer;
    [layer removeAnimationForKey:@"lift"];
    NSPoint destination = row.frame.origin;
    if (!layer || NSEqualPoints(release, destination)) {
        [layer removeAnimationForKey:@"position"];
    } else {
        NSPoint start = layer.position;
        start.x += release.x - destination.x;
        start.y += release.y - destination.y;
        CABasicAnimation *landing = [CABasicAnimation animationWithKeyPath:@"position"];
        landing.fromValue = [NSValue valueWithPoint:start];
        landing.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionDefault];
        // CALayer copies the paused animation. Keep the original for acceptance.
        landing.speed = 0;
        [layer addAnimation:landing forKey:landing.keyPath];
        landing.speed = 1;
        [self.pendingLandings setObject:landing forKey:layer];
    }
    row.hidden = NO;
}

- (void)prepareLanding:(id<NSDraggingInfo>)info {
    if (!self.dragPreview || self.pendingLandings) return;
    self.pendingLandings = [NSMapTable strongToStrongObjectsMapTable];
    NSCollectionView *view = self.list;
    NSIndexPath *target = [NSIndexPath indexPathForItem:self.dragSlots.firstIndex inSection:0];
    NSView *row = [view itemAtIndexPath:target].view;
    [info enumerateDraggingItemsWithOptions:0 forView:view classes:@[NSPasteboardItem.class] searchOptions:@{}
        usingBlock:^(NSDraggingItem *item, __unused NSInteger idx, BOOL *stop) {
            if (row) [self prepareRow:row atReleasePoint:item.draggingFrame.origin];
            *stop = YES;
        }];
    // Waiting for the next run loop can leave one blank frame at handoff.
    [view displayIfNeeded];
    [CATransaction flush];
}

- (BOOL)collectionView:(NSCollectionView *)view acceptDrop:(id<NSDraggingInfo>)info
             indexPath:(NSIndexPath *)path dropOperation:(NSCollectionViewDropOperation)operation {
    if (info.draggingSource != view || !self.dragSources) return NO;
    if (!self.dragPreview) return [self acceptLocalInsertion:info];
    NSIndexSet *slots = self.dragSlots;
    BOOL moved = ![slots isEqualToIndexSet:self.dragSources];
    if (moved) {
        [self noteBrowsing];
        [self recordListChange:GAComparisonMoveFont];
        self.positionBeforePin = nil;
        if (self.pinnedSample) {
            // Move past the same neighbor in the saved order. The pin stays
            // between its original neighbors, even when the drag crosses it.
            GAComparisonSample *neighbor = self.displaySamples[[self oppositeIndex:slots.firstIndex]];
            NSUInteger target = [self.samples indexOfObjectIdenticalTo:neighbor];
            [self.samples removeObjectIdenticalTo:self.draggedSample];
            [self.samples insertObject:self.draggedSample atIndex:target];
        } else self.samples = self.dragPreview;
        self.displaySamples = self.dragPreview;
        [self updateListEdited];
    }
    [self finishReordering:YES];
    if (![view.selectionIndexes isEqualToIndexSet:slots]) view.selectionIndexes = slots;
    return YES;
}

- (BOOL)acceptLocalInsertion:(id<NSDraggingInfo>)info {
    NSDragOperation operation = [self updateLocalDrag:info];
    if (operation == NSDragOperationNone || self.dragPreview || NSIsEmptyRect(self.insertionLine)) return NO;
    BOOL copy = operation == NSDragOperationCopy;
    GAComparisonSample *source = self.draggedSample;
    GAComparisonSample *row = copy ? [[GAComparisonSample alloc] initWithChoice:source.choice] : source;
    NSMutableArray *samples = self.samples.mutableCopy;
    // Removing the exact occurrence also works for a carried pin, which
    // has no slot in the saved order. The following row determines the gap.
    if (!copy) [samples removeObjectIdenticalTo:source];
    NSUInteger index = self.dropBefore ? [samples indexOfObjectIdenticalTo:self.dropBefore] : samples.count;
    if (index == NSNotFound) return NO;
    [samples insertObject:row atIndex:index];
    [self noteBrowsing];
    [self recordListChange:copy ? GAComparisonCopyFont : GAComparisonPlacePin];
    [self updateInsertionLine:nil];
    [self finishReordering:YES];
    if (!copy) self.pinnedSample = nil;
    [self loadSamples:samples keepingComparison:NO matchingPinIn:nil];
    [self selectSample:row restoringPosition:NAN];
    return YES;
}

- (void)collectionView:(NSCollectionView *)view draggingSession:(NSDraggingSession *)session
          endedAtPoint:(NSPoint)point dragOperation:(NSDragOperation)operation {
    [self updateInsertionLine:nil];
    if (self.dragSources) {
        [self restoreDragPreview];
        if (self.draggedSample != self.pinnedSample) view.selectionIndexes = self.dragSources;
        [self finishReordering:NO];
    }
    [self resumeFontLoads];
}

- (void)finishLanding:(BOOL)accepted {
    for (CALayer *layer in self.pendingLandings) {
        if (accepted && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion)
            [layer addAnimation:[self.pendingLandings objectForKey:layer] forKey:@"position"];
        else
            [layer removeAnimationForKey:@"position"];
    }
    self.pendingLandings = nil;
}

- (void)finishReordering:(BOOL)accepted {
    [self finishLanding:accepted];
    self.preparedDrop = NSDragOperationNone;
    self.dragPreview = nil;
    self.dragSlots = nil;
    self.dragSources = nil;
    self.draggedSample = nil;
    [self updateVisibleItemsRefreshingText:NO];
}
@end
