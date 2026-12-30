#import "GAFontWindow.h"
#import "GABackToolbarHostView.h"
#import "GABoundingBoxView.h"
#import "GAGlyphGalleryView.h"
#import "SharedUI/GAAppKit.h"
#import "SharedUI/GAInputSidebarController.h"

NSToolbarItemIdentifier const GATextInputItem = @"GATextInput";
NSToolbarItemIdentifier const GABackItem = @"GABack";

#pragma mark - Toolbar grouping

// Number of glass groups when Back, VF and the input are all present.
static NSUInteger GAToolbarGroupCount(CGFloat width) {
    return width >= 324 ? 3 : width >= 316 ? 2 : 1;
}

// AppKit separates a text field automatically. Only wrap it to share glass.
API_AVAILABLE(macos(26.0))
static void GASetToolbarInputWrapped(NSWindow *window, NSToolbarItem *input, BOOL wrap) {
    BOOL wrapped = ![input.view isKindOfClass:NSTextField.class];
    if (wrap == wrapped) return;
    // Refresh the group before AppKit decides which items overflow on a direct resize.
    input.hidden = YES;
    if (wrap) {
        NSView *field = input.view;
        input.view = nil;
        NSView *host = [NSView new];
        GAAddFillingSubview(host, field);
        input.view = host;
    } else {
        NSView *field = input.view.subviews.firstObject;
        [field removeFromSuperview];
        input.view = field;
    }
    input.bordered = YES;
    input.hidden = NO;
    [window.contentView.superview layoutSubtreeIfNeeded];
}

static void GAUpdateToolbarGrouping(NSWindow *window, NSUInteger groups) {
    if (@available(macOS 26.0, *)) {
        NSToolbar *toolbar = window.toolbar;
        if (!toolbar) return;
        NSUInteger inputIndex = GAIndexOfToolbarItem(toolbar, GATextInputItem);
        if (inputIndex == NSNotFound) return;

        // Only Back and VF can precede the input.
        BOOL bothButtons = inputIndex == 2;
        NSToolbarItem *back = toolbar.items.firstObject;
        if ([back.itemIdentifier isEqualToString:GABackItem]) {
            BOOL separate = bothButtons && groups == 3;
            if (back.isNavigational != separate) back.navigational = separate;
        }

        GASetToolbarInputWrapped(window, toolbar.items[inputIndex], bothButtons && groups == 1);
    }
}

#pragma mark - Title and touch handling

@implementation GAFontTitleField

- (void)mouseDown:(NSEvent *)event {
    if (event.clickCount == 2) {
        [self.window performZoom:self];
        return;
    }
    [super mouseDown:event];
}

@end

@implementation GATouchClickObserver
- (BOOL)canPreventGestureRecognizer:(NSGestureRecognizer *)other {
    return NO;
}

- (BOOL)canBePreventedByGestureRecognizer:(NSGestureRecognizer *)other {
    // The native pan's mouse-down is queued and may outlive its Began state.
    if ([other isKindOfClass:NSPanGestureRecognizer.class] && other.state == NSGestureRecognizerStateBegan &&
        [other.view isKindOfClass:GABoundingBoxView.class])
        [(GABoundingBoxView *)other.view prepareForTouchWindowDrag];
    return [other isKindOfClass:NSPanGestureRecognizer.class] ||
        [other isKindOfClass:NSPressGestureRecognizer.class] ||
        [other isKindOfClass:NSMagnificationGestureRecognizer.class] ||
        [other isKindOfClass:NSRotationGestureRecognizer.class];
}

- (void)reset {
    [super reset];
    self.onClick = nil;
}
@end

#pragma mark - Font window

@implementation GAFontWindow

- (void)updateToolbarGrouping {
    GAUpdateToolbarGrouping(self, GAToolbarGroupCount(NSWidth(self.frame)));
}

- (void)setFrame:(NSRect)frame display:(BOOL)display {
    NSUInteger groups = GAToolbarGroupCount(NSWidth(frame));
    if (groups != GAToolbarGroupCount(NSWidth(self.frame))) GAUpdateToolbarGrouping(self, groups);
    [super setFrame:frame display:display];
}

- (nullable NSView *)viewAtWindowPoint:(NSPoint)point {
    NSView *hit = GAHitTestAtWindowPoint(self.contentView.superview, point);
    NSUInteger index = GAIndexOfToolbarItem(self.toolbar, GABackItem);
    if (hit && index != NSNotFound) {
        NSView *back = self.toolbar.items[index].view;
        if (back.window == self && [back isDescendantOf:hit]) {
            // Some systems stop at a toolbar ancestor instead of its item view.
            NSView *backHit = GAHitTestAtWindowPoint(back, point);
            if (backHit) return backHit;
        }
    }
    return hit;
}

- (void)sendEvent:(NSEvent *)event {
    if (event.type == NSEventTypeKeyDown) {
        if (self.onGlyphKey && self.onGlyphKey(event)) return;
    } else if (GAEventIsContextClick(event)) {
        if (event.type == NSEventTypeLeftMouseDown) _lastMouseDownWasGlyphDoubleClick = NO;
        NSView *hit = [self viewAtWindowPoint:event.locationInWindow];
        for (NSView *view = hit; view; view = view.superview) {
            if ([view isKindOfClass:GABackToolbarHostView.class]) {
                [view rightMouseDown:event];
                return;
            }
        }
    } else if (event.type == NSEventTypeLeftMouseDown) {
        // Capture the original hit before input callbacks, reflow or navigation.
        // Keep it through mouse-up; the next primary click replaces it.
        _lastMouseDownWasGlyphDoubleClick = event.clickCount == 2 &&
            self.glyphDoubleClickHitTest && self.glyphDoubleClickHitTest(event.locationInWindow);
        void (^handleClick)(NSView *) = self.onPrimaryClick;
        if (handleClick) {
            NSView *hit = [self viewAtWindowPoint:event.locationInWindow];
            if (hit && !GAViewOwnsPrimaryClick(hit)) {
                handleClick(hit);
                NSView *document = hit.enclosingScrollView.documentView;
                if ([document isKindOfClass:GAGlyphGalleryView.class] && [hit isDescendantOf:document] &&
                    [(GAGlyphGalleryView *)document preparePrimaryClick:event]) return;
            }
        }
    }
    [super sendEvent:event];
}

@end
