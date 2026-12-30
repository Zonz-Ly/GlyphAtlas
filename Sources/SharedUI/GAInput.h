#import <AppKit/AppKit.h>

// AppKit input controls, retained native editors and separator display conversion.

NS_ASSUME_NONNULL_BEGIN

/// Private input attribute for the original character of a history entry.
FOUNDATION_EXPORT NSString *const GANavigationSourceIDAttributeName;

/// Object is the original NSEvent. One application-wide mouse monitor posts
/// blank-area left-mouse-down events while editing is active.
FOUNDATION_EXPORT NSNotificationName const GAInputBlankClickNotification;
FOUNDATION_EXPORT NSString *const GASavedTextsKey;

/// The active editor replaces its selection. Outside it, each window appends
/// through its regular text paste path.
@protocol GAInputPasteTarget <NSObject>
- (void)pasteInputText:(NSString *)text;
@end

typedef NS_ENUM(NSInteger, GAInputPasteMode) {
    GAInputPasteNormal,
    GAInputPasteWithoutLineBreaks,
};
FOUNDATION_EXPORT BOOL GACanPasteInputText(NSPasteboard *board, GAInputPasteMode mode);
FOUNDATION_EXPORT void GAPasteInputText(NSPasteboard *board, GAInputPasteMode mode, id<GAInputPasteTarget> target);

@class GAGlyphInputEditor;
@protocol GASavedTextTarget <NSObject>
@property (nonatomic, readonly) BOOL canAcceptInputText;
@property (nonatomic, readonly) GAGlyphInputEditor *inputEditor;
/// Application commands read committed text even while the field is composing.
@property (nonatomic, readonly) NSString *inputText;
/// Returns NO if the active field cannot take focus.
- (BOOL)applyInputText:(NSString *)text append:(BOOL)append;
@end

FOUNDATION_EXPORT NSString *GAInputPlaceholder(void);

/// Let AppKit validate and end field editing outside the clicked window.
FOUNDATION_EXPORT BOOL GAEndInputEditingOutsideWindow(NSWindow *window);

/// Native numeric control with editing-lifetime hooks.
@interface GAInputTextField : NSTextField
@end

@interface GASearchField : NSSearchField
+ (instancetype)sidebarInputWithDelegate:(id<NSSearchFieldDelegate>)delegate;
@end
@interface GAGlyphInputField : NSTextField
+ (instancetype)toolbarInputWithDelegate:(id<NSTextFieldDelegate>)delegate;
- (void)limitWidthTo:(CGFloat)width;
@end
/// Both the input editor and the multi-character preview require TextKit 2.
@interface GATextKit2View : NSTextView
- (instancetype)initWithTextKit2;
@end

@interface GAGlyphInputEditor : GATextKit2View <GAInputPasteTarget>
/// Let the input method handle commands until its marked text is resolved.
- (BOOL)handleInputCommand:(SEL)command finish:(void (^)(BOOL cancelled))finish;
/// The field before the first marked edit, including replaced text and glyph attributes.
@property (nonatomic, readonly) NSAttributedString *committedFieldText;
@property (nonatomic, readonly) NSRange committedSelection;
/// Start a new append at the end without disturbing an existing editing selection.
- (BOOL)focusField:(NSTextField *)field appending:(BOOL)append;
/// Apply a command to the active field only if it can take focus.
- (BOOL)applyText:(NSString *)text toField:(NSTextField *)field append:(BOOL)append;
/// Keep an explicit replacement or append separate from surrounding typing.
- (void)insertTextAsSeparateEdit:(NSString *)text append:(BOOL)append;
- (void)setSourceID:(NSNumber *)sourceID range:(NSRange)range;
- (void)clearSourceIDs;
- (void)saveSourceIDsForNextEdit;
@property (nonatomic, weak, nullable) NSUndoManager *inputUndoManager;
@property (nonatomic, readonly) BOOL isReplayingInput;
@property (nonatomic, readonly) BOOL checkingInputChange;
/// Restore history IDs only if another edit arrives before publication.
@property (nonatomic, copy, nullable) void (^beforeReplacingReplayedText)(void);
/// Restore the displayed source mapping before any analysis retry.
@property (nonatomic, copy, nullable) dispatch_block_t discardMarkedEditsOnCancel;
/// One retry for a result discarded during this composition, only if cancellation restores the input.
@property (nonatomic, copy, nullable) dispatch_block_t retryAnalysisOnCancel;
/// One completed native insertion, cleared when the pending selection changes.
@property (nonatomic) NSRange inputCommitRange;
@end

FOUNDATION_EXPORT NSString *const GALineBreakAttributeName;
/// Returns the visible symbol for a separator, or 0 for ordinary text.
FOUNDATION_EXPORT unichar GAInputSeparatorMarker(unichar separator);
FOUNDATION_EXPORT NSString *GANormalizeInputLineBreaks(NSString *string);
NS_INLINE NSDictionary<NSAttributedStringKey, id> *GAInputTextAttributes(NSFont *font) {
    return @{NSFontAttributeName: font, NSForegroundColorAttributeName: NSColor.controlTextColor};
}

NS_INLINE void GAPrepareInputEditor(NSTextView *editor, NSFont *font) {
    editor.richText = NO;
    editor.usesFontPanel = NO;
    editor.typingAttributes = GAInputTextAttributes(font);
}

NS_INLINE NSRange GAClampedInputSelection(NSRange selection, NSUInteger length) {
    NSUInteger start = MIN(selection.location, length);
    return NSMakeRange(start, MIN(selection.length, length - start));
}

/// Preserve each separator one-for-one so existing model ranges stay valid.
FOUNDATION_EXPORT NSAttributedString *
GAFieldTextFromString(NSString *string, NSDictionary<NSAttributedStringKey, id> *attributes);

/// Both editing and analysis need the original text and glyph selections.
/// Only editing needs navigation IDs. Styling belongs to the field.
FOUNDATION_EXPORT NSMutableAttributedString *
GAModelTextFromFieldText(NSAttributedString *fieldText, BOOL includeSourceIDs);
FOUNDATION_EXPORT NSMutableAttributedString *
GAFieldTextFromModelText(NSAttributedString *modelText, NSFont *font);
FOUNDATION_EXPORT NSString *GAModelStringFromFieldText(NSAttributedString *fieldText);
/// Detached cells display the same glyphs and line breaks without history run boundaries.
FOUNDATION_EXPORT NSMutableAttributedString *
GANormalizedSidebarInput(NSAttributedString *source, NSFont *font, BOOL includeSourceIDs);
NS_ASSUME_NONNULL_END
