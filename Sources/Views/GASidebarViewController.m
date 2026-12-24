#import "GASidebarViewController.h"
#import "GAScrollSupport.h"
#import "GAInput.h"
#import "GAGlyphGalleryView.h"
#import "GAGlyphChoicesController.h"
#import "Font/GAUnicode.h"
#import "GAAppKit.h"

static BOOL GAGroupInRange(GACharacterGroup *group, NSRange extent) {
    NSRange source = group.textRange;
    return source.location >= extent.location && NSMaxRange(source) <= NSMaxRange(extent);
}

static NSArray<GAGlyphListRow *> *GARowsForGroups(NSArray<GACharacterGroup *> *groups,
                                                 GAGlyphResolution *temporary, const NSRange *extent) {
    NSMutableArray<GAGlyphListRow *> *rows = [NSMutableArray array];
    for (GACharacterGroup *group in groups) {
        if (extent && !GAGroupInRange(group, *extent)) continue;
        for (GAGlyphVariant *variant in group.variants) {
            [rows addObject:[GAGlyphListRow rowWithGroup:group variant:variant]];
            if (variant == temporary.parent)
                [rows addObject:[GAGlyphListRow rowWithGroup:group variant:temporary.variant]];
        }
    }
    return rows;
}

@interface GASidebarTableView : NSTableView
@end

@implementation GASidebarTableView

- (void)keyDown:(NSEvent *)event {
    id<GAGlyphListActions> owner = self.target;
    if (![owner performGlyphListKeyEvent:event horizontal:NO])
        [super keyDown:event];
}

@end

typedef NS_ENUM(NSUInteger, GAFieldReplayState) {
    GAFieldReplayNone,
    GAFieldReplayChanged,
    GAFieldReplayWholeField,
    GAFieldReplayAwaitingRedoRange,
};

/// A pending selection can precede the rows that identify the final glyph.
@interface GAUndoGlyphSelection : NSObject
@property (nonatomic, strong, nullable) GAGlyphResolution *temporary;
@property (nonatomic, strong, nullable) GACharacterGroup *sourceGroup;
@property (nonatomic) NSRange range;
@property (nonatomic) NSRange commitRange;
@property (nonatomic) GAGlyphMatch match;
@property (nonatomic, copy, nullable) GAGlyphIdentity *identity;
@property (nonatomic, copy, nullable) NSArray<NSNumber *> *glyphIDs;
@end

@implementation GAUndoGlyphSelection
@end

@interface GASidebarViewController () <NSSearchFieldDelegate,
                                       NSTableViewDataSource,
                                       NSTableViewDelegate, GAGlyphGalleryDataSource,
                                       NSCollectionViewDelegate, GAGlyphListActions>
// Input fields and layout
@property (nonatomic, strong) NSTextField *inputField;
@property (nonatomic, strong) GASearchField *sidebarInputField;
@property (nonatomic, strong, nullable) NSTextField *toolbarInputField;
@property (nonatomic, strong) NSLayoutConstraint *sidebarListTopConstraint;
@property (nonatomic, strong, nullable) NSLayoutConstraint *pinnedSidebarListTopConstraint;
@property (nonatomic, copy) NSArray<NSLayoutConstraint *> *sidebarInputConstraints;
@property (nonatomic, copy, nullable) NSArray<NSLayoutConstraint *> *pinnedSidebarInputConstraints;
@property (nonatomic, strong, nullable) NSLayoutConstraint *pinnedAccessoryHeightConstraint;
@property (nonatomic) BOOL sidebarAdjustsContentInsets;
// List and gallery presentation
@property (nonatomic, strong) NSTableView *tableView;
@property (nonatomic, strong) NSScrollView *scrollView;
@property (nonatomic, strong) NSScrollView *glyphGalleryView;
@property (nonatomic) BOOL synchronizingGallerySelection;
@property (nonatomic) NSRange galleryRows;
@property (nonatomic) BOOL galleryDataInvalid;
@property (nonatomic, strong) NSViewController *inputAccessory;
// Published rows and source tracking
@property (nonatomic, strong) NSArray<GACharacterGroup *> *groups;
@property (nonatomic, strong) NSArray<GAGlyphListRow *> *rows;
@property (nonatomic, strong, nullable) GAGlyphResolution *temporaryResolution;
@property (nonatomic, copy, nullable) NSString *displayedText;
@property (nonatomic, copy, nullable) NSString *trackedFieldText;
@property (nonatomic, strong, nullable) NSMutableData *displayedSourceEdits;
@property (nonatomic, strong) NSHashTable<GAInputSourceAnchor *> *inputSourceAnchors;
// Selection and pending glyph commands
@property (nonatomic, strong, nullable) GAGlyphVariant *selectedVariant;
@property (nonatomic) NSRange selectedVariantTextRange;
@property (nonatomic) BOOL suppressSelectionCallback;
@property (nonatomic, copy, nullable) NSArray<NSNumber *> *pendingSelectionGlyphIDs;
@property (nonatomic, copy, nullable) GAGlyphIdentity *pendingSelectionIdentity;
@property (nonatomic) NSRange pendingSelectionTextRange;
@property (nonatomic) GAGlyphMatch pendingSelectionMatch;
@property (nonatomic) GAPendingSelectionScroll pendingSelectionScroll;
@property (nonatomic, copy, nullable) GAGlyphIdentity *lastNotifiedIdentity;
@property (nonatomic) NSRange lastNotifiedRange;
@property (nonatomic, strong, nullable) NSLayoutConstraint *searchTopConstraint;
// Native input editing
@property (nonatomic) BOOL suppressTextChangeCallback;
@property (nonatomic) BOOL handlingNativeInputEdit;
@property (nonatomic) GAFieldReplayState replayState;
@property (nonatomic) NSUInteger selectionRevision;
@property (nonatomic, strong, nullable) GAUndoGlyphSelection *selectionBeforeReplay;
@property (nonatomic, strong, nullable) GAUndoGlyphSelection *selectionToRestore;
@property (nonatomic, strong, nullable) GAUndoGlyphSelection *pendingReplaySelection;
@property (nonatomic) BOOL useTextDiffForSelection;
@property (nonatomic) NSUInteger unpublishedGlyphEditCount;
@property (nonatomic) GASourceEdit pendingUndoSourceEdit;
@property (nonatomic) NSUInteger lastSourceID;
@property (nonatomic) NSUInteger lastClearedSourceID;
@property (nonatomic, strong) NSMutableDictionary<NSValue *, NSArray<NSNumber *> *> *displayedSourceIDs;
@property (nonatomic) NSRange inputAutoSelectionRange;
@property (nonatomic) NSRange selectionAfterMarkedDeletion;
@property (nonatomic, strong) GAGlyphInputEditor *inputEditor;
/// Rebinds the same visual row sequence, including shifted source ranges,
/// without reloading the table or changing the selected row.
/// The horizontal glyph list still reveals the selection by its existing rules.
/// Returns NO if the rows or selected source need to change.
- (BOOL)updateGroupsWithSameRows:(NSArray<GACharacterGroup *> *)groups
                           rows:(NSArray<GAGlyphListRow *> *)rows
                  selectedRange:(NSRange)selectedRange;
- (void)clearTemporaryGlyph;
@end

static const CGFloat GASidebarInactiveGlyphListAlpha = 0.37;
static const CGFloat GASidebarInputSpacing = 9;

static NSRange GAClampedInputSelection(NSRange selection, NSUInteger length) {
    NSUInteger start = MIN(selection.location, length);
    return NSMakeRange(start, MIN(selection.length, length - start));
}

static void GAApplyInputAttributes(NSTextStorage *storage, NSAttributedString *text) {
    [storage beginEditing];
    [text enumerateAttributesInRange:NSMakeRange(0, text.length) options:0
        usingBlock:^(NSDictionary<NSAttributedStringKey, id> *attributes, NSRange range, BOOL *stop) {
            (void)stop;
            [storage setAttributes:attributes range:range];
        }];
    [storage endEditing];
}

@implementation GASidebarViewController

- (void)loadView {
    // The sidebar item + NSTableView Source List style provide the material.
    self.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 280, 760)];
}

- (GASearchField *)newSidebarInputField {
    GASearchField *field = [[GASearchField alloc] initWithFrame:NSZeroRect];
    field.translatesAutoresizingMaskIntoConstraints = NO;
    field.placeholderString = GAInputPlaceholder();
    NSSearchFieldCell *cell = (NSSearchFieldCell *)field.cell;
    cell.searchButtonCell = nil;
    cell.cancelButtonCell = nil;
    [field setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
        forOrientation:NSLayoutConstraintOrientationHorizontal];
    field.controlSize = NSControlSizeLarge;
    field.font = [NSFont systemFontOfSize:0];
    field.allowsEditingTextAttributes = YES;
    field.delegate = self;
    field.accessibilityLabel = field.placeholderString;
    return field;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.sidebarInputField = [self newSidebarInputField];
    self.inputField = self.sidebarInputField;
    self.inputEditor = [[GAGlyphInputEditor alloc] initWithTextKit2];
    self.inputEditor.fieldEditor = YES;
    self.inputEditor.allowsUndo = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(recordFieldEdit:)
        name:NSTextStorageWillProcessEditingNotification object:self.inputEditor.textStorage];

    GASidebarTableView *tableView = [[GASidebarTableView alloc] initWithFrame:NSZeroRect];
    self.tableView = tableView;
    tableView.rowHeight = 44;
    GAConfigureGlyphTable(tableView, self);
    tableView.doubleAction = @selector(tableDoubleClicked:);

    self.scrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrollView.hasVerticalScroller = YES;
    self.scrollView.autohidesScrollers = YES;
    self.scrollView.documentView = self.tableView;
    // Preserve AppKit's native Source List background setup before automatic inset adjustment.
    self.scrollView.contentInsets = NSEdgeInsetsMake(4, 0, 14, 0);
    CGFloat selectionBottomInset;
    if (@available(macOS 26.0, *)) {
        selectionBottomInset = 9;
        self.scrollView.drawsBackground = NO;
        self.tableView.backgroundColor = NSColor.clearColor;
    } else {
        selectionBottomInset = 10;
    }
    self.scrollView.contentView.additionalSafeAreaInsets = NSEdgeInsetsMake(0, 0, selectionBottomInset, 0);
    self.scrollView.accessibilityLabel = NSLocalizedString(@"Text and alternate glyph list", @"Text and alternate glyph list");

    [self.view addSubview:self.inputField];
    [self.view addSubview:self.scrollView];

    BOOL tahoeLayout = GAUsesMacOS26Layout();
    NSLayoutGuide *safeArea = self.view.safeAreaLayoutGuide;
    self.sidebarListTopConstraint =
        [self.scrollView.topAnchor constraintEqualToAnchor:self.sidebarInputField.bottomAnchor
                                                  constant:GASidebarInputSpacing];
    [NSLayoutConstraint activateConstraints:@[
        [self.inputField.leadingAnchor constraintEqualToAnchor:
            tahoeLayout ? safeArea.leadingAnchor : self.view.leadingAnchor
                                                        constant:tahoeLayout ? 12 : 9],
        [self.inputField.trailingAnchor constraintEqualToAnchor:
            tahoeLayout ? safeArea.trailingAnchor : self.view.trailingAnchor
                                                         constant:tahoeLayout ? -12 : -9],
        self.sidebarListTopConstraint,
        [self.scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.scrollView.bottomAnchor constraintEqualToAnchor:
            tahoeLayout ? safeArea.bottomAnchor : self.view.bottomAnchor],
    ]];
}

- (void)viewDidAppear {
    [super viewDidAppear];
    [self prepareInputLayout];
}

- (void)enableScrollEdgeEffectForSplitViewItem:(NSSplitViewItem *)item {
    [self view];
    self.searchTopConstraint.active = NO;
    self.searchTopConstraint = nil;
    self.sidebarListTopConstraint.active = NO;
    [self.sidebarInputField removeFromSuperview];

    NSView *content = [[NSView alloc] initWithFrame:
        NSMakeRect(0, 0, NSWidth(self.view.bounds),
                   self.sidebarInputField.fittingSize.height + GASidebarInputSpacing)];
    [content addSubview:self.sidebarInputField];
    self.sidebarInputConstraints = @[
        [self.sidebarInputField.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:12],
        [self.sidebarInputField.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
        [self.sidebarInputField.topAnchor constraintEqualToAnchor:content.topAnchor],
        [self.sidebarInputField.bottomAnchor constraintEqualToAnchor:content.bottomAnchor
                                                          constant:-GASidebarInputSpacing],
    ];
    [NSLayoutConstraint activateConstraints:self.sidebarInputConstraints];

    // Resolve at runtime so builds with an older SDK can use the public class.
    NSSplitViewItemAccessoryViewController *accessory =
        [NSClassFromString(@"NSSplitViewItemAccessoryViewController") new];
    accessory.automaticallyAppliesContentInsets = NO;
    if (@available(macOS 26.1, *)) {
        accessory.preferredScrollEdgeEffectStyle =
            [NSClassFromString(@"NSScrollEdgeEffectStyle") softStyle];
    }
    accessory.view = content;
    self.inputAccessory = accessory;
    self.sidebarListTopConstraint =
        [self.scrollView.topAnchor constraintEqualToAnchor:self.view.topAnchor];
    self.sidebarListTopConstraint.active = YES;
    [item addTopAlignedAccessoryViewController:accessory];
}

- (void)prepareInputLayout {
    self.searchTopConstraint.active = NO;
    self.searchTopConstraint = nil;
    if (self.inputAccessory) return;
    NSLayoutGuide *guide = (NSLayoutGuide *)self.view.window.contentLayoutGuide;
    if (!guide) return;

    self.searchTopConstraint = [self.sidebarInputField.topAnchor constraintEqualToAnchor:guide.topAnchor constant:-1];
    self.searchTopConstraint.active = YES;
}

- (void)setSidebarContentTopPinned:(BOOL)pinned {
    if (pinned == (self.pinnedSidebarInputConstraints != nil)) return;
    self.pinnedSidebarListTopConstraint.active = NO;
    self.pinnedSidebarListTopConstraint = nil;
    self.sidebarListTopConstraint.active = !pinned;
    if (pinned) {
        NSEdgeInsets insets = self.scrollView.contentInsets;
        NSPoint origin = self.scrollView.contentView.bounds.origin;
        self.sidebarAdjustsContentInsets = self.scrollView.automaticallyAdjustsContentInsets;
        self.scrollView.automaticallyAdjustsContentInsets = NO;
        self.scrollView.contentInsets = insets;
        [self.scrollView tile];
        [self.scrollView.contentView scrollToPoint:origin];
        [self.scrollView reflectScrolledClipView:self.scrollView.contentView];
        NSRect inputFrame = [self.view convertRect:self.sidebarInputField.bounds fromView:self.sidebarInputField];
        self.searchTopConstraint.active = NO;
        if (self.inputAccessory) {
            NSView *host = self.inputAccessory.view;
            self.pinnedAccessoryHeightConstraint =
                [host.heightAnchor constraintEqualToConstant:NSHeight(host.frame)];
            self.pinnedAccessoryHeightConstraint.active = YES;
            [NSLayoutConstraint deactivateConstraints:self.sidebarInputConstraints];
            [self.sidebarInputField removeFromSuperview];
            [self.view addSubview:self.sidebarInputField positioned:NSWindowAbove relativeTo:self.scrollView];
        }
        CGFloat inputTop = GATopOffsetInView(self.view, inputFrame);
        NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
            [self.sidebarInputField.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:inputTop],
            [self.sidebarInputField.heightAnchor constraintEqualToConstant:NSHeight(inputFrame)],
        ]];
        if (self.inputAccessory) {
            [constraints addObjectsFromArray:@[
                [self.sidebarInputField.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor
                                                                   constant:NSMinX(inputFrame)],
                [self.sidebarInputField.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor
                                                                    constant:NSMaxX(inputFrame) - NSWidth(self.view.bounds)],
            ]];
        }
        self.pinnedSidebarInputConstraints = constraints;
        [NSLayoutConstraint activateConstraints:constraints];
        NSRect frame = self.scrollView.frame;
        CGFloat top = GATopOffsetInView(self.view, frame);
        self.pinnedSidebarListTopConstraint =
            [self.scrollView.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:top];
        self.pinnedSidebarListTopConstraint.active = YES;
    } else {
        [NSLayoutConstraint deactivateConstraints:self.pinnedSidebarInputConstraints];
        self.pinnedSidebarInputConstraints = nil;
        if (self.inputAccessory) {
            [self.sidebarInputField removeFromSuperview];
            [self.inputAccessory.view addSubview:self.sidebarInputField];
            [NSLayoutConstraint activateConstraints:self.sidebarInputConstraints];
            self.pinnedAccessoryHeightConstraint.active = NO;
            self.pinnedAccessoryHeightConstraint = nil;
        } else {
            [self prepareInputLayout];
        }
        NSPoint origin = self.scrollView.contentView.bounds.origin;
        self.scrollView.automaticallyAdjustsContentInsets = self.sidebarAdjustsContentInsets;
        [self.scrollView tile];
        [self.scrollView.contentView scrollToPoint:origin];
        [self.scrollView reflectScrolledClipView:self.scrollView.contentView];
    }
}

- (void)useInputInToolbar:(BOOL)toolbar {
    if (toolbar && !self.toolbarInputField)
        self.toolbarInputField = [GAGlyphInputField toolbarInputWithDelegate:self];
    NSTextField *input = toolbar ? self.toolbarInputField : self.sidebarInputField;
    if (input == self.inputField) return;
    // Both controls use the same editor and undo history, one at a time.
    self.inputField.editable = NO;
    self.inputField.selectable = NO;
    self.inputField = input;
    input.editable = YES;
    [self syncDetachedInput];
}

- (void)setToolbarInputPlaceholder:(NSString *)placeholder {
    self.toolbarInputField.placeholderString = placeholder;
}

- (void)viewDidLayout {
    [super viewDidLayout];
    [self.tableView sizeLastColumnToFit];
}

- (NSFont *)inputFont {
    return self.inputField.font ?: [NSFont systemFontOfSize:0];
}

- (NSColor *)inputTextColor {
    return [NSColor controlTextColor];
}

- (void)prepareFieldEditor {
    NSTextView *editor = (NSTextView *)self.inputField.currentEditor;
    if (editor == nil) {
        return;
    }
    NSFont *font = [self inputFont];
    NSColor *color = [self inputTextColor];
    // Allow programmatic attributes (selection runs), but keep user edits and
    // pastes plain so external formatting cannot enter the field.
    BOOL wasSuppressed = self.suppressTextChangeCallback;
    self.suppressTextChangeCallback = YES;
    editor.richText = NO;
    editor.usesFontPanel = NO;
    editor.typingAttributes = GAInputTextAttributes(font, color);
    self.suppressTextChangeCallback = wasSuppressed;

    NSTextStorage *storage = editor.textStorage;
    if (storage.length == 0) {
        return;
    }
    NSRange all = NSMakeRange(0, storage.length);
    __block BOOL needsNormalization = NO;
    [storage enumerateAttributesInRange:all
                                options:0
                             usingBlock:^(NSDictionary<NSAttributedStringKey, id> *attrs,
                                          NSRange range, BOOL *stop) {
        // AppKit may extend a marker's attributes to adjacent pasted text.
        if (attrs[GALineBreakAttributeName] != nil) {
            unichar marker = GAInputSeparatorMarker([attrs[GALineBreakAttributeName] unsignedShortValue]);
            for (NSUInteger i = range.location; i < NSMaxRange(range); i++) {
                if (!marker || [storage.string characterAtIndex:i] != marker) {
                    needsNormalization = YES;
                    *stop = YES;
                    break;
                }
            }
            return;
        }
        for (NSAttributedStringKey key in attrs) {
            if ([key isEqualToString:GANavigationSourceIDAttributeName] ||
                [key isEqualToString:GAGlyphSelectionAttributeName] ||
                [key isEqualToString:GAGlyphDisplaySelectionAttributeName] ||
                ([key isEqualToString:NSFontAttributeName] && [attrs[key] isEqual:font]) ||
                ([key isEqualToString:NSForegroundColorAttributeName] && [attrs[key] isEqual:color]))
                continue;
            needsNormalization = YES;
            *stop = YES;
            return;
        }
    }];
    if (!needsNormalization) {
        return;
    }

    self.suppressTextChangeCallback = YES;
    GAApplyInputAttributes(storage, GANormalizedSidebarInput(storage, font, color, YES));
    self.suppressTextChangeCallback = wasSuppressed;
}

- (NSMutableAttributedString *)attributedText {
    return GAModelTextFromFieldText(self.inputEditor.textStorage, self.inputFont, self.inputTextColor);
}

- (NSMutableAttributedString *)attributedTextForAnalysis {
    return GAAnalysisTextFromFieldText(self.inputEditor.textStorage);
}

- (void)seedInputFromSidebar:(GASidebarViewController *)source {
    self.inputEditor.textStorage.attributedString =
        GANormalizedSidebarInput(source.inputEditor.textStorage, self.inputFont, self.inputTextColor, NO);
    [self syncDetachedInput];
    GAUndoGlyphSelection *selection = source.currentUndoSelection;
    if (!selection.glyphIDs) return;
    [self prepareGlyphSelection:selection.glyphIDs textRange:selection.range
                         scroll:GAPendingSelectionScrollGroup replay:selection];
}

- (BOOL)hasInputText {
    // Each visible line-break marker replaces one UTF-16 unit.
    return self.inputEditor.textStorage.length != 0;
}

- (NSString *)text {
    return GAModelStringFromFieldText(self.inputEditor.textStorage);
}

- (NSRange)inputSelectionRange {
    NSTextView *editor = (NSTextView *)self.inputField.currentEditor;
    return editor != nil ? editor.selectedRange : NSMakeRange(NSNotFound, 0);
}

- (BOOL)isInputFocused {
    NSText *editor = self.inputField.currentEditor;
    return editor != nil && self.inputField.window.firstResponder == editor;
}

- (void)setGlyphSelection:(GAGlyphSelection *)selection inRange:(NSRange)range
                attribute:(NSAttributedStringKey)key registerUndo:(BOOL)registerUndo {
    NSTextStorage *storage = self.inputEditor.textStorage;
    if (NSMaxRange(range) > storage.length) return;
    GAGlyphSelection *previous = [storage attribute:key
                                            atIndex:range.location effectiveRange:NULL];
    if (selection == previous) return;
    if (registerUndo) {
        [self.inputEditor.undoManager registerUndoWithTarget:self
            handler:^(GASidebarViewController *target) {
                [target setGlyphSelection:previous inRange:range attribute:key registerUndo:YES];
            }];
    }
    if (selection) [storage addAttribute:key value:selection range:range];
    else [storage removeAttribute:key range:range];
}

- (void)updateGlyphSelectionsFromText:(NSAttributedString *)text ranges:(NSArray<NSValue *> *)ranges {
    GAGlyphInputEditor *editor = self.inputEditor;
    NSTextStorage *storage = editor.textStorage;
    NSUndoManager *manager = editor.undoManager;
    BOOL registerUndo = self.handlingNativeInputEdit && manager.undoRegistrationEnabled && manager.groupingLevel > 0;
    // Keep the cleanup with its text edit, and prevent the next keystroke
    // from being coalesced into the text operation ahead of this cleanup.
    if (registerUndo) [editor breakUndoCoalescing];
    [storage beginEditing];
    for (NSAttributedStringKey key in @[GAGlyphSelectionAttributeName, GAGlyphDisplaySelectionAttributeName]) {
        for (NSValue *value in ranges) {
            NSRange range = value.rangeValue;
            [text enumerateAttribute:key inRange:range options:0
                usingBlock:^(GAGlyphSelection *selection, NSRange subrange, BOOL *stop) {
                    (void)stop;
                    [self setGlyphSelection:selection inRange:subrange attribute:key registerUndo:registerUndo];
                }];
        }
    }
    [storage endEditing];
    [self syncDetachedInput];
}

- (void)syncDetachedInput {
    NSTextField *sidebar = self.sidebarInputField;
    NSTextField *toolbar = self.toolbarInputField;
    BOOL updateSidebar = !sidebar.currentEditor;
    BOOL updateToolbar = toolbar && !toolbar.currentEditor;
    if (!updateSidebar && !updateToolbar) return;
    if (!self.inputEditor.window) [self.inputEditor saveSourceIDsForNextEdit];
    NSTextStorage *text = self.inputEditor.textStorage;
    NSColor *color = self.inputTextColor;
    NSAttributedString *display = nil;
    if (updateSidebar) {
        display = GANormalizedSidebarInput(text, sidebar.font, color, NO);
        sidebar.attributedStringValue = display;
    }
    if (updateToolbar) {
        if (!display || ![toolbar.font isEqual:sidebar.font])
            display = GANormalizedSidebarInput(text, toolbar.font, color, NO);
        toolbar.attributedStringValue = display;
    }
}

- (void)clearSourceIDs {
    if (self.lastClearedSourceID == self.lastSourceID) return;
    // Older native undo records may still carry IDs from the cleared history.
    self.lastClearedSourceID = self.lastSourceID;
    [self.displayedSourceIDs removeAllObjects];
    [self.inputEditor clearSourceIDs];
}

- (NSArray<NSNumber *> *)sourceIDsForDisplayedRange:(NSRange)range {
    if (range.location == NSNotFound || !range.length) return nil;
    NSValue *key = [NSValue valueWithRange:range];
    NSArray *stored = self.displayedSourceIDs[key];
    if (stored) return stored;
    NSRange current = [self currentInputRangeForDisplayedRange:range];
    NSArray *ids = [self sourceIDsForCurrentRange:current restoring:nil];
    if (ids) self.displayedSourceIDs[key] = ids;
    return ids;
}

- (NSArray<NSNumber *> *)sourceIDsForCurrentRange:(NSRange)range
                                          restoring:(NSArray<NSNumber *> *)previousIDs {
    GAGlyphInputEditor *editor = self.inputEditor;
    NSTextStorage *storage = editor.textStorage;
    if (range.location == NSNotFound || !range.length ||
        NSMaxRange(range) > storage.length || editor.hasMarkedText) return nil;
    NSMutableArray<NSNumber *> *ids = [NSMutableArray array];
    BOOL didAdd = NO;
    NSString *text = storage.string;
    NSUInteger end = NSMaxRange(range);
    for (NSUInteger index = range.location; index < end;) {
        NSUInteger length = index + 1 < end &&
            CFStringIsSurrogateHighCharacter([text characterAtIndex:index]) &&
            CFStringIsSurrogateLowCharacter([text characterAtIndex:index + 1]) ? 2 : 1;
        NSNumber *sourceID = [storage attribute:GANavigationSourceIDAttributeName atIndex:index effectiveRange:NULL];
        if (sourceID.unsignedIntegerValue <= self.lastClearedSourceID) {
            if (!didAdd) {
                [storage beginEditing];
                didAdd = YES;
            }
            // A snapshot from before the first visit has no ID. Reuse the verified
            // character's ID so that older and newer undo records still agree.
            NSNumber *previous = ids.count < previousIDs.count ? previousIDs[ids.count] : nil;
            sourceID = previous.unsignedIntegerValue > self.lastClearedSourceID ? previous : @(++_lastSourceID);
            [editor setSourceID:sourceID range:NSMakeRange(index, length)];
        }
        [ids addObject:sourceID];
        index += length;
    }
    if (didAdd) [storage endEditing];
    return ids;
}

- (NSDictionary<NSNumber *, NSValue *> *)currentSourceLocations {
    NSTextStorage *storage = self.inputEditor.textStorage;
    NSUInteger lastClearedSourceID = self.lastClearedSourceID;
    NSMutableDictionary<NSNumber *, NSValue *> *positions = [NSMutableDictionary dictionary];
    [storage enumerateAttribute:GANavigationSourceIDAttributeName inRange:NSMakeRange(0, storage.length) options:0
        usingBlock:^(NSNumber *sourceID, NSRange range, BOOL *stop) {
            (void)stop;
            if (sourceID.unsignedIntegerValue <= lastClearedSourceID) return;
            positions[sourceID] = [NSValue valueWithRange:positions[sourceID] ? NSMakeRange(NSNotFound, 0) : range];
        }];
    return positions;
}

- (GAInputSourceAnchor *)trackInputSourceRange:(NSRange)range {
    GAInputSourceAnchor *anchor = [[GAInputSourceAnchor alloc] initWithRange:range];
    if (!self.inputSourceAnchors) self.inputSourceAnchors = NSHashTable.weakObjectsHashTable;
    [self.inputSourceAnchors addObject:anchor];
    return anchor;
}

- (void)recordSourceEdit:(GASourceEdit)edit text:(NSString *)text exact:(BOOL)exact {
    for (GAInputSourceAnchor *anchor in self.inputSourceAnchors) {
        [anchor applyEdit:edit exact:exact];
    }
    if (exact) [self.displayedSourceEdits appendBytes:&edit length:sizeof(edit)];
    else self.displayedSourceEdits = nil;
    self.trackedFieldText = text;
}

static NSRange GAReplacementRange(GASourceEdit edit) {
    return NSMakeRange(edit.changed.location, (NSUInteger)((NSInteger)edit.changed.length + edit.shift));
}

/// AppKit restores the entire field. Keep the precise edit in the same undo group.
- (void)registerSourceEdit:(GASourceEdit)edit {
    [self.inputEditor.undoManager registerUndoWithTarget:self handler:^(GASidebarViewController *target) {
        // Registered after the native text change, so this runs first on Undo and last on Redo.
        if (target.inputEditor.undoManager.isUndoing) {
            target.pendingUndoSourceEdit = edit;
        } else if (target.replayState == GAFieldReplayAwaitingRedoRange) {
            target.replayState = GAFieldReplayWholeField;
            [target recordFieldChange:GAReplacementRange(edit) shift:edit.shift replaying:YES];
            target.unpublishedGlyphEditCount++;
        }
        [target registerSourceEdit:edit];
    }];
}

- (BOOL)commitGlyphInput:(NSAttributedString *)attributedText
          replacingRange:(NSRange)range actionName:(NSString *)actionName {
    GAGlyphInputEditor *editor = self.inputEditor;
    if (editor.hasMarkedText) return NO;
    NSMutableAttributedString *replacement = GAFieldTextFromModelText(attributedText, self.inputFont, self.inputTextColor);
    NSTextStorage *storage = editor.textStorage;
    if ([storage isEqualToAttributedString:replacement]) return YES;

    NSRange all = NSMakeRange(0, storage.length);
    NSRange selection = editor.selectedRange;
    BOOL changesCharacters = ![storage.string isEqualToString:replacement.string];
    NSUndoManager *undoManager = editor.undoManager;
    BOOL registersUndo = undoManager.undoRegistrationEnabled;
    [editor breakUndoCoalescing];
    if (registersUndo) [undoManager beginUndoGrouping];
    BOOL wasSuppressed = self.suppressTextChangeCallback;
    self.suppressTextChangeCallback = YES;
    BOOL applied = [editor shouldChangeTextInRange:all
                               replacementString:changesCharacters ? replacement.string : nil];
    if (applied) {
        if (registersUndo) [self registerUndoSelection:self.currentUndoSelection];
        if (changesCharacters) {
            GASourceEdit edit = {range, (NSInteger)replacement.length - (NSInteger)storage.length};
            [self recordSourceEdit:edit text:replacement.string
                exact:[self.trackedFieldText isEqualToString:storage.string]];
            NSRange inserted = GAReplacementRange(edit);
            if (inserted.length) [replacement removeAttribute:GANavigationSourceIDAttributeName range:inserted];
            [storage replaceCharactersInRange:all withAttributedString:replacement];
            self.unpublishedGlyphEditCount = registersUndo ? self.unpublishedGlyphEditCount + 1 : 0;
            if (registersUndo) [self registerSourceEdit:edit];
        } else {
            GAApplyInputAttributes(storage, replacement);
        }
        [editor didChangeText];
        if (self.inputField.currentEditor == editor && selection.location != NSNotFound) {
            editor.selectedRange = GAClampedInputSelection(selection, storage.length);
        }
        if (registersUndo) [undoManager setActionName:actionName];
    }
    self.suppressTextChangeCallback = wasSuppressed;
    if (registersUndo) [undoManager endUndoGrouping];
    if (applied) {
        [self clearPendingGlyphSelection];
        [self syncDetachedInput];
    }
    return applied;
}

- (void)replaceInputText:(NSString *)text {
    if (!self.inputFocused && ![self.inputField.window makeFirstResponder:self.inputField]) return;
    [self prepareFieldEditor];
    NSTextView *editor = (NSTextView *)self.inputField.currentEditor;
    [editor insertText:text replacementRange:NSMakeRange(0, editor.string.length)];
}

- (BOOL)performGlyphDeletionForEvent:(NSEvent *)event {
    if (!GAIsGlyphDeletionKey(event) ||
        [self.inputField.window.firstResponder isKindOfClass:NSText.class]) return NO;
    if (self.onDeleteRequested) self.onDeleteRequested(nil, nil, event);
    return YES;
}

// This position locates a source group after analysis, never a deletion unit.
static NSRange GASelectionAfterGlyphDeletion(NSRange deleted, NSUInteger remaining, BOOL forward) {
    if (!remaining) return NSMakeRange(NSNotFound, 0);
    NSUInteger position = deleted.location;
    if (position && (!forward || position == remaining)) position--;
    return NSMakeRange(position, 1);
}

- (NSRange)deleteGlyphSourceRange:(NSRange)range forward:(BOOL)forward {
    NSMutableAttributedString *text = self.attributedText;
    if (range.location == NSNotFound || !range.length || NSMaxRange(range) > text.length)
        return NSMakeRange(NSNotFound, 0);
    BOOL selected = [self deletionIntersectsSelection:range];
    [text deleteCharactersInRange:range];
    NSRange next = GASelectionAfterGlyphDeletion(range, text.length, forward);
    NSUndoManager *undoManager = self.inputEditor.undoManager;
    // Several queued deletes can commit in one run-loop pass. Each commit already opens its own group.
    BOOL isolateUndo = undoManager.undoRegistrationEnabled && undoManager.groupsByEvent && undoManager.groupingLevel == 0;
    if (isolateUndo) undoManager.groupsByEvent = NO;
    BOOL applied;
    @try {
        applied = [self commitGlyphInput:text replacingRange:range actionName:NSLocalizedString(@"Delete", @"Delete")];
    } @finally {
        if (isolateUndo) undoManager.groupsByEvent = YES;
    }
    if (!applied) return NSMakeRange(NSNotFound, 0);
    [self inputDidChangeSelectingGlyphIDs:selected && next.length ? @[] : nil textRange:next
                                   match:forward ? GAGlyphMatchForward : GAGlyphMatchAutomatic];
    return next;
}

- (void)clearPendingGlyphSelection {
    self.pendingSelectionGlyphIDs = nil;
    self.pendingSelectionIdentity = nil;
    self.pendingReplaySelection = nil;
}

- (NSRange)pendingGlyphSelectionRange {
    return self.pendingSelectionGlyphIDs != nil ? self.pendingSelectionTextRange : NSMakeRange(NSNotFound, 0);
}

- (NSRange)pendingInputSelectionRange {
    if (!self.pendingReplaySelection && (self.pendingSelectionGlyphIDs.count || self.pendingSelectionIdentity))
        return NSMakeRange(NSNotFound, 0);
    return self.pendingGlyphSelectionRange;
}

- (void)cancelPendingGlyphSelection {
    [self clearPendingGlyphSelection];
    self.inputEditor.inputCommitRange = NSMakeRange(0, 0);
}

- (NSRange)pendingInputCommitRange {
    return !self.inputEditor.hasMarkedText && self.pendingSelectionGlyphIDs != nil &&
        self.pendingSelectionGlyphIDs.count == 0
        ? self.inputEditor.inputCommitRange : NSMakeRange(0, 0);
}

- (void)selectGlyphIDsAfterNextReload:(NSArray<NSNumber *> *)glyphIDs textRange:(NSRange)range {
    [self prepareGlyphSelection:glyphIDs textRange:range scroll:GAPendingSelectionScrollGroup replay:nil];
}

- (void)selectGlyphIdentityAfterNextReload:(GAGlyphIdentity *)identity textRange:(NSRange)range
                                  scroll:(GAPendingSelectionScroll)scroll {
    [self prepareGlyphSelection:identity.glyphIDs textRange:range scroll:scroll replay:nil];
    self.pendingSelectionIdentity = identity;
}

- (void)prepareGlyphSelection:(NSArray<NSNumber *> *)glyphIDs textRange:(NSRange)range
                      scroll:(GAPendingSelectionScroll)scroll replay:(GAUndoGlyphSelection *)replay {
    self.pendingSelectionGlyphIDs = glyphIDs;
    self.pendingSelectionTextRange = range;
    self.pendingSelectionMatch = replay ? replay.match : GAGlyphMatchAutomatic;
    self.pendingSelectionScroll = scroll;
    self.pendingSelectionIdentity = replay.identity;
    self.pendingReplaySelection = replay;
    self.inputEditor.inputCommitRange = replay.commitRange;
}

- (void)inputDidChangeSelectingGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
                               textRange:(NSRange)range match:(GAGlyphMatch)match {
    [self selectGlyphIDsAfterNextReload:glyphIDs textRange:range];
    self.pendingSelectionMatch = match;
    if (self.onTextChanged) self.onTextChanged();
}

- (NSString *)selectedGlyphSourceText {
    GAGlyphListRow *row = [self selectedVariantRow];
    NSRange range = GAExactGlyphSourceRange(row.variant, row.group);
    if (row.variant.isLigature && range.location != NSNotFound) {
        NSString *text = self.displayedText;
        if (NSMaxRange(range) <= text.length) return [text substringWithRange:range];
    }
    return row.group.text ?: @"";
}

- (GAGlyphListRow *)selectedVariantRow {
    return GARowAtIndex(self.rows, self.tableView.selectedRow);
}

/// Keep the selected variant and its source range as one state update.
- (void)rememberSelectedRow:(NSInteger)row {
    GAGlyphListRow *item = GARowAtIndex(self.rows, row);
    self.selectedVariant = item.variant;
    self.selectedVariantTextRange = item ? item.group.textRange : NSMakeRange(NSNotFound, 0);
}

- (BOOL)performGlyphListKeyEvent:(NSEvent *)event horizontal:(BOOL)horizontal {
    if ([self performGlyphDeletionForEvent:event]) return YES;
    if (GAIsGlyphActivationKey(event)) {
        [self activateSelectedVariantWithModifiers:event.modifierFlags];
        return YES;
    }
    if (GAIsGlyphCopyKey(event)) {
        [self copy:nil];
        return YES;
    }
    if ([self.inputField.window.firstResponder isKindOfClass:NSText.class]) return NO;
    if (!GAIsGlyphNavigationKey(event, horizontal)) return NO;
    BOOL edge;
    NSInteger row = GAGlyphNavigationRow(event, self.rows, self.tableView.selectedRow, &edge);
    [self.galleryCollectionView prepareKeyboardSelection];
    [self navigateToGlyphRow:row edge:edge forward:event.keyCode == 125];
    return YES;
}

- (void)navigateGlyphForward:(BOOL)forward byGroup:(BOOL)group toEdge:(BOOL)edge {
    NSInteger row = GAGlyphNavigationTarget(self.rows, self.tableView.selectedRow, forward, group, edge);
    [self navigateToGlyphRow:row edge:edge forward:forward];
}

- (void)performGlyphSelectionChange:(void (^)(void))changes {
    if (self.galleryCollectionView)
        [self.galleryCollectionView performSelectionChange:changes];
    else changes();
}

- (void)navigateToGlyphRow:(NSInteger)row edge:(BOOL)edge forward:(BOOL)forward {
    [self performGlyphSelectionChange:^{
        if (row == NSNotFound) return;
        GASelectGlyphRow(self.tableView, (NSUInteger)row);
        if (edge && !self.glyphListIsHorizontal) GAScrollToVerticalEdge(self.scrollView, forward);
        else [self revealGlyphListSelection];
    }];
}

- (void)copy:(id)sender {
    GACopyGlyphEncoding(self.selectedVariantRow.variant);
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    return item.action == @selector(copy:) && self.selectedVariantRow.variant.unicodeScalars.count > 0;
}

- (void)activateSelectedVariantWithModifiers:(NSEventModifierFlags)modifiers {
    if (self.onSelectedGlyphActivationRequested)
        self.onSelectedGlyphActivationRequested(GAModifiersAre(modifiers, NSEventModifierFlagShift));
}

- (void)tableDoubleClicked:(id)sender {
    GAGlyphListRow *item = GARowAtIndex(self.rows, self.tableView.clickedRow);
    if (item && self.onGlyphActivated)
        self.onGlyphActivated(item.group, item.variant,
            GAModifiersAre(NSApp.currentEvent.modifierFlags, NSEventModifierFlagShift));
}

static NSRange GASelectionAfterInput(NSRange inserted) {
    return inserted.length ? NSMakeRange(NSMaxRange(inserted) - 1, 1) : NSMakeRange(0, 0);
}

- (BOOL)appendInputString:(NSString *)string
               selection:(GAGlyphSelection *)selection
       selectingGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
              actionName:(NSString *)actionName {
    if (string.length == 0) {
        return NO;
    }
    NSMutableAttributedString *text = self.attributedText;
    NSRange range = NSMakeRange(text.length, string.length);
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:string]];
    if (selection != nil) {
        [text addAttribute:GAGlyphSelectionAttributeName value:selection range:range];
    }
    if (![self commitGlyphInput:text replacingRange:NSMakeRange(range.location, 0) actionName:actionName]) return NO;
    // Plain text follows native paste: select the last source, or its complete shaped suffix.
    [self inputDidChangeSelectingGlyphIDs:glyphIDs textRange:glyphIDs.count ? range : GASelectionAfterInput(range)
                                   match:GAGlyphMatchAutomatic];
    if (!glyphIDs.count) self.inputEditor.inputCommitRange = range;
    return YES;
}

- (void)focusInput {
    NSWindow *window = self.inputField.window;
    if (window == nil || ![window makeFirstResponder:self.inputField]) return;
    [self prepareFieldEditor];
}

- (void)restoreInputSelection:(NSRange)selection {
    [self focusInput];
    NSTextView *editor = (NSTextView *)self.inputField.currentEditor;
    editor.selectedRange = GAClampedInputSelection(selection, editor.string.length);
}

- (void)focusGlyphList {
    NSView *list = self.inputField == self.sidebarInputField ? self.tableView : nil;
    [self.inputField.window makeFirstResponder:list];
}

/// The active glyph input gets the retained editor; other controls keep the
/// window's default editor.
- (NSTextView *)fieldEditorForControl:(id)control {
    if (control != self.inputField) {
        return nil;
    }
    NSUndoManager *manager = self.inputField.window.undoManager;
    NSUndoManager *previousManager = self.inputEditor.inputUndoManager;
    if (manager != previousManager) {
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        if (previousManager) [center removeObserver:self name:nil object:previousManager];
        if (manager) {
            [center addObserver:self selector:@selector(inputUndoGroupOpened:)
                           name:NSUndoManagerDidOpenUndoGroupNotification object:manager];
            for (NSNotificationName name in @[NSUndoManagerWillUndoChangeNotification,
                                               NSUndoManagerWillRedoChangeNotification])
                [center addObserver:self selector:@selector(willReplayInputEdit:) name:name object:manager];
            for (NSNotificationName name in @[NSUndoManagerDidUndoChangeNotification,
                                               NSUndoManagerDidRedoChangeNotification])
                [center addObserver:self selector:@selector(didReplayInputEdit:) name:name object:manager];
        }
        self.inputEditor.inputUndoManager = manager;
    }
    return self.inputEditor;
}

- (void)recordUndoOfSourceEdit:(GASourceEdit)edit {
    if (!edit.changed.length && !edit.shift) {
        [self recordSourceEdit:(GASourceEdit){} text:self.inputEditor.string exact:NO];
        return;
    }
    [self recordFieldChange:edit.changed shift:-edit.shift replaying:YES];

    // Two Undo actions at the same position can refer to different copies of a glyph.
    if (!self.unpublishedGlyphEditCount) return;
    NSMutableData *mapping = self.displayedSourceEdits;
    const GASourceEdit *edits = mapping.bytes;
    NSUInteger count = mapping.length / sizeof(*edits);
    if (count < 2 || edits[count - 2].shift != edit.shift ||
        !NSEqualRanges(edits[count - 2].changed, edit.changed)) {
        self.unpublishedGlyphEditCount = 0;
        return;
    }
    mapping.length = (count - 2) * sizeof(*edits);
    self.unpublishedGlyphEditCount--;
}

- (GAUndoGlyphSelection *)currentUndoSelection {
    if (self.pendingReplaySelection) return self.pendingReplaySelection;
    GAUndoGlyphSelection *selection = [GAUndoGlyphSelection new];
    if (self.pendingSelectionGlyphIDs) {
        selection.range = self.pendingSelectionTextRange;
        selection.match = self.pendingSelectionMatch;
        selection.identity = self.pendingSelectionIdentity;
        selection.glyphIDs = self.pendingSelectionGlyphIDs;
        selection.commitRange = self.pendingInputCommitRange;
    } else {
        NSRange range = self.selectedGlyphTextRange;
        selection.range = self.displayedSourceEdits.length ? [self currentInputRangeForDisplayedRange:range] : range;
        selection.match = GAGlyphMatchAutomatic;
        selection.identity = self.selectedVariant.glyphIdentity;
        selection.glyphIDs = selection.identity.glyphIDs;
        if (self.selectedVariant.isTemporary) {
            selection.temporary = self.temporaryResolution;
            // Keep only the fields checked by GASameGroupContent, without the candidate list.
            GACharacterGroup *group = self.selectedVariantRow.group;
            selection.sourceGroup = [GACharacterGroup new];
            selection.sourceGroup.text = group.text;
            selection.sourceGroup.seeded = group.seeded;
            selection.sourceGroup.insertedLigature = group.insertedLigature;
        }
    }
    return selection;
}

- (void)registerUndoSelection:(GAUndoGlyphSelection *)selection {
    NSUInteger revision = self.selectionRevision;
    [self.inputEditor.undoManager registerUndoWithTarget:self handler:^(GASidebarViewController *target) {
        // A later explicit choice takes precedence in both directions.
        if (target.selectionRevision != revision) return;
        [target registerUndoSelection:target.selectionBeforeReplay];
        target.selectionToRestore = selection;
    }];
}

- (void)inputUndoGroupOpened:(NSNotification *)notification {
    // Register before AppKit's typing action so consecutive keystrokes still coalesce.
    NSUndoManager *manager = notification.object;
    if (self.inputEditor.checkingInputChange && !self.suppressTextChangeCallback &&
        manager.groupingLevel == 1 && manager.undoRegistrationEnabled && !self.inputEditor.isReplayingInput)
        [self registerUndoSelection:self.currentUndoSelection];
}

- (void)willReplayInputEdit:(NSNotification *)notification {
    // The first storage change can clear the pending insertion range of a ligature.
    self.selectionBeforeReplay = self.currentUndoSelection;
}

- (void)didReplayInputEdit:(NSNotification *)notification {
    GAUndoGlyphSelection *selection = self.selectionToRestore;
    self.selectionToRestore = nil;
    self.selectionBeforeReplay = nil;
    self.pendingUndoSourceEdit = (GASourceEdit){};
    if (self.replayState == GAFieldReplayNone) return;
    if (self.replayState == GAFieldReplayAwaitingRedoRange)
        [self recordSourceEdit:(GASourceEdit){} text:self.inputEditor.string exact:NO];
    self.replayState = GAFieldReplayNone;
    [self syncDetachedInput];
    [self prepareFieldEditor];
    [self prepareGlyphSelection:selection.glyphIDs textRange:selection.range
                         scroll:GAPendingSelectionScrollGroup replay:selection];
    // A full-field snapshot can predate the first visit to a surviving character.
    self.inputEditor.beforeReplacingReplayedText = self.onEditAfterReplay;
    if (self.onInputUndoRedo) self.onInputUndoRedo();
}

/// Uses the source before this deletion, including edits not yet published.
- (BOOL)deletionIntersectsSelection:(NSRange)deleted {
    NSRange selectedRange = GARemapSourceRangeThroughEdits(self.selectedVariantTextRange,
                                                          self.displayedSourceEdits);
    return selectedRange.location != NSNotFound && NSIntersectionRange(selectedRange, deleted).length;
}

- (void)recordFieldEdit:(NSNotification *)notification {
    NSTextStorage *storage = notification.object;
    BOOL replaying = self.inputEditor.isReplayingInput;
    GAFieldReplayState previous = self.replayState;
    if (replaying) {
        self.inputAutoSelectionRange = NSMakeRange(0, 0);
        if (previous == GAFieldReplayNone) self.replayState = GAFieldReplayChanged;
    } else if (self.suppressTextChangeCallback || self.inputField.currentEditor != self.inputEditor) {
        return;
    }
    if (!(storage.editedMask & NSTextStorageEditedCharacters)) return;
    if (!self.inputEditor.hasMarkedText) self.inputEditor.inputCommitRange = NSMakeRange(0, 0);
    NSRange changed = storage.editedRange;
    if (!replaying) {
        if (changed.length) [storage removeAttribute:GANavigationSourceIDAttributeName range:changed];
        self.inputAutoSelectionRange = GASelectionAfterInput(changed);
    } else {
        // Each whole-field restore has its own range, even within a single undo group.
        GASourceEdit edit = self.pendingUndoSourceEdit;
        self.pendingUndoSourceEdit = (GASourceEdit){};
        BOOL wholeField = self.trackedFieldText.length && changed.length &&
            NSEqualRanges(changed, NSMakeRange(0, storage.length));
        // A compound whole-field replay has always selected rows from the net
        // text change. Only navigation needs each intermediate source position.
        if (previous == GAFieldReplayWholeField || (wholeField && previous != GAFieldReplayNone))
            self.useTextDiffForSelection = YES;
        if (previous == GAFieldReplayAwaitingRedoRange) {
            self.replayState = GAFieldReplayChanged;
            [self recordSourceEdit:(GASourceEdit){} text:storage.string exact:NO];
            return;
        }
        if (wholeField) {
            BOOL redo = self.inputEditor.undoManager.isRedoing;
            self.replayState = redo ? GAFieldReplayAwaitingRedoRange : GAFieldReplayWholeField;
            if (!redo) [self recordUndoOfSourceEdit:edit];
            return;
        }
    }
    self.unpublishedGlyphEditCount = 0;
    [self recordFieldChange:changed shift:storage.changeInLength replaying:replaying];
}

- (void)recordFieldChange:(NSRange)changed shift:(NSInteger)shift replaying:(BOOL)replaying {
    NSString *before = self.trackedFieldText;
    NSString *after = self.inputEditor.string;
    NSInteger oldLength = (NSInteger)changed.length - shift;
    if (!before || oldLength < 0 || changed.location > before.length ||
        (NSUInteger)oldLength > before.length - changed.location || NSMaxRange(changed) > after.length ||
        (NSInteger)before.length + shift != (NSInteger)after.length) {
        [self recordSourceEdit:(GASourceEdit){} text:after exact:NO];
        return;
    }
    NSRange replaced = NSMakeRange(changed.location, (NSUInteger)oldLength);
    BOOL exact = [[before substringToIndex:replaced.location] isEqualToString:[after substringToIndex:changed.location]] &&
        [[before substringFromIndex:NSMaxRange(replaced)] isEqualToString:[after substringFromIndex:NSMaxRange(changed)]];
    BOOL marked = self.inputEditor.hasMarkedText;
    NSMutableData *edits = self.displayedSourceEdits;
    if (exact && edits && !replaying) {
        if (marked && !replaced.length && changed.length && !self.inputEditor.discardMarkedEditsOnCancel) {
            // A temporary insertion inside a ligature would invalidate its entire source range.
            NSUInteger start = edits.length;
            // Pending actions track edits directly. Do not keep cancelled actions' anchors alive.
            NSMapTable<GAInputSourceAnchor *, NSValue *> *ranges = self.inputSourceAnchors.count
                ? NSMapTable.weakToStrongObjectsMapTable : nil;
            for (GAInputSourceAnchor *anchor in self.inputSourceAnchors)
                [ranges setObject:[NSValue valueWithRange:anchor.range] forKey:anchor];
            self.inputEditor.discardMarkedEditsOnCancel = ^{
                if (edits.length > start) edits.length = start;
                for (GAInputSourceAnchor *anchor in ranges)
                    [anchor restoreRangeAfterCancelledComposition:[ranges objectForKey:anchor].rangeValue];
            };
        } else if (replaced.length && after.length && (!changed.length || marked)) {
            // Marked text can displace the selected glyph before the final deletion arrives.
            NSRange next = [self deletionIntersectsSelection:replaced]
                ? GASelectionAfterGlyphDeletion(replaced, after.length, NO) : NSMakeRange(0, 0);
            if (!changed.length)
                self.inputAutoSelectionRange = next.length ? next : self.selectionAfterMarkedDeletion;
            else if (next.length)
                self.selectionAfterMarkedDeletion = next;
        }
    }
    if (!marked || !changed.length || replaying) self.selectionAfterMarkedDeletion = NSMakeRange(0, 0);
    [self recordSourceEdit:(GASourceEdit){replaced, shift} text:after exact:exact];
}

- (NSData *)currentSourceEdits {
    return self.displayedSourceEdits && [self.trackedFieldText isEqualToString:self.inputEditor.string]
        ? self.displayedSourceEdits : nil;
}

- (NSRange)currentInputRangeForDisplayedRange:(NSRange)range {
    NSData *edits = self.currentSourceEdits;
    return edits ? GARemapSourceRangeThroughEdits(range, edits) : NSMakeRange(NSNotFound, 0);
}

- (void)setGlyphListDimmed:(BOOL)dimmed {
    self.tableView.alphaValue = dimmed ? GASidebarInactiveGlyphListAlpha : 1.0;
}

- (void)controlTextDidBeginEditing:(NSNotification *)obj {
    if (obj.object != self.inputField) return;
    [self prepareFieldEditor];
}

- (void)controlTextDidChange:(NSNotification *)obj {
    if (obj.object != self.inputField || self.suppressTextChangeCallback) {
        return;
    }
    NSTextView *editor = (NSTextView *)self.inputField.currentEditor;
    if (editor.hasMarkedText || self.inputEditor.isReplayingInput) return;
    self.selectionAfterMarkedDeletion = NSMakeRange(0, 0);
    NSRange autoSelectionRange = self.inputAutoSelectionRange;
    self.inputAutoSelectionRange = NSMakeRange(0, 0);
    [self prepareFieldEditor];
    self.handlingNativeInputEdit = YES;
    [self inputDidChangeSelectingGlyphIDs:autoSelectionRange.length ? @[] : nil
                               textRange:autoSelectionRange match:GAGlyphMatchAutomatic];
    self.handlingNativeInputEdit = NO;
}

- (BOOL)control:(NSControl *)control
    textView:(NSTextView *)textView
    doCommandBySelector:(SEL)commandSelector {
    BOOL backwards = commandSelector == @selector(insertBacktab:);
    if (control == self.inputField && (commandSelector == @selector(insertTab:) || backwards)) {
        if (textView.hasMarkedText) return NO;
        NSString *next = GANextSavedText(self.text, backwards);
        if (next) [self replaceInputText:next];
        return YES;
    }
    if (commandSelector == @selector(cancelOperation:) ||
        commandSelector == @selector(insertNewline:)) {
        [self focusGlyphList];
        return YES;
    }
    if (commandSelector == @selector(insertNewlineIgnoringFieldEditor:)) {
        [textView insertText:@"\n" replacementRange:textView.selectedRange];
        return YES;
    }
    return NO;
}

#pragma mark - Row lookup

static BOOL GAVariantMatchesRequest(GAGlyphVariant *variant, NSArray<NSNumber *> *glyphIDs,
                                    id<GAGlyphIdentityFields> identity) {
    return identity ? GAGlyphIdentityFieldsEqual(variant, identity) : [variant.glyphIDs isEqualToArray:glyphIDs];
}

/// Identity requests also distinguish marks and ligatures with the same GIDs.
- (NSInteger)exactRowForGlyphIDs:(NSArray<NSNumber *> *)glyphIDs identity:(id<GAGlyphIdentityFields>)identity
                           range:(NSRange)range {
    if (!range.length) return NSNotFound;
    NSArray<GAGlyphListRow *> *rows = self.rows;
    for (NSUInteger i = 0; i < rows.count; i++) {
        GAGlyphListRow *row = rows[i];
        if (NSEqualRanges(row.group.textRange, range) &&
            GAVariantMatchesRequest(row.variant, glyphIDs, identity)) return (NSInteger)i;
    }
    return NSNotFound;
}

- (NSInteger)rowForScrollAnchor:(GAGlyphVariant *)variant inGroup:(GACharacterGroup *)group {
    NSInteger first = NSNotFound;
    for (NSInteger index = 0; index < (NSInteger)self.rows.count; index++) {
        GAGlyphListRow *item = self.rows[index];
        if (item.group != group) continue;
        if (GAGlyphIdentityFieldsEqual(item.variant, variant)) return index;
        if (first == NSNotFound) first = index;
    }
    return first;
}

/// Exact glyph requests never move to another source. Automatic base selection
/// skips separators in the requested direction before trying the other side.
- (GACharacterGroup *)groupForPendingTextRange:(NSRange)textRange match:(GAGlyphMatch)match {
    BOOL nearest = match != GAGlyphMatchExact;
    if (!textRange.length || textRange.location == NSNotFound) return nil;
    GACharacterGroup *containing, *before, *after;
    NSUInteger beforeEnd = 0, afterStart = NSNotFound;
    for (GACharacterGroup *group in self.groups) {
        if (!group.variants.count) continue;
        if (nearest) {
            BOOL hasBase = NO;
            for (GAGlyphVariant *variant in group.variants)
                if (variant.isBase) { hasBase = YES; break; }
            if (!hasBase) continue;
        }
        NSRange range = group.textRange;
        if (range.location == NSNotFound) continue;
        if (NSEqualRanges(range, textRange)) return group;
        if (!containing && textRange.location >= range.location && NSMaxRange(textRange) <= NSMaxRange(range))
            containing = group;
        if (nearest && !group.insertedLigature && range.length) {
            if (NSMaxRange(range) <= textRange.location && (!before || NSMaxRange(range) > beforeEnd)) {
                before = group;
                beforeEnd = NSMaxRange(range);
            } else if (range.location > textRange.location && range.location < afterStart) {
                after = group;
                afterStart = range.location;
            }
        }
    }
    if (containing) return containing;
    return match == GAGlyphMatchForward ? (after ?: before) : (before ?: after);
}

/// Resolves the pending selection by text range first. An empty GID list
/// requests the base row directly; an unavailable GID also falls back to it.
- (NSInteger)rowForSelectionGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
    identity:(GAGlyphIdentity *)identity range:(NSRange)range match:(GAGlyphMatch)match {
    if (!glyphIDs) return NSNotFound;
    BOOL requestsExactGlyph = glyphIDs.count > 0;
    GACharacterGroup *group = [self groupForPendingTextRange:range match:requestsExactGlyph ? GAGlyphMatchExact : match];
    if (!group) return NSNotFound;
    NSInteger baseRow = NSNotFound;
    for (NSInteger index = 0; index < (NSInteger)self.rows.count; index++) {
        GAGlyphListRow *item = self.rows[(NSUInteger)index];
        if (item.group != group) continue;
        if (requestsExactGlyph && GAVariantMatchesRequest(item.variant, glyphIDs, identity)) return index;
        if (item.variant.isBase && baseRow == NSNotFound) {
            if (!requestsExactGlyph) return index;
            // Keep the first base as fallback while looking for the exact GID.
            baseRow = index;
        }
    }
    return baseRow;
}

- (GAGlyphListRow *)glyphRowForIDs:(NSArray<NSNumber *> *)glyphIDs
    identity:(GAGlyphIdentity *)identity range:(NSRange)range match:(GAGlyphMatch)match {
    NSInteger row = match == GAGlyphMatchExact
        ? [self exactRowForGlyphIDs:glyphIDs identity:identity range:range]
        : [self rowForSelectionGlyphIDs:glyphIDs identity:identity range:range match:match];
    return GARowAtIndex(self.rows, row);
}

- (NSRange)rowRangeContainingRow:(NSInteger)row {
    GAGlyphListRow *item = GARowAtIndex(self.rows, row);
    if (!item) return NSMakeRange(NSNotFound, 0);
    NSInteger first = row, last = row;
    while (first > 0 && self.rows[(NSUInteger)first - 1].group == item.group) first--;
    while (last + 1 < (NSInteger)self.rows.count && self.rows[(NSUInteger)last + 1].group == item.group) last++;
    return NSMakeRange((NSUInteger)first, (NSUInteger)(last - first + 1));
}

#pragma mark - Selection

- (NSRange)selectedGlyphTextRange {
    return self.selectedVariant ? self.selectedVariantTextRange : NSMakeRange(NSNotFound, 0);
}

- (BOOL)selectGlyphIdentity:(GAGlyphIdentity *)identity textRange:(NSRange)range {
    return [self selectRowAtIndex:[self exactRowForGlyphIDs:nil identity:identity range:range]];
}

- (BOOL)selectGlyphIDs:(NSArray<NSNumber *> *)glyphIDs textRange:(NSRange)range {
    return [self selectRowAtIndex:[self exactRowForGlyphIDs:glyphIDs identity:nil range:range]];
}

- (BOOL)selectRowAtIndex:(NSInteger)index {
    if (index == NSNotFound) return NO;
    GAGlyphListRow *row = self.rows[(NSUInteger)index];
    if (self.temporaryResolution && !row.variant.isTemporary)
        return [self selectVariant:row.variant inGroup:row.group temporaryResolution:nil];
    [self selectRowAtIndex:(NSUInteger)index inRows:self.rows temporaryResolution:self.temporaryResolution];
    return YES;
}

/// A temporary row may shift every later index. Find the variant in the final list.
- (BOOL)selectVariant:(GAGlyphVariant *)variant inGroup:(GACharacterGroup *)group
    temporaryResolution:(GAGlyphResolution *)temporary {
    NSArray<GAGlyphListRow *> *rows = self.temporaryResolution == temporary
        ? self.rows : GARowsForGroups(self.groups, temporary, NULL);
    NSInteger index = GAFindVariantRow(rows, group, variant);
    if (index == NSNotFound) return NO;
    [self selectRowAtIndex:(NSUInteger)index inRows:rows temporaryResolution:temporary];
    return YES;
}

- (void)selectRowAtIndex:(NSUInteger)index inRows:(NSArray<GAGlyphListRow *> *)rows
    temporaryResolution:(GAGlyphResolution *)temporary {
    BOOL replacesRows = self.temporaryResolution != temporary;
    GAGlyphListRow *row = rows[index];
    [self notifyWillSelectRow:row];
    [self performGlyphSelectionChange:^{
        NSDictionary *anchor = replacesRows ? [self captureScrollAnchor] : nil;
        self.suppressSelectionCallback = YES;
        [self clearPendingGlyphSelection];
        // Publish only the final row set. Removing an old temporary item must
        // not select/notify its parent or navigate before the target is ready.
        if (replacesRows) {
            self.temporaryResolution = temporary;
            self.rows = rows;
            [self reloadTableGeometry];
        }
        GASelectGlyphRow(self.tableView, index);
        [self rememberSelectedRow:(NSInteger)index];
        if (replacesRows) [self restoreScrollAnchor:anchor];
        [self scrollGroupContainingRow:index];
        self.suppressSelectionCallback = NO;
        [self notifySelection];
    }];
}

- (void)clearTemporaryGlyph {
    if (!self.temporaryResolution) return;
    NSDictionary *anchor = [self captureScrollAnchor];
    GAGlyphVariant *selected = self.selectedVariant;
    self.temporaryResolution = nil;
    self.rows = GARowsForGroups(self.groups, nil, NULL);
    self.suppressSelectionCallback = YES;
    [self reloadTableGeometry];
    [self.tableView deselectAll:nil];
    for (NSUInteger i = 0; i < self.rows.count; i++)
        if (self.rows[i].variant == selected) {
            GASelectGlyphRow(self.tableView, i);
            break;
        }
    [self restoreScrollAnchor:anchor];
    self.suppressSelectionCallback = NO;
}

- (void)showGlyphResolution:(GAGlyphResolution *)resolution {
    for (GAGlyphListRow *parent in self.rows) {
        if (parent.variant != resolution.parent) continue;
        [self selectVariant:resolution.variant inGroup:parent.group temporaryResolution:resolution];
        return;
    }
}

/// Consumes the request when its query publishes, even if there is no target row.
- (BOOL)applyPendingSelection {
    NSInteger row = [self rowForSelectionGlyphIDs:self.pendingSelectionGlyphIDs
        identity:self.pendingSelectionIdentity range:self.pendingSelectionTextRange match:self.pendingSelectionMatch];
    [self clearPendingGlyphSelection];
    if (row == NSNotFound) {
        return NO;
    }
    GASelectGlyphRow(self.tableView, (NSUInteger)row);
    if (self.pendingSelectionScroll == GAPendingSelectionScrollSelectedToTopIfNeeded) {
        [self scrollSelectedRowToTopIfNeeded:row];
    } else {
        [self scrollGroupContainingRow:row];
    }
    [self rememberSelectedRow:row];
    self.suppressSelectionCallback = NO;
    [self notifySelectionWithQuickReveal:self.pendingSelectionScroll == GAPendingSelectionScrollGroup];
    return YES;
}

- (void)notifyWillSelectRow:(GAGlyphListRow *)row {
    BOOL changed = !NSEqualRanges(self.selectedVariantTextRange, row.group.textRange) ||
        !GAGlyphIdentityFieldsEqual(self.selectedVariant, row.variant);
    self.selectionRevision++;
    if (self.onWillSelectGlyph) self.onWillSelectGlyph(changed);
}

- (void)notifySelection {
    [self notifySelectionWithQuickReveal:NO];
}

- (void)notifySelectionWithQuickReveal:(BOOL)quickReveal {
    [self synchronizeGallerySelection];
    GAGlyphVariant *variant = self.selectedVariant;
    NSRange range = self.selectedVariantTextRange;
    BOOL same = variant ? NSEqualRanges(range, self.lastNotifiedRange) &&
                          GAGlyphIdentityFieldsEqual(variant, self.lastNotifiedIdentity)
                        : !self.lastNotifiedIdentity;
    if (same) {
        if (self.onSelectedVariantUpdated) self.onSelectedVariantUpdated(variant);
        return;
    }
    if (!self.onSelectionChanged) return;
    self.lastNotifiedIdentity = variant.glyphIdentity;
    self.lastNotifiedRange = range;
    self.onSelectionChanged(variant, quickReveal);
}

#pragma mark - Glyph list geometry and scrolling

- (BOOL)glyphListIsHorizontal {
    return self.galleryCollectionView && !self.galleryCollectionView.hiddenOrHasHiddenAncestor;
}

- (NSScrollView *)activeGlyphScrollView {
    return self.glyphListIsHorizontal ? self.glyphGalleryView : self.scrollView;
}

- (NSRect)glyphListVisibleRect {
    // Hidden lists still have a viewport for positioning before they appear;
    // their document view's visibleRect can be empty during either transition.
    if (self.glyphListIsHorizontal) return self.glyphGalleryView.contentView.documentVisibleRect;
    NSClipView *clipView = self.scrollView.contentView;
    return [self.tableView convertRect:clipView.safeAreaRect fromView:clipView];
}

- (NSRect)rectForGlyphAtIndex:(NSInteger)index {
    if (self.glyphListIsHorizontal) {
        if (self.galleryRows.location == NSNotFound || index < (NSInteger)self.galleryRows.location ||
            (NSUInteger)index >= NSMaxRange(self.galleryRows)) return NSZeroRect;
        return [self.galleryCollectionView layoutAttributesForItemAtIndexPath:
            [NSIndexPath indexPathForItem:index - (NSInteger)self.galleryRows.location inSection:0]].frame;
    }
    return [self.tableView rectOfRow:index];
}

- (CGFloat)glyphListStart:(NSRect)rect {
    return self.glyphListIsHorizontal ? NSMinX(rect) : NSMinY(rect);
}

- (NSRect)rectToRevealGlyphAtIndex:(NSInteger)index {
    NSRect rect = [self rectForGlyphAtIndex:index];
    return self.glyphListIsHorizontal ? GAGlyphGalleryRevealRect(rect) : rect;
}

- (CGFloat)glyphListLength:(NSRect)rect {
    return self.glyphListIsHorizontal ? NSWidth(rect) : NSHeight(rect);
}

- (void)scrollGlyphListToOffset:(CGFloat)offset {
    NSScrollView *scrollView = self.activeGlyphScrollView;
    NSRect bounds = scrollView.contentView.bounds;
    CGFloat shift = offset - [self glyphListStart:self.glyphListVisibleRect];
    if (self.glyphListIsHorizontal) bounds.origin.x += shift;
    else bounds.origin.y += shift;
    GAScrollToProposedBounds(scrollView, bounds);
}

- (void)scrollSelectedRowToTopIfNeeded:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)self.rows.count) return;
    if (self.glyphListIsHorizontal) [self synchronizeGallerySelection];
    [self.activeGlyphScrollView layoutSubtreeIfNeeded];
    NSRect rect = [self rectToRevealGlyphAtIndex:row];
    if (!NSIntersectsRect(rect, self.glyphListVisibleRect))
        [self scrollGlyphListToOffset:[self glyphListStart:rect]];
}

- (void)scrollGroupContainingRow:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)self.rows.count) return;
    if (self.isViewLoaded) [self.view.window.contentView layoutSubtreeIfNeeded];
    if (self.glyphListIsHorizontal) [self synchronizeGallerySelection];
    [self.activeGlyphScrollView layoutSubtreeIfNeeded];
    NSRect selectedRect = [self rectToRevealGlyphAtIndex:row];
    NSRect visibleRect = self.glyphListVisibleRect;
    CGFloat selectedStart = [self glyphListStart:selectedRect];
    CGFloat selectedEnd = selectedStart + [self glyphListLength:selectedRect];
    CGFloat visibleStart = [self glyphListStart:visibleRect];
    CGFloat visibleLength = [self glyphListLength:visibleRect];
    if (selectedStart >= visibleStart && selectedEnd <= visibleStart + visibleLength) return;

    if (!self.glyphListIsHorizontal) {
        NSRange groupRows = [self rowRangeContainingRow:row];
        NSInteger first = (NSInteger)groupRows.location, last = (NSInteger)NSMaxRange(groupRows) - 1;
        NSRect firstRect = [self rectForGlyphAtIndex:first];
        NSRect lastRect = [self rectForGlyphAtIndex:last];
        visibleLength = [self glyphListLength:self.glyphListVisibleRect];
        CGFloat groupCenter = ([self glyphListStart:firstRect] + [self glyphListStart:lastRect] +
                               [self glyphListLength:lastRect]) * 0.5;
        [self scrollGlyphListToOffset:groupCenter - visibleLength * 0.5];
    }
    // The gallery only reveals the selection; the sidebar first centers its group.
    selectedRect = [self rectToRevealGlyphAtIndex:row];
    selectedStart = [self glyphListStart:selectedRect];
    selectedEnd = selectedStart + [self glyphListLength:selectedRect];
    visibleStart = [self glyphListStart:self.glyphListVisibleRect];
    if (selectedStart < visibleStart) [self scrollGlyphListToOffset:selectedStart];
    else if (selectedEnd > visibleStart + visibleLength)
        [self scrollGlyphListToOffset:selectedEnd - visibleLength];
}

- (void)revealGlyphListSelection {
    [self scrollGroupContainingRow:self.tableView.selectedRow];
}

// Preserve the visible row, not just a pixel offset that becomes stale when
// candidates above it change height or the native scroller changes width.
- (NSDictionary *)captureScrollAnchor {
    NSScrollView *scrollView = self.activeGlyphScrollView;
    NSPoint origin = scrollView.contentView.bounds.origin;
    NSMutableIndexSet *visible = [NSMutableIndexSet indexSet];
    if (self.glyphListIsHorizontal) {
        for (NSIndexPath *path in self.galleryCollectionView.indexPathsForVisibleItems) {
            NSInteger row = [self rowForGalleryItemAtIndex:(NSUInteger)path.item];
            if (row != NSNotFound) [visible addIndex:(NSUInteger)row];
        }
    } else {
        NSRange range = [self.tableView rowsInRect:self.tableView.visibleRect];
        if (range.location != NSNotFound) [visible addIndexesInRange:range];
    }
    NSMutableArray *rows = [NSMutableArray array];
    [visible enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
        (void)stop;
        if (i >= self.rows.count) return;
        [rows addObject:@{
            @"row" : self.rows[i],
            @"offset" : @([self glyphListStart:scrollView.contentView.documentVisibleRect] -
                           [self glyphListStart:[self rectForGlyphAtIndex:(NSInteger)i]])
        }];
    }];
    NSMutableDictionary *anchor = [@{@"origin" : [NSValue valueWithPoint:origin], @"rows" : rows} mutableCopy];
    if (self.displayedText != nil) anchor[@"text"] = self.displayedText;
    return anchor;
}

- (void)restoreScrollAnchor:(NSDictionary *)anchor {
    // Row reloads invalidate gallery data. Establish the final selected group
    // and native layout before reading any of its item positions.
    [self synchronizeGallerySelection];
    if (self.glyphListIsHorizontal) [self.activeGlyphScrollView layoutSubtreeIfNeeded];
    NSPoint origin = [anchor[@"origin"] pointValue];
    GASourceEdit edit = GASourceEditBetween(anchor[@"text"], self.displayedText);
    for (NSDictionary *visible in anchor[@"rows"]) {
        GAGlyphListRow *oldRow = visible[@"row"];
        NSRange range = GARemapSourceRange(oldRow.group.textRange, edit);
        GACharacterGroup *group;
        for (GACharacterGroup *candidate in self.groups)
            if (NSEqualRanges(candidate.textRange, range) &&
                [candidate.text isEqualToString:oldRow.group.text] &&
                candidate.insertedLigature == oldRow.group.insertedLigature) {
                group = candidate;
                break;
            }
        if (group == nil) continue;
        NSInteger row = [self rowForScrollAnchor:oldRow.variant inGroup:group];
        if (row == NSNotFound) continue;
        if (self.glyphListIsHorizontal &&
            (self.galleryRows.location == NSNotFound ||
             !NSLocationInRange((NSUInteger)row, self.galleryRows))) continue;
        NSRect rect = [self rectForGlyphAtIndex:row];
        if (NSIsEmptyRect(rect)) continue;
        CGFloat target = [self glyphListStart:rect] +
            MIN([visible[@"offset"] doubleValue], [self glyphListLength:rect] - 1);
        NSClipView *clipView = self.activeGlyphScrollView.contentView;
        CGFloat shift = target - [self glyphListStart:clipView.documentVisibleRect];
        // AppKit can clamp/reset the clip origin while reloading its document.
        // The shift was measured from that current origin, not the saved one.
        if (self.glyphListIsHorizontal) origin.x = clipView.bounds.origin.x + shift;
        else origin.y = clipView.bounds.origin.y + shift;
        break;
    }
    NSScrollView *scrollView = self.activeGlyphScrollView;
    NSRect bounds = scrollView.contentView.bounds;
    bounds.origin = origin;
    GAScrollToProposedBounds(scrollView, bounds);
}

- (NSArray<GAGlyphListRow *> *)glyphChoiceRowsForTextRange:(NSRange)range resolution:(GAGlyphResolution *)resolution {
    if (range.location == NSNotFound || !range.length) return @[];
    NSRange extent = range;
    for (GACharacterGroup *group in self.groups)
        if (group.insertedLigature && NSIntersectionRange(group.textRange, range).length)
            extent = NSUnionRange(extent, group.textRange);
    if (resolution) return GARowsForGroups(self.groups, resolution, &extent);

    // The visible picker locates its selection by published row identity.
    NSMutableArray<GAGlyphListRow *> *rows = [NSMutableArray array];
    for (GAGlyphListRow *row in self.rows)
        if (GAGroupInRange(row.group, extent)) [rows addObject:row];
    return rows;
}

- (GAGlyphChoicesController *)glyphChoicesForTextRange:(NSRange)range maximumHeight:(CGFloat)height
                                  updatingController:(GAGlyphChoicesController *)controller
                                  onActivate:(void (^)(GACharacterGroup *, GAGlyphVariant *, BOOL))activate {
    NSArray<GAGlyphListRow *> *rows = [self glyphChoiceRowsForTextRange:range resolution:nil];
    if (!rows.count) return nil;
    NSUInteger selected = [rows indexOfObjectIdenticalTo:[self selectedVariantRow]];
    __weak typeof(self) weakSelf = self;
    if (!controller) controller = [[GAGlyphChoicesController alloc] initWithNibName:nil bundle:nil];
    [controller updateRows:rows appliedRow:selected == NSNotFound ? -1 : (NSInteger)selected
             maximumHeight:height onActivate:activate onDelete:^(GAGlyphListRow *row, NSEvent *event) {
        if (weakSelf.onDeleteRequested) weakSelf.onDeleteRequested(row.group, row.variant, event);
    }];
    [controller view];
    return controller;
}

#pragma mark - Group publication

static BOOL GASameGroupContent(GACharacterGroup *a, GACharacterGroup *b) {
    return [a.text isEqualToString:b.text] && a.seeded == b.seeded && a.insertedLigature == b.insertedLigature;
}

- (void)updateGroups:(NSArray<GACharacterGroup *> *)groups
           sourceText:(NSString *)text
         fontDocument:(GAFontDocument *)document {
    // Compute the previous selection's source before resetting the edit baseline.
    NSRange selectedRange = self.selectedGlyphTextRange;
    if (selectedRange.location != NSNotFound) {
        selectedRange = self.displayedSourceEdits && !self.useTextDiffForSelection
            ? [self currentInputRangeForDisplayedRange:selectedRange]
            : GARemapSourceRange(selectedRange, GASourceEditBetween(self.displayedText, text));
    }
    self.temporaryResolution = [self rebindTemporaryForGroups:groups sourceRange:selectedRange document:document];
    self.trackedFieldText = self.inputEditor.string;
    self.displayedSourceIDs = [NSMutableDictionary dictionary];
    self.inputEditor.beforeReplacingReplayedText = nil;
    self.useTextDiffForSelection = NO;
    self.unpublishedGlyphEditCount = 0;
    self.displayedSourceEdits = [NSMutableData data];
    NSArray<GAGlyphListRow *> *rows = GARowsForGroups(groups, self.temporaryResolution, NULL);
    if ([self updateGroupsWithSameRows:groups rows:rows selectedRange:selectedRange]) {
        self.displayedText = text;
    } else {
        [self setGroups:groups sourceText:text rows:rows selectedRange:selectedRange];
    }
}

- (GAGlyphResolution *)rebindTemporaryForGroups:(NSArray<GACharacterGroup *> *)groups
                                    sourceRange:(NSRange)range
                                      document:(GAFontDocument *)document {
    GAGlyphResolution *temporary = self.pendingSelectionGlyphIDs ? self.pendingReplaySelection.temporary : self.temporaryResolution;
    if (!temporary) return nil;
    GACharacterGroup *oldGroup = self.pendingReplaySelection.sourceGroup;
    if (oldGroup) {
        range = self.pendingReplaySelection.range;
    } else {
        if (range.location == NSNotFound || self.selectedVariant != temporary.variant) return nil;
        GAGlyphListRow *selected = self.selectedVariantRow;
        if (selected.variant != temporary.variant) return nil;
        oldGroup = selected.group;
    }
    for (GACharacterGroup *group in groups) {
        if (!NSEqualRanges(group.textRange, range) || !GASameGroupContent(group, oldGroup)) continue;
        GAGlyphVariant *parent;
        for (GAGlyphVariant *variant in group.variants) {
            // A newly persistent result takes over without a duplicate row.
            if (GAGlyphIdentityFieldsEqual(variant, temporary.variant)) return nil;
            if (GAGlyphIdentityFieldsEqual(variant, temporary.parent)) parent = variant;
        }
        if (!parent) return nil;
        GAGlyphResolution *rebound = [[GAGlyphResolution alloc] init];
        rebound.parent = parent;
        rebound.variant = [document rebindVariant:temporary.variant content:group.text cancelled:nil];
        rebound.variant.sourceTextRange = range;
        return rebound;
    }
    return nil;
}

- (BOOL)updateGroupsWithSameRows:(NSArray<GACharacterGroup *> *)groups
                           rows:(NSArray<GAGlyphListRow *> *)rows
                  selectedRange:(NSRange)selectedRange {
    if (self.pendingSelectionGlyphIDs != nil) return NO;
    NSArray<GAGlyphListRow *> *oldRows = self.rows;
    if (rows.count != oldRows.count) return NO;
    NSInteger selected = self.tableView.selectedRow;
    GAGlyphListRow *selectedRow = GARowAtIndex(rows, selected);
    if (selectedRow && !NSEqualRanges(selectedRow.group.textRange, selectedRange)) return NO;
    for (NSUInteger i = 0; i < rows.count; i++) {
        GAGlyphListRow *old = oldRows[i], *updated = rows[i];
        BOOL oldGroupStarts = i == 0 || oldRows[i - 1].group != old.group;
        BOOL newGroupStarts = i == 0 || rows[i - 1].group != updated.group;
        // Absolute source locations move after edits. They are rebound below,
        // not a reason to reload an otherwise identical visual row sequence.
        if (oldGroupStarts != newGroupStarts) return NO;
        if (oldGroupStarts && (old.group.textRange.length != updated.group.textRange.length ||
                              !GASameGroupContent(old.group, updated.group))) return NO;
        if (old.variant.isBase != updated.variant.isBase ||
            old.variant.isLigature != updated.variant.isLigature ||
            old.variant.isTemporary != updated.variant.isTemporary ||
            !GAGlyphIdentityFieldsEqual(old.variant, updated.variant) ||
            ![old.variant.featureSources isEqualToArray:updated.variant.featureSources] ||
            ![old.variant.unicodeScalars isEqualToArray:updated.variant.unicodeScalars] ||
            ![old.variant.glyphName isEqualToString:updated.variant.glyphName]) return NO;
    }
    _groups = [groups copy];
    self.rows = rows;
    if (selectedRow) {
        [self rememberSelectedRow:selected];
        // Identity is unchanged; move the notification baseline with its source.
        self.lastNotifiedRange = self.selectedVariantTextRange;
    }
    NSRange visible = [self.tableView rowsInRect:self.tableView.visibleRect];
    if (visible.location != NSNotFound) {
        for (NSUInteger i = visible.location; i < MIN(rows.count, NSMaxRange(visible)); i++) {
            GAVariantCellView *cell = [self.tableView viewAtColumn:0 row:(NSInteger)i makeIfNecessary:NO];
            [cell configureWithVariant:rows[i].variant];
        }
    }
    for (GAGlyphGalleryItem *item in self.galleryCollectionView.visibleItems) {
        NSIndexPath *path = [self.galleryCollectionView indexPathForItem:item];
        if (path) [item configureWithVariant:[self glyphGalleryVariantAtIndex:(NSUInteger)path.item]];
    }
    [self.galleryCollectionView.collectionViewLayout invalidateLayout];
    [self synchronizeGallerySelection];
    if (self.glyphListIsHorizontal) [self scrollGroupContainingRow:selected];
    if (self.onSelectedVariantUpdated) self.onSelectedVariantUpdated(self.selectedVariant);
    return YES;
}

- (void)setGroups:(NSArray<GACharacterGroup *> *)groups sourceText:(NSString *)text
             rows:(NSArray<GAGlyphListRow *> *)rows selectedRange:(NSRange)selectedRange {
    [NSAnimationContext beginGrouping];
    NSAnimationContext.currentContext.duration = 0;
    @try {
        NSDictionary *scrollAnchor = [self captureScrollAnchor];
        GAGlyphVariant *oldVariant = self.selectedVariant;

        _groups = [groups copy];
        self.displayedText = text;
        self.rows = rows;

        self.suppressSelectionCallback = YES;
        [self reloadTableGeometry];

        if ([self applyPendingSelection]) return;

        NSInteger rowToSelect = oldVariant
            ? [self exactRowForGlyphIDs:nil identity:oldVariant range:selectedRange] : NSNotFound;
        // The selected text may have been deleted; fall back to the first base row.
        if (rowToSelect == NSNotFound) rowToSelect = GAFindBaseRow(self.rows, 0, 1, nil);
        if (rowToSelect != NSNotFound && rowToSelect != self.tableView.selectedRow)
            GASelectGlyphRow(self.tableView, (NSUInteger)rowToSelect);
        [self rememberSelectedRow:rowToSelect];
        self.suppressSelectionCallback = NO;
        [self notifySelection];
        [self restoreScrollAnchor:scrollAnchor];
    } @finally {
        [NSAnimationContext endGrouping];
    }
}

- (void)clearGroupsForFontChange:(BOOL)fontChanged {
    if (fontChanged) self.selectionRevision++;
    [self clearPendingGlyphSelection];
    self.displayedSourceEdits = nil;
    self.displayedSourceIDs = nil;
    self.temporaryResolution = nil;
    [self setGroups:@[] sourceText:nil rows:@[] selectedRange:NSMakeRange(NSNotFound, 0)];
}

- (void)reloadTableGeometry {
    [self.tableView reloadData];
    self.galleryDataInvalid = YES;
    if (self.rows.count) {
        [NSAnimationContext beginGrouping];
        NSAnimationContext.currentContext.duration = 0;
        NSIndexSet *allRows = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, self.rows.count)];
        [self.tableView noteHeightOfRowsWithIndexesChanged:allRows];
        [NSAnimationContext endGrouping];
        // rectOfRow: realizes the final row before a scroll position is clamped.
        [self.tableView rectOfRow:(NSInteger)self.rows.count - 1];
    }
    [self.tableView tile];
}

#pragma mark - Gallery presentation of the shared rows

- (NSScrollView *)glyphGalleryView {
    [self view];
    if (!_glyphGalleryView) {
        GAGlyphGalleryView *collection = [[GAGlyphGalleryView alloc]
            initWithFrame:NSMakeRect(0, 0, 300, GAGlyphGalleryHeightForScrollView(nil))];
        collection.commandTarget = self;
        collection.dataSource = self;
        collection.delegate = self;
        _galleryCollectionView = collection;
        _glyphGalleryView = [[GAGlyphGalleryScrollView alloc] initWithFrame:NSZeroRect];
        _glyphGalleryView.hasHorizontalScroller = YES;
        _glyphGalleryView.horizontalScrollElasticity = NSScrollElasticityAllowed;
        _glyphGalleryView.verticalScrollElasticity = NSScrollElasticityNone;
        _glyphGalleryView.autohidesScrollers = YES;
        _glyphGalleryView.automaticallyAdjustsContentInsets = NO;
        _glyphGalleryView.documentView = collection;
        _glyphGalleryView.contentView.postsBoundsChangedNotifications = YES;
        _glyphGalleryView.accessibilityLabel = self.scrollView.accessibilityLabel;
        [collection reloadData];
        [self synchronizeGallerySelection];
    }
    return _glyphGalleryView;
}

- (void)synchronizeGallerySelection {
    GAGlyphGalleryView *gallery = self.galleryCollectionView;
    if (!gallery) return;
    NSInteger row = self.tableView.selectedRow;
    NSRange range = [self rowRangeContainingRow:row];
    self.synchronizingGallerySelection = YES;
    if (self.galleryDataInvalid || !NSEqualRanges(self.galleryRows, range)) {
        self.galleryDataInvalid = NO;
        self.galleryRows = range;
        [gallery reloadData];
    }
    NSSet<NSIndexPath *> *selection = range.length
        ? [NSSet setWithObject:[NSIndexPath indexPathForItem:row - (NSInteger)range.location inSection:0]] : [NSSet set];
    if (![gallery.selectionIndexPaths isEqualToSet:selection]) gallery.selectionIndexPaths = selection;
    self.synchronizingGallerySelection = NO;
    [gallery refreshAppearance];
}

- (NSInteger)rowForGalleryItemAtIndex:(NSUInteger)index {
    return self.galleryRows.location != NSNotFound && index < self.galleryRows.length
        ? (NSInteger)(self.galleryRows.location + index) : NSNotFound;
}

- (GAGlyphVariant *)glyphGalleryVariantAtIndex:(NSUInteger)index {
    return GARowAtIndex(self.rows, [self rowForGalleryItemAtIndex:index]).variant;
}

- (NSInteger)collectionView:(NSCollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    return (NSInteger)self.galleryRows.length;
}

- (NSCollectionViewItem *)collectionView:(NSCollectionView *)collectionView
    itemForRepresentedObjectAtIndexPath:(NSIndexPath *)indexPath {
    GAGlyphGalleryItem *item = [collectionView makeItemWithIdentifier:@"Glyph" forIndexPath:indexPath];
    [item configureWithVariant:[self glyphGalleryVariantAtIndex:(NSUInteger)indexPath.item]];
    return item;
}

- (void)collectionView:(NSCollectionView *)collectionView
    didSelectItemsAtIndexPaths:(NSSet<NSIndexPath *> *)indexPaths {
    if (self.synchronizingGallerySelection) return;
    NSIndexPath *path = indexPaths.anyObject;
    if (path) [self selectGlyphGalleryItemAtIndex:(NSUInteger)path.item];
}

- (void)selectGlyphGalleryItemAtIndex:(NSUInteger)index {
    NSInteger row = [self rowForGalleryItemAtIndex:index];
    if (row != NSNotFound)
        GASelectGlyphRow(self.tableView, (NSUInteger)row);
}

#pragma mark - Table data source / delegate

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    return (NSInteger)self.rows.count;
}

- (CGFloat)tableView:(NSTableView *)tableView heightOfRow:(NSInteger)row {
    GAGlyphListRow *item = GARowAtIndex(self.rows, row);
    return item ? [GAVariantCellView rowHeightForVariant:item.variant] : 0;
}

- (NSTableRowView *)tableView:(NSTableView *)tableView rowViewForRow:(NSInteger)row {
    return GARowViewForTable(tableView);
}

- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
    GAGlyphListRow *item = GARowAtIndex(self.rows, row);
    return item ? GACellForVariant(tableView, item.variant) : nil;
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    if (self.suppressSelectionCallback) {
        return;
    }
    NSInteger row = self.tableView.selectedRow;
    GAGlyphListRow *target = GARowAtIndex(self.rows, row);
    if (!target) {
        [self rememberSelectedRow:NSNotFound];
        [self clearTemporaryGlyph];
        [self notifySelection];
        return;
    }
    [self notifyWillSelectRow:target];
    // A manual click overrides any pending auto-selection from an append or
    // activation; later list snapshots must not snap the user back.
    [self clearPendingGlyphSelection];
    [self rememberSelectedRow:row];
    if (!self.selectedVariant.isTemporary) [self clearTemporaryGlyph];
    [self notifySelection];
}

@end
