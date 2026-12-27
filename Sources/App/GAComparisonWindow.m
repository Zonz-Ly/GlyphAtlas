#import "GAComparisonWindow.h"
#import "GAComparisonPasteboard.h"
#import "GAAppDelegate.h"
#import "Views/GAAppKit.h"
#import "Views/GAGlyphInteraction.h"
#import "Views/GAGlyphList.h"
#import "Views/GAScrollSupport.h"

static BOOL GAIsComparisonTransfer(id<NSDraggingInfo> info, NSWindow *destination) {
    NSView *source = info.draggingSource;
    return [source isKindOfClass:GAComparisonList.class] && source.window != destination;
}

// Keep the reference a real collection item, so it shares the text, zoom,
// keyboard and context-menu paths of every other sample.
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

@interface GAComparisonWindow ()
@property (nonatomic) BOOL receivingCopy;
@end

@implementation GAComparisonWindow
- (GAComparisonWindowController *)owner { return (id)self.windowController; }

- (NSDragOperation)textDropOperation:(id<NSDraggingInfo>)sender {
    // Finder also supplies names as strings. Never turn an unsupported file
    // or a comparison row into preview text.
    NSArray *types = sender.draggingPasteboard.types;
    if (![types containsObject:NSPasteboardTypeString] || [types containsObject:NSPasteboardTypeFileURL] ||
        [types containsObject:GAComparisonDragType] || !(sender.draggingSourceOperationMask & NSDragOperationCopy))
        return NSDragOperationNone;
    return [self.owner.list containsPreviewPoint:sender.draggingLocation] ? NSDragOperationCopy : NSDragOperationNone;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if (!GAIsComparisonTransfer(sender, self) && [super draggingEntered:sender] != NSDragOperationCopy)
        return [self textDropOperation:sender];
    // Keep the destination stable through the drop, even without an insertion line.
    if (!self.receivingCopy) {
        self.receivingCopy = YES;
        self.owner.loadDeferrals++;
    }
    return [self draggingUpdated:sender];
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    if (!self.receivingCopy) return [self textDropOperation:sender];
    if (GAIsComparisonTransfer(sender, self))
        [[(GAComparisonList *)sender.draggingSource owner] updateDragSourceForShift];
    GAComparisonWindowController *owner = self.owner;
    if (owner.latestSwitchIndex == NSNotFound) {
        [owner scrollOverPinAtLocation:sender.draggingLocation];
        [owner updateInsertionLine:sender];
    } else {
        // As with Paste, the old collection cannot supply a position in the new one.
        [owner updateInsertionLine:nil];
    }
    return NSDragOperationCopy;
}

- (void)draggingExited:(id<NSDraggingInfo>)sender {
    if (!self.receivingCopy) return;
    self.receivingCopy = NO;
    [self.owner updateInsertionLine:nil];
    [self.owner resumeFontLoads];
}

- (void)draggingEnded:(id<NSDraggingInfo>)sender {
    [self draggingExited:sender];
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSDragOperation operation = [self draggingUpdated:sender];
    if (!self.receivingCopy)
        return operation == NSDragOperationCopy && [self.owner appendTextFromPasteboard:sender.draggingPasteboard];
    BOOL accepted;
    if (GAIsComparisonTransfer(sender, self)) {
        GAFontChoice *choice = [(GAComparisonList *)sender.draggingSource owner].draggedSample.choice;
        accepted = choice != nil;
        if (choice) [self.owner insertChoices:@[choice] at:self.owner.dropInsertion];
    } else {
        accepted = [super performDragOperation:sender];
    }
    [self draggingExited:sender];
    return accepted;
}

- (BOOL)handleListKeyEvent:(NSEvent *)event {
    // Keep both the preview input and inline renaming in the native field editor.
    if ([self.firstResponder isKindOfClass:NSText.class]) return NO;
    GAComparisonWindowController *owner = self.owner;
    if (owner.sidebarHidden && self.firstResponder != owner.list) return NO;
    if (event.keyCode == 49 && GAModifiersAre(event.modifierFlags, 0)) {
        if (!event.isARepeat)
            [owner compareAtPoint:[owner.list convertPoint:self.mouseLocationOutsideOfEventStream fromView:nil]];
        return YES;
    }
    if (owner.sidebarHidden) return NO;
    if (GAIsGlyphNavigationKey(event, NO)) {
        [owner.sidebar navigateForward:event.keyCode == 125
                               toEdge:GAModifiersAre(event.modifierFlags, NSEventModifierFlagCommand)];
    } else if (GAIsGlyphDeletionKey(event)) {
        if (!event.isARepeat) [owner delete:nil];
    } else if (GAIsGlyphActivationKey(event)) {
        NSString *name = owner.sidebar.selectedName;
        if (name && !event.isARepeat) [owner.sidebar beginRenaming:name];
    } else {
        return [owner scrollForEvent:event fromPreview:NO];
    }
    return YES;
}

- (void)sendEvent:(NSEvent *)event {
    GAComparisonWindowController *owner = self.owner;
    if (event.type == NSEventTypeKeyDown && [self handleListKeyEvent:event]) return;
    if (event.type == NSEventTypeKeyUp && event.keyCode == 49 && owner.comparisonSample) {
        [owner endComparison];
        return;
    }
    if (event.type == NSEventTypeLeftMouseDown || event.type == NSEventTypeRightMouseDown)
        [owner endComparison];
    if (GAEventIsContextClick(event)) {
        // Toolbar ancestors can consume a context click before it reaches the segment.
        NSUInteger index = GAIndexOfToolbarItem(self.toolbar, GAComparisonAdd);
        NSView *add = index == NSNotFound ? nil : self.toolbar.items[index].view;
        if (add.window == self && GAHitTestAtWindowPoint(add, event.locationInWindow)) {
            [NSMenu popUpContextMenu:owner.collectionsMenu withEvent:event forView:add];
            return;
        }
        GAComparisonList *list = owner.list;
        // Transparent toolbar gaps can hit the scroll view itself. Leave its controls to AppKit.
        NSPoint point = event.locationInWindow;
        if ([list containsPreviewPoint:point] ||
            (self.titlebarAppearsTransparent &&
             GAHitTestAtWindowPoint(self.contentView.superview, point) == list.enclosingScrollView)) {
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
            [owner focusList];
            [owner openSampleAtPath:path hit:hit];
            return;
        }
    }
    [super sendEvent:event];
}
@end

// This edge belongs to the window, including during elastic overscroll.
@implementation GAComparisonToolbarLine
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    [self.owner.previewColors.comparisonSeparatorColor setFill];
    GADrawComparisonSeparator(self.bounds, NO, YES, 1 / MAX(1, self.window.backingScaleFactor));
}
@end

// Draw separators behind the rows so they stay put during reordering.
@implementation GAComparisonSeparators
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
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

// Limit font paste to this field editor. Text and IME composition stay native.
@implementation GAComparisonInputEditor
- (GAComparisonWindowController *)fontPasteTarget {
    return self.hasMarkedText ? nil : (GAComparisonWindowController *)self.window.windowController;
}

- (BOOL)canPasteFontsForAction:(SEL)action {
    return action == @selector(paste:) && [self.fontPasteTarget canPasteIncludingText:NO];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    return [self canPasteFontsForAction:item.action] || [super validateMenuItem:item];
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    return [self canPasteFontsForAction:item.action] || [super validateUserInterfaceItem:item];
}

- (void)paste:(id)sender {
    if (![self.fontPasteTarget pasteFontsFromPasteboard:NSPasteboard.generalPasteboard at:nil]) [super paste:sender];
}
@end

@interface GAComparisonList ()
@property (nonatomic, strong) NSEvent *mouseDownEvent;
@property (nonatomic, weak) GAComparisonSample *mouseSample;
@property (nonatomic, weak) GAComparisonSample *touchSample;
@property (nonatomic) unsigned short repeatDeleteKey;
@property (nonatomic) BOOL touchingBlank;
@property (nonatomic) NSPoint touchStart;
@property (nonatomic, strong) NSMenu *pressMenu;
@property (nonatomic) BOOL slidingInMenu;
@end

@implementation GAComparisonList
- (BOOL)acceptsFirstResponder { return self.owner.sidebarHidden; }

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
    NSEvent *down = self.mouseDownEvent;
    NSPoint point = down.locationInWindow;
    if (![self dragSample:self.mouseSample atWindowPoint:point press:press]) return;

    // AppKit can wait for mouse motion before requesting the drag image.
    // Give a stationary hold one local update without replaying a real move.
    NSWindow *window = self.window;
    if (!window || down.window != window || !(NSEvent.pressedMouseButtons & 1)) return;
    NSPoint cursor = window.mouseLocationOutsideOfEventStream;
    if (hypot(cursor.x - point.x, cursor.y - point.y) >= 0.5) return;
    NSEvent *drag = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDragged location:point
        modifierFlags:NSEvent.modifierFlags timestamp:NSProcessInfo.processInfo.systemUptime
        windowNumber:window.windowNumber context:nil eventNumber:down.eventNumber
        clickCount:down.clickCount pressure:down.pressure];
    if (drag) [window postEvent:drag atStart:NO];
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

- (BOOL)dragSample:(GAComparisonSample *)sample atWindowPoint:(NSPoint)point press:(NSPressGestureRecognizer *)press {
    // A completed import can move or replace the row during the hold.
    NSIndexPath *path = [self.owner previewAtPoint:[self convertPoint:point fromView:nil] sourceIndex:NULL];
    if (!sample || sample != [self sampleAtPath:path] || self.owner.dragSources) return NO;
    NSCollectionViewItem *row = [self itemAtIndexPath:path];
    if (!row || !GAEndInputEditingOutsideWindow(self.window)) return NO;
    [self.owner focusList];
    // Space can start a comparison during the hold. Snapshot the row being dragged.
    [self.owner endComparison];
    if (sample == self.owner.pinnedSample) [self.owner noteBrowsing];
    else [self.owner selectPathForBrowsing:path];
    // A row drag offers the file, but no plain text for an input field to insert.
    NSPasteboardItem *writer = GAComparisonFileItem(sample.choice, NO);
    if (![writer setString:@(path.item).stringValue forType:GAComparisonDragType]) return NO;
    NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:writer];
    item.draggingFrame = [row.view convertRect:row.view.bounds toView:self];
    NSArray *components = row.draggingImageComponents;
    item.imageComponentsProvider = ^{ return components; };
    NSDraggingSession *session;
    if (@available(macOS 27.0, *))
        session = [self beginDraggingSessionWithItems:@[item] gesture:press source:self];
    else
        session = [self beginDraggingSessionWithItems:@[item] event:self.mouseDownEvent source:self];
    if (!session) return NO;
    [self.owner beginRowDrag:path];
    return YES;
}

- (void)mouseDown:(NSEvent *)event {
    self.mouseDownEvent = event;
    if (!GAEndInputEditingOutsideWindow(self.window)) return;
    [self.owner focusList];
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

- (BOOL)resignFirstResponder {
    self.repeatDeleteTarget = nil;
    [self.owner endComparison];
    return [super resignFirstResponder];
}

- (void)removeClickedSample:(NSMenuItem *)item { [self.owner removeSample:item.representedObject forward:YES]; }
- (void)revealSample:(NSMenuItem *)item {
    GAFontChoice *choice = [item.representedObject choice];
    NSError *error;
    NSURL *source = GAResolveFontFileReference(choice.fileReference, choice.url, &error);
    if (source) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[source]];
    else [NSApp presentError:error];
}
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

- (void)scrollWheel:(NSEvent *)event {
    if (NSIsEmptyRect(self.owner.viewport)) return;
    NSPoint origin = self.enclosingScrollView.contentView.bounds.origin;
    [super scrollWheel:event];
    [self.owner noteScrollFromOrigin:origin];
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    return [self menuAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
}

static NSMenuItem *GAAddRowItem(NSMenu *menu, NSString *title, SEL action, id target, GAComparisonSample *sample) {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:@""];
    item.target = target;
    item.representedObject = sample;
    return item;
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
        NSMenuItem *pin = GAAddRowItem(menu, title, @selector(pinSample:), self.owner, sample);
        if (pinned) pin.identifier = @"UnpinComparisonFont";
        GAAddRowItem(menu, NSLocalizedString(@"Copy Font", @"Copy one comparison font"),
            @selector(copyClickedSample:), self, sample);
    }
    if ([self.owner canPasteIncludingText:NO]) {
        // A queued switch can replace the displayed rows before the paste lands.
        GAComparisonSample *anchor = self.owner.latestSwitchIndex == NSNotFound ? sample : nil;
        NSString *title = anchor ? NSLocalizedString(@"Paste After", @"Paste fonts after this comparison row")
                                 : NSLocalizedString(@"Paste", @"Paste");
        GAAddRowItem(menu, title, @selector(pasteFonts:), self, anchor);
    }
    if (path) {
        if (state != GAComparisonPinTemporary) {
            NSString *title = NSLocalizedString(@"Remove from Collection", @"Remove a font from the collection only");
            GAAddRowItem(menu, title, @selector(removeClickedSample:), self, sample).identifier = @"RemoveFromCollection";
        }
        GAAddRowItem(menu, NSLocalizedString(@"Show in Finder", @"Reveal font file"),
            @selector(revealSample:), self, sample);
    }
    if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *vertical = GAAddVerticalLayoutItem(menu, self.owner);
    vertical.representedObject = sample;
    vertical.state = GACheckmark(self.owner.vertical);
    [(GAAppDelegate *)NSApp.delegate addTextAlignmentToMenu:menu forView:self];
    GAApplyMenuItemImages(menu);
    return menu;
}
@end
