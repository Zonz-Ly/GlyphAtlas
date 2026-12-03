#import "GAInput.h"
#import "GAGlyphInteraction.h"

NSString *const GASavedTextsKey = @"GASavedTexts";
#import "App/GAAppDelegate.h"
#import "Font/GAGlyphSelection.h"
#import "GABoundingBoxView.h"

#pragma mark - Native input menus

typedef NS_OPTIONS(NSUInteger, GAInputMenuOptions) {
    GAInputMenuFont = 1 << 0,
    GAInputMenuSpelling = 1 << 1,
    GAInputMenuSubstitutions = 1 << 2,
};

static BOOL GAMenuHasAction(NSMenu *menu, SEL action) {
    for (NSMenuItem *item in menu.itemArray)
        if (item.action == action) return YES;
    return NO;
}

static void GAFilterInputMenu(NSMenu *menu, GAInputMenuOptions options) {
    for (NSMenuItem *item in [menu.itemArray copy]) {
        NSMenu *submenu = item.submenu;
        if (((options & GAInputMenuFont) && GAMenuHasAction(submenu, @selector(orderFrontFontPanel:))) ||
            ((options & GAInputMenuSpelling) && GAMenuHasAction(submenu, @selector(showGuessPanel:))) ||
            ((options & GAInputMenuSubstitutions) && GAMenuHasAction(submenu, @selector(orderFrontSubstitutionsPanel:))))
            [menu removeItem:item];
    }
    BOOL previousSeparator = YES;
    for (NSMenuItem *item in [menu.itemArray copy]) {
        if (item.separatorItem && previousSeparator) [menu removeItem:item];
        else previousSeparator = item.separatorItem;
    }
    if (menu.itemArray.lastObject.separatorItem) [menu removeItemAtIndex:menu.numberOfItems - 1];
}

static void GAInsertTextMenuItem(NSMenu *menu, NSMenuItem *item) {
    NSInteger index = 0;
    for (NSInteger i = 0; i < menu.numberOfItems; i++) {
        SEL action = [menu itemAtIndex:i].action;
        if (action == @selector(cut:) || action == @selector(copy:) ||
            action == @selector(paste:) || action == @selector(delete:) ||
            action == @selector(selectAll:)) index = i + 1;
    }
    [menu insertItem:item atIndex:index++];
    if (index < menu.numberOfItems && ![menu itemAtIndex:index].separatorItem)
        [menu insertItem:NSMenuItem.separatorItem atIndex:index];
}

#pragma mark - Editing focus

NSNotificationName const GAInputBlankClickNotification = @"GAInputBlankClickNotification";

// Field editor callbacks and local event delivery run on the main thread.
static id GAInputClickMonitorToken;

static BOOL GAWindowHasFocusedInput(NSWindow *window) {
    NSResponder *responder = window.firstResponder;
    return window.visible && [responder isKindOfClass:NSTextView.class] &&
        [(NSTextView *)responder isFieldEditor];
}

static BOOL GAHasFocusedInput(void) {
    for (NSWindow *window in NSApp.windows) {
        if (GAWindowHasFocusedInput(window)) return YES;
    }
    return NO;
}

BOOL GAEndInputEditingOutsideWindow(NSWindow *destination) {
    for (NSWindow *window in NSApp.windows) {
        if (window != destination && GAWindowHasFocusedInput(window) &&
            ![window makeFirstResponder:nil]) return NO;
    }
    return YES;
}

static NSView *GAInputHitViewForEvent(NSEvent *event) {
    NSView *content = event.window.contentView;
    NSView *root = content.superview ?: content;
    if (root == nil) return nil;
    NSPoint point = [root convertPoint:event.locationInWindow fromView:nil];
    return [root hitTest:[root convertPoint:point toView:root.superview]];
}

BOOL GAInputShouldEndEditingForBlankHit(NSView *hitView) {
    if (!GAInputClickMonitorToken || !hitView || !GAHasFocusedInput()) return NO;
    for (NSView *view = hitView; view != nil; view = view.superview) {
        if ([view isKindOfClass:NSTextField.class]) {
            NSTextField *field = (NSTextField *)view;
            if (!field.editable && !field.selectable) continue;
        }
        if ([view isKindOfClass:NSControl.class]) return NO;
        if ([view isKindOfClass:NSTextView.class]) {
            NSTextView *text = (NSTextView *)view;
            if (text.editable || text.selectable) return NO;
        }
    }
    return YES;
}

static void GAInputFieldDidGainFocus(NSView *view, NSText *editor) {
    if (view.window.firstResponder != editor || GAInputClickMonitorToken) return;
    GAInputClickMonitorToken = [NSEvent addLocalMonitorForEventsMatchingMask:
        NSEventMaskLeftMouseDown
        handler:^NSEvent *(NSEvent *event) {
            // Canvas click/drag routing owns its focus handoff.
            NSView *hit = GAInputHitViewForEvent(event);
            if (![hit isKindOfClass:GABoundingBoxView.class] && !GAViewOwnsGlyphInteraction(hit) && GAInputShouldEndEditingForBlankHit(hit)) {
                [NSNotificationCenter.defaultCenter postNotificationName:GAInputBlankClickNotification
                                                                  object:event];
            }
            return event;
        }];
}

static void GAInputEditingDidEnd(void) {
    // Check later on the main queue rather than during the current focus handoff.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!GAInputClickMonitorToken || GAHasFocusedInput()) return;
        [NSEvent removeMonitor:GAInputClickMonitorToken];
        GAInputClickMonitorToken = nil;
    });
}

#pragma mark - Numeric field editing

@interface GANumericFieldEditor : NSTextView
@end
@implementation GANumericFieldEditor
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSMenu *menu = [super menuForEvent:event];
    GAFilterInputMenu(menu, GAInputMenuSpelling | GAInputMenuSubstitutions);
    return menu;
}
@end

@interface GAInputTextFieldCell : NSTextFieldCell
@property(nonatomic, strong) GANumericFieldEditor *numericEditor;
@end

@implementation GAInputTextFieldCell
- (NSTextView *)fieldEditorForView:(NSView *)controlView {
    (void)controlView;
    if (!self.numericEditor) {
        self.numericEditor = [[GANumericFieldEditor alloc] initWithFrame:NSZeroRect];
        self.numericEditor.fieldEditor = YES;
    }
    return self.numericEditor;
}
- (NSText *)setUpFieldEditorAttributes:(NSText *)textObj {
    NSTextView *editor = (NSTextView *)[super setUpFieldEditorAttributes:textObj];
    editor.enabledTextCheckingTypes = 0;
    return editor;
}
- (void)editWithFrame:(NSRect)rect inView:(NSView *)view editor:(NSText *)editor
             delegate:(id)delegate event:(NSEvent *)event {
    [super editWithFrame:rect inView:view editor:editor delegate:delegate event:event];
    GAInputFieldDidGainFocus(view, editor);
}

- (void)selectWithFrame:(NSRect)rect inView:(NSView *)view editor:(NSText *)editor
               delegate:(id)delegate start:(NSInteger)start length:(NSInteger)length {
    [super selectWithFrame:rect inView:view editor:editor delegate:delegate start:start length:length];
    GAInputFieldDidGainFocus(view, editor);
}

- (void)endEditing:(NSText *)editor {
    [super endEditing:editor];
    GAInputEditingDidEnd();
}
@end

@implementation GAInputTextField
+ (Class)cellClass { return GAInputTextFieldCell.class; }
@end

#pragma mark - Sidebar field editing

/// YES when the shortcut modifiers in `modifiers` are exactly `expected`.
/// Caps Lock, the function key, the numeric keypad, Help, and device-dependent
/// bits do not count.
BOOL GAModifiersAre(NSEventModifierFlags modifiers,
                    NSEventModifierFlags expected) {
  NSEventModifierFlags mask =
      NSEventModifierFlagCommand | NSEventModifierFlagShift |
      NSEventModifierFlagOption | NSEventModifierFlagControl;
  return (modifiers & mask) == expected;
}

#pragma mark - Line-break marker

/// The field uses one visible symbol per separator, with the original UTF-16
/// code unit in this attribute. An unmarked symbol is literal text.
NSString *const GALineBreakAttributeName = @"com.zonz.GlyphAtlas.lineBreak";
static const struct {
  unichar separator;
  unichar marker;
} GASeparatorMarkers[] = {
    {'\n', 0x23CE}, // ⏎ Line feed.
    {'\r', 0x23CE}, // ⏎ Carriage return.
    {'\v', 0x240B}, // ␋ Line tabulation.
    {'\f', 0x240C}, // ␌ Form feed.
    {0x0085, 0x2424}, // ␤ Next line.
    {0x2028, 0x21B5}, // ↵ Line separator.
    {0x2029, 0x00B6}, // ¶ Paragraph separator.
};

unichar GAInputSeparatorMarker(unichar separator) {
  for (NSUInteger i = 0; i < sizeof(GASeparatorMarkers) / sizeof(*GASeparatorMarkers); i++) {
    if (GASeparatorMarkers[i].separator == separator) return GASeparatorMarkers[i].marker;
  }
  return 0;
}

static void GAEnumerateLineBreakMarkers(NSAttributedString *text,
                                        void (^visit)(NSRange, unichar)) {
  NSString *string = text.string;
  [text enumerateAttribute:GALineBreakAttributeName
                   inRange:NSMakeRange(0, text.length) options:0
                usingBlock:^(id value, NSRange range, BOOL *stop) {
    (void)stop;
    if (!value) return;
    unichar separator = [value unsignedShortValue];
    unichar marker = GAInputSeparatorMarker(separator);
    if (!marker) return;
    for (NSUInteger i = range.location; i < NSMaxRange(range); i++) {
      if ([string characterAtIndex:i] == marker) visit(NSMakeRange(i, 1), separator);
    }
  }];
}

static BOOL GANeedsExplicitLineBreakAttributes(NSString *string) {
  static NSCharacterSet *specialCharacters;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSMutableCharacterSet *characters = [NSCharacterSet.newlineCharacterSet mutableCopy];
    for (NSUInteger i = 0; i < sizeof(GASeparatorMarkers) / sizeof(*GASeparatorMarkers); i++) {
      [characters addCharactersInRange:NSMakeRange(GASeparatorMarkers[i].marker, 1)];
    }
    specialCharacters = [characters copy];
  });
  return [string rangeOfCharacterFromSet:specialCharacters].location != NSNotFound;
}

/// Records the separator on its visible symbol and gives it the secondary text
/// colour used by AppKit for auxiliary inline content.
static void GASetLineBreakMarker(NSMutableAttributedString *text,
                                 NSRange range, unichar separator) {
  [text addAttribute:GALineBreakAttributeName value:@(separator) range:range];
  [text addAttribute:NSForegroundColorAttributeName
               value:[NSColor secondaryLabelColor]
               range:range];
}

/// Replaces line breaks with markers and attaches the line-break attribute.
static NSAttributedString *GAMarkerTextFromString(NSString *string,
                                                  NSDictionary *attributes) {
  NSString *normalized = [[string stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
                          stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
  return GAFieldTextFromModelText([[NSAttributedString alloc] initWithString:normalized
                                                                  attributes:attributes]);
}

/// Restores the separators for the model text.
NSString *GAModelStringFromFieldText(NSAttributedString *fieldText) {
  NSMutableString *model = [fieldText.string mutableCopy];
  GAEnumerateLineBreakMarkers(fieldText, ^(NSRange range, unichar separator) {
    [model replaceCharactersInRange:range withString:[NSString stringWithCharacters:&separator length:1]];
  });
  return model;
}

/// Restores the separators and retains the model's other attributes.
NSAttributedString *GAModelTextFromFieldText(NSAttributedString *fieldText) {
  NSMutableAttributedString *model = [fieldText mutableCopy];
  GAEnumerateLineBreakMarkers(fieldText, ^(NSRange range, unichar separator) {
    [model replaceCharactersInRange:range withString:[NSString stringWithCharacters:&separator length:1]];
  });
  [model removeAttribute:GALineBreakAttributeName range:NSMakeRange(0, model.length)];
  return model;
}

/// Substitutes visible symbols for the model's separators in the field.
NSAttributedString *GAFieldTextFromModelText(NSAttributedString *modelText) {
  NSMutableAttributedString *field = [modelText mutableCopy];
  [field removeAttribute:GALineBreakAttributeName range:NSMakeRange(0, field.length)];
  NSString *string = modelText.string;
  for (NSUInteger index = 0; index < string.length; index++) {
    unichar separator = [string characterAtIndex:index];
    unichar marker = GAInputSeparatorMarker(separator);
    if (!marker) continue;
    NSRange range = NSMakeRange(index, 1);
    [field replaceCharactersInRange:range withString:[NSString stringWithCharacters:&marker length:1]];
    GASetLineBreakMarker(field, range, separator);
  }
  return field;
}

/// Converts separators to inline markers. The attribute distinguishes each
/// separator from its literal symbol, independently of visual wrapping.
@interface GAGlyphInputEditor ()
@property (nonatomic) BOOL transitioningFieldEditor;
/// Paste can call readSelection or insertText; report only the outer operation.
@property (nonatomic) NSUInteger inputCommitDepth;
@end

@implementation GAGlyphInputEditor

- (NSUndoManager *)undoManager {
  return self.transitioningFieldEditor ? nil : self.inputUndoManager;
}

- (BOOL)shouldChangeTextInRange:(NSRange)range replacementString:(NSString *)replacement {
  NSTextStorage *storage = self.textStorage;
  if (replacement && range.location != NSNotFound && NSMaxRange(range) <= storage.length) {
    __block BOOL touchesSelection = NO;
    for (NSAttributedStringKey key in @[GAGlyphSelectionAttributeName, GAGlyphDisplaySelectionAttributeName]) {
      if (range.length) {
        [storage enumerateAttribute:key inRange:range
                            options:NSAttributedStringEnumerationLongestEffectiveRangeNotRequired
            usingBlock:^(id value, NSRange span, BOOL *stop) {
              (void)span;
              if (value) {
                touchesSelection = YES;
                *stop = YES;
              }
            }];
      } else if (range.location > 0 && range.location < storage.length) {
        id selection = [storage attribute:key atIndex:range.location
                                  effectiveRange:NULL];
        touchesSelection = selection &&
            selection == [storage attribute:key atIndex:range.location - 1
                               effectiveRange:NULL];
      }
      if (touchesSelection) break;
    }
    // The edit needs an open group for any glyph selection it invalidates.
    if (touchesSelection) [self breakUndoCoalescing];
  }
  return [super shouldChangeTextInRange:range replacementString:replacement];
}

- (void)updateFontPanel {
  // This plain-text input does not synchronize the shared font and color panels.
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
  NSMenu *menu = [super menuForEvent:event];
  GAFilterInputMenu(menu, GAInputMenuFont);
  GAInsertTextMenuItem(menu, [(GAAppDelegate *)NSApp.delegate savedTextMenuItemForWindow:self.window]);
  return menu;
}

/// Map all four Command-arrow variants to the document start/end, independently
/// of the input's current visual wrapping.
- (void)keyDown:(NSEvent *)event {
  BOOL commandOnly =
      GAModifiersAre(event.modifierFlags, NSEventModifierFlagCommand);
  if (commandOnly) {
    if (event.keyCode == 123 || event.keyCode == 126) { // Left, Up
      [self moveToBeginningOfDocument:nil];
      return;
    }
    if (event.keyCode == 124 || event.keyCode == 125) { // Right, Down
      [self moveToEndOfDocument:nil];
      return;
    }
  }
  [super keyDown:event];
}

- (void)insertText:(id)string replacementRange:(NSRange)replacementRange {
  NSString *inserted;
  if ([string isKindOfClass:[NSAttributedString class]]) {
    inserted = [(NSAttributedString *)string string];
  } else if ([string isKindOfClass:[NSString class]]) {
    inserted = string;
  }
  self.inputCommitDepth++;
  if (inserted.length && GANeedsExplicitLineBreakAttributes(inserted)) {
    NSMutableDictionary *attributes = [self.typingAttributes mutableCopy];
    [attributes removeObjectForKey:GALineBreakAttributeName];
    // AppKit resolves an unspecified range against marked text, commits the
    // composition, and registers the same native Undo as ordinary input.
    NSAttributedString *fieldText = GAMarkerTextFromString(inserted, attributes);
    [super insertText:fieldText replacementRange:replacementRange];
    inserted = fieldText.string;
    self.typingAttributes = attributes;
  } else {
    [super insertText:string replacementRange:replacementRange];
  }
  self.inputCommitDepth--;
  [self didCommitText:inserted];
}

- (void)didCommitText:(NSString *)inserted {
  if (self.inputCommitDepth || self.undoManager.isUndoing || self.undoManager.isRedoing) return;
  NSRange caret = self.selectedRange;
  if (inserted.length && !self.hasMarkedText && !caret.length &&
      caret.location != NSNotFound && caret.location >= inserted.length) {
    NSRange range = NSMakeRange(caret.location - inserted.length, inserted.length);
    if (NSMaxRange(range) <= self.string.length &&
        [[self.string substringWithRange:range] isEqualToString:inserted] && self.onTextCommitted)
      self.onTextCommitted(range);
  }
}

- (BOOL)readSelectionFromPasteboard:(NSPasteboard *)pasteboard type:(NSPasteboardType)type {
  if ([type isEqualToString:NSPasteboardTypeString] || [type isEqualToString:@"NSStringPboardType"]) {
    NSString *string = [pasteboard stringForType:type];
    if (string.length && GANeedsExplicitLineBreakAttributes(string)) {
      // AppKit has already set the insertion range for the drop.
      [self insertText:string replacementRange:self.selectedRange];
      return YES;
    }
    self.inputCommitDepth++;
    BOOL read = [super readSelectionFromPasteboard:pasteboard type:type];
    self.inputCommitDepth--;
    if (read) [self didCommitText:string];
    return read;
  }
  return [super readSelectionFromPasteboard:pasteboard type:type];
}

- (void)paste:(id)sender {
  NSString *string =
      [[NSPasteboard generalPasteboard] stringForType:NSPasteboardTypeString];
  if (string.length && GANeedsExplicitLineBreakAttributes(string)) {
    [self insertText:string replacementRange:self.selectedRange];
    return;
  }
  self.inputCommitDepth++;
  [super paste:sender];
  self.inputCommitDepth--;
  [self didCommitText:string];
}

/// Read the selection as plain text, restoring the original separators.
- (NSString *)modelTextInRange:(NSRange)range {
  return GAModelTextFromFieldText(
      [self.textStorage attributedSubstringFromRange:range]).string;
}

- (void)copy:(id)sender {
  NSRange range = self.selectedRange;
  if (range.length == 0) {
    [super copy:sender];
    return;
  }
  NSString *model = [self modelTextInRange:range];
  NSPasteboard *pasteboard = [NSPasteboard generalPasteboard];
  [pasteboard clearContents];
  [pasteboard setString:model forType:NSPasteboardTypeString];
}

- (void)cut:(id)sender {
  NSRange range = self.selectedRange;
  if (range.length == 0) {
    [super cut:sender];
    return;
  }
  [self copy:sender];
  if ([self shouldChangeTextInRange:range replacementString:@""]) {
    [self.textStorage replaceCharactersInRange:range withString:@""];
    [self didChangeText];
    [self setSelectedRange:NSMakeRange(range.location, 0)];
  }
}

/// Dragging out of the field also carries real line breaks. The superclass
/// writes the selection for every requested type; the plain-text entries are
/// then replaced with the model text.
- (BOOL)writeSelectionToPasteboard:(NSPasteboard *)pboard
                             types:(NSArray<NSPasteboardType> *)types {
  BOOL result = [super writeSelectionToPasteboard:pboard types:types];
  NSRange range = self.selectedRange;
  if (range.length == 0) {
    return result;
  }
  NSString *model = [self modelTextInRange:range];
  [pboard setString:model forType:NSPasteboardTypeString];
  // Older pasteboard readers ask for the legacy name instead.
  [pboard setString:model forType:@"NSStringPboardType"];
  return YES;
}

@end

// AppKit clears and refills the editor during focus changes. Keep that
// housekeeping out of the undo history for the retained text storage.
static void GAWithInputEditorTransition(NSText *editor, void (^operation)(void)) {
  GAGlyphInputEditor *input = (GAGlyphInputEditor *)editor;
  BOOL wasTransitioning = input.transitioningFieldEditor;
  input.transitioningFieldEditor = YES;
  operation();
  input.transitioningFieldEditor = wasTransitioning;
}

static void GABeginGlyphInputEditing(NSView *view, NSText *editor, void (^beginEditing)(void)) {
  GAWithInputEditorTransition(editor, ^{
    beginEditing();
    GAInputFieldDidGainFocus(view, editor);
  });
}

static void GAEndGlyphInputEditing(NSText *editor, void (^endEditing)(void)) {
  NSTextStorage *storage = ((GAGlyphInputEditor *)editor).textStorage;
  NSAttributedString *text = [storage copy];
  GAWithInputEditorTransition(editor, ^{
    endEditing();
    GAInputEditingDidEnd();
    [storage setAttributedString:text];
  });
}

static NSRect GAInputRectByInsettingTextEdges(NSRect rect, NSRect bounds) {
  const CGFloat inset = 9;
  rect.origin.x = NSMinX(bounds) + inset;
  rect.size.width = MAX(0, NSMaxX(bounds) - inset - NSMinX(rect));
  return rect;
}

@interface GAGlyphInputCell : NSTextFieldCell
@end

@implementation GAGlyphInputCell
- (void)editWithFrame:(NSRect)rect inView:(NSView *)view editor:(NSText *)editor
             delegate:(id)delegate event:(NSEvent *)event {
  GABeginGlyphInputEditing(view, editor, ^{
    [super editWithFrame:rect inView:view editor:editor delegate:delegate event:event];
  });
}
- (void)selectWithFrame:(NSRect)rect inView:(NSView *)view editor:(NSText *)editor
              delegate:(id)delegate start:(NSInteger)start length:(NSInteger)length {
  GABeginGlyphInputEditing(view, editor, ^{
    [super selectWithFrame:rect inView:view editor:editor delegate:delegate start:start length:length];
  });
}
- (void)endEditing:(NSText *)editor {
  GAEndGlyphInputEditing(editor, ^{ [super endEditing:editor]; });
}
- (NSRect)titleRectForBounds:(NSRect)bounds {
  return GAInputRectByInsettingTextEdges([super titleRectForBounds:bounds], bounds);
}
- (NSRect)drawingRectForBounds:(NSRect)bounds {
  return GAInputRectByInsettingTextEdges([super drawingRectForBounds:bounds], bounds);
}
@end

@interface GASearchFieldCell : NSSearchFieldCell
@end

@implementation GASearchFieldCell
- (void)editWithFrame:(NSRect)rect inView:(NSView *)view editor:(NSText *)editor
             delegate:(id)delegate event:(NSEvent *)event {
  GABeginGlyphInputEditing(view, editor, ^{
    [super editWithFrame:rect inView:view editor:editor delegate:delegate event:event];
  });
}
- (void)selectWithFrame:(NSRect)rect inView:(NSView *)view editor:(NSText *)editor
              delegate:(id)delegate start:(NSInteger)start length:(NSInteger)length {
  GABeginGlyphInputEditing(view, editor, ^{
    [super selectWithFrame:rect inView:view editor:editor delegate:delegate start:start length:length];
  });
}
- (void)endEditing:(NSText *)editor {
  GAEndGlyphInputEditing(editor, ^{ [super endEditing:editor]; });
}

- (NSRect)searchTextRectForBounds:(NSRect)bounds {
  return GAInputRectByInsettingTextEdges([super searchTextRectForBounds:bounds], bounds);
}
- (NSRect)titleRectForBounds:(NSRect)bounds {
  return GAInputRectByInsettingTextEdges([super titleRectForBounds:bounds], bounds);
}
- (NSRect)drawingRectForBounds:(NSRect)bounds {
  return GAInputRectByInsettingTextEdges([super drawingRectForBounds:bounds], bounds);
}
@end

@implementation GASearchField
+ (Class)cellClass { return GASearchFieldCell.class; }
@end

@implementation GAGlyphInputField
+ (Class)cellClass { return GAGlyphInputCell.class; }
@end

/// Drops every attribute except the app font, the app foreground color,
/// selection runs, and line-break markers. Shared by the plain copy and the
/// field editor normalization path.
NSAttributedString *GANormalizedSidebarInput(NSAttributedString *source,
                                             NSFont *font, NSColor *color) {
  NSMutableAttributedString *storage =
      [[NSMutableAttributedString alloc] initWithString:source.string];
  NSRange all = NSMakeRange(0, storage.length);
  [storage beginEditing];
  [storage setAttributes:@{
    NSFontAttributeName : font,
    NSForegroundColorAttributeName : color,
  }
                   range:all];
  for (NSAttributedStringKey key in @[GAGlyphSelectionAttributeName, GAGlyphDisplaySelectionAttributeName]) {
    [source enumerateAttribute:key
                       inRange:NSMakeRange(0, source.length)
                       options:0
                    usingBlock:^(id value, NSRange range, BOOL *stop) {
                      (void)stop;
                      if ([value isKindOfClass:GAGlyphSelection.class]) {
                        [storage addAttribute:key
                                        value:value
                                        range:range];
                      }
                    }];
  }
  GAEnumerateLineBreakMarkers(source, ^(NSRange range, unichar separator) {
    GASetLineBreakMarker(storage, range, separator);
  });
  [storage endEditing];
  return storage;
}
