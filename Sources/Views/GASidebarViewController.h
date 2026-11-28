#import <AppKit/AppKit.h>
#import "Font/GAFontEngine.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, GAPendingSelectionScroll) {
    GAPendingSelectionScrollGroup = 0,
    GAPendingSelectionScrollSelectedToTopIfNeeded,
};

/// A source range in the current input, following exact edits until publication.
@interface GAInputSourceAnchor : NSObject
@property (nonatomic, readonly) NSRange range;
/// An imprecise edit lost a tracked range; exact source edits do not enable this recovery.
@property (nonatomic, readonly) BOOL needsRecovery;
@end

@interface GASidebarViewController : NSViewController

/// Requests analysis after native input or an append prepares its pending selection.
@property (nonatomic, copy, nullable) void (^onTextChanged)(void);
@property (nonatomic, copy, nullable) void (^onInputUndoRedo)(void);
@property (nonatomic, copy, nullable) void (^onSelectionChanged)(GAGlyphVariant * _Nullable variant, BOOL quickReveal);
/// Shift+Return and Shift+double-click insert after the row's source range.
@property (nonatomic, copy, nullable) void (^onGlyphActivated)(GACharacterGroup *group, GAGlyphVariant *variant, BOOL insert);
/// Called before an explicit list/layout selection changes, never for query publication.
@property (nonatomic, copy, nullable) void (^onWillNavigate)(void);
@property (nonatomic, readonly) NSRange selectedGlyphTextRange;
- (BOOL)containsGlyphIDs:(NSArray<NSNumber *> *)glyphIDs textRange:(NSRange)range;
- (BOOL)containsGlyphIdentity:(GAGlyphIdentity *)identity textRange:(NSRange)range;
- (BOOL)selectGlyphIdentity:(GAGlyphIdentity *)identity textRange:(NSRange)range;
- (void)selectGlyphIdentityAfterNextReload:(GAGlyphIdentity *)identity textRange:(NSRange)range
                                  scroll:(GAPendingSelectionScroll)scroll;
- (NSDictionary<NSValue *, NSSet<NSArray<NSNumber *> *> *> *)glyphSequencesForTextRanges:(NSSet<NSValue *> *)ranges;
@property (nonatomic, readonly) NSString *text;
@property (nonatomic, readonly) NSString *selectedGlyphSourceText;
@property (nonatomic, readonly) NSAttributedString *attributedText;
/// Selected range in the field editor, or NSNotFound when the field is not
/// being edited.
@property (nonatomic, readonly) NSRange inputSelectionRange;
/// Whether the sidebar input's field editor is its window's first responder.
@property (nonatomic, readonly, getter=isInputFocused) BOOL inputFocused;

- (void)updateGlyphSelectionsFromText:(NSAttributedString *)text
                              ranges:(NSArray<NSValue *> *)ranges;
- (BOOL)commitGlyphInput:(NSAttributedString *)attributedText
          replacingRange:(NSRange)range actionName:(NSString *)actionName;
/// Replaces the whole input through its native editor, retaining native undo
/// and the existing plain-text/newline conversion.
- (void)replaceInputText:(NSString *)text;
/// Handles unmodified Backspace outside text editing, deleting the selected
/// row's surviving source through the retained editor without taking focus.
- (BOOL)performGlyphDeletionForEvent:(NSEvent *)event;
/// Return / Shift-Return share activation with the single-glyph window.
- (BOOL)performGlyphActivationForEvent:(NSEvent *)event;
/// One selection implementation for sidebar keys and the hidden-sidebar canvas.
- (BOOL)performGlyphNavigationForEvent:(NSEvent *)event horizontal:(BOOL)horizontal;
- (void)clearGroups;
/// Publishes a text/list snapshot, preserving visible rows across source edits.
/// A selected temporary row is rebound while its source and parent survive.
- (void)updateGroups:(NSArray<GACharacterGroup *> *)groups
           sourceText:(NSString *)text
         fontDocument:(GAFontDocument *)document;
/// Tracks an unchanged source span through recorded edits since the visible snapshot.
- (NSRange)currentInputRangeForDisplayedRange:(NSRange)range;
/// History-only recovery after native Undo drops edit tracking; requires an unambiguous surviving source.
- (NSRange)navigationRangeForDisplayedRange:(NSRange)range;
/// Retains no text or list snapshot. Replacing the source invalidates the anchor.
- (GAInputSourceAnchor *)trackInputSourceRange:(NSRange)range;
/// Selects an exact layout glyph sequence and source span. A miss leaves the
/// list, selection and scroll position untouched while lazy resolution runs.
/// Does not scroll when the selected row is already fully visible. Otherwise
/// centers its character group, then minimally reveals the selected row.
- (BOOL)selectGlyphIDs:(NSArray<NSNumber *> *)glyphIDs textRange:(NSRange)range;
/// Replaces the previous temporary row and selects the result in one update.
/// The new row sits immediately below its existing parent.
- (void)showGlyphResolution:(GAGlyphResolution *)resolution;
- (void)selectBaseForTextRange:(NSRange)range;
/// Explicit selection with a scroll policy. `Group` keeps the existing
/// group-centering rules; `SelectedToTopIfNeeded` scrolls only when the
/// selected row is completely outside the visible area, aligning it to the top.
/// Empty glyph IDs select the source group's base; nil cancels the request.
- (void)selectGlyphIDsAfterNextReload:(nullable NSArray<NSNumber *> *)glyphIDs
                            textRange:(NSRange)textRange
                               scroll:(GAPendingSelectionScroll)scroll;
/// Appends text with an optional selection run, prepares the requested glyph
/// selection and requests analysis without changing focus. Returns NO for an
/// empty or rejected edit. Empty glyph IDs request the source group's base.
- (BOOL)appendInputString:(NSString *)string
               selection:(nullable GAGlyphSelection *)selection
       selectingGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
              actionName:(NSString *)actionName;
/// Returns the custom field editor when \c control is the active input, so
/// the window can keep line breaks as marked U+23CE characters.
- (nullable NSTextView *)fieldEditorForControl:(id _Nullable)control;
- (void)focusInput;
/// Return focus to the glyph list or to the window when the sidebar is hidden.
- (void)focusGlyphList;
/// A second presentation of the same rows and selection, hosted in the detail pane.
@property (nonatomic, strong, readonly) NSScrollView *glyphGalleryView;
- (void)revealGlyphListSelection;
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
- (void)restoreInputSelection:(NSRange)selection;
- (void)setGlyphListDimmed:(BOOL)dimmed;

@end

NS_ASSUME_NONNULL_END
