#import "GAInput.h"
#import "GAAppKit.h"
#import "GAFontPasteboard.h"
#import "App/GAAppDelegate.h"
#import "Font/GAGlyphSelection.h"

NSString *const GASavedTextsKey = @"GASavedTexts";

NSString *GAInputPlaceholder(void) {
    return NSLocalizedString(@"Enter text", @"Enter text");
}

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
    return GAHitTestAtWindowPoint(content.superview ?: content, event.locationInWindow);
}

static BOOL GAInputShouldEndEditingForBlankHit(NSView *hitView) {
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
            // Control-click opens the same menu as a secondary click, without moving focus.
            if (!GAEventIsContextClick(event) && GAInputShouldEndEditingForBlankHit(GAInputHitViewForEvent(event))) {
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
@property (nonatomic) GANumericFieldEditor *numericEditor;
@end

@implementation GAInputTextFieldCell
- (NSTextView *)fieldEditorForView:(NSView *)controlView {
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

#pragma mark - Line-break marker

/// The field uses one visible symbol per separator, with the original UTF-16
/// code unit in this attribute. An unmarked symbol is literal text.
static NSString *const GALineBreakAttributeName = @"com.zonz.GlyphAtlas.lineBreak";

static const struct {
    unichar separator;
    unichar marker;
} GASeparatorMarkers[] = {
    {'\n', 0x23CE},   // ⏎ Line feed.
    {'\r', 0x23CE},   // ⏎ Carriage return.
    {'\v', 0x240B},   // ␋ Line tabulation.
    {'\f', 0x240C},   // ␌ Form feed.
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
                  usingBlock:^(id value, NSRange range, __unused BOOL *stop) {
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
    if (!string.length) return NO;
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

static void GAInsertLineBreakMarkers(NSMutableAttributedString *field, NSString *string) {
    for (NSUInteger index = 0; index < string.length; index++) {
        unichar separator = [string characterAtIndex:index];
        unichar marker = GAInputSeparatorMarker(separator);
        if (!marker) continue;
        NSRange range = NSMakeRange(index, 1);
        [field replaceCharactersInRange:range withString:[NSString stringWithCharacters:&marker length:1]];
        GASetLineBreakMarker(field, range, separator);
    }
}

NSString *GANormalizeInputLineBreaks(NSString *string) {
    return [[string stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
            stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
}

#pragma mark - Plain-text paste and conversion

static NSString *GAHTMLPasteboardText(NSPasteboard *board) {
    NSData *html = [board dataForType:NSPasteboardTypeHTML];
    return html
        ? [[NSAttributedString alloc] initWithPasteboardPropertyList:html ofType:NSPasteboardTypeHTML].string
        : nil;
}

BOOL GACanPasteInputText(NSPasteboard *board, GAInputPasteMode mode) {
    // Only ordinary Paste in a font window accepts Finder's file names.
    // Collection windows handle files before reaching the text path.
    if ([board.types containsObject:NSPasteboardTypeFileURL])
        return mode == GAInputPasteNormal && [board availableTypeFromArray:@[NSPasteboardTypeString]] != nil;
    return [board availableTypeFromArray:@[NSPasteboardTypeString, NSPasteboardTypeHTML]] != nil;
}

void GAPasteInputText(NSPasteboard *board, GAInputPasteMode mode, id<GAInputPasteTarget> target) {
    if (!GACanPasteInputText(board, mode)) return;
    NSString *text = [board stringForType:NSPasteboardTypeString] ?: GAHTMLPasteboardText(board);
    // Strip the model separators, preserving literal marker glyphs such as ⏎.
    if (mode == GAInputPasteWithoutLineBreaks)
        text = [[text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]
                componentsJoinedByString:@""];
    if (text.length) [target pasteInputText:text];
}

NSAttributedString *GAFieldTextFromString(NSString *string, NSDictionary<NSAttributedStringKey, id> *attributes) {
    NSMutableAttributedString *field = [[NSMutableAttributedString alloc] initWithString:string attributes:attributes];
    GAInsertLineBreakMarkers(field, string);
    return field;
}

NSString *GAModelStringFromFieldText(NSAttributedString *fieldText) {
    NSMutableString *model = [fieldText.string mutableCopy];
    GAEnumerateLineBreakMarkers(fieldText, ^(NSRange range, unichar separator) {
        [model replaceCharactersInRange:range withString:[NSString stringWithCharacters:&separator length:1]];
    });
    return model;
}

#pragma mark - TextKit 2 setup

@implementation GATextKit2View {
    // When AppKit doesn't build the text system, the view must retain its storage.
    NSTextContentStorage *_ownedTextContentStorage;
}

- (instancetype)initWithTextKit2 {
    // The SDK omits the availability annotation. macOS 12 lacks this initializer.
    if ([NSTextView instancesRespondToSelector:@selector(initUsingTextLayoutManager:)])
        return [super initUsingTextLayoutManager:YES];

    NSTextLayoutManager *layout = [[NSTextLayoutManager alloc] init];
    NSTextContainer *container = [[NSTextContainer alloc] initWithSize:NSZeroSize];
    layout.textContainer = container;
    NSTextContentStorage *storage = [[NSTextContentStorage alloc] init];
    [storage addTextLayoutManager:layout];
    if ((self = [super initWithFrame:NSZeroRect textContainer:container]))
        _ownedTextContentStorage = storage;
    return self;
}

@end

#pragma mark - Glyph input and navigation history

NSString *const GANavigationSourceIDAttributeName = @"org.glyphatlas.navigationSourceID";

static BOOL GAHasAttributeInRange(NSAttributedString *text, NSAttributedStringKey key, NSRange range) {
    if (!range.length) return NO;
    // A missing value covers the entire range only when the attribute is absent throughout.
    NSRange firstRun;
    return [text attribute:key atIndex:range.location longestEffectiveRange:&firstRun inRange:range] != nil ||
           firstRun.length < range.length;
}

static BOOL GAEditTouchesSelection(NSAttributedString *text, NSAttributedStringKey key, NSRange range) {
    if (range.length) return GAHasAttributeInRange(text, key, range);
    // An insertion splits a selection only when both neighbours belong to the same one.
    if (!range.location || range.location == text.length) return NO;
    id selection = [text attribute:key atIndex:range.location effectiveRange:NULL];
    return selection && selection == [text attribute:key atIndex:range.location - 1 effectiveRange:NULL];
}

static NSAttributedString *GAInputTextInRange(NSAttributedString *text, NSRange range) {
    return range.length == text.length ? text : [text attributedSubstringFromRange:range];
}

/// Return nil to keep AppKit's normal paragraph or cell when there are no history runs.
static NSAttributedString *GADisplayOverride(NSAttributedString *text, NSRange range) {
    if (!GAHasAttributeInRange(text, GANavigationSourceIDAttributeName, range)) return nil;
    NSMutableAttributedString *display = [GAInputTextInRange(text, range) mutableCopy];
    [display removeAttribute:GANavigationSourceIDAttributeName range:NSMakeRange(0, display.length)];
    return display;
}

/// Converts separators to inline markers. The attribute distinguishes each
/// separator from its literal symbol, independently of visual wrapping.
@interface GAGlyphInputEditor () <NSTextContentStorageDelegate>
@property (nonatomic) BOOL transitioningFieldEditor;
@end

@implementation GAGlyphInputEditor {
    // AppKit reloads the untagged cell on focus. Keep the missing runs until then.
    NSMutableDictionary<NSValue *, NSNumber *> *_pendingSourceIDs;
    NSAttributedString *_textBeforeComposition;
    NSRange _selectionBeforeComposition;
    // Reading a selection may call insertText. Only the outer operation sets the range.
    NSUInteger _inputCommitDepth;
}

- (instancetype)initWithTextKit2 {
    if ((self = [super initWithTextKit2])) {
        self.textContentStorage.delegate = self;
        self.fieldEditor = YES;
        self.allowsUndo = YES;
    }
    return self;
}

- (NSTextParagraph *)textContentStorage:(NSTextContentStorage *)content
                 textParagraphWithRange:(NSRange)range {
    // Native Undo can retain source IDs without adding run boundaries to layout.
    NSAttributedString *display = GADisplayOverride(content.textStorage, range);
    return display ? [[NSTextParagraph alloc] initWithAttributedString:display] : nil;
}

- (void)setSourceID:(NSNumber *)sourceID range:(NSRange)range {
    [self.textStorage addAttribute:GANavigationSourceIDAttributeName value:sourceID range:range];
    if (!self.window) {
        if (!_pendingSourceIDs) _pendingSourceIDs = [NSMutableDictionary dictionary];
        _pendingSourceIDs[[NSValue valueWithRange:range]] = sourceID;
    }
}

- (void)clearSourceIDs {
    _pendingSourceIDs = nil;
    [self.textStorage removeAttribute:GANavigationSourceIDAttributeName range:NSMakeRange(0, self.textStorage.length)];
}

- (void)saveSourceIDsForNextEdit {
    NSMutableDictionary<NSValue *, NSNumber *> *sourceIDs = [NSMutableDictionary dictionary];
    [self.textStorage enumerateAttribute:GANavigationSourceIDAttributeName
                                 inRange:NSMakeRange(0, self.textStorage.length) options:0
                              usingBlock:^(NSNumber *sourceID, NSRange range, __unused BOOL *stop) {
        if (sourceID) sourceIDs[[NSValue valueWithRange:range]] = sourceID;
    }];
    _pendingSourceIDs = sourceIDs;
}

- (void)restoreSourceIDs {
    NSDictionary<NSValue *, NSNumber *> *sourceIDs = _pendingSourceIDs;
    _pendingSourceIDs = nil;
    if (!sourceIDs.count) return;
    NSTextStorage *storage = self.textStorage;
    [storage beginEditing];
    for (NSValue *value in sourceIDs) {
        NSRange range = value.rangeValue;
        if (NSMaxRange(range) <= storage.length)
            [storage addAttribute:GANavigationSourceIDAttributeName value:sourceIDs[value] range:range];
    }
    [storage endEditing];
}

#pragma mark - Undo and saved text

- (NSUndoManager *)undoManager {
    return self.transitioningFieldEditor ? nil : self.inputUndoManager;
}

- (BOOL)isReplayingInput {
    NSUndoManager *manager = self.undoManager;
    return manager.isUndoing || manager.isRedoing;
}

- (void)prepareForEditAfterReplay {
    void (^prepare)(void) = self.beforeReplacingReplayedText;
    if (!prepare || self.isReplayingInput || self.hasMarkedText) return;
    self.beforeReplacingReplayedText = nil;
    prepare();
}

- (void)cycleSavedTextBackwards:(BOOL)backwards {
    NSArray<NSString *> *texts = [NSUserDefaults.standardUserDefaults arrayForKey:GASavedTextsKey];
    if (!texts.count) {
        NSBeep();
        return;
    }
    NSString *currentText = GAModelStringFromFieldText(self.textStorage);
    NSUInteger current = [texts indexOfObject:currentText];
    NSUInteger next = backwards
        ? (current == NSNotFound || current == 0 ? texts.count - 1 : current - 1)
        : (current == NSNotFound || current + 1 == texts.count ? 0 : current + 1);
    [self replaceTextAsSeparateEdit:texts[next] currentText:currentText];
}

- (BOOL)handleInputCommand:(SEL)command finish:(void (^)(BOOL))finish {
    if (self.hasMarkedText) return NO;
    if (command == @selector(insertTab:) || command == @selector(insertBacktab:)) {
        [self cycleSavedTextBackwards:command == @selector(insertBacktab:)];
        return YES;
    }
    if (command == @selector(insertNewlineIgnoringFieldEditor:)) {
        [self insertText:@"\n" replacementRange:self.selectedRange];
        return YES;
    }
    if (command != @selector(insertNewline:) && command != @selector(cancelOperation:)) return NO;
    finish(command == @selector(cancelOperation:));
    return YES;
}

#pragma mark - Input method composition

- (NSAttributedString *)committedFieldText {
    return self.hasMarkedText && _textBeforeComposition ? _textBeforeComposition : self.textStorage;
}

- (NSRange)committedSelection {
    return self.hasMarkedText && _textBeforeComposition ? _selectionBeforeComposition : self.selectedRange;
}

- (void)unmarkText {
    // AppKit can clear the mark before committing the same text.
    _discardMarkedEditsOnCancel = nil;
    _retryAnalysisOnCancel = nil;
    [super unmarkText];
}

- (void)finishCompositionCancelled:(BOOL)cancelled {
    dispatch_block_t discard = _discardMarkedEditsOnCancel;
    dispatch_block_t retry = _retryAnalysisOnCancel;
    _discardMarkedEditsOnCancel = nil;
    _retryAnalysisOnCancel = nil;
    _textBeforeComposition = nil;
    if (!cancelled) return;
    if (discard) discard();
    if (retry) retry();
}

- (void)didChangeText {
    if (_textBeforeComposition && !self.hasMarkedText) [self finishCompositionCancelled:NO];
    [super didChangeText];
}

- (void)setMarkedText:(id)string selectedRange:(NSRange)selection replacementRange:(NSRange)replacement {
    if (!self.hasMarkedText) {
        // An IME can start at the caret and extend the replacement into existing text later.
        [self prepareForEditAfterReplay];
        _selectionBeforeComposition = self.selectedRange;
        _textBeforeComposition = [self.textStorage copy];
    }
    [super setMarkedText:string selectedRange:selection replacementRange:replacement];
    // Clearing marked text may delete the original selection without a change notification.
    if (!_textBeforeComposition || self.hasMarkedText) return;
    if ([_textBeforeComposition.string isEqualToString:self.string]) [self finishCompositionCancelled:YES];
    else [self didChangeText];
}

- (BOOL)shouldChangeTextInRange:(NSRange)range replacementString:(NSString *)replacement {
    NSTextStorage *storage = self.textStorage;
    BOOL validRange = range.location != NSNotFound && NSMaxRange(range) <= storage.length;
    if (replacement && validRange) {
        if (range.length) [self prepareForEditAfterReplay];
        // The edit needs an open group for any glyph selection it invalidates.
        if (GAEditTouchesSelection(storage, GAGlyphSelectionAttributeName, range) ||
            GAEditTouchesSelection(storage, GAGlyphDisplaySelectionAttributeName, range))
            [self breakUndoCoalescing];
    }
    _checkingInputChange = YES;
    BOOL result = [super shouldChangeTextInRange:range replacementString:replacement];
    _checkingInputChange = NO;
    // AppKit has recorded the original attributes for Undo. A literal ⏎ can
    // otherwise keep the separator attribute of the identical symbol it replaces.
    if (result && _inputCommitDepth && validRange && range.length && replacement.length &&
        !self.hasMarkedText && !self.isReplayingInput &&
        GAHasAttributeInRange(storage, GALineBreakAttributeName, range))
        [storage removeAttribute:GALineBreakAttributeName range:range];
    return result;
}

#pragma mark - Editor commands and text insertion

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
    BOOL arrow = GAIsHorizontalArrow(event) || GAIsVerticalArrow(event);
    if (!arrow || !GAModifiersAre(event.modifierFlags, NSEventModifierFlagCommand)) [super keyDown:event];
    else if (GAIsForwardArrow(event)) [self moveToEndOfDocument:nil];
    else [self moveToBeginningOfDocument:nil];
}

- (BOOL)focusField:(NSTextField *)field appending:(BOOL)append {
    NSWindow *window = field.window;
    if (!window || !GAEndInputEditingOutsideWindow(window)) return NO;
    if (!window.isKeyWindow) [window makeKeyAndOrderFront:nil];
    if (field.currentEditor == self && window.firstResponder == self) return YES;
    if (![window makeFirstResponder:field] || field.currentEditor != self) return NO;
    // Otherwise the field's initial Select All survives the append and the next key replaces the prefix.
    if (append && !self.hasMarkedText) self.selectedRange = NSMakeRange(self.string.length, 0);
    return YES;
}

- (BOOL)applyText:(NSString *)text toField:(NSTextField *)field append:(BOOL)append {
    if (![self focusField:field appending:append]) return NO;
    [self insertTextAsSeparateEdit:text append:append];
    return YES;
}

- (void)insertTextAsSeparateEdit:(NSString *)text append:(BOOL)append {
    if (append) [self insertTextAsSeparateEdit:text replacementRange:NSMakeRange(self.string.length, 0)];
    else [self replaceTextAsSeparateEdit:text currentText:nil];
}

- (void)replaceTextAsSeparateEdit:(NSString *)text currentText:(NSString *)currentText {
    // The editor can include marked text that hasn't reached the preview yet.
    NSUInteger length = self.string.length;
    // Reapplying the same saved text still moves the caret, but must preserve
    // glyph choices and Redo. A literal ⏎ and a line break look identical.
    if (text.length == length && !self.hasMarkedText &&
        [text isEqualToString:currentText ?: GAModelStringFromFieldText(self.textStorage)]) {
        [self breakUndoCoalescing];
        self.selectedRange = NSMakeRange(length, 0);
        [self scrollRangeToVisible:self.selectedRange];
        return;
    }
    [self insertTextAsSeparateEdit:text replacementRange:NSMakeRange(0, length)];
}

- (void)insertTextAsSeparateEdit:(NSString *)text replacementRange:(NSRange)range {
    [self breakUndoCoalescing];
    [self insertText:text replacementRange:range];
    [self breakUndoCoalescing];
}

- (void)pasteInputText:(NSString *)text {
    [self insertTextAsSeparateEdit:text replacementRange:NSMakeRange(NSNotFound, 0)];
    [self.undoManager setActionName:NSLocalizedString(@"Paste", @"Paste")];
}

- (void)insertText:(id)string replacementRange:(NSRange)replacementRange {
    NSString *inserted;
    if ([string isKindOfClass:[NSAttributedString class]]) {
        inserted = [(NSAttributedString *)string string];
    } else if ([string isKindOfClass:[NSString class]]) {
        inserted = string;
    }
    _inputCommitDepth++;
    if (GANeedsExplicitLineBreakAttributes(inserted)) {
        NSMutableDictionary *attributes = [self.typingAttributes mutableCopy];
        [attributes removeObjectForKey:GALineBreakAttributeName];
        // AppKit resolves an unspecified range against marked text, commits the
        // composition, and registers the same native Undo as ordinary input.
        NSAttributedString *fieldText = GAFieldTextFromString(GANormalizeInputLineBreaks(inserted), attributes);
        [super insertText:fieldText replacementRange:replacementRange];
        inserted = fieldText.string;
        self.typingAttributes = attributes;
    } else {
        // Strip external attributes only on commit, leaving marked text to the input method.
        [super insertText:inserted ?: string replacementRange:replacementRange];
    }
    [self endInputCommit:inserted];
}

- (void)endInputCommit:(NSString *)inserted {
    _inputCommitDepth--;
    if (_inputCommitDepth || !inserted.length || self.isReplayingInput || self.hasMarkedText) return;
    NSRange caret = self.selectedRange;
    if (caret.length || caret.location < inserted.length || caret.location > self.string.length) return;
    NSRange range = NSMakeRange(caret.location - inserted.length, inserted.length);
    if (![[self.string substringWithRange:range] isEqualToString:inserted]) return;
    // Plain paste can inherit the separator attribute from the adjacent or replaced marker.
    if ([self.textStorage attribute:GALineBreakAttributeName atIndex:range.location effectiveRange:nil] &&
        !GANeedsExplicitLineBreakAttributes(inserted))
        [self.textStorage removeAttribute:GALineBreakAttributeName range:range];
    self.inputCommitRange = range;
}

#pragma mark - Clipboard and drag operations

- (NSDragOperation)dragOperationForDraggingInfo:(id<NSDraggingInfo>)info type:(NSPasteboardType)type {
    // A collection row's file URL is for other apps, not a path to insert.
    if (GAIsLocalCollectionDrag(info)) return NSDragOperationNone;
    return [super dragOperationForDraggingInfo:info type:type];
}

- (BOOL)readSelectionFromPasteboard:(NSPasteboard *)pasteboard type:(NSPasteboardType)type {
    // AppKit can still request the legacy names for both pasteboard types.
    NSString *text;
    if ([type isEqualToString:NSPasteboardTypeString] || [type isEqualToString:@"NSStringPboardType"]) {
        text = [pasteboard stringForType:type];
        if (!GANeedsExplicitLineBreakAttributes(text)) {
            _inputCommitDepth++;
            BOOL read = [super readSelectionFromPasteboard:pasteboard type:type];
            [self endInputCommit:read ? text : nil];
            return read;
        }
    } else if ([type isEqualToString:NSPasteboardTypeHTML] || [type isEqualToString:@"Apple HTML pasteboard type"]) {
        // Read the text before the search field flattens HTML line breaks.
        text = GAHTMLPasteboardText(pasteboard);
    }
    if (!text.length) return [super readSelectionFromPasteboard:pasteboard type:type];
    // AppKit supplies the insertion range for both paste and drop.
    [self insertTextAsSeparateEdit:text replacementRange:self.selectedRange];
    return YES;
}

/// Read the selection as plain text, restoring the original separators.
- (NSString *)modelTextInRange:(NSRange)range {
    return GAModelStringFromFieldText(GAInputTextInRange(self.textStorage, range));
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

#pragma mark - Field editor transitions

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
    GAGlyphInputEditor *input = (GAGlyphInputEditor *)editor;
    GAWithInputEditorTransition(editor, ^{
        beginEditing();
        // AppKit loads the field's attributed text first. A paste can choose
        // its format before controlTextDidBeginEditing: is sent.
        GAPrepareInputEditor(input, [(NSTextField *)view font]);
        [input restoreSourceIDs];
        GAInputFieldDidGainFocus(view, editor);
    });
}

static void GAEndGlyphInputEditing(NSCell *cell, NSText *editor, void (^endEditing)(void)) {
    GAGlyphInputEditor *input = (GAGlyphInputEditor *)editor;
    NSTextStorage *storage = input.textStorage;
    NSAttributedString *text = [storage copy];
    GAWithInputEditorTransition(editor, ^{
        endEditing();
        GAInputEditingDidEnd();
        [storage setAttributedString:text];
        [input saveSourceIDsForNextEdit];
        // The detached cell also draws the text, independently of the editor.
        NSAttributedString *cellText = cell.attributedStringValue;
        NSAttributedString *display = GADisplayOverride(cellText, NSMakeRange(0, cellText.length));
        if (display) cell.attributedStringValue = display;
    });
}

#pragma mark - Sidebar and toolbar fields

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
    GAEndGlyphInputEditing(self, editor, ^{ [super endEditing:editor]; });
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
// AppKit's legacy AX query tries to insert a missing cancel button for nonempty text.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
- (id)accessibilityAttributeValue:(NSAccessibilityAttributeName)attribute {
    if ([attribute isEqual:NSAccessibilityChildrenAttribute] && !self.searchButtonCell && !self.cancelButtonCell)
        return @[];
    return [super accessibilityAttributeValue:attribute];
}
#pragma clang diagnostic pop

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
    GAEndGlyphInputEditing(self, editor, ^{ [super endEditing:editor]; });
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

static void GAConfigureGlyphInputField(NSTextField *field, id<NSTextFieldDelegate> delegate) {
    field.translatesAutoresizingMaskIntoConstraints = NO;
    field.font = [NSFont systemFontOfSize:0];
    // Keep separator markers through editing. The field editor accepts plain text.
    field.allowsEditingTextAttributes = YES;
    field.delegate = delegate;
    GASetControlAccessibilityLabel(field, GAInputPlaceholder());
}

@implementation GASearchField
+ (Class)cellClass { return GASearchFieldCell.class; }

+ (instancetype)sidebarInputWithDelegate:(id<NSSearchFieldDelegate>)delegate {
    GASearchField *field = [[self alloc] initWithFrame:NSZeroRect];
    field.placeholderString = GAInputPlaceholder();
    NSSearchFieldCell *cell = (NSSearchFieldCell *)field.cell;
    cell.searchButtonCell = nil;
    cell.cancelButtonCell = nil;
    [field setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                    forOrientation:NSLayoutConstraintOrientationHorizontal];
    field.controlSize = NSControlSizeLarge;
    GAConfigureGlyphInputField(field, delegate);
    return field;
}
@end

@implementation GAGlyphInputField {
    NSLayoutConstraint *_widthLimit;
}
+ (Class)cellClass { return GAGlyphInputCell.class; }

- (void)limitWidthTo:(CGFloat)width {
    if (!_widthLimit) {
        _widthLimit = [self.widthAnchor constraintLessThanOrEqualToConstant:width];
        _widthLimit.active = YES;
    } else if (_widthLimit.constant != width) {
        _widthLimit.constant = width;
    }
}

+ (instancetype)toolbarInputWithDelegate:(id<NSTextFieldDelegate>)delegate {
    GAGlyphInputField *field = [[self alloc] initWithFrame:NSZeroRect];
    field.bezelStyle = NSTextFieldRoundedBezel;
    if (@available(macOS 26.0, *)) field.controlSize = NSControlSizeExtraLarge;
    else field.controlSize = NSControlSizeLarge;
    GAConfigureGlyphInputField(field, delegate);
    [field setContentHuggingPriority:NSLayoutPriorityFittingSizeCompression
                      forOrientation:NSLayoutConstraintOrientationHorizontal];
    [field.widthAnchor constraintGreaterThanOrEqualToConstant:120].active = YES;
    return field;
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (@available(macOS 26.0, *)) {
        // Regrouping toolbar glass can clear the Tab entry point. Leave focus alone.
        NSWindow *window = self.window;
        if (window && !window.initialFirstResponder) window.initialFirstResponder = self;
    }
}
@end

#pragma mark - Field and model attributes

static void GACopyInputAttribute(NSAttributedString *source, NSMutableAttributedString *copy,
                                 NSAttributedStringKey key, Class expected) {
    [source enumerateAttribute:key
                       inRange:NSMakeRange(0, source.length) options:0
                    usingBlock:^(id value, NSRange range, __unused BOOL *stop) {
        if ([value isKindOfClass:expected]) [copy addAttribute:key value:value range:range];
    }];
}

static NSMutableAttributedString *GAInputCopy(NSAttributedString *source, NSString *string,
                                              NSDictionary *attributes, BOOL includeSourceIDs) {
    NSMutableAttributedString *copy = [[NSMutableAttributedString alloc] initWithString:string attributes:attributes];
    [copy beginEditing];
    GACopyInputAttribute(source, copy, GAGlyphSelectionAttributeName, GAGlyphSelection.class);
    GACopyInputAttribute(source, copy, GAGlyphDisplaySelectionAttributeName, GAGlyphSelection.class);
    if (includeSourceIDs) GACopyInputAttribute(source, copy, GANavigationSourceIDAttributeName, NSNumber.class);
    [copy endEditing];
    return copy;
}

// A separator and its marker each occupy one UTF-16 unit, so the same ranges apply in both directions.
NSMutableAttributedString *GAModelTextFromFieldText(NSAttributedString *fieldText, BOOL includeSourceIDs) {
    return GAInputCopy(fieldText, GAModelStringFromFieldText(fieldText), nil, includeSourceIDs);
}

NSMutableAttributedString *GAFieldTextFromModelText(NSAttributedString *modelText, NSFont *font) {
    NSMutableAttributedString *field = GAInputCopy(modelText, modelText.string, GAInputTextAttributes(font), YES);
    GAInsertLineBreakMarkers(field, modelText.string);
    return field;
}

NSMutableAttributedString *GANormalizedSidebarInput(NSAttributedString *source, NSFont *font,
                                                    BOOL includeSourceIDs) {
    NSMutableAttributedString *storage =
        GAInputCopy(source, source.string, GAInputTextAttributes(font), includeSourceIDs);
    GAEnumerateLineBreakMarkers(source, ^(NSRange range, unichar separator) {
        GASetLineBreakMarker(storage, range, separator);
    });
    return storage;
}
