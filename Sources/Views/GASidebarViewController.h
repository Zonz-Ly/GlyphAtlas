#import <AppKit/AppKit.h>
#import "Font/GAFontEngine.h"
#import "Font/GAGlyphInput.h"

NS_ASSUME_NONNULL_BEGIN

@class GAGlyphChoicesController, GAGlyphGalleryView, GAGlyphListRow, GAGlyphInputEditor;

/// Automatic selection can cross sources without a row, such as line breaks.
typedef NS_ENUM(NSInteger, GAGlyphMatch) {
    GAGlyphMatchExact,
    GAGlyphMatchAutomatic,
    GAGlyphMatchForward,
};

typedef NS_ENUM(NSInteger, GAPendingSelectionScroll) {
    GAPendingSelectionScrollGroup,
    GAPendingSelectionScrollSelectedToTopIfNeeded,
};

@interface GASidebarViewController : NSViewController <NSUserInterfaceValidations>

#pragma mark - Callbacks

/// Requests analysis after native input or an append prepares its pending selection.
@property (nonatomic, copy, nullable) void (^onTextChanged)(void);

@property (nonatomic, copy, nullable) void (^onInputUndoRedo)(void);
@property (nonatomic, copy, nullable) void (^onEditAfterReplay)(void);

@property (nonatomic, copy, nullable) void (^onSelectionChanged)(GAGlyphVariant * _Nullable variant, BOOL quickReveal);

/// Refreshes the selected object's data without navigation, scroll or highlight.
@property (nonatomic, copy, nullable) void (^onSelectedVariantUpdated)(GAGlyphVariant * _Nullable variant);

/// Shift+Return and Shift+double-click insert after the row's source range.
@property (nonatomic, copy, nullable) void (^onGlyphActivated)(GACharacterGroup *group, GAGlyphVariant *variant, BOOL insert);

/// A native/direct selection proceeds immediately. `changed` controls history recording.
@property (nonatomic, copy, nullable) void (^onWillSelectGlyph)(BOOL changed);
@property (nonatomic, copy, nullable) void (^onDeleteRequested)(GACharacterGroup * _Nullable, GAGlyphVariant * _Nullable, NSEvent *event);
@property (nonatomic, copy, nullable) void (^onSelectedGlyphActivationRequested)(BOOL insert);

#pragma mark - Input state

@property (nonatomic, readonly) BOOL hasInputText;
@property (nonatomic, readonly) NSString *text;

/// Each read returns an editable model snapshot independent of the field editor.
@property (nonatomic, readonly) NSMutableAttributedString *attributedText;
/// Validation needs the model string and glyph selections only.
@property (nonatomic, readonly) NSMutableAttributedString *attributedTextForAnalysis;

/// Seed a new window without copying navigation IDs or registering an edit.
- (void)seedInputFromSidebar:(GASidebarViewController *)source;
- (NSDictionary *)captureScrollAnchor;
- (void)restoreScrollAnchor:(NSDictionary *)anchor;

/// Selected range in the field editor, or NSNotFound when the field is not
/// being edited.
@property (nonatomic, readonly) NSRange inputSelectionRange;
@property (nonatomic, strong, readonly) GAGlyphInputEditor *inputEditor;

/// Whether the sidebar input's field editor is its window's first responder.
@property (nonatomic, readonly, getter=isInputFocused) BOOL inputFocused;

#pragma mark - Immediate glyph selection

@property (nonatomic, readonly) NSRange selectedGlyphTextRange;
@property (nonatomic, readonly) NSString *selectedGlyphSourceText;

/// Selects an exact layout glyph sequence and source span. A miss leaves the
/// list, selection and scroll position untouched while lazy resolution runs.
/// Does not scroll when the selected row is already fully visible. Otherwise
/// centers its character group, then minimally reveals the selected row.
- (BOOL)selectGlyphIDs:(NSArray<NSNumber *> *)glyphIDs textRange:(NSRange)range;

- (BOOL)selectGlyphIdentity:(GAGlyphIdentity *)identity textRange:(NSRange)range;

/// Replaces the previous temporary row and selects the result in one update.
/// The new row sits immediately below its existing parent.
- (void)showGlyphResolution:(GAGlyphResolution *)resolution;

#pragma mark - Selection after publication

/// Full insertion for a pending automatic selection, including one restored
/// before the original commit's glyphs were published.
- (NSRange)pendingInputCommitRange;

- (void)cancelPendingGlyphSelection;

/// Match the glyphs within their source group, or pass nil to clear the request.
- (void)selectGlyphIDsAfterNextReload:(nullable NSArray<NSNumber *> *)glyphIDs textRange:(NSRange)range;

/// Explicit selection with a scroll policy. `Group` keeps the existing
/// group-centering rules; `SelectedToTopIfNeeded` scrolls only when the
/// selected row is completely outside the visible area, aligning it to the top.
- (void)selectGlyphIdentityAfterNextReload:(GAGlyphIdentity *)identity textRange:(NSRange)range
                                  scroll:(GAPendingSelectionScroll)scroll;

#pragma mark - Input editing and source tracking

- (void)updateGlyphSelectionsFromText:(NSAttributedString *)text
                              ranges:(NSArray<NSValue *> *)ranges;

- (BOOL)commitGlyphInput:(NSAttributedString *)attributedText
          replacingRange:(NSRange)range actionName:(NSString *)actionName;

/// Replaces the whole input through its native editor, retaining native undo
/// and the existing plain-text/newline conversion.
- (void)replaceInputText:(NSString *)text;

/// Appends text with an optional selection run, prepares the requested glyph
/// selection and requests analysis without changing focus. Returns NO for an
/// empty or rejected edit. Empty glyph IDs request the source group's base.
- (BOOL)appendInputString:(NSString *)string
               selection:(nullable GAGlyphSelection *)selection
       selectingGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
              actionName:(NSString *)actionName;

/// Valid for a synchronous batch of range lookups. Nil if the input no longer matches.
- (nullable NSData *)currentSourceEdits;

/// Tracks an unchanged source span through recorded edits since the visible snapshot.
- (NSRange)currentInputRangeForDisplayedRange:(NSRange)range;

/// Source IDs follow individual input characters through native Undo and Redo.
- (void)clearSourceIDs;
- (nullable NSArray<NSNumber *> *)sourceIDsForCurrentRange:(NSRange)range
                                                   restoring:(nullable NSArray<NSNumber *> *)previousIDs;
- (nullable NSArray<NSNumber *> *)sourceIDsForDisplayedRange:(NSRange)range;
- (NSDictionary<NSNumber *, NSValue *> *)currentSourceLocations;

/// Retains no text or list snapshot. Replacing the source invalidates the anchor.
- (GAInputSourceAnchor *)trackInputSourceRange:(NSRange)range;

#pragma mark - Query publication

/// Publishes a text/list snapshot, preserving visible rows across source edits.
/// A selected temporary row is rebound while its source and parent survive.
- (void)updateGroups:(NSArray<GACharacterGroup *> *)groups
           sourceText:(NSString *)text
         fontDocument:(GAFontDocument *)document;

- (void)clearGroupsForFontChange:(BOOL)fontChanged;

#pragma mark - Keyboard commands

/// Copy the selected glyph's encoding through the shared selection owner.
- (void)copy:(nullable id)sender;

/// Handles Backspace and Forward Delete outside text editing, deleting the selected
/// row's surviving source through the retained editor without taking focus.
- (BOOL)performGlyphDeletionForEvent:(NSEvent *)event;

/// Direct navigation over the currently displayed list.
- (void)navigateGlyphForward:(BOOL)forward byGroup:(BOOL)group toEdge:(BOOL)edge;
/// Returns the successor in the edited text, even if the visible selection moved.
- (NSRange)deleteGlyphSourceRange:(NSRange)range forward:(BOOL)forward;
/// Reads selection metadata without selecting, scrolling or publishing a row.
/// Automatic requests use the existing post-input exact/base and nearest-source rules.
- (nullable GAGlyphListRow *)glyphRowForIDs:(NSArray<NSNumber *> *)glyphIDs
    identity:(nullable GAGlyphIdentity *)identity range:(NSRange)range match:(GAGlyphMatch)match;
/// The edit result is already in current input coordinates.
@property (nonatomic, readonly) NSRange pendingGlyphSelectionRange;
@property (nonatomic, readonly) GAGlyphMatch pendingSelectionMatch;
@property (nonatomic, copy, readonly, nullable) NSArray<NSNumber *> *pendingSelectionGlyphIDs;
@property (nonatomic, copy, readonly, nullable) GAGlyphIdentity *pendingSelectionIdentity;
/// Only automatic input selections and replay can precede the next command.
@property (nonatomic, readonly) NSRange pendingInputSelectionRange;

#pragma mark - Focus and field editor

/// Returns the custom field editor when \c control is the active input, so
/// the window can keep line breaks as marked U+23CE characters.
- (nullable NSTextView *)fieldEditorForControl:(id _Nullable)control;

- (void)focusInput;

- (void)restoreInputSelection:(NSRange)selection;

/// Return focus to the sidebar list, or to the window when the sidebar is hidden.
- (void)focusGlyphList;

- (void)revealGlyphListSelection;

- (NSArray<GAGlyphListRow *> *)glyphChoiceRowsForTextRange:(NSRange)range
                                              resolution:(nullable GAGlyphResolution *)resolution;
/// A native picker over the corresponding existing rows, including temporary glyphs.
- (nullable GAGlyphChoicesController *)glyphChoicesForTextRange:(NSRange)range
                                         maximumHeight:(CGFloat)height
                                    updatingController:(nullable GAGlyphChoicesController *)controller
                                            onActivate:(void (^)(GACharacterGroup *, GAGlyphVariant *, BOOL insert))activate;

#pragma mark - Input and gallery presentation

/// A second presentation of the same rows and selection, hosted in the detail pane.
@property (nonatomic, strong, readonly) NSScrollView *glyphGalleryView;
@property (nonatomic, strong, readonly, nullable) GAGlyphGalleryView *galleryCollectionView;

/// Created when first selected for use directly in the toolbar item.
@property (nonatomic, strong, readonly, nullable) NSTextField *toolbarInputField;

/// Selects the toolbar input, or the sidebar input when NO.
- (void)useInputInToolbar:(BOOL)toolbar;

/// Shown only while the toolbar input is empty; never becomes query text.
- (void)setToolbarInputPlaceholder:(NSString *)placeholder;

/// Prepares the input's window-relative constraints after attaching the sidebar.
- (void)prepareInputLayout;

- (void)setSidebarContentTopPinned:(BOOL)pinned;

- (void)enableScrollEdgeEffectForSplitViewItem:(NSSplitViewItem *)item API_AVAILABLE(macos(26.0));

- (void)setGlyphListDimmed:(BOOL)dimmed;

@end

NS_ASSUME_NONNULL_END
