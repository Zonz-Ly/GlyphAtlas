#import "GACollectionWindow.h"
#import "App/GAAppDelegate.h"
#import "SharedUI/GAAppKit.h"
#import "SharedUI/GAFontPasteboard.h"
#import "SharedUI/GAGlyphInteraction.h"
#import "SharedUI/GAListSupport.h"
#import "SharedUI/GAScrollSupport.h"

static BOOL GAIsCollectionTransfer(id<NSDraggingInfo> info, NSWindow *destination) {
    NSView *source = info.draggingSource;
    return [source isKindOfClass:GACollectionPreviewList.class] && source.window != destination;
}

#pragma mark - Preview geometry

// Keep the reference a real collection item, so it shares the text, zoom,
// keyboard and context-menu paths of every other sample.
@implementation GACollectionFlow
- (BOOL)shouldInvalidateLayoutForBoundsChange:(NSRect)bounds {
    return self.owner.pinnedSample || [super shouldInvalidateLayoutForBoundsChange:bounds];
}

- (NSCollectionViewLayoutAttributes *)layoutAttributesForItemAtIndexPath:(NSIndexPath *)path {
    NSCollectionViewLayoutAttributes *item = [super layoutAttributesForItemAtIndexPath:path];
    GACollectionWindowController *owner = self.owner;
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

@implementation GACollectionClipView
- (void)setDrawsBackground:(BOOL)drawsBackground {
    // A scrolling NSCollectionView background asks the clip to paint again on every layout.
    if (!@available(macOS 26.0, *)) drawsBackground = NO;
    [super setDrawsBackground:drawsBackground];
}

- (void)setFrameSize:(NSSize)size {
    GACollectionPreviewList *list = self.documentView;
    if (!list || NSEqualSizes(size, self.frame.size)) { [super setFrameSize:size]; return; }
    GAPreserveScrollPosition(self.enclosingScrollView, ^{
        // AppKit validates the flow inside setFrameSize:, before the clip has settled.
        [list.owner prepareItemSizeForViewport:size];
        [super setFrameSize:size];
        [list.owner updateItemSizeForViewport:size];
    });
}
@end

#pragma mark - Collection window

@interface GACollectionPreviewList ()
@property (nonatomic) NSEvent *mouseDownEvent;
@property (nonatomic, weak) GACollectionSample *pressedSample;
@property (nonatomic, weak) NSString *pressedText;
@property (nonatomic) NSUInteger pressedSourceIndex;
@property (nonatomic, weak) GACollectionSample *clickedSample;
@property (nonatomic, weak) NSString *clickedText;
@property (nonatomic) NSUInteger clickedSourceIndex;
@property (nonatomic, weak) GACollectionSample *selectionBeforeTouch;
@property (nonatomic) NSPoint pressPoint;
@property (nonatomic) NSClickGestureRecognizer *click;
@property (nonatomic) NSClickGestureRecognizer *doubleTap;
@property (nonatomic) unsigned short repeatDeleteKey;
- (BOOL)handleDoubleClickAtWindowPoint:(NSPoint)point;
- (NSMenu *)menuAtWindowPoint:(NSPoint)point matchingPress:(BOOL)matchingPress;
@end

@interface GACollectionWindow ()
@property (nonatomic) BOOL receivingCopy;
@end

@implementation GACollectionWindow
- (GACollectionWindowController *)owner { return (id)self.windowController; }

- (NSDragOperation)textDropOperation:(id<NSDraggingInfo>)sender {
    // Finder also supplies names as strings. Never turn an unsupported file
    // or a collection row into preview text.
    NSArray *types = sender.draggingPasteboard.types;
    if (![types containsObject:NSPasteboardTypeString] || [types containsObject:NSPasteboardTypeFileURL] ||
        [types containsObject:GACollectionDragType] || !(sender.draggingSourceOperationMask & NSDragOperationCopy))
        return NSDragOperationNone;
    return [self.owner.list containsPreviewPoint:sender.draggingLocation] ? NSDragOperationCopy : NSDragOperationNone;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if (!GAIsCollectionTransfer(sender, self) && [super draggingEntered:sender] != NSDragOperationCopy)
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
    if (GAIsCollectionTransfer(sender, self))
        [[(GACollectionPreviewList *)sender.draggingSource owner] updateDragSourceForShift];
    GACollectionWindowController *owner = self.owner;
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
    if (!self.receivingCopy) {
        if (operation != NSDragOperationCopy) return NO;
        NSString *text = [sender.draggingPasteboard stringForType:NSPasteboardTypeString];
        return text.length && [self.owner applyInputText:text append:YES];
    }
    BOOL accepted;
    if (GAIsCollectionTransfer(sender, self)) {
        GAFontChoice *choice = [(GACollectionPreviewList *)sender.draggingSource owner].draggedSample.choice;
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
    GACollectionWindowController *owner = self.owner;
    if (owner.sidebarHidden && self.firstResponder != owner.list) return NO;
    if (event.keyCode == GASpaceKeyCode && GAModifiersAre(event.modifierFlags, 0)) {
        if (!event.isARepeat)
            [owner compareAtPoint:[owner.list convertPoint:self.mouseLocationOutsideOfEventStream fromView:nil]];
        return YES;
    }
    if (owner.sidebarHidden) return NO;
    if (GAIsListNavigationKey(event, NO)) {
        [owner.sidebar navigateForward:GAIsForwardArrow(event)
                               toEdge:GAModifiersAre(event.modifierFlags, NSEventModifierFlagCommand)];
    } else if (GAIsListDeletionKey(event)) {
        if (!event.isARepeat) [owner delete:nil];
    } else if (GAIsListActivationKey(event)) {
        NSString *name = owner.sidebar.selectedName;
        if (name && !event.isARepeat) [owner.sidebar beginRenaming:name];
    } else {
        return [owner scrollForEvent:event fromPreview:NO];
    }
    return YES;
}

- (void)sendEvent:(NSEvent *)event {
    GACollectionWindowController *owner = self.owner;
    if (event.type == NSEventTypeKeyDown && [self handleListKeyEvent:event]) return;
    if (event.type == NSEventTypeKeyUp && event.keyCode == GASpaceKeyCode && owner.comparisonSample) {
        [owner endComparison];
        return;
    }
    if (event.type == NSEventTypeLeftMouseDown || event.type == NSEventTypeRightMouseDown)
        [owner endComparison];
    if (GAEventIsContextClick(event)) {
        // Toolbar ancestors can consume a context click before it reaches the segment.
        NSView *add = owner.addToolbarItem.view;
        if (add.window == self && GAHitTestAtWindowPoint(add, event.locationInWindow)) {
            [NSMenu popUpContextMenu:owner.collectionsMenu withEvent:event forView:add];
            return;
        }
        GACollectionPreviewList *list = owner.list;
        // Transparent toolbar gaps can hit the scroll view itself. Leave its controls to AppKit.
        NSPoint point = event.locationInWindow;
        if ([list containsPreviewPoint:point] ||
            (self.titlebarAppearsTransparent &&
             GAHitTestAtWindowPoint(self.contentView.superview, point) == list.enclosingScrollView)) {
            NSMenu *menu = [list menuAtWindowPoint:point matchingPress:NO];
            [NSMenu popUpContextMenu:menu withEvent:event forView:list];
            return;
        }
    } else if (event.type == NSEventTypeLeftMouseDown && event.clickCount == 2) {
        // Resolve the clicked row before collection selection or drag tracking consumes the event.
        if ([owner.list handleDoubleClickAtWindowPoint:event.locationInWindow]) return;
    }
    [super sendEvent:event];
}
@end

#pragma mark - Separators

// This edge belongs to the window, including during elastic overscroll.
@implementation GACollectionToolbarLine
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    GAPreviewColors *colors = self.owner.previewColors;
    CGFloat pixel = 1 / MAX(1, self.window.backingScaleFactor);
    // Give the translucent hairline a uniform base where column dividers meet it.
    [[colors colorForRole:GAPreviewColorBackground] setFill];
    GADrawCollectionSeparator(self.bounds, NO, YES, pixel);
    [colors.collectionSeparatorColor setFill];
    GADrawCollectionSeparator(self.bounds, NO, YES, pixel);
}
@end

// Draw separators behind the rows so they stay put during reordering.
@implementation GACollectionSeparators
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    BOOL vertical = self.owner.vertical;
    CGFloat pixel = 1.0 / MAX(1, self.window.backingScaleFactor);
    NSInteger first = [self.owner oppositeIndex:0];
    [self.owner.previewColors.collectionSeparatorColor setFill];
    for (NSCollectionViewLayoutAttributes *item in [self.owner.flow layoutAttributesForElementsInRect:dirtyRect]) {
        if (item.indexPath.item == first) {
            if (self.owner.pinnedSample) continue; // The pinned row draws its own trailing edge.
            GADrawCollectionSeparator(item.frame, vertical, YES, pixel);
        }
        GADrawCollectionSeparator(item.frame, vertical, NO, pixel);
    }
    if (!NSIsEmptyRect(self.owner.insertionLine)) {
        [NSColor.controlAccentColor setFill];
        NSRectFill(self.owner.insertionLine);
    }
}
@end

#pragma mark - Input editor

// Limit font paste to this field editor. Text and IME composition stay native.
@implementation GACollectionInputEditor
- (GACollectionWindowController *)fontPasteTarget {
    return self.hasMarkedText ? nil : (GACollectionWindowController *)self.window.windowController;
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

#pragma mark - Preview list

@implementation GACollectionPreviewList
- (BOOL)acceptsFirstResponder { return self.owner.sidebarHidden; }

- (GACollectionSample *)sampleAtPath:(NSIndexPath *)path {
    if (!path || (NSUInteger)path.item >= self.owner.displaySamples.count) return nil;
    return self.owner.displaySamples[[self.owner oppositeIndex:path.item]];
}

- (NSIndexPath *)pathForSample:(GACollectionSample *)sample {
    NSUInteger index = sample ? [self.owner.displaySamples indexOfObjectIdenticalTo:sample] : NSNotFound;
    if (index == NSNotFound) return nil;
    return [NSIndexPath indexPathForItem:[self.owner oppositeIndex:index] inSection:0];
}

- (NSIndexPath *)pathAtWindowPoint:(NSPoint)point {
    return [self.owner previewAtPoint:[self convertPoint:point fromView:nil] sourceIndex:NULL];
}

- (BOOL)containsPreviewPoint:(NSPoint)windowPoint {
    // The clip still covers the blank area when the document is short or empty.
    NSClipView *clip = self.enclosingScrollView.contentView;
    return (!self.owner.sidebarHidden || NSPointInRect(windowPoint, self.window.contentLayoutRect)) &&
        NSPointInRect([clip convertPoint:windowPoint fromView:nil], clip.bounds);
}

- (void)installListGestures {
    self.click = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(clickRow:)];
    GAWindowDragPressRecognizer *press = [[GAWindowDragPressRecognizer alloc] initWithTarget:self action:@selector(holdMouse:)];
    // NSCollectionView owns the direct-touch hold, including its menu and drag.
    press.allowedTouchTypes = 0;
    if (@available(macOS 27.0, *))
        self.doubleTap = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(clickRow:)];
    GAConfigurePreviewGestures(self, self.click, self.doubleTap, press);
    if (self.doubleTap) [self addGestureRecognizer:self.doubleTap];
    [self addGestureRecognizer:self.click];
    [self addGestureRecognizer:press];
}

- (BOOL)focusForPreviewAction {
    return GAEndInputEditingOutsideWindow(self.window) && [self.owner focusList];
}

- (BOOL)focusForSample:(GACollectionSample *)sample atPath:(NSIndexPath *)path {
    // Ending an inline rename can synchronously insert queued fonts.
    return [self focusForPreviewAction] && sample == [self sampleAtPath:path];
}

- (void)recordPressAtWindowPoint:(NSPoint)point mouseEvent:(NSEvent *)event {
    self.mouseDownEvent = event;
    self.pressPoint = point;
    // Focus changes can reflow the text before even the first click ends.
    NSPoint local = [self convertPoint:point fromView:nil];
    self.pressedText = self.owner.inputText;
    NSIndexPath *path = [self.owner previewAtPoint:local sourceIndex:&_pressedSourceIndex];
    self.pressedSample = [self sampleAtPath:path];
}

- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldAttemptToRecognizeWithEvent:(NSEvent *)event {
    if (GAEventIsContextClick(event)) return NO;
    if (event.type != NSEventTypeLeftMouseDown) return YES;
    if (gesture != self.click) return [self pathAtWindowPoint:event.locationInWindow] != nil;

    // Overriding the collection's mouseDown: switches native touch drags
    // and their context menus to mouse emulation on macOS 27.
    [self recordPressAtWindowPoint:event.locationInWindow mouseEvent:event];
    if (![self focusForPreviewAction]) {
        self.pressedSample = nil;
        return NO;
    }
    if (!self.pressedSample) [self.window performWindowDragWithEvent:event];
    return NSPointInRect([self convertPoint:self.pressPoint fromView:nil], self.owner.visibleContent);
}

- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldReceiveTouch:(NSTouch *)touch {
    NSPoint point = [touch locationInView:nil];
    if (touch.type != NSTouchTypeDirect || ![self containsPreviewPoint:point]) return NO;
    if (gesture == self.click && touch.phase == NSTouchPhaseBegan) {
        [self recordPressAtWindowPoint:point mouseEvent:nil];
        self.selectionBeforeTouch = [self sampleAtPath:self.selectionIndexPaths.anyObject];
    }
    return YES;
}

- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(NSGestureRecognizer *)other {
    return GAIsPreviewClickPair(gesture, other, self.click, self.doubleTap);
}

- (void)clickRow:(NSClickGestureRecognizer *)click {
    if (!GAShouldHandlePreviewClick(click, self.doubleTap)) return;
    if (click == self.doubleTap) {
        [self handleDoubleClickAtWindowPoint:self.pressPoint];
        return;
    }
    self.clickedSample = nil;
    if (!self.mouseDownEvent) {
        if (![self focusForPreviewAction]) return;
        [self.owner endComparison];
    }
    // A load can replace the row between button-down and release.
    NSIndexPath *path = [self pathAtWindowPoint:self.pressPoint];
    if ([self sampleAtPath:path] != self.pressedSample) return;
    self.clickedSample = self.pressedSample;
    self.clickedText = self.pressedText;
    self.clickedSourceIndex = self.pressedSourceIndex;
    [self.owner selectPathForBrowsing:path];
}

- (BOOL)handleDoubleClickAtWindowPoint:(NSPoint)point {
    NSIndexPath *path = [self pathAtWindowPoint:point];
    if (!path) return NO;
    // Consume a stale double-click without opening the replacement occurrence.
    GACollectionSample *sample = [self sampleAtPath:path];
    if (!sample || sample != self.clickedSample || sample != self.pressedSample) return YES;
    if (![self focusForSample:sample atPath:path]) return YES;
    // The first click owns the character. Resolve its glyph in the current
    // layout only when a double-click succeeds with the same source text.
    GAGlyphLayoutRun *hit = nil;
    if (self.clickedSourceIndex != NSNotFound && [self.clickedText isEqualToString:self.owner.inputText]) {
        GACollectionPreviewItem *item = (id)[self itemAtIndexPath:path];
        hit = [item glyphAtSourceIndex:self.clickedSourceIndex text:self.owner.inputText];
    }
    [self.owner openSampleAtPath:path hit:hit];
    return YES;
}

- (void)holdMouse:(GAWindowDragPressRecognizer *)press {
    if (press.state != NSGestureRecognizerStateBegan) return;
    NSEvent *down = self.mouseDownEvent;
    NSPoint point = down.locationInWindow;
    // Starting a native drag can reset the recognizer.
    BOOL feedback = press.isOrdinaryMousePress;
    NSIndexPath *path = [self pathAtWindowPoint:point];
    NSCollectionViewItem *row = path ? [self itemAtIndexPath:path] : nil;
    if (!row) return;
    NSPasteboardItem *writer = [self dragWriterAtPath:path];
    if (!writer) return;
    NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:writer];
    item.draggingFrame = [row.view convertRect:row.view.bounds toView:self];
    NSArray *components = row.draggingImageComponents;
    item.imageComponentsProvider = ^{ return components; };
    NSDraggingSession *session;
    if (@available(macOS 27.0, *))
        session = [self beginDraggingSessionWithItems:@[item] gesture:press source:self];
    else
        session = [self beginDraggingSessionWithItems:@[item] event:down source:self];
    if (!session) return;
    [self.owner beginRowDrag:path];
    if (feedback) GAPerformHoldFeedback();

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

- (BOOL)hasTouchPress {
    return !self.mouseDownEvent && self.pressedSample;
}

- (BOOL)canBeginTouchDrag {
    // Check before AppKit changes the selection. At willBegin the source
    // view is already hidden, so it no longer participates in hit testing.
    return self.hasTouchPress && self.pressedSample == [self sampleAtPath:[self pathAtWindowPoint:self.pressPoint]];
}

- (NSPasteboardItem *)dragWriterAtPath:(NSIndexPath *)path {
    // Shift can include the old selection. Only offer the pressed occurrence
    // if it is still under the finger after any intervening imports.
    GACollectionSample *sample = self.pressedSample;
    if (!sample || sample != [self sampleAtPath:path] || self.owner.draggedSample) return nil;
    // The mouse already transferred focus on button-down. Wait for a native
    // lift before transferring focus for touch.
    if (!self.mouseDownEvent && ![self focusForSample:sample atPath:path]) return nil;
    [self.owner endComparison];
    // A touch lift selects the pin in AppKit. Keep the previous browsing
    // target for cancellation and the Unpin command, just like a mouse hold.
    if (sample != self.owner.pinnedSample) [self.owner selectPathForBrowsing:path];
    else if (self.mouseDownEvent) [self.owner noteBrowsing];
    else [self.owner selectPathForBrowsing:[self pathForSample:self.selectionBeforeTouch]];
    // A row drag offers the file, but no plain text for an input field to insert.
    NSPasteboardItem *writer = GAFontFileItem(sample.choice, NO);
    return [writer setString:@(path.item).stringValue forType:GACollectionDragType] ? writer : nil;
}

// Keep AppKit's collection drag tracking for local operations. A row from
// another window uses the same insertion boundary as a Finder drop.
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if (GAIsCollectionTransfer(sender, self.window)) return [(GACollectionWindow *)self.window draggingEntered:sender];
    return [super draggingEntered:sender];
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    if (GAIsCollectionTransfer(sender, self.window)) return [(GACollectionWindow *)self.window draggingUpdated:sender];
    if (sender.draggingSource == self && self.owner.dragLeftPin)
        [self.owner scrollOverPinAtLocation:sender.draggingLocation];
    return [super draggingUpdated:sender];
}

- (BOOL)autoscroll:(NSEvent *)event {
    if (self.owner.draggedSample && !self.owner.dragLeftPin) return NO;
    if ([(GACollectionWindow *)self.window receivingCopy] && self.owner.latestSwitchIndex != NSNotFound) return NO;
    return [super autoscroll:event];
}

- (void)draggingExited:(id<NSDraggingInfo>)sender {
    if (GAIsCollectionTransfer(sender, self.window)) {
        [(GACollectionWindow *)self.window draggingExited:sender];
        return;
    }
    [super draggingExited:sender];
    [self.owner restoreDragPreview];
    [self.owner updateInsertionLine:nil];
}

- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender {
    if (GAIsCollectionTransfer(sender, self.window)) return YES;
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
    if (GAIsCollectionTransfer(sender, self.window)) return [(GACollectionWindow *)self.window performDragOperation:sender];
    return [super performDragOperation:sender];
}

- (void)draggingEnded:(id<NSDraggingInfo>)sender {
    if (GAIsCollectionTransfer(sender, self.window)) [(GACollectionWindow *)self.window draggingEnded:sender];
    else if ([NSCollectionView instancesRespondToSelector:_cmd]) [super draggingEnded:sender];
}

- (void)keyDown:(NSEvent *)event {
    if ([self.owner scrollForEvent:event fromPreview:YES]) return;
    [self.owner endComparison];
    if (GAIsListDeletionKey(event)) {
        GACollectionSample *sample = self.owner.visibleSelection;
        BOOL continuing = event.keyCode == self.repeatDeleteKey && sample == self.repeatDeleteTarget;
        self.repeatDeleteKey = event.keyCode;
        self.repeatDeleteTarget = sample && (!event.isARepeat || continuing)
            ? [self.owner removeSample:sample forKeyEvent:event] : nil;
    } else if (GAIsListActivationKey(event)) {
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

- (void)removeClickedSample:(NSMenuItem *)item { [self.owner removeSample:item.representedObject forKeyEvent:nil]; }
- (void)revealSample:(NSMenuItem *)item {
    GAFontChoice *choice = [item.representedObject choice];
    NSError *error;
    NSURL *source = GAResolveFontFileReference(choice.fileReference, choice.url, &error);
    if (source) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[source]];
    else [NSApp presentError:error];
}
- (void)copyClickedSample:(NSMenuItem *)item {
    GACollectionSample *sample = item.representedObject;
    if ([self.owner.displaySamples containsObject:sample]) GACopyFontChoice(sample.choice);
}
- (void)pasteFonts:(NSMenuItem *)item {
    GACollectionInsertion *gap;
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
    // The window handles context clicks directly. For the collection's native
    // touch menu, an in-flight load may have replaced the pressed row.
    BOOL touch = !self.mouseDownEvent && NSEqualPoints(self.pressPoint, event.locationInWindow);
    [self.owner endComparison];
    return [self menuAtWindowPoint:event.locationInWindow matchingPress:touch];
}

static NSMenuItem *GAAddRowItem(NSMenu *menu, NSString *title, SEL action, id target, GACollectionSample *sample) {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:@""];
    item.target = target;
    item.representedObject = sample;
    return item;
}

- (NSMenu *)menuAtWindowPoint:(NSPoint)point matchingPress:(BOOL)matchingPress {
    NSIndexPath *path = [self pathAtWindowPoint:point];
    GACollectionSample *sample = [self sampleAtPath:path];
    if (matchingPress && sample != self.pressedSample) return nil;
    GAContextViewMenu *menu = [GAContextViewMenu new];
    menu.contextView = self;
    GACollectionPin state = sample ? [self.owner pinForSample:sample] : GACollectionPinNone;
    if (path) {
        BOOL pinned = state != GACollectionPinNone;
        NSString *title = pinned ? NSLocalizedString(@"Unpin", @"Unpin reference font")
                                 : NSLocalizedString(@"Pin", @"Pin reference font");
        NSMenuItem *pin = GAAddRowItem(menu, title, @selector(pinSample:), self.owner, sample);
        if (pinned) pin.identifier = @"UnpinCollectionFont";
        GAAlwaysShowMenuItemImage(pin);
        [menu addItem:NSMenuItem.separatorItem];
        if (state != GACollectionPinTemporary) {
            NSString *removeTitle = NSLocalizedString(@"Remove from Collection", @"Remove a font from the collection only");
            GAAddRowItem(menu, removeTitle, @selector(removeClickedSample:), self, sample).identifier = @"RemoveFromCollection";
        }
        GAAddRowItem(menu, NSLocalizedString(@"Copy Font", @"Copy one collection font"),
            @selector(copyClickedSample:), self, sample);
    }
    if ([self.owner canPasteIncludingText:NO]) {
        // A queued switch can replace the displayed rows before the paste lands.
        GACollectionSample *anchor = self.owner.latestSwitchIndex == NSNotFound ? sample : nil;
        NSString *title = anchor ? NSLocalizedString(@"Paste After", @"Paste fonts after this collection row")
                                 : NSLocalizedString(@"Paste", @"Paste");
        GAAddRowItem(menu, title, @selector(pasteFonts:), self, anchor);
    }
    if (path) {
        GAAddRowItem(menu, NSLocalizedString(@"Show in Finder", @"Reveal font file"),
            @selector(revealSample:), self, sample);
    }
    if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
    [(GAAppDelegate *)NSApp.delegate finishCollectionContextMenu:menu];
    return menu;
}
@end
