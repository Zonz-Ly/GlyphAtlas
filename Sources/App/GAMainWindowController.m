#import "GAMainWindowController.h"
#import "Views/GAScrollSupport.h"
#import "GAGlyphNavigation.h"
#import "Views/GADetailViewController.h"
#import "Views/GASidebarViewController.h"
#import "Font/GAFontEngine.h"
#import "Font/GATextQueryModel.h"
#import "Font/GAGlyphInput.h"
#import "Font/GAUnicode.h"
#import "Font/GAFontResource.h"
#import "Font/GAFontBatch.h"
#import "GAFontDropWindow.h"
#import "Views/GAVariationViewController.h"
#import "Views/GABackToolbarHostView.h"
#import "Views/GAAppKit.h"
#import "Views/GAInput.h"
#import "Views/GAMultiGlyphView.h"
#import "Views/GAGlyphHitMapping.h"
#import "Views/GAGlyphList.h"
#import "Views/GAGlyphInteraction.h"
#import "Views/GAGlyphGalleryView.h"
#import "Views/GAGlyphChoicesController.h"
#import "Views/GABoundingBoxView.h"
#import "Font/GAFontFeatures.h"
#import <CoreText/CoreText.h>
#import <math.h>

static NSString *const GAOpeningSettingsKey = @"GAOpeningSettings";
static NSToolbarItemIdentifier const GAFontNameItem = @"GAFontName";
static NSToolbarItemIdentifier const GATextInputItem = @"GATextInput";
static NSToolbarItemIdentifier const GAVariationItem = @"GAVariation";
static NSToolbarItemIdentifier const GABackItem = @"GABack";
static const CGFloat GAMacOS26SidebarInputTopOffset = -8;
/// Initial motion outside either endpoint, relative to finger motion.
static const CGFloat GAGlyphGalleryOverscrollFactor = 0.10;
static const CGFloat GAGlyphChoicesWindowHeightFraction = 0.80;

static NSEventModifierFlags GAGestureModifierFlags(NSGestureRecognizer *gesture) {
    if (@available(macOS 26.0, *)) return gesture.modifierFlags;
    return NSEvent.modifierFlags;
}

static CGFloat GAGlyphGalleryElasticPosition(CGFloat position, CGFloat height, BOOL undoResistance) {
    CGFloat edge = MIN(height, MAX(0, position));
    CGFloat offset = position - edge;
    CGFloat scale = height * GAGlyphGalleryOverscrollFactor;
    return edge + (undoResistance ? height * sinh(offset / scale) : scale * asinh(offset / height));
}

static BOOL GAResponderIsInView(NSResponder *responder, NSView *view) {
    return view && [responder isKindOfClass:NSView.class] && [(NSView *)responder isDescendantOf:view];
}

static NSUInteger GAIndexOfToolbarItem(NSToolbar *toolbar, NSToolbarItemIdentifier identifier) {
    return [toolbar.items indexOfObjectPassingTest:^BOOL(NSToolbarItem *item, NSUInteger index, BOOL *stop) {
        (void)index; (void)stop;
        return [item.itemIdentifier isEqualToString:identifier];
    }];
}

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
        [host addSubview:field];
        [NSLayoutConstraint activateConstraints:@[
            [field.leadingAnchor constraintEqualToAnchor:host.leadingAnchor],
            [field.trailingAnchor constraintEqualToAnchor:host.trailingAnchor],
            [field.topAnchor constraintEqualToAnchor:host.topAnchor],
            [field.bottomAnchor constraintEqualToAnchor:host.bottomAnchor],
        ]];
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

#pragma mark - Font title

@interface GAFontTitleField : NSTextField
@end

@implementation GAFontTitleField

- (void)mouseDown:(NSEvent *)event {
    if (event.clickCount == 2) {
        [self.window performZoom:self];
        return;
    }
    [super mouseDown:event];
}

@end

#pragma mark - Drop window

/// Observe completed touches alongside native control clicks, yielding to
/// presses, scrolling and pinching without delaying the controls' actions.
@interface GATouchClickObserver : NSClickGestureRecognizer
@property (nonatomic, copy, nullable) dispatch_block_t onClick;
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

@interface GADropWindow : GAFontDropWindow
@property (nonatomic, copy, nullable) void (^onPrimaryClick)(NSView *hitView);
@property (nonatomic, copy, nullable) BOOL (^onGlyphKey)(NSEvent *event);
@property (nonatomic, copy, nullable) BOOL (^glyphDoubleClickHitTest)(NSPoint point);
@property (nonatomic, readonly) BOOL lastMouseDownWasGlyphDoubleClick;
@end

@implementation GADropWindow

- (void)setFrame:(NSRect)frame display:(BOOL)display {
    NSUInteger groups = GAToolbarGroupCount(NSWidth(frame));
    if (groups != GAToolbarGroupCount(NSWidth(self.frame))) GAUpdateToolbarGrouping(self, groups);
    [super setFrame:frame display:display];
}

- (nullable NSView *)viewAtWindowPoint:(NSPoint)point {
    NSView *root = self.contentView.superview;
    NSPoint rootPoint = [root convertPoint:point fromView:nil];
    NSView *hit = [root hitTest:[root convertPoint:rootPoint toView:root.superview]];
    NSUInteger index = GAIndexOfToolbarItem(self.toolbar, GABackItem);
    if (hit && index != NSNotFound) {
        NSView *back = self.toolbar.items[index].view;
        if (back.window == self && [back isDescendantOf:hit]) {
            // Some systems stop at a toolbar ancestor instead of its item view.
            NSPoint backPoint = [back convertPoint:point fromView:nil];
            NSView *backHit = [back hitTest:[back convertPoint:backPoint toView:back.superview]];
            if (backHit) return backHit;
        }
    }
    return hit;
}

- (void)sendEvent:(NSEvent *)event {
    if (GAEventIsContextClick(event)) {
        NSView *hit = [self viewAtWindowPoint:event.locationInWindow];
        for (NSView *view = hit; view; view = view.superview) {
            if ([view isKindOfClass:GABackToolbarHostView.class]) {
                [view rightMouseDown:event];
                return;
            }
        }
    }
    if (event.type == NSEventTypeKeyDown) {
        if (self.onGlyphKey && self.onGlyphKey(event)) return;
    } else if (event.type == NSEventTypeLeftMouseDown) {
        // Capture the original hit before input callbacks, reflow or navigation.
        // Keep it through mouse-up; the next primary click replaces it.
        _lastMouseDownWasGlyphDoubleClick = event.clickCount == 2 &&
            self.glyphDoubleClickHitTest && self.glyphDoubleClickHitTest(event.locationInWindow);
        void (^handleClick)(NSView *) = self.onPrimaryClick;
        if (handleClick) {
            NSView *hit = [self viewAtWindowPoint:event.locationInWindow];
            if (hit && !GAViewOwnsPrimaryClick(hit)) handleClick(hit);
        }
    }
    [super sendEvent:event];
}

@end

#pragma mark - Main window

typedef NS_ENUM(NSUInteger, GAAnalysisReason) {
    GAAnalysisRefresh,
    GAAnalysisInput,
};

typedef NS_ENUM(NSUInteger, GANavigationAvailability) {
    GANavigationUnavailable,
    GANavigationPending,
    GANavigationReady,
};

@interface GAPendingNavigation : NSObject
@property (nonatomic) BOOL opensSingleGlyph;
@property (nonatomic, strong, nullable) GAGlyphNavigationStep *previousStep;
@property (nonatomic, strong, nullable) GAGlyphNavigationStep *selectionBeforeInput;
@end
@implementation GAPendingNavigation
@end

@class GAGlyphResolutionContext;
/// A pending layout lookup or an accepted command owns these source coordinates.
@interface GAGlyphTarget : NSObject
@property (nonatomic, strong) GAInputSourceAnchor *source;
@property (nonatomic, strong) GAInputSourceAnchor *leadingSource;
/// Departure for a pending layout hit or an automatic selection.
@property (nonatomic, strong) GAGlyphTarget *navigationOrigin;
/// Navigation keeps its own source anchor even when an edit result is invalid.
@property (nonatomic, strong) GAGlyphNavigationStep *navigationStep;
@property (nonatomic, copy) NSArray<NSNumber *> *glyphIDs;
@property (nonatomic, copy) NSArray<NSNumber *> *leadingGlyphIDs;
@property (nonatomic, strong) GAGlyphIdentity *identity;
@property (nonatomic) BOOL layoutSelection;
@property (nonatomic) GAGlyphMatch match;
@property (nonatomic) BOOL inputSelection;
@property (nonatomic) NSUInteger layoutGeneration;
@property (nonatomic, strong) GAGlyphResolutionContext *context;
@property (nonatomic, strong) NSProgress *lookup;
@property (nonatomic, strong) GAGlyphListRow *row;
@property (nonatomic, strong) GAGlyphResolution *resolution;
@property (nonatomic, strong) GAInputSourceAnchor *editSource;
@property (nonatomic) BOOL doubleClick;
@property (nonatomic) BOOL selectionApplied;
/// The inspection owns this pending selection even if navigation clears its completion.
@property (nonatomic) BOOL glyphPopoverSelection;
@property (nonatomic, strong) NSMutableArray<NSEvent *> *candidateNavigationEvents;
@property (nonatomic, copy) void (^completion)(NSArray<NSEvent *> *);
@end
@implementation GAGlyphTarget
@end

typedef NS_ENUM(NSInteger, GAGlyphOperationKind) {
    GAGlyphOperationDelete,
    GAGlyphOperationActivate,
    GAGlyphOperationAppend,
    GAGlyphOperationHistory,
    GAGlyphOperationRecordNavigation,
};
/// One physical press may enqueue several deletes before the first scan completes.
@interface GAGlyphDeletion : NSObject
@property (nonatomic) BOOL forward;
@property (nonatomic) NSUInteger selectionRevision;
@property (nonatomic) NSUInteger boundary;
- (BOOL)allowsRange:(NSRange)range;
@end
@implementation GAGlyphDeletion
- (BOOL)allowsRange:(NSRange)range {
    if (_boundary == NSNotFound) return YES;
    return _forward ? range.location >= _boundary : NSMaxRange(range) <= _boundary;
}
@end

/// Writes, history commands and their departure records; native selection stays immediate.
@interface GAGlyphOperation : NSObject
@property (nonatomic) GAGlyphOperationKind kind;
@property (nonatomic, strong) GAGlyphTarget *target;
/// Selection before this edit; an explicit candidate payload may have a different source.
@property (nonatomic, strong) GAGlyphTarget *selection;
@property (nonatomic, strong) GAGlyphTarget *result;
@property (nonatomic, strong) GAGlyphVariant *variant;
@property (nonatomic, copy) NSArray<NSEvent *> *candidateNavigationEvents;
@property (nonatomic, strong) GAInputSourceAnchor *candidateSource;
@property (nonatomic, strong) GAAllGlyphEntry *entry;
@property (nonatomic, copy) NSString *pastedText;
@property (nonatomic) BOOL insert;
@property (nonatomic, strong) GAGlyphDeletion *deletion;
@property (nonatomic) BOOL applied;
@property (nonatomic) NSUInteger selectionRevision;
@property (nonatomic, copy) dispatch_block_t historyNavigation;
@property (nonatomic, strong) GAGlyphNavigationStep *departure;
@end
@implementation GAGlyphOperation
@end

/// Immutable inputs shared by preview-hit and history resolution.
@interface GAGlyphResolutionContext : NSObject
@property (nonatomic, strong, readonly) GAFontDocument *document;
@property (nonatomic, strong, readonly) GAScanDisplaySnapshot *snapshot;
@property (nonatomic, readonly) BOOL vertical;
@property (nonatomic, readonly) NSWritingDirection direction;
@property (nonatomic, copy, readonly) NSString *language;
@property (nonatomic, copy, readonly) NSArray *features;
- (instancetype)initWithDocument:(GAFontDocument *)document snapshot:(GAScanDisplaySnapshot *)snapshot
                       vertical:(BOOL)vertical direction:(NSWritingDirection)direction
                       language:(NSString *)language features:(NSArray *)features;
- (BOOL)matchesContext:(GAGlyphResolutionContext *)other;
- (GAGlyphResolution *)resolveGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
                            identity:(GAGlyphIdentity *)identity range:(NSRange)range
                           cancelled:(BOOL (^)(void))cancelled;
@end

@implementation GAGlyphResolutionContext
- (instancetype)initWithDocument:(GAFontDocument *)document snapshot:(GAScanDisplaySnapshot *)snapshot
                       vertical:(BOOL)vertical direction:(NSWritingDirection)direction
                       language:(NSString *)language features:(NSArray *)features {
    self = [super init];
    if (self) {
        _document = document;
        _snapshot = snapshot;
        _vertical = vertical;
        _direction = direction;
        _language = [language copy];
        _features = [features copy];
    }
    return self;
}

- (BOOL)matchesContext:(GAGlyphResolutionContext *)other {
    return other && self.document == other.document && self.snapshot == other.snapshot &&
        self.vertical == other.vertical && self.direction == other.direction &&
        [self.language isEqualToString:other.language] && [self.features isEqualToArray:other.features];
}

- (GAGlyphResolution *)resolveGlyphIDs:(NSArray<NSNumber *> *)glyphIDs
                            identity:(GAGlyphIdentity *)identity range:(NSRange)range
                           cancelled:(BOOL (^)(void))cancelled {
    return [self.document resolveGlyphIDs:glyphIDs matchingIdentity:identity textRange:range
        text:self.snapshot.text selections:self.snapshot.selections groups:self.snapshot.display
        vertical:self.vertical featureSettings:self.features baseWritingDirection:self.direction
        languageTag:self.language cancelled:cancelled];
}
@end

/// A completed lookup in the current input/layout context; nil means unavailable.
@interface GAHistoryGlyphResolution : NSObject
@property (nonatomic, strong, nullable) GAGlyphResolution *resolution;
@end
@implementation GAHistoryGlyphResolution
@end

/// A duplicate installs its own document and query model. Keep only the state
/// needed until its first rows are published, never the originating window.
@interface GADuplicateViewState : NSObject
@property (nonatomic, strong) GAFontFeatures *features;
@property (nonatomic, copy) NSString *filterTag;
@property (nonatomic, copy) NSIndexSet *filterOutputs;
@property (nonatomic, copy) NSDictionary *sidebarAnchor;
@property (nonatomic) NSPoint previewOrigin;
@property (nonatomic) NSRange inputSelection;
@property (nonatomic) GAViewMode mode;
@end
@implementation GADuplicateViewState
@end

@interface GAMainWindowController () <NSWindowDelegate, NSToolbarDelegate, NSPopoverDelegate, NSMenuDelegate, NSGestureRecognizerDelegate>
// Window components and toolbar
@property (nonatomic) BOOL didFocusInitialField;
@property (nonatomic) BOOL opensFullScreen;
@property (nonatomic) NSSize windowedSize;
@property (nonatomic, strong) NSSplitViewController *splitViewController;
@property (nonatomic, strong) NSSplitViewItem *sidebarItem;
@property (nonatomic) CGFloat sidebarExpandedWidth;
@property (nonatomic, strong) NSLayoutConstraint *toolbarInputWidthLimit;
@property (nonatomic) BOOL sidebarTransitionInProgress;
@property (nonatomic) BOOL sidebarTransitionHides;
@property (nonatomic, strong) GASidebarViewController *sidebarViewController;
@property (nonatomic, strong) GADetailViewController *detailViewController;
@property (nonatomic, strong, nullable) GAFontDocument *fontDocument;
@property (nonatomic, strong) NSTextField *titleFontNameField;
@property (nonatomic, strong) NSStackView *fontTitleView;
@property (nonatomic, copy) NSArray<NSLayoutConstraint *> *pinnedSidebarTitleConstraints;
@property (nonatomic, strong) NSButton *variationButton;
@property (nonatomic, strong) NSPopover *variationPopover;
@property (nonatomic) CGFloat attachedVariationWindowHeight;
// Font construction
@property (nonatomic, strong, nullable) GAFontResource *fontResource;
@property (nonatomic, copy) NSDictionary<NSNumber *, NSNumber *> *variationCoordinates;
@property (nonatomic) NSUInteger fontLoadGeneration;
@property (nonatomic) NSUInteger installedFontGeneration;
@property (nonatomic, copy, nullable) dispatch_block_t pendingFontInstallation;
@property (nonatomic, strong, nullable) GAGlyphLayoutRun *openingGlyphHit;
@property (nonatomic, strong, nullable) GADuplicateViewState *duplicateState;
// Queues
@property (nonatomic, strong) dispatch_queue_t fontQueue;
@property (nonatomic, strong) dispatch_queue_t analysisQueue;
// All-glyph filtering
@property (nonatomic, strong) dispatch_queue_t glyphFilterQueue;
@property (nonatomic, strong, nullable) NSProgress *glyphFilterRequest;
@property (nonatomic, copy, nullable) NSString *pendingGlyphFilterTag;
@property (nonatomic, strong, nullable) GAGlyphNavigationStep *pendingFilterNavigationStep;
@property (nonatomic, copy, readwrite, nullable) NSString *allGlyphFeatureTag;
@property (nonatomic, weak, nullable) GAFontDocument *appliedGlyphFilterDocument;
@property (nonatomic, copy, nullable) NSIndexSet *appliedGlyphFilterOutputs;
// Analysis-queue state, independent of the main-thread display document.
@property(nonatomic, strong, nullable) GATextQueryModel *queryModel;
@property (nonatomic, strong, nullable) GAFontDocument *workerFontDocument;
// Requests handed off under @synchronized (self).
@property (nonatomic, copy, nullable) NSString *pendingWorkerText;
@property (nonatomic, copy, nullable) NSArray<GAGlyphSelectionRun *> *pendingWorkerSelections;
@property (nonatomic, copy, nullable) NSArray<GAGlyphSelectionRun *> *pendingWorkerDisplaySelections;
@property (nonatomic, strong, nullable) GAFontDocument *pendingWorkerDocument;
// Main-thread snapshot publication
@property (nonatomic, strong, nullable) GAScanDisplaySnapshot *scanSnapshot;
@property (nonatomic) NSUInteger scanSnapshotGeneration;
@property (nonatomic, strong) NSMutableArray<GAGlyphOperation *> *glyphOperations;
@property (nonatomic) BOOL applyingGlyphOperation;
@property (nonatomic) BOOL presentingGlyphState;
@property (nonatomic) NSUInteger glyphSelectionRevision;
@property (nonatomic, strong) GAGlyphTarget *pendingLayoutSelection;
@property (nonatomic, strong) GAGlyphTarget *glyphEditTarget;
@property (nonatomic, strong) GAGlyphDeletion *repeatingDeletion;
// Resolution and text settings
@property (nonatomic, strong, nullable) NSProgress *historyLookup;
@property(nonatomic, strong, nullable) NSPopover *glyphPopover;
@property(nonatomic, weak, nullable) NSScrollView *glyphPopoverScrollView;
@property(nonatomic, strong, nullable) NSProgress *glyphPopoverLookup;
@property(nonatomic) NSUInteger glyphPopoverRequest;
@property(nonatomic, strong) GAGlyphLayoutRun *glyphPopoverHit;
@property(nonatomic, strong) GAAllGlyphEntry *glyphPopoverEntry;
@property(nonatomic, weak) NSView *glyphPopoverAnchorView;
@property(nonatomic) NSRect glyphPopoverAnchorRect;
@property(nonatomic) BOOL updatingGlyphPopover;
@property (nonatomic) NSTextAlignment textAlignment;
@property (nonatomic) BOOL verticalWriting;
@property(nonatomic, strong) GAFontFeatures *fontFeatures;
@property(nonatomic) BOOL underlined;
@property(nonatomic) BOOL struckThrough;
@property(nonatomic) BOOL outlined;
@property(nonatomic) NSWritingDirection baseWritingDirection;
@property(nonatomic, copy) NSString *typesettingLanguageTag;
// Glyph selection, gallery and navigation
@property (nonatomic, strong, nullable) GAGlyphVariant *lastSelectedVariant;
@property (nonatomic) BOOL glyphNavigationEnabled;
@property (nonatomic) BOOL glyphGalleryOpen;
@property (nonatomic) BOOL galleryGestureTracking;
@property (nonatomic) BOOL galleryGestureStartOpen;
@property (nonatomic) NSEventGestureAxis galleryGestureAxis;
@property (nonatomic) CGFloat galleryGesturePosition;
@property (nonatomic, strong) NSPanGestureRecognizer *galleryTouchPan;
@property (nonatomic) CGFloat galleryTouchTranslation;
@property (nonatomic, strong) GAGlyphNavigationHistory *navigation;
@property (nonatomic, strong, nullable) GAGlyphResolutionContext *historyResolutionContext;
@property (nonatomic, strong) NSMutableDictionary<NSArray *, GAHistoryGlyphResolution *> *historyResolutions;
/// A fresh filter action awaiting its navigation record, not a restored history item.
@property (nonatomic) BOOL navigationFilterChange;
@property (nonatomic, strong, nullable) NSToolbarItem *backToolbarItem;
@property (nonatomic) BOOL suppressNavigationRecording;
@property (nonatomic, strong, nullable) GAPendingNavigation *pendingNavigation;
@end

@implementation GAMainWindowController {
    _Atomic(NSUInteger) _workerGeneration;
}

static const NSSize GADefaultWindowSize = {600, 400};

- (instancetype)init {
    return [self initWithOpeningSettings:[NSUserDefaults.standardUserDefaults dictionaryForKey:GAOpeningSettingsKey]];
}

- (instancetype)initDuplicating:(GAMainWindowController *)source {
    GAFontChoice *choice = [source fontChoiceForComparison];
    if (!choice || !source.fontURL) return nil;
    GAGlyphInputEditor *editor = (GAGlyphInputEditor *)source.window.firstResponder;
    if ([editor isKindOfClass:GAGlyphInputEditor.class] && editor.hasMarkedText &&
        ![source.window makeFirstResponder:nil]) return nil;
    GADuplicateViewState *state = [GADuplicateViewState new];
    state.features = source.fontFeatures.copy;
    state.filterTag = source.allGlyphFeatureTag;
    state.filterOutputs = source.appliedGlyphFilterOutputs;
    state.mode = source.viewMode;
    state.previewOrigin = source.detailViewController.previewScrollOrigin;
    state.sidebarAnchor = [source.sidebarViewController captureScrollAnchor];
    state.inputSelection = source.sidebarViewController.inputSelectionRange;
    self = [self initWithOpeningSettings:source.currentOpeningSettings];
    if (self) {
        self.duplicateState = state;
        [self.sidebarViewController seedInputFromSidebar:source.sidebarViewController];
        [self loadChoice:choice usingInstance:YES];
    }
    return self;
}

- (instancetype)initWithOpeningSettings:(NSDictionary *)settings {
    NSRect frame = {NSZeroPoint, GADefaultWindowSize};
    GADropWindow *window = [[GADropWindow alloc] initWithContentRect:frame
                                                          styleMask:(NSWindowStyleMaskTitled |
                                                                     NSWindowStyleMaskClosable |
                                                                     NSWindowStyleMaskMiniaturizable |
                                                                     NSWindowStyleMaskResizable |
                                                                     NSWindowStyleMaskFullSizeContentView)
                                                            backing:NSBackingStoreBuffered
                                                              defer:NO];
    window.autorecalculatesKeyViewLoop = YES;
    window.restorable = NO;
    window.tabbingMode = NSWindowTabbingModeDisallowed;
    window.titleVisibility = NSWindowTitleHidden;
    window.titlebarAppearsTransparent = YES;
    window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;

    self = [super initWithWindow:window];
    if (self) {
        _navigation = [GAGlyphNavigationHistory new];
        _opensFullScreen = [settings[@"fullScreen"] boolValue];
        _viewMode = (GAViewMode)[settings[@"viewMode"] integerValue];
        _glyphGalleryOpen = [settings[@"glyphGalleryOpen"] boolValue];
        _verticalWriting = [settings[@"vertical"] boolValue];
        _textAlignment = (NSTextAlignment)[settings[@"alignment"] integerValue];
        _underlined = [settings[@"underlined"] boolValue];
        _struckThrough = [settings[@"struckThrough"] boolValue];
        _outlined = [settings[@"outlined"] boolValue];
        _baseWritingDirection = settings[@"baseWritingDirection"]
            ? [settings[@"baseWritingDirection"] integerValue] : NSWritingDirectionNatural;
        _typesettingLanguageTag = settings[@"typesettingLanguageTag"] ?: @"";
        window.delegate = self;
        [self configureInterfaceWithWindow:window];
        [self.detailViewController applyOpeningSettings:settings];
        [self.detailViewController setUnderlined:_underlined];
        [self.detailViewController setStruckThrough:_struckThrough];
        [self.detailViewController setOutlined:_outlined];
        [self.detailViewController setTextAlignment:_textAlignment];
        [self.detailViewController setWritingDirectionVertical:_verticalWriting];
        [self.detailViewController setBaseWritingDirection:_baseWritingDirection];
        [self.detailViewController setTypesettingLanguage:
            GAIdentifierForOpenTypeLanguage(_typesettingLanguageTag) ?: @""];
        [self setViewMode:_viewMode];

        __weak typeof(self) weakSelf = self;
        window.onFontDrop = ^(NSArray<NSURL *> *urls) {
            if (weakSelf.onFontDropRequest != nil) {
                weakSelf.onFontDropRequest(urls);
            }
        };

        NSRect windowFrame = window.frame;
        windowFrame.size = settings[@"windowSize"]
            ? NSSizeFromString(settings[@"windowSize"]) : GADefaultWindowSize;
        [window setFrame:windowFrame display:NO];
        CGFloat sidebarWidth = settings[@"sidebarWidth"] ? [settings[@"sidebarWidth"] doubleValue] : 200;
        [self initializeSidebarWithWidth:sidebarWidth];
        if ([settings[@"sidebarHidden"] boolValue]) [self toggleSidebar];
        [self setGlyphNavigationEnabled:[settings[@"glyphNavigation"] boolValue]];
        [window center];
    }
    return self;
}

- (void)initializeSidebarWithWidth:(CGFloat)width {
    NSWindow *window = self.window;
    [self.sidebarViewController prepareInputLayout];
    [window.contentView.superview layoutSubtreeIfNeeded];
    [self.splitViewController.splitView setPosition:width ofDividerAtIndex:0];
}

- (void)configureInterfaceWithWindow:(NSWindow *)window {
    self.fontQueue = dispatch_queue_create("com.zonz.GlyphAtlas.font", DISPATCH_QUEUE_SERIAL);
    self.analysisQueue = dispatch_queue_create("com.zonz.GlyphAtlas.analysis",
                                               DISPATCH_QUEUE_SERIAL);
    self.glyphFilterQueue = dispatch_queue_create("com.zonz.GlyphAtlas.glyphFilter", DISPATCH_QUEUE_SERIAL);

    self.sidebarViewController = [[GASidebarViewController alloc] init];
    self.detailViewController = [[GADetailViewController alloc] init];
    self.detailViewController.viewMode = _viewMode;

    NSSplitViewController *split = [[NSSplitViewController alloc] init];
    self.splitViewController = split;

    NSSplitViewItem *sidebarItem =
        [NSSplitViewItem sidebarWithViewController:self.sidebarViewController];
    sidebarItem.minimumThickness = 200;
    sidebarItem.maximumThickness = 1000;
    sidebarItem.canCollapse = NO;
    sidebarItem.collapseBehavior = NSSplitViewItemCollapseBehaviorPreferResizingSiblingsWithFixedSplitView;
    self.sidebarItem = sidebarItem;
    [split addSplitViewItem:sidebarItem];

    NSSplitViewItem *detailItem =
        [NSSplitViewItem splitViewItemWithViewController:self.detailViewController];
    if (GAUsesMacOS26Layout()) {
        if (@available(macOS 26.0, *)) detailItem.automaticallyAdjustsSafeAreaInsets = YES;
    }
    [split addSplitViewItem:detailItem];

    window.contentViewController = split;

    self.detailViewController.glyphGalleryView = self.sidebarViewController.glyphGalleryView;
    self.detailViewController.glyphGalleryView.contentView.postsFrameChangedNotifications = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(glyphGalleryGeometryDidChange:)
        name:NSViewFrameDidChangeNotification object:self.detailViewController.glyphGalleryView.contentView];

    self.titleFontNameField = [GAFontTitleField labelWithString:@""];
    self.titleFontNameField.lineBreakMode = NSLineBreakByTruncatingTail;
    self.titleFontNameField.allowsExpansionToolTips = YES;
    NSFont *titleBarFont = [NSFont titleBarFontOfSize:0];
    NSFontDescriptor *titleDescriptor = [titleBarFont.fontDescriptor
        fontDescriptorByAddingAttributes:@{
            NSFontTraitsAttribute: @{NSFontWeightTrait: @(NSFontWeightMedium)},
        }];
    self.titleFontNameField.font = [NSFont fontWithDescriptor:titleDescriptor size:0]
        ?: [NSFont systemFontOfSize:0 weight:NSFontWeightMedium];
    self.titleFontNameField.textColor = [NSColor windowFrameTextColor];

    self.variationButton = [NSButton buttonWithImage:
        [NSImage imageWithSystemSymbolName:@"slider.horizontal.3" accessibilityDescription:nil]
                                             target:self action:@selector(showVariations:)];
    self.variationButton.bordered = NO;
    self.variationButton.accessibilityLabel = NSLocalizedString(@"Variable", @"Variable font controls");
    self.fontTitleView = [NSStackView stackViewWithViews:@[self.variationButton, self.titleFontNameField]];
    self.fontTitleView.spacing = 0;
    [self.fontTitleView setCustomSpacing:5 afterView:self.variationButton];
    self.variationButton.hidden = YES;
    [self.titleFontNameField setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                                     forOrientation:NSLayoutConstraintOrientationHorizontal];

    // AppKit synchronizes item changes between toolbars with the same identifier.
    NSString *toolbarIdentifier = [@"GATitleToolbar." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:toolbarIdentifier];
    toolbar.delegate = self;
    toolbar.displayMode = NSToolbarDisplayModeIconOnly;
    if (@available(macOS 15.0, *)) toolbar.allowsDisplayModeCustomization = NO;
    window.toolbar = toolbar;
    window.toolbarStyle = GAUsesMacOS26Layout()
        ? NSWindowToolbarStyleUnified : NSWindowToolbarStyleUnifiedCompact;
    if (@available(macOS 26.0, *)) {
        [self.sidebarViewController enableScrollEdgeEffectForSplitViewItem:sidebarItem];
    }
    [self updateSidebarAccessoryTopInsetForHiddenSidebar:NO];

    __weak typeof(self) weakSelf = self;
    ((GADropWindow *)window).onGlyphKey = ^BOOL(NSEvent *event) {
        return [weakSelf handleGlyphKeyEvent:event];
    };
    void (^primaryClick)(NSView *) = ^(NSView *hit) {
        [weakSelf handlePrimaryClick:hit];
        [weakSelf closeGalleryNamePopoverOutsideView:hit];
    };
    ((GADropWindow *)window).onPrimaryClick = primaryClick;
    self.detailViewController.onPrimaryClick = self.detailViewController.boundingBoxView.onPrimaryClick = primaryClick;
    GATouchClickObserver *click = [[GATouchClickObserver alloc] initWithTarget:self action:@selector(handleTouchClick:)];
    click.buttonMask = 0;
    click.allowedTouchTypes = NSTouchTypeMaskDirect;
    click.delegate = self;
    [window.contentView.superview addGestureRecognizer:click];
    self.galleryTouchPan = [[NSPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleGlyphGalleryTouchPan:)];
    self.galleryTouchPan.buttonMask = 0;
    self.galleryTouchPan.allowedTouchTypes = NSTouchTypeMaskDirect;
    if (@available(macOS 27.0, *))
        self.galleryTouchPan.maximumNumberOfTouches = 0;
    self.galleryTouchPan.delegate = self;
    [self.detailViewController.view addGestureRecognizer:self.galleryTouchPan];
    ((GADropWindow *)window).glyphDoubleClickHitTest = ^BOOL(NSPoint point) {
        return [weakSelf.detailViewController containsAllGlyphAtWindowPoint:point];
    };
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(handleInputBlankClick:)
                                              name:GAInputBlankClickNotification object:nil];
    self.detailViewController.onGalleryScroll = ^BOOL(NSEvent *event) {
        return [weakSelf handleGlyphGalleryScroll:event];
    };
    self.sidebarViewController.onTextChanged = ^{
        GAMainWindowController *controller = weakSelf;
        controller.duplicateState.sidebarAnchor = nil;
        if (!controller.applyingGlyphOperation &&
            controller.sidebarViewController.pendingInputSelectionRange.location != NSNotFound) {
            controller.glyphEditTarget = nil;
            [controller discardPendingGlyphSelection];
            controller.glyphSelectionRevision++;
        }
        [controller scheduleAnalysisForReason:GAAnalysisInput];
    };
    self.sidebarViewController.onInputUndoRedo = ^{
        GAMainWindowController *controller = weakSelf;
        [controller cancelLayoutNavigation];
        [controller cancelGlyphOperations];
        [controller scheduleAnalysisForReason:GAAnalysisRefresh];
    };
    self.sidebarViewController.onEditAfterReplay = ^{
        GAMainWindowController *controller = weakSelf;
        [controller updateNavigationSourcesForText:controller.inputText rebindOnly:YES];
    };
    self.sidebarViewController.onWillSelectGlyph = ^(BOOL changed) {
        GAMainWindowController *controller = weakSelf;
        if (!controller.applyingGlyphOperation && !controller.presentingGlyphState &&
            !controller.suppressNavigationRecording) {
            [controller cancelLayoutNavigationPreservingGlyphEdits:YES];
            [controller discardPendingGlyphSelection];
            controller.glyphEditTarget = nil;
            controller.glyphSelectionRevision++;
        }
        if (changed) [controller recordNavigation];
    };
    self.sidebarViewController.onDeleteRequested = ^(GACharacterGroup *group, GAGlyphVariant *variant, NSEvent *event) {
        GAMainWindowController *controller = weakSelf;
        BOOL hasChoice = group && variant && !event.isARepeat;
        if (hasChoice) [controller.sidebarViewController selectGlyphIdentity:variant.glyphIdentity
            textRange:GAExactGlyphSourceRange(variant, group)];
        [controller requestGlyphDeletionForEvent:event];
        // Finish a ready candidate's delete in its key event, before the next key can reuse that row.
        if (hasChoice && controller.glyphPopover) [controller drainGlyphOperations];
    };
    self.sidebarViewController.onSelectedGlyphActivationRequested = ^(BOOL insert) {
        [weakSelf requestGlyphActivationInserting:insert];
    };
    self.sidebarViewController.onSelectionChanged = ^(GAGlyphVariant *variant, BOOL quickReveal) {
        GAMainWindowController *controller = weakSelf;
        controller.navigationFilterChange = NO;
        [controller updateSelectedVariant:variant];
        [controller updateGlyphGallery];
        [controller revealGlyphForVariant:variant quick:quickReveal];
        if (!controller.pendingNavigation) [controller updateNavigationButton];
    };
    self.sidebarViewController.onSelectedVariantUpdated = ^(GAGlyphVariant *variant) {
        [weakSelf updateSelectedVariant:variant];
    };
    self.sidebarViewController.onGlyphActivated = ^(GACharacterGroup *group,
                                                     GAGlyphVariant *variant, BOOL insert) {
        [weakSelf editGlyphVariant:variant inGroup:group insert:insert];
    };
    self.detailViewController.onDismissGlyphPopover = ^{ [weakSelf closeGlyphPopover]; };
    self.detailViewController.onAllGlyphPressed = ^(GAAllGlyphEntry *entry, NSRect rect, NSView *view) {
        [weakSelf showGlyphInformationForEntry:entry rect:rect inView:view];
    };
    self.detailViewController.onMultiGlyphPressed = ^(GAGlyphLayoutRun *hit, NSRect rect, NSView *view) {
        [weakSelf showGlyphChoicesForHit:hit rect:rect inView:view];
    };
    for (NSNotificationName name in @[GAGlyphPreviewWillScrollNotification,
            NSScrollViewWillStartLiveScrollNotification, NSViewBoundsDidChangeNotification,
            NSViewFrameDidChangeNotification, NSMenuDidBeginTrackingNotification]) {
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(glyphPreviewGeometryChanged:)
                                                  name:name object:nil];
    }
    self.detailViewController.onAllGlyphDoubleClick = ^(GAAllGlyphEntry *entry) {
        [weakSelf appendAllGlyphEntry:entry];
    };
    self.detailViewController.onGlyphSelected = ^(GAGlyphLayoutRun *hit, BOOL doubleClick) {
        [weakSelf selectLayoutGlyphHit:hit doubleClick:doubleClick completion:nil];
    };
}

#pragma mark - Input

- (BOOL)canUseSavedText { return self.fontURL != nil; }

- (NSString *)inputText {
    return self.sidebarViewController.text;
}

- (void)replaceInputText:(NSString *)text {
    if (!GAEndInputEditingOutsideWindow(self.window)) return;
    [self.window makeKeyAndOrderFront:nil];
    [self.sidebarViewController replaceInputText:text];
}

#pragma mark - View actions

- (void)updateSelectedVariant:(GAGlyphVariant *)variant {
    if (variant && self.glyphNavigationEnabled)
        [self.sidebarViewController sourceIDsForDisplayedRange:self.sidebarViewController.selectedGlyphTextRange];
    if (self.lastSelectedVariant == variant) return;
    self.lastSelectedVariant = variant;
    [self.detailViewController setVariant:variant];
}

- (void)revealGlyphForVariant:(GAGlyphVariant *)variant {
    [self revealGlyphForVariant:variant quick:NO];
}

- (void)revealGlyphForVariant:(GAGlyphVariant *)variant quick:(BOOL)quick {
    if (self.viewMode != GAViewModeAllGlyphs) return;
    if (self.presentingGlyphState && self.duplicateState.sidebarAnchor && self.duplicateState.mode == self.viewMode) return;
    NSNumber *glyphID = self.navigation.restoredStep.mode == GAViewModeAllGlyphs
        ? self.navigation.restoredStep.glyphIDs.firstObject : nil;
    glyphID = glyphID ?: variant.glyphIDs.firstObject;
    if (glyphID) [self.detailViewController revealAllGlyphID:glyphID quick:quick];
}

- (void)setViewMode:(GAViewMode)viewMode {
    [self closeGlyphPopover];
    // Record before changing mode: a glyph jump saves its selected glyph in the old view.
    [self cancelPendingNavigation];
    if (_viewMode != viewMode) [self recordNavigation];
    _viewMode = viewMode;
    self.detailViewController.viewMode = viewMode;
    [self updateGlyphGallery];
    [self revealGlyphForVariant:self.lastSelectedVariant];
    if (!self.suppressNavigationRecording)
        [self.navigation finishAtStep:[self currentNavigationStep]];
    [self updateNavigationButton];
    [self refreshPendingGlyphNavigationOrigin];
}

#pragma mark - All-glyph filtering

- (NSArray<NSString *> *)allGlyphFeatureTags {
    return self.fontDocument.glyphFeatureTags ?: @[];
}

- (BOOL)glyphFilterMatchesTag:(NSString *)tag {
    return (tag == self.allGlyphFeatureTag || [tag isEqualToString:self.allGlyphFeatureTag]) &&
        (!tag || self.appliedGlyphFilterDocument == self.fontDocument);
}

- (void)cancelGlyphFilterRequest {
    BOOL navigation = self.pendingFilterNavigationStep != nil;
    [self.glyphFilterRequest cancel];
    self.glyphFilterRequest = nil;
    self.pendingGlyphFilterTag = nil;
    self.pendingFilterNavigationStep = nil;
    if (navigation) [self scheduleGlyphOperations];
}

- (void)loadGlyphFilter:(NSString *)tag completion:(void (^)(NSString *, NSIndexSet *))completion {
    [self cancelGlyphFilterRequest];
    if (!tag) {
        completion(nil, nil);
        return;
    }
    self.pendingGlyphFilterTag = tag;
    GAFontDocument *document = self.fontDocument;
    NSProgress *request = [NSProgress discreteProgressWithTotalUnitCount:1];
    self.glyphFilterRequest = request;
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.glyphFilterQueue, ^{
        NSIndexSet *outputs = [document glyphOutputsForFeatureTag:tag
                                                       cancelled:^BOOL { return request.cancelled; }];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || request.cancelled || self.glyphFilterRequest != request ||
                self.fontDocument != document) return;
            if (!outputs && self.pendingFilterNavigationStep &&
                self.glyphOperations.firstObject.kind == GAGlyphOperationHistory)
                self.glyphOperations.firstObject.historyNavigation = nil;
            [self cancelGlyphFilterRequest];
            // Retain the current grid if this font's query cannot provide a result.
            if (!outputs && (!self.allGlyphFeatureTag || self.appliedGlyphFilterDocument == document))
                return;
            completion(outputs ? tag : nil, outputs);
        });
    });
}

- (void)applyGlyphFilter:(NSString *)tag outputs:(NSIndexSet *)outputs {
    [self closeGlyphPopover];
    self.allGlyphFeatureTag = tag;
    self.appliedGlyphFilterDocument = tag ? self.fontDocument : nil;
    self.appliedGlyphFilterOutputs = outputs;
    [self.detailViewController setAllGlyphVisibleIDs:outputs];
}

- (void)filterAllGlyphsByFeature:(NSString *)tag {
    [self filterAllGlyphsByFeature:tag recordingNavigation:YES];
}

- (void)filterAllGlyphsByFeature:(NSString *)tag recordingNavigation:(BOOL)recording {
    [self cancelLayoutNavigation];
    __weak typeof(self) weakSelf = self;
    [self loadGlyphFilter:tag completion:^(NSString *appliedTag, NSIndexSet *outputs) {
        GAMainWindowController *controller = weakSelf;
        if (!controller) return;
        BOOL changed = recording && controller.glyphNavigationEnabled &&
            controller.viewMode == GAViewModeAllGlyphs &&
            ![controller glyphFilterMatchesTag:appliedTag];
        if (changed) [controller recordNavigationStep:nil];
        [controller applyGlyphFilter:appliedTag outputs:outputs];
        if (changed) {
            controller.navigationFilterChange = YES;
            // If input is still being analyzed, its old origin was just saved.
            // Its next departure is now this newly displayed filter position.
            if (controller.pendingNavigation.selectionBeforeInput)
                controller.pendingNavigation.previousStep = [controller currentNavigationStep];
        }
        [controller revealGlyphForVariant:controller.lastSelectedVariant];
        [controller updateNavigationButton];
        [controller refreshPendingGlyphNavigationOrigin];
    }];
}

#pragma mark - Preview selection

- (void)bindGlyphTarget:(GAGlyphTarget *)target source:(NSRange)source
    glyphIDs:(NSArray<NSNumber *> *)glyphIDs identity:(GAGlyphIdentity *)identity match:(GAGlyphMatch)match {
    target.source = [self.sidebarViewController trackInputSourceRange:source];
    target.glyphIDs = glyphIDs;
    target.identity = identity;
    target.match = match;
}

- (GAGlyphTarget *)glyphTargetForIDs:(NSArray<NSNumber *> *)glyphIDs
    identity:(GAGlyphIdentity *)identity range:(NSRange)range {
    GAGlyphTarget *target = [GAGlyphTarget new];
    NSRange source = [self.sidebarViewController currentInputRangeForDisplayedRange:range];
    [self bindGlyphTarget:target source:source glyphIDs:glyphIDs identity:identity match:GAGlyphMatchExact];
    return target;
}

- (GAGlyphTarget *)sidebarGlyphTarget {
    return self.lastSelectedVariant ? [self glyphTargetForIDs:self.lastSelectedVariant.glyphIDs
        identity:self.lastSelectedVariant.glyphIdentity range:self.sidebarViewController.selectedGlyphTextRange] : nil;
}

- (void)bindPendingSelectionToTarget:(GAGlyphTarget *)target {
    GASidebarViewController *sidebar = self.sidebarViewController;
    [self bindGlyphTarget:target source:sidebar.pendingGlyphSelectionRange glyphIDs:sidebar.pendingSelectionGlyphIDs
                 identity:sidebar.pendingSelectionIdentity match:sidebar.pendingSelectionMatch];
}

- (GAGlyphTarget *)currentGlyphEditTarget {
    if (self.glyphEditTarget) return self.glyphEditTarget;
    if (self.pendingLayoutSelection) return self.pendingLayoutSelection;
    NSRange range = self.sidebarViewController.pendingInputSelectionRange;
    if (!range.length || range.location == NSNotFound || [self canEditFromScanSnapshot])
        return [self sidebarGlyphTarget];
    GAGlyphTarget *target = [GAGlyphTarget new];
    [self bindPendingSelectionToTarget:target];
    target.inputSelection = YES;
    return target;
}

/// Capture the departure now; an asynchronous canvas lookup may finish after a later click.
- (GAGlyphTarget *)glyphNavigationOrigin {
    GAGlyphTarget *origin = self.glyphEditTarget ?: self.pendingLayoutSelection.navigationOrigin;
    for (GAGlyphOperation *operation in self.glyphOperations)
        if (operation.result == origin && operation.kind == GAGlyphOperationHistory &&
            !operation.historyNavigation && !operation.result.source)
            return [self captureGlyphNavigationOrigin];
    return origin ?: [self captureGlyphNavigationOrigin];
}

- (GAInputSourceAnchor *)sourceAnchorForNavigationStep:(GAGlyphNavigationStep *)step {
    if (step.pendingSourceAnchor) return step.pendingSourceAnchor;
    GASidebarViewController *sidebar = self.sidebarViewController;
    NSRange range = [sidebar currentInputRangeForDisplayedRange:step.range];
    if (range.location == NSNotFound && step.sourceIDs.count)
        range = [step sourceRangeInText:sidebar.text positions:sidebar.currentSourceLocations];
    return [sidebar trackInputSourceRange:range];
}

- (GAGlyphTarget *)captureGlyphNavigationOrigin {
    if (!self.glyphNavigationEnabled) return nil;
    GAGlyphTarget *origin = [GAGlyphTarget new];
    origin.navigationStep = [self currentNavigationStep];
    origin.source = [self sourceAnchorForNavigationStep:origin.navigationStep];
    return origin;
}

/// View/filter changes are real departures even while a canvas request awaits data.
- (void)refreshPendingGlyphNavigationOrigin {
    GAGlyphTarget *origin = self.pendingLayoutSelection.navigationOrigin;
    if (!origin.navigationStep || self.suppressNavigationRecording) return;
    origin.navigationStep = [self currentNavigationStep];
    origin.navigationStep.pendingSourceAnchor = [self sourceAnchorForNavigationStep:origin.navigationStep];
}

- (void)selectLayoutGlyphHit:(GAGlyphLayoutRun *)hit doubleClick:(BOOL)doubleClick
                  completion:(void (^)(NSArray<NSEvent *> *))completion {
    NSRange range = hit.range;
    if (!self.scanSnapshot || !range.length || range.location == NSNotFound ||
        NSMaxRange(range) > self.scanSnapshot.text.length) return;
    [self cancelLayoutNavigationPreservingGlyphEdits:YES];
    if ([self canEditFromScanSnapshot] &&
        [self.sidebarViewController selectGlyphIDs:hit.glyphIDs textRange:range]) {
        if (doubleClick && self.glyphNavigationEnabled && self.glyphOperations.count) {
            GAGlyphTarget *jump = [self sidebarGlyphTarget];
            jump.doubleClick = YES;
            jump.selectionApplied = YES;
            self.pendingLayoutSelection = jump;
        } else {
            [self finishLayoutNavigationForDoubleClick:doubleClick];
            if (completion) completion(nil);
        }
        return;
    }
    GAGlyphTarget *origin = [self glyphNavigationOrigin];
    [self discardPendingGlyphSelection];
    self.glyphEditTarget = nil;
    GAGlyphTarget *target = [self glyphTargetForIDs:hit.glyphIDs identity:nil range:range];
    target.navigationOrigin = origin;
    if (hit.leadingGlyphIDs.count && hit.leadingRange.length < range.length) {
        target.leadingSource = [self.sidebarViewController trackInputSourceRange:
            [self.sidebarViewController currentInputRangeForDisplayedRange:hit.leadingRange]];
        target.leadingGlyphIDs = hit.leadingGlyphIDs;
    }
    target.layoutSelection = YES;
    target.layoutGeneration = self.scanSnapshotGeneration;
    target.doubleClick = doubleClick;
    target.glyphPopoverSelection = completion != nil;
    target.completion = completion;
    self.glyphSelectionRevision++;
    self.pendingLayoutSelection = target;
    [self.sidebarViewController cancelPendingGlyphSelection];
    [self completePendingLayoutSelection];
}

- (void)resolveGlyphTarget:(GAGlyphTarget *)target row:(GAGlyphListRow *)row
    resolution:(GAGlyphResolution *)resolution context:(GAGlyphResolutionContext *)context {
    target.row = row;
    target.resolution = resolution;
    target.context = context;
    if (row) {
        // A resolved request becomes a stable row source, not a live layout hit.
        [self bindGlyphTarget:target source:row.group.textRange glyphIDs:row.variant.glyphIDs
                     identity:row.variant.glyphIdentity match:GAGlyphMatchExact];
        target.layoutSelection = NO;
        NSRange editRange = GAExactGlyphSourceRange(row.variant, row.group);
        target.editSource = NSEqualRanges(editRange, row.group.textRange) ? target.source
            : [self.sidebarViewController trackInputSourceRange:editRange];
    } else target.editSource = nil;
}

- (GAGlyphListRow *)glyphRowForResolution:(GAGlyphResolution *)resolution {
    for (GACharacterGroup *group in self.scanSnapshot.display)
        if ([group.variants containsObject:resolution.parent])
            return [GAGlyphListRow rowWithGroup:group variant:resolution.variant];
    return nil;
}

- (GAGlyphListRow *)baseGlyphRowInSource:(NSRange)source {
    GACharacterGroup *match = nil;
    for (GACharacterGroup *group in self.scanSnapshot.display)
        if (NSEqualRanges(group.textRange, source)) { match = group; break; }
    if (!match)
        for (GACharacterGroup *group in self.scanSnapshot.display)
            if (NSIntersectionRange(group.textRange, source).length) { match = group; break; }
    for (GAGlyphVariant *variant in match.variants)
        if (variant.isBase) return [self.sidebarViewController glyphRowForIDs:variant.glyphIDs
            identity:variant.glyphIdentity range:match.textRange match:GAGlyphMatchExact];
    return nil;
}

/// Resolution reads data only. Presentation and accepted edits independently consume it.
- (BOOL)resolveGlyphTarget:(GAGlyphTarget *)target {
    if (!target.source) return NO; // An earlier edit/history still owns this result.
    GAGlyphResolutionContext *context = [self currentGlyphResolutionContext];
    if ([target.context matchesContext:context]) return YES;
    NSRange source = target.source.range;
    if (!self.scanSnapshot || source.location == NSNotFound || !source.length) {
        [self resolveGlyphTarget:target row:nil resolution:nil context:context];
        return YES;
    }
    if (target.lookup) return NO;
    if (target.layoutSelection && self.viewMode == GAViewModeMultiCharacter &&
        target.layoutGeneration != self.scanSnapshotGeneration) {
        GAGlyphLayoutRun *hit = [self.detailViewController multiGlyphHitInTextRange:source];
        if (!hit) {
            [self resolveGlyphTarget:target row:nil resolution:nil context:context];
            return YES;
        }
        target.source = [self.sidebarViewController trackInputSourceRange:hit.range];
        source = hit.range;
        target.glyphIDs = hit.glyphIDs;
        target.leadingGlyphIDs = hit.leadingGlyphIDs;
        target.leadingSource = hit.leadingGlyphIDs.count && hit.leadingRange.length < hit.range.length
            ? [self.sidebarViewController trackInputSourceRange:hit.leadingRange] : nil;
        target.layoutGeneration = self.scanSnapshotGeneration;
    }
    GAGlyphListRow *row = [self.sidebarViewController glyphRowForIDs:target.glyphIDs
        identity:target.identity range:source match:target.match];
    if (row || target.match != GAGlyphMatchExact) {
        // Publication can select a complete commit before a pending component target.
        // Keep that departure only while this target still owns the visible intent.
        GAGlyphOperation *active = self.glyphOperations.firstObject;
        if (target.match != GAGlyphMatchExact && self.lastSelectedVariant && !target.navigationOrigin &&
            (target == self.pendingLayoutSelection || (active.kind != GAGlyphOperationHistory &&
                target == active.target && active.selectionRevision == self.glyphSelectionRevision)))
            target.navigationOrigin = [self captureGlyphNavigationOrigin];
        [self resolveGlyphTarget:target row:row resolution:nil context:context];
        return YES;
    }
    NSProgress *lookup = [NSProgress discreteProgressWithTotalUnitCount:1];
    target.lookup = lookup;
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.analysisQueue, ^{
        GAGlyphResolution *resolution = [context resolveGlyphIDs:target.glyphIDs identity:target.identity
            range:source cancelled:^BOOL { return lookup.cancelled; }];
        dispatch_async(dispatch_get_main_queue(), ^{
            GAMainWindowController *controller = weakSelf;
            if (!controller || lookup.cancelled || target.lookup != lookup) return;
            target.lookup = nil;
            if ([context matchesContext:[controller currentGlyphResolutionContext]]) {
                if ([controller deferGlyphOperationsIfComposing]) return;
                GAGlyphListRow *resolved;
                if (resolution) resolved = [controller glyphRowForResolution:resolution];
                else if (!target.identity) {
                    if (target.leadingSource && target.leadingSource.range.location != NSNotFound)
                        resolved = [controller.sidebarViewController glyphRowForIDs:target.leadingGlyphIDs identity:nil
                            range:target.leadingSource.range match:GAGlyphMatchExact];
                    if (!resolved) resolved = [controller baseGlyphRowInSource:source];
                }
                [controller resolveGlyphTarget:target row:resolved resolution:resolution context:context];
            }
            [controller completePendingLayoutSelection];
            [controller drainGlyphOperations];
        });
    });
    return NO;
}

- (void)selectResolvedGlyphWithoutRecording:(GAGlyphTarget *)target {
    BOOL suppress = self.suppressNavigationRecording;
    self.suppressNavigationRecording = YES;
    if (target.resolution) [self.sidebarViewController showGlyphResolution:target.resolution];
    else [self.sidebarViewController selectGlyphIdentity:target.row.variant.glyphIdentity
        textRange:target.row.group.textRange];
    self.suppressNavigationRecording = suppress;
}

- (BOOL)prepareGlyphTarget:(GAGlyphTarget *)target {
    return [self resolveGlyphTarget:target] && [self flushGlyphTargetNavigation:target];
}

- (void)completePendingLayoutSelection {
    GAGlyphTarget *target = self.pendingLayoutSelection;
    if (!target || self.presentingGlyphState || self.applyingGlyphOperation) return;
    NSViewController *content = self.glyphPopover.contentViewController;
    if (target.glyphPopoverSelection && [content isKindOfClass:GAGlyphChoicesController.class] &&
        ((GAGlyphChoicesController *)content).isTrackingSelection) return;
    if ((target.doubleClick && self.glyphOperations.count) ||
        ![self canEditFromScanSnapshot] ||
        ![self prepareGlyphTarget:target]) return;
    self.pendingLayoutSelection = nil;
    if (!target.row) {
        if (target.completion) [self closeGlyphPopover];
        return;
    }
    self.presentingGlyphState = YES;
    if (!target.selectionApplied) [self selectResolvedGlyphWithoutRecording:target];
    self.presentingGlyphState = NO;
    [self finishLayoutNavigationForDoubleClick:target.doubleClick];
    if (target.completion) target.completion(target.candidateNavigationEvents);
}

- (void)requestGlyphDeletionForEvent:(NSEvent *)event {
    BOOL forward = event.keyCode == GAForwardDeleteKeyCode;
    GAGlyphDeletion *deletion = self.repeatingDeletion;
    if (event.isARepeat) {
        if (!deletion || deletion.forward != forward || deletion.selectionRevision != self.glyphSelectionRevision) return;
    } else {
        self.repeatingDeletion = nil;
        deletion = [GAGlyphDeletion new];
        deletion.forward = forward;
        deletion.selectionRevision = self.glyphSelectionRevision;
        deletion.boundary = NSNotFound;
    }
    GAGlyphOperation *operation = [GAGlyphOperation new];
    operation.kind = GAGlyphOperationDelete;
    operation.deletion = deletion;
    [self requestGlyphEdit:operation];
}

- (void)requestGlyphActivationInserting:(BOOL)insert {
    GAGlyphOperation *operation = [GAGlyphOperation new];
    operation.kind = GAGlyphOperationActivate;
    operation.insert = insert;
    [self requestGlyphEdit:operation];
}

- (void)requestGlyphEdit:(GAGlyphOperation *)operation {
    GAGlyphTarget *target = [self currentGlyphEditTarget];
    if (!target) return;
    operation.target = target;
    operation.selection = target;
    if (target == self.pendingLayoutSelection && target.candidateNavigationEvents.count) {
        operation.candidateNavigationEvents = target.candidateNavigationEvents;
        operation.candidateSource = [self.sidebarViewController trackInputSourceRange:
            [self.sidebarViewController currentInputRangeForDisplayedRange:self.glyphPopoverHit.range]];
    }
    if (operation.insert) operation.result = target;
    [self enqueueGlyphOperation:operation];
}

- (void)enqueueGlyphOperation:(GAGlyphOperation *)operation {
    self.repeatingDeletion = operation.deletion;
    if (!self.glyphOperations) self.glyphOperations = [NSMutableArray array];
    if (!operation.result) operation.result = [GAGlyphTarget new];
    if (operation.kind == GAGlyphOperationHistory) operation.target = [self currentGlyphEditTarget];
    else if (!operation.selection && operation.kind != GAGlyphOperationAppend)
        operation.selection = [self currentGlyphEditTarget];
    operation.selectionRevision = self.glyphSelectionRevision;
    self.glyphEditTarget = operation.result;
    [self.glyphOperations addObject:operation];
    [self scheduleGlyphOperations];
}

- (void)scheduleGlyphOperations {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf drainGlyphOperations]; });
}

- (BOOL)deferGlyphOperationsIfComposing {
    GAGlyphInputEditor *editor = (GAGlyphInputEditor *)self.window.firstResponder;
    if (![editor isKindOfClass:GAGlyphInputEditor.class] || !editor.hasMarkedText) return NO;
    if (!editor.retryAnalysisOnCancel) {
        __weak typeof(self) weakSelf = self;
        editor.retryAnalysisOnCancel = ^{ [weakSelf scheduleGlyphOperations]; };
    }
    return YES;
}

- (void)cancelGlyphLookupForTarget:(GAGlyphTarget *)target {
    for (; target; target = target.navigationOrigin) {
        [target.lookup cancel];
        target.lookup = nil;
    }
}

/// A blank/input click cancels only an unfinished display request, not an accepted edit.
- (void)discardPendingGlyphSelection {
    GAGlyphTarget *target = self.pendingLayoutSelection;
    if (!target) return;
    self.pendingLayoutSelection = nil;
    target.doubleClick = NO;
    target.completion = nil;
    for (GAGlyphOperation *operation in self.glyphOperations)
        if (operation.target == target || operation.selection == target) return;
    [target.lookup cancel];
}

- (void)cancelGlyphLookups {
    [self cancelGlyphLookupForTarget:self.pendingLayoutSelection];
    [self cancelGlyphLookupForTarget:self.glyphEditTarget];
    for (GAGlyphOperation *operation in self.glyphOperations) {
        [self cancelGlyphLookupForTarget:operation.target];
        [self cancelGlyphLookupForTarget:operation.selection];
        [self cancelGlyphLookupForTarget:operation.result];
    }
}

- (void)cancelGlyphOperations {
    [self cancelGlyphLookups];
    self.repeatingDeletion = nil;
    [self.glyphOperations removeAllObjects];
    self.pendingLayoutSelection = nil;
    self.glyphEditTarget = nil;
    if (self.pendingFontInstallation) [self scheduleGlyphOperations];
}

- (void)finishGlyphOperation:(GAGlyphOperation *)operation {
    if (self.glyphOperations.firstObject != operation) return;
    if (operation.kind == GAGlyphOperationHistory && !operation.result.source) {
        GAGlyphNavigationStep *departure = [self navigationStepForGlyphTarget:operation.target];
        if (!departure.pendingSourceAnchor) departure.pendingSourceAnchor = operation.target.source;
        operation.result.navigationStep = departure;
    }
    if (!operation.result.source)
        [self bindGlyphTarget:operation.result source:NSMakeRange(NSNotFound, 0) glyphIDs:@[] identity:nil match:GAGlyphMatchExact];
    [self.glyphOperations removeObjectAtIndex:0];
    if (self.glyphEditTarget == operation.result &&
        (operation.kind == GAGlyphOperationHistory || operation.target.row || operation.target.navigationStep ||
         operation.kind == GAGlyphOperationAppend))
        self.glyphEditTarget = nil;
    [self completePendingLayoutSelection];
    [self drainGlyphOperations];
}

/// Earlier history commands can still move the stacks. Record each captured
/// departure after those moves, without consulting an edit's eventual result.
- (void)recordReadyGlyphDepartures {
    NSMutableIndexSet *recorded;
    for (NSUInteger i = 0; i < self.glyphOperations.count; i++) {
        GAGlyphOperation *operation = self.glyphOperations[i];
        if (operation.kind == GAGlyphOperationHistory && operation.historyNavigation) break;
        if (operation.kind != GAGlyphOperationRecordNavigation) continue;
        [self recordNavigationStep:operation.departure];
        if (!recorded) recorded = [NSMutableIndexSet indexSet];
        [recorded addIndex:i];
    }
    if (!recorded) return;
    [self.glyphOperations removeObjectsAtIndexes:recorded];
    [self updateNavigationButton];
}

- (void)resolvePopoverCandidateForOperation:(GAGlyphOperation *)operation {
    GAGlyphTarget *layout = operation.target;
    if (!layout.row || !operation.candidateNavigationEvents.count) return;
    NSArray<GAGlyphListRow *> *rows = [self.sidebarViewController
        glyphChoiceRowsForTextRange:operation.candidateSource.range resolution:layout.resolution];
    NSInteger selected = GAFindVariantRow(rows, layout.row.group, layout.row.variant);
    if (selected == NSNotFound) selected = -1;
    for (NSEvent *event in operation.candidateNavigationEvents) {
        NSInteger row = GAGlyphNavigationRow(event, rows, selected, NULL);
        if (row != NSNotFound) selected = row;
    }
    operation.candidateNavigationEvents = nil;
    operation.candidateSource = nil;
    GAGlyphListRow *choice = GARowAtIndex(rows, selected);
    if (choice.group == layout.row.group && choice.variant == layout.row.variant) return;
    GAGlyphTarget *target = [GAGlyphTarget new];
    GAGlyphResolution *resolution = choice.variant == layout.resolution.variant ? layout.resolution : nil;
    [self resolveGlyphTarget:target row:choice resolution:resolution context:layout.context];
    operation.target = target;
    if (operation.kind == GAGlyphOperationDelete && choice) {
        // The visible picker selects the candidate before deleting its source.
        operation.selection = target;
        target.navigationOrigin = layout;
        [self flushGlyphTargetNavigation:target];
    }
}

- (void)drainGlyphOperations {
    if (self.applyingGlyphOperation || self.presentingGlyphState) return;
    if ([self installPendingFontIfReady]) return;
    [self recordReadyGlyphDepartures];
    GAGlyphOperation *operation = self.glyphOperations.firstObject;
    // Consecutive appends can share the final scan. Other commands need the resolved row.
    BOOL appendCanProceed = operation.kind == GAGlyphOperationAppend &&
        (!operation.applied || (self.glyphOperations.count > 1 &&
         self.glyphOperations[1].kind == GAGlyphOperationAppend));
    if (!operation || (!appendCanProceed && self.sidebarViewController.hasInputText &&
                       ![self canEditFromScanSnapshot])) {
        // Another composition can begin before the previous cancellation's retry runs.
        if ((operation || self.pendingLayoutSelection) && [self deferGlyphOperationsIfComposing]) return;
        [self completePendingLayoutSelection];
        return;
    }
    if (operation.applied) {
        if (operation.kind == GAGlyphOperationHistory && operation.historyNavigation &&
            (self.historyLookup || self.pendingFilterNavigationStep)) return;
        [self finishGlyphOperation:operation];
        return;
    }
    // The native commit chooser has now published its complete selection. A
    // history departure uses that row, rather than the provisional last component.
    if (operation.kind == GAGlyphOperationHistory && operation.target.inputSelection &&
        operation.selectionRevision == self.glyphSelectionRevision && self.lastSelectedVariant)
        operation.target = [self sidebarGlyphTarget];
    if (operation.kind == GAGlyphOperationDelete || operation.kind == GAGlyphOperationActivate ||
        (operation.kind == GAGlyphOperationHistory && operation.target)) {
        if (![self prepareGlyphTarget:operation.target]) return;
        [self resolvePopoverCandidateForOperation:operation];
        if (operation.kind != GAGlyphOperationHistory && (!operation.target.row || operation.target.editSource.range.location == NSNotFound)) {
            if (operation.deletion == self.repeatingDeletion) self.repeatingDeletion = nil;
            [self finishGlyphOperation:operation];
            return;
        }
        // A fallback selection can lie across the deletion boundary, including
        // when analysis skipped a source with no glyph row. Keep it for a fresh key.
        if (operation.deletion && ![operation.deletion allowsRange:operation.target.editSource.range]) {
            if (self.repeatingDeletion == operation.deletion) self.repeatingDeletion = nil;
            [self bindGlyphTarget:operation.result source:operation.target.source.range
                         glyphIDs:operation.target.glyphIDs identity:operation.target.identity match:GAGlyphMatchExact];
            [self finishGlyphOperation:operation];
            return;
        }
    }
    if (self.glyphNavigationEnabled && operation.selection && operation.selection != operation.target &&
        ![self prepareGlyphTarget:operation.selection]) return;
    [self applyGlyphOperation:operation];
}

- (void)applyGlyphOperation:(GAGlyphOperation *)operation {
    operation.applied = YES;
    NSUInteger generation = self.workerGeneration;
    self.applyingGlyphOperation = YES;
    NSRange editedSource = operation.target.editSource.range;
    GAGlyphVariant *variant = operation.variant ?: operation.target.row.variant;
    GAGlyphListRow *selected = operation.selection.row;
    if (selected && operation.selectionRevision == self.glyphSelectionRevision &&
        (!NSEqualRanges(self.sidebarViewController.selectedGlyphTextRange, selected.group.textRange) ||
         !GAGlyphIdentityFieldsEqual(self.lastSelectedVariant, selected.variant))) {
        [self selectResolvedGlyphWithoutRecording:operation.selection];
    }
    NSRange successor = NSMakeRange(NSNotFound, 0);
    switch (operation.kind) {
        case GAGlyphOperationDelete:
            successor = [self.sidebarViewController deleteGlyphSourceRange:editedSource forward:operation.deletion.forward];
            operation.deletion.boundary = editedSource.location;
            break;
        case GAGlyphOperationActivate:
            [self applyGlyphVariant:variant sourceRange:editedSource insert:operation.insert];
            break;
        case GAGlyphOperationAppend: {
            if (operation.pastedText) {
                operation.result.inputSelection = [self.sidebarViewController appendInputString:operation.pastedText selection:nil
                    selectingGlyphIDs:@[] actionName:NSLocalizedString(@"Paste", @"Paste")];
                break;
            }
            GAGlyphNavigationStep *departure = operation.departure;
            operation.departure = nil;
            [self applyAllGlyphEntry:operation.entry navigationOrigin:departure];
            break;
        }
        case GAGlyphOperationHistory:
            if (operation.historyNavigation) operation.historyNavigation();
            break;
        case GAGlyphOperationRecordNavigation:
            break;
    }
    if (self.workerGeneration != generation && operation.kind != GAGlyphOperationHistory) {
        // A queued deletion follows its own source even if another row is now selected.
        if (operation.kind == GAGlyphOperationDelete)
            [self bindGlyphTarget:operation.result source:successor glyphIDs:@[] identity:nil
                            match:operation.deletion.forward ? GAGlyphMatchForward : GAGlyphMatchAutomatic];
        else if (!operation.insert)
            [self bindPendingSelectionToTarget:operation.result];
        if (operation.selectionRevision != self.glyphSelectionRevision)
            [self.sidebarViewController cancelPendingGlyphSelection];
    }
    self.applyingGlyphOperation = NO;
    if ([self installPendingFontIfReady]) return;
    if (operation.kind == GAGlyphOperationHistory) [self drainGlyphOperations];
    else if (self.workerGeneration == generation || !self.sidebarViewController.hasInputText)
        [self finishGlyphOperation:operation];
}

- (void)finishLayoutNavigationForDoubleClick:(BOOL)doubleClick {
    if (doubleClick && self.glyphNavigationEnabled && self.lastSelectedVariant)
        [self setViewMode:GAViewModeSingleGlyph];
}

#pragma mark - Glyph popovers

- (void)cancelGlyphPopoverLookup {
    self.glyphPopoverRequest += 1;
    [self.glyphPopoverLookup cancel];
    self.glyphPopoverLookup = nil;
    if (self.pendingLayoutSelection.glyphPopoverSelection) [self discardPendingGlyphSelection];
}

- (void)prepareGlyphPopoverInView:(NSView *)view {
    if (self.updatingGlyphPopover && self.glyphPopover) [self cancelGlyphPopoverLookup];
    else [self handlePrimaryClick:view];
}

- (void)closeGlyphPopover {
    if (!self.glyphPopover && !self.glyphPopoverLookup && !self.glyphPopoverScrollView) return;
    self.glyphPopoverHit = nil;
    self.glyphPopoverEntry = nil;
    self.glyphPopoverAnchorView = nil;
    [self cancelGlyphPopoverLookup];
    self.glyphPopoverScrollView = nil;
    NSPopover *popover = self.glyphPopover;
    self.glyphPopover = nil;
    [popover close];
}

- (void)glyphPreviewGeometryChanged:(NSNotification *)notification {
    NSScrollView *scroll = self.glyphPopoverScrollView;
    BOOL menu = [notification.name isEqualToString:NSMenuDidBeginTrackingNotification];
    if (scroll && (menu || (!self.updatingGlyphPopover &&
        (notification.object == scroll || notification.object == scroll.contentView ||
         notification.object == scroll.documentView)))) [self closeGlyphPopover];
}

- (void)showGlyphPopover:(NSViewController *)content rect:(NSRect)rect inView:(NSView *)view
          preferredEdge:(NSRectEdge)edge {
    NSPopover *popover = self.glyphPopover;
    BOOL updating = popover != nil;
    if (updating) popover.animates = NO;
    else {
        popover = [NSPopover new];
        popover.behavior = NSPopoverBehaviorTransient;
        popover.delegate = self;
    }
    if (updating) {
        self.updatingGlyphPopover = YES;
        // Finish revealing the target before updating its popover. scrollRectToVisible:
        // can animate after this transaction and dismiss the popover on later bounds changes.
        NSScrollView *scroll = view.enclosingScrollView;
        NSClipView *clip = scroll.contentView;
        NSRect target = [clip convertRect:rect fromView:view];
        NSRect visible = scroll.automaticallyAdjustsContentInsets ? clip.safeAreaRect : clip.bounds;
        NSRect bounds = clip.bounds;
        bounds.origin.x += MIN(MAX(NSMinX(visible), NSMaxX(target) - NSWidth(visible)), NSMinX(target)) - NSMinX(visible);
        bounds.origin.y += MIN(MAX(NSMinY(visible), NSMaxY(target) - NSHeight(visible)), NSMinY(target)) - NSMinY(visible);
        GAScrollToProposedBounds(scroll, bounds);
        self.updatingGlyphPopover = NO;
    }
    if (popover.contentViewController != content) {
        __weak typeof(self) weakSelf = self;
        __weak NSViewController *weakContent = content;
        BOOL isChoices = [content isKindOfClass:GAGlyphChoicesController.class];
        ((id<GAGlyphPopoverNavigation>)content).onNavigationKey = ^BOOL(NSEvent *event) {
            GAMainWindowController *controller = weakSelf;
            // A queued Delete can still reach the old table after it closes.
            if (isChoices && GAIsGlyphDeletionKey(event) && controller.glyphPopover.contentViewController != weakContent) {
                [controller handleGlyphKeyEvent:event];
                return YES;
            }
            return [controller navigateGlyphPopoverForEvent:event];
        };
        if (isChoices) ((GAGlyphChoicesController *)content).onTrackingSelectionEnded = ^{
            GAMainWindowController *controller = weakSelf;
            if (controller.glyphPopover.contentViewController == weakContent)
                [controller completePendingLayoutSelection];
        };
        popover.contentViewController = content;
    }
    popover.contentSize = content.preferredContentSize;
    self.glyphPopover = popover;
    NSRect positioningRect = rect;
    if (NSIsEmptyRect(positioningRect)) {
        // Empty rectangles mean the whole view to NSPopover. Preserve the native
        // edge while giving only the popover a device-pixel positioning area.
        CGFloat pixel = 1.0 / view.window.backingScaleFactor;
        if (NSWidth(positioningRect) == 0) {
            positioningRect.size.width = pixel;
            positioningRect.origin.x -= edge == NSRectEdgeMaxX ? pixel :
                (edge == NSRectEdgeMinX ? 0 : pixel * 0.5);
        }
        if (NSHeight(positioningRect) == 0) {
            positioningRect.size.height = pixel;
            positioningRect.origin.y -= edge == NSRectEdgeMaxY ? pixel :
                (edge == NSRectEdgeMinY ? 0 : pixel * 0.5);
        }
    }
    [popover showRelativeToRect:positioningRect ofView:view preferredEdge:edge];
    if (updating) popover.animates = YES;
}

- (void)showGlyphInformationForEntry:(GAAllGlyphEntry *)entry rect:(NSRect)rect inView:(NSView *)view {
    [self prepareGlyphPopoverInView:view];
    self.glyphPopoverEntry = entry;
    self.glyphPopoverAnchorView = view;
    GAFontDocument *document = self.fontDocument;
    NSUInteger request = self.glyphPopoverRequest;
    NSProgress *progress = [NSProgress discreteProgressWithTotalUnitCount:1];
    self.glyphPopoverLookup = progress;
    self.glyphPopoverScrollView = view.enclosingScrollView;
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.glyphFilterQueue, ^{
        GAGlyphVariant *variant = [document informationForGlyphID:entry.glyphID
            cancelled:^BOOL { return progress.cancelled; }];
        dispatch_async(dispatch_get_main_queue(), ^{
            GAMainWindowController *controller = weakSelf;
            if (!controller || !variant || progress.cancelled || request != controller.glyphPopoverRequest ||
                controller.fontDocument != document || view.window != controller.window) return;
            controller.glyphPopoverLookup = nil;
            GAGlyphInformationController *information =
                (GAGlyphInformationController *)controller.glyphPopover.contentViewController;
            controller.glyphPopover.animates = NO;
            if (!information) information = [GAGlyphInformationController new];
            [information setVariant:variant];
            [controller showGlyphPopover:information rect:rect inView:view preferredEdge:NSRectEdgeMaxY];
        });
    });
}

- (void)showGlyphChoicesForHit:(GAGlyphLayoutRun *)hit rect:(NSRect)rect inView:(NSView *)view {
    [self prepareGlyphPopoverInView:view];
    if (!self.sidebarHidden) return;
    if (!self.glyphPopover && ![self.window makeFirstResponder:nil]) return;
    // A native hit can span several source groups even when selection falls back to one.
    NSRange sourceRange = [self.sidebarViewController currentInputRangeForDisplayedRange:hit.range];
    if (sourceRange.location == NSNotFound) return;
    self.glyphPopoverHit = hit;
    self.glyphPopoverAnchorRect = rect;
    self.glyphPopoverAnchorView = view;
    NSUInteger request = self.glyphPopoverRequest;
    self.glyphPopoverScrollView = view.enclosingScrollView;
    __weak typeof(self) weakSelf = self;
    [self selectLayoutGlyphHit:hit doubleClick:NO completion:^(NSArray<NSEvent *> *candidateNavigation) {
        GAMainWindowController *controller = weakSelf;
        if (!controller || request != controller.glyphPopoverRequest || !controller.sidebarHidden) return;
        GAGlyphResolutionContext *context = [controller currentGlyphResolutionContext];
        __block __weak GAGlyphChoicesController *presentedChoices;
        controller.glyphPopover.animates = NO;
        GAGlyphChoicesController *choices = [controller.sidebarViewController glyphChoicesForTextRange:sourceRange
            maximumHeight:NSHeight(view.window.contentView.bounds) * GAGlyphChoicesWindowHeightFraction
            updatingController:(GAGlyphChoicesController *)controller.glyphPopover.contentViewController
            onActivate:^(GACharacterGroup *group, GAGlyphVariant *variant, BOOL insert) {
                GAMainWindowController *owner = weakSelf;
                if (!owner || owner.glyphPopover.contentViewController != presentedChoices ||
                    ![context matchesContext:[owner currentGlyphResolutionContext]]) return;
                [owner closeGlyphPopover];
                [owner editGlyphVariant:variant inGroup:group insert:insert];
            }];
        if (!choices) {
            [controller closeGlyphPopover];
            return;
        }
        presentedChoices = choices;
        NSRectEdge edge = view.userInterfaceLayoutDirection == NSUserInterfaceLayoutDirectionRightToLeft
            ? NSRectEdgeMinX : NSRectEdgeMaxX;
        [controller showGlyphPopover:choices rect:rect inView:view preferredEdge:edge];
        for (NSEvent *event in candidateNavigation) [choices performCandidateNavigationForEvent:event];
    }];
}

- (BOOL)navigateGlyphPopoverForEvent:(NSEvent *)event {
    if (event.keyCode == 53 && GAModifiersAre(event.modifierFlags, 0)) {
        if (self.glyphPopoverHit || self.glyphPopoverEntry) {
            [self closeGlyphPopover];
            return YES;
        }
        GAGlyphGalleryView *gallery = self.sidebarViewController.galleryCollectionView;
        if (gallery.informationPopoverShown) {
            [gallery closeNamePopover];
            return YES;
        }
    }
    if (!self.glyphPopoverHit && !self.glyphPopoverEntry) return NO;
    GAGlyphTarget *pending = self.pendingLayoutSelection;
    // Route keys to the requested candidates even before the first table appears.
    if (pending.completion) {
        if (GAIsGlyphChoiceNavigationKey(event)) {
            if (!pending.candidateNavigationEvents) pending.candidateNavigationEvents = [NSMutableArray array];
            [pending.candidateNavigationEvents addObject:event];
            return YES;
        }
        BOOL activate = GAIsGlyphActivationKey(event);
        if (activate || GAIsGlyphDeletionKey(event)) {
            // Capture queued navigation before closing cancels the lookup.
            if (activate) [self requestGlyphActivationInserting:GAModifiersAre(event.modifierFlags, NSEventModifierFlagShift)];
            else [self requestGlyphDeletionForEvent:event];
            [self closeGlyphPopover];
            return YES;
        }
    }
    BOOL sideways = event.keyCode == 123 || event.keyCode == 124;
    BOOL arrow = sideways || event.keyCode == 125 || event.keyCode == 126;
    if (!arrow) return NO;
    if (!GAModifiersAre(event.modifierFlags, 0) || (self.glyphPopoverHit && !sideways)) return NO;
    NSView *view = self.glyphPopoverAnchorView;
    NSRect rect;
    GAAllGlyphEntry *entry;
    GAGlyphLayoutRun *hit;
    if (self.glyphPopoverEntry)
        entry = [self.detailViewController neighborOfAllGlyphEntry:self.glyphPopoverEntry
            keyCode:event.keyCode rect:&rect inView:&view];
    else
        hit = [self.detailViewController neighborOfMultiGlyphHit:self.glyphPopoverHit
            rect:self.glyphPopoverAnchorRect forward:event.keyCode == 124 neighborRect:&rect];
    if (!entry && !hit) return YES;
    self.updatingGlyphPopover = YES;
    if (entry) [self showGlyphInformationForEntry:entry rect:rect inView:view];
    else [self showGlyphChoicesForHit:hit rect:rect inView:view];
    self.updatingGlyphPopover = NO;
    return YES;
}

#pragma mark - Glyph navigation

- (GAGlyphNavigationStep *)navigationOriginForStep:(GAGlyphNavigationStep *)step {
    GAGlyphNavigationStep *origin = [self.navigation restoredOrigin] ?: step;
    origin.filterChange = origin.filterChange || self.navigationFilterChange;
    return origin;
}

- (GAGlyphNavigationStep *)currentNavigationStep {
    return [self navigationOriginForStep:[self sidebarNavigationStep]];
}

// Input change detection needs the sidebar selection even when a historical
// grid location remains visible after its source has disappeared.
- (GAGlyphNavigationStep *)sidebarNavigationStep {
    GAGlyphOperation *active = self.glyphOperations.firstObject;
    if (self.applyingGlyphOperation && active.kind != GAGlyphOperationHistory &&
        active.kind != GAGlyphOperationAppend && active.selectionRevision == self.glyphSelectionRevision)
        return [self navigationStepForGlyphTarget:active.selection]
            ?: [self navigationStepForVariant:nil range:NSMakeRange(NSNotFound, 0)];
    return [self navigationStepForVariant:self.lastSelectedVariant range:self.sidebarViewController.selectedGlyphTextRange];
}

- (GAGlyphNavigationStep *)navigationStepForGlyphTarget:(GAGlyphTarget *)target {
    if (target.navigationStep) {
        GAGlyphNavigationStep *step = [target.navigationStep copy];
        step.pendingSourceAnchor = step.pendingSourceAnchor ?: target.source;
        step.range = step.pendingSourceAnchor.range;
        return step;
    }
    return target.row ? [self navigationStepForVariant:target.row.variant range:target.row.group.textRange] : nil;
}

- (GAGlyphNavigationStep *)navigationStepForVariant:(GAGlyphVariant *)variant range:(NSRange)range {
    GAGlyphNavigationStep *step = [GAGlyphNavigationStep new];
    step.mode = self.viewMode;
    if (self.viewMode == GAViewModeAllGlyphs) step.filterTag = self.allGlyphFeatureTag;
    step.range = range;
    if (!variant) return step;

    step.glyphIdentity = variant.glyphIdentity;
    NSNumber *scalar = GAInputScalarForGlyph([self.fontDocument unicodeScalarsForGlyphIDs:step.glyphIDs]);
    step.glyphLabel = scalar ? GAStringFromUnicodeScalars(@[scalar]) : variant.glyphName;
    if (self.glyphNavigationEnabled)
        step.sourceIDs = [self.sidebarViewController sourceIDsForDisplayedRange:range];
    NSString *text = self.scanSnapshot.text;
    if (range.location != NSNotFound && NSMaxRange(range) <= text.length)
        step.sourceText = [text substringWithRange:range];
    return step;
}

- (BOOL)flushGlyphTargetNavigation:(GAGlyphTarget *)target {
    GAGlyphTarget *origin = target.navigationOrigin;
    if (!origin) return YES;
    if (!self.glyphNavigationEnabled) { target.navigationOrigin = nil; return YES; }
    if (!origin.navigationStep && ![self resolveGlyphTarget:origin]) return NO;
    target.navigationOrigin = nil;
    GAGlyphNavigationStep *step = [self navigationStepForGlyphTarget:origin];
    if (step && ![step matchesLocation:[self navigationStepForGlyphTarget:target]])
        [self recordNavigationStep:step];
    self.navigationFilterChange = NO;
    return YES;
}

- (void)recordNavigation {
    if (self.suppressNavigationRecording) return;
    self.pendingNavigation = nil;
    [self recordReadyGlyphDepartures];
    if (self.glyphNavigationEnabled && self.fontDocument) {
        BOOL movesPending = NO;
        BOOL recordedDeparturePending = NO;
        for (GAGlyphOperation *operation in self.glyphOperations) {
            if (operation.kind == GAGlyphOperationHistory && operation.historyNavigation) movesPending = YES;
            if (operation.kind == GAGlyphOperationRecordNavigation) recordedDeparturePending = YES;
        }
        if (movesPending) {
            GAGlyphOperation *record = [GAGlyphOperation new];
            record.kind = GAGlyphOperationRecordNavigation;
            record.departure = recordedDeparturePending ? [self sidebarNavigationStep] : [self currentNavigationStep];
            [self.glyphOperations addObject:record];
        } else [self recordNavigationStep:nil];
    }
    self.navigationFilterChange = NO;
}

- (void)recordNavigationStep:(nullable GAGlyphNavigationStep *)step {
    if (!self.glyphNavigationEnabled || !self.fontDocument) return;
    [self.navigation recordStep:step ?: [self currentNavigationStep]];
}

- (GAGlyphResolutionContext *)currentGlyphResolutionContext {
    if (!self.fontDocument || !self.scanSnapshot) return nil;
    return [[GAGlyphResolutionContext alloc] initWithDocument:self.fontDocument snapshot:self.scanSnapshot
        vertical:self.verticalWriting direction:self.baseWritingDirection language:self.typesettingLanguageTag
        features:self.fontFeatures.replaySettings ?: @[]];
}

- (NSArray *)historyResolutionKeyForStep:(GAGlyphNavigationStep *)step {
    return @[step.glyphIdentity, [NSValue valueWithRange:step.range]];
}

/// Known results belong to one font, text and shaping context.
- (void)prepareHistoryResolutions {
    GAGlyphResolutionContext *context = [self currentGlyphResolutionContext];
    if (![self.historyResolutionContext matchesContext:context]) {
        self.historyResolutionContext = context;
        self.historyResolutions = [NSMutableDictionary dictionary];
    }
}

- (GAHistoryGlyphResolution *)historyResolutionForStep:(GAGlyphNavigationStep *)step {
    [self prepareHistoryResolutions];
    return self.historyResolutions[[self historyResolutionKeyForStep:step]];
}

- (BOOL)hasSidebarRowForStep:(GAGlyphNavigationStep *)step {
    return [self.sidebarViewController glyphRowForIDs:step.glyphIDs identity:step.glyphIdentity
                                               range:step.range match:GAGlyphMatchExact] != nil;
}

/// Both ready and unresolved glyphs are offered. Only a known failure needs
/// a row check here: a temporary row may have appeared since that lookup.
- (BOOL)canOfferGlyphStep:(GAGlyphNavigationStep *)step inText:(NSString *)text {
    if (![step matchesSourceInText:text]) return NO;
    GAHistoryGlyphResolution *known = self.historyResolutions.count ? [self historyResolutionForStep:step] : nil;
    return !known || known.resolution || [self hasSidebarRowForStep:step];
}

- (GANavigationAvailability)navigationAvailabilityForStep:(GAGlyphNavigationStep *)step {
    if (!step || !self.glyphNavigationEnabled || !self.fontDocument) return GANavigationUnavailable;
    if (step.mode == GAViewModeAllGlyphs && step.filterTag.length &&
        ![self.allGlyphFeatureTags containsObject:step.filterTag]) return GANavigationUnavailable;
    if (step.allowsViewOnly) return GANavigationReady;
    if (![self canEditFromScanSnapshot]) return GANavigationPending;
    if (![step matchesSourceInText:self.scanSnapshot.text]) return GANavigationUnavailable;
    if ([self hasSidebarRowForStep:step]) return GANavigationReady;
    GAHistoryGlyphResolution *known = [self historyResolutionForStep:step];
    return known ? (known.resolution ? GANavigationReady : GANavigationUnavailable) : GANavigationPending;
}

- (BOOL)canNavigateToStep:(GAGlyphNavigationStep *)step {
    return [self navigationAvailabilityForStep:step] == GANavigationReady;
}

- (BOOL)navigationSelectionMatchesCurrentText:(GAGlyphNavigationStep *)step {
    return step.glyphIDs && [step matchesSourceInText:self.scanSnapshot.text] &&
        [self canEditFromScanSnapshot];
}

- (nullable GAGlyphNavigationStep *)nextNavigationStepForward:(BOOL)forward {
    if (!self.glyphNavigationEnabled || !self.fontDocument) return nil;
    NSArray<GAGlyphNavigationStep *> *history = forward ? self.navigation.forwardSteps : self.navigation.backSteps;
    NSString *text = nil;
    BOOL skipMulti = self.viewMode == GAViewModeMultiCharacter;
    BOOL lastMulti = forward && ![self currentNavigationStep].glyphIDs.count &&
        self.viewMode != GAViewModeMultiCharacter;
    GAGlyphNavigationStep *target = nil;
    for (GAGlyphNavigationStep *step in history.reverseObjectEnumerator) {
        if (target && step.mode != GAViewModeMultiCharacter) break;
        if (skipMulti && step.mode == GAViewModeMultiCharacter) continue;
        if (step.allowsViewOnly) {
            if (![self canNavigateToStep:step]) continue;
        } else {
            // A pending analysis can still be queued for Back/Forward.
            if (!text && [self canEditFromScanSnapshot]) text = self.scanSnapshot.text;
            if (text && ![self canOfferGlyphStep:step inText:text]) continue;
        }
        target = step;
        if (!lastMulti || step.mode != GAViewModeMultiCharacter) break;
    }
    return target;
}

- (BOOL)canNavigateBack {
    return [self nextNavigationStepForward:NO] != nil;
}

- (BOOL)canNavigateForward {
    return [self nextNavigationStepForward:YES] != nil;
}

- (void)invalidateBackToolbarItem {
    [(GABackToolbarHostView *)self.backToolbarItem.view invalidate];
    self.backToolbarItem = nil;
}

- (void)updateNavigationButton {
    GABackToolbarHostView *host = (GABackToolbarHostView *)self.backToolbarItem.view;
    if (!host) return;
    host.control.enabled = self.canNavigateBack;
    // Keep the host/item interactive for protection and forward-only history.
    // The command itself lives on the genuinely disabled native control.
    BOOL hasHistory = self.navigation.backSteps.count || self.navigation.forwardSteps.count;
    if (hasHistory != (host.history.numberOfItems > 0)) [self menuNeedsUpdate:host.history];
    self.backToolbarItem.menuFormRepresentation.enabled = hasHistory;
}

- (void)navigateBack:(id)sender {
    if (!self.canNavigateBack) return;
    __weak typeof(self) weakSelf = self;
    [self enqueueHistoryNavigation:^{
        [weakSelf navigateToStep:[weakSelf nextNavigationStepForward:NO]];
    }];
}

- (void)navigateForward:(id)sender {
    __weak typeof(self) weakSelf = self;
    [self enqueueHistoryNavigation:^{
        [weakSelf navigateToStep:[weakSelf nextNavigationStepForward:YES]];
    }];
}

- (void)navigateToStep:(GAGlyphNavigationStep *)step {
    GANavigationAvailability availability = [self navigationAvailabilityForStep:step];
    if (availability == GANavigationUnavailable) {
        if (self.glyphOperations.firstObject.kind == GAGlyphOperationHistory)
            self.glyphOperations.firstObject.historyNavigation = nil;
        [self cancelLayoutNavigation];
        return;
    }
    if (availability == GANavigationPending) {
        [self resolveHistoryStep:step];
        return;
    }
    [self cancelPendingNavigation];
    [self cancelGlyphFilterRequest];
    if (step.mode == GAViewModeAllGlyphs && ![self glyphFilterMatchesTag:step.filterTag]) {
        __weak typeof(self) weakSelf = self;
        [self loadGlyphFilter:step.filterTag completion:^(NSString *tag, NSIndexSet *outputs) {
            GAMainWindowController *controller = weakSelf;
            if (!controller || (tag != step.filterTag && ![tag isEqualToString:step.filterTag])) return;
            [controller restoreNavigationToStep:step filterOutputs:outputs];
        }];
        if (self.glyphFilterRequest) self.pendingFilterNavigationStep = step;
        return;
    }
    [self restoreNavigationToStep:step filterOutputs:nil];
}

- (void)enqueueHistoryNavigation:(dispatch_block_t)navigation {
    if (self.glyphPopoverLookup) [self closeGlyphPopover];
    [self cancelLayoutNavigationPreservingGlyphEdits:YES];
    [self discardPendingGlyphSelection];
    GAGlyphOperation *operation = [GAGlyphOperation new];
    operation.kind = GAGlyphOperationHistory;
    operation.historyNavigation = navigation;
    [self enqueueGlyphOperation:operation];
}

- (void)resolveHistoryStep:(GAGlyphNavigationStep *)step {
    [self cancelPendingNavigation];
    [self cancelGlyphFilterRequest];
    GAGlyphResolutionContext *context = [self currentGlyphResolutionContext];
    NSArray *key = [self historyResolutionKeyForStep:step];
    GAGlyphIdentity *identity = step.glyphIdentity;
    NSRange range = step.range;
    NSProgress *progress = [NSProgress discreteProgressWithTotalUnitCount:1];
    self.historyLookup = progress;
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.analysisQueue, ^{
        if (progress.cancelled) return;
        GAGlyphResolution *resolution = [context resolveGlyphIDs:identity.glyphIDs identity:identity range:range
            cancelled:^BOOL { return progress.cancelled; }];
        dispatch_async(dispatch_get_main_queue(), ^{
            GAMainWindowController *controller = weakSelf;
            if (!controller || progress.cancelled || controller.historyLookup != progress ||
                ![context matchesContext:[controller currentGlyphResolutionContext]]) return;
            controller.historyLookup = nil;
            [controller prepareHistoryResolutions];
            GAHistoryGlyphResolution *known = [GAHistoryGlyphResolution new];
            known.resolution = resolution;
            controller.historyResolutions[key] = known;
            if (resolution) {
                [controller restoreNavigationToStep:step filterOutputs:nil];
            } else {
                GAGlyphOperation *operation = controller.glyphOperations.firstObject;
                operation.applied = NO;
                [controller drainGlyphOperations];
                [controller updateNavigationButton];
            }
        });
    });
}

- (void)restoreNavigationToStep:(GAGlyphNavigationStep *)step filterOutputs:(NSIndexSet *)outputs {
    if (![self canNavigateToStep:step]) return;
    GAGlyphOperation *history = self.glyphOperations.firstObject;
    GAGlyphNavigationStep *origin = history.selectionRevision == self.glyphSelectionRevision
        ? [self currentNavigationStep] : [self navigationOriginForStep:
            [self navigationStepForGlyphTarget:history.target] ?: [self currentNavigationStep]];
    if (![self.navigation moveToStep:step leavingStep:origin]) return;
    self.suppressNavigationRecording = YES;
    [self cancelPendingNavigation];
    if (step.mode == GAViewModeAllGlyphs && ![self glyphFilterMatchesTag:step.filterTag])
        [self applyGlyphFilter:step.filterTag outputs:outputs];
    BOOL hasSource = [self navigationSelectionMatchesCurrentText:step];
    BOOL needsResolution = hasSource && history.selectionRevision == self.glyphSelectionRevision &&
        ![self.sidebarViewController selectGlyphIdentity:step.glyphIdentity textRange:step.range];
    GAGlyphResolution *known = hasSource ? [self historyResolutionForStep:step].resolution : nil;
    if (needsResolution && known) [self.sidebarViewController showGlyphResolution:known];
    GAGlyphListRow *row = known ? [self glyphRowForResolution:known] : hasSource
        ? [self.sidebarViewController glyphRowForIDs:step.glyphIDs identity:step.glyphIdentity range:step.range match:GAGlyphMatchExact]
        : history.target.row;
    if (row) [self resolveGlyphTarget:history.result row:row resolution:known context:[self currentGlyphResolutionContext]];
    [self setViewMode:step.mode];
    self.navigationFilterChange = NO;
    self.suppressNavigationRecording = NO;
}

- (void)chooseNavigationStep:(NSMenuItem *)item {
    __weak typeof(self) weakSelf = self;
    GAGlyphNavigationStep *step = item.representedObject;
    [self enqueueHistoryNavigation:^{ [weakSelf navigateToStep:step]; }];
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];
    BOOL canNavigate = self.glyphNavigationEnabled && self.fontDocument != nil;
    NSString *text = canNavigate && [self canEditFromScanSnapshot] ? self.scanSnapshot.text : nil;
    NSArray<GAGlyphNavigationStep *> *forward = self.navigation.forwardSteps;
    for (NSArray<GAGlyphNavigationStep *> *steps in @[forward, self.navigation.backSteps]) {
        if (menu.numberOfItems && steps.count) [menu addItem:NSMenuItem.separatorItem];
        NSEnumerator *orderedSteps = steps == forward ? steps.objectEnumerator : steps.reverseObjectEnumerator;
        for (GAGlyphNavigationStep *step in orderedSteps) {
            NSMenuItem *item = [menu addItemWithTitle:step.glyphLabel ?: @""
                action:@selector(chooseNavigationStep:) keyEquivalent:@""];
            GASetViewModeMenuItemImage(item, step.mode);
            if (step.filterChange) {
                if (!step.filterTag)
                    item.title = NSLocalizedString(@"All Glyphs", @"Show every glyph without filtering");
                else if (!step.filterTag.length)
                    item.title = NSLocalizedString(@"No Feature", @"Glyphs outside feature outputs");
                else
                    item.title = step.filterTag;
                item.image = [NSImage imageWithSystemSymbolName:@"line.3.horizontal.decrease"
                    accessibilityDescription:NSLocalizedString(@"Filter by Feature", @"Glyph Grid feature output filter")];
            } else if (step.mode == GAViewModeAllGlyphs && step.filterTag != nil) {
                item.image = [NSImage imageWithSystemSymbolName:@"square.grid.2x2"
                    accessibilityDescription:GAViewModeTitle(step.mode)];
            }
            item.target = self;
            item.representedObject = step;
            item.enabled = step.allowsViewOnly ? [self canNavigateToStep:step]
                : [self canOfferGlyphStep:step inText:text];
        }
    }
}

- (void)clearNavigationHistory {
    [self cancelPendingNavigation];
    [self.navigation clear];
    [self.sidebarViewController clearSourceIDs];
    if (self.glyphNavigationEnabled && self.lastSelectedVariant)
        [self.sidebarViewController sourceIDsForDisplayedRange:self.sidebarViewController.selectedGlyphTextRange];
    self.navigationFilterChange = NO;
    self.historyResolutionContext = nil;
    self.historyResolutions = nil;
}

- (void)setGlyphNavigationEnabled:(BOOL)enabled {
    if (_glyphNavigationEnabled == enabled) return;
    _glyphNavigationEnabled = enabled;
    [self clearNavigationHistory];
    [self updateToolbarButton:GABackItem visible:enabled];
    if (!enabled) [self invalidateBackToolbarItem];
}

- (NSArray<GAGlyphNavigationStep *> *)navigationStepsWithPendingOrigins {
    NSMutableArray<GAGlyphNavigationStep *> *steps = [self.navigation.backSteps mutableCopy];
    [steps addObjectsFromArray:self.navigation.forwardSteps];
    if (self.navigation.restoredStep) [steps addObject:self.navigation.restoredStep];
    for (GAGlyphOperation *operation in self.glyphOperations)
        if (operation.departure) [steps addObject:operation.departure];
    if (self.pendingNavigation.previousStep) [steps addObject:self.pendingNavigation.previousStep];
    GAGlyphNavigationStep *selection = self.pendingNavigation.selectionBeforeInput;
    if (selection && selection != self.pendingNavigation.previousStep) [steps addObject:selection];
    return steps;
}

/// Publish exact edit positions first. Recover lost positions only from the original runs.
- (void)updateNavigationSourcesForText:(NSString *)text rebindOnly:(BOOL)rebindOnly {
    if (!self.glyphNavigationEnabled) return;
    NSArray<GAGlyphNavigationStep *> *steps = self.navigationStepsWithPendingOrigins;
    if (!steps.count) return;
    // Only attributes change in this loop. Validate the input string once for all steps.
    NSData *edits = self.sidebarViewController.currentSourceEdits;
    if (rebindOnly && !edits) return;
    NSDictionary<NSNumber *, NSValue *> *positions = nil;
    for (GAGlyphNavigationStep *step in steps) {
        if (!step.glyphIDs) continue;
        NSRange mapped = edits ? GARemapSourceRangeThroughEdits(step.range, edits) : NSMakeRange(NSNotFound, 0);
        if (!rebindOnly) step.pendingSourceAnchor = nil;
        if ([step matchesSourceAtRange:mapped inText:text]) {
            if (!rebindOnly) step.range = mapped;
            // During composition the editor cannot assign IDs. Keep the known source.
            step.sourceIDs = [self.sidebarViewController sourceIDsForCurrentRange:mapped
                                                                        restoring:step.sourceIDs] ?: step.sourceIDs;
        } else if (!rebindOnly) {
            if (!positions) positions = [self.sidebarViewController currentSourceLocations];
            step.range = [step sourceRangeInText:text positions:positions];
        }
    }
}

- (void)cancelLayoutNavigation {
    [self cancelLayoutNavigationPreservingGlyphEdits:NO];
}

- (void)cancelLayoutNavigationPreservingGlyphEdits:(BOOL)preserve {
    GAGlyphOperation *active = self.glyphOperations.firstObject;
    if (!self.applyingGlyphOperation && !self.presentingGlyphState && !self.suppressNavigationRecording) {
        if (self.pendingNavigation.opensSingleGlyph) {
            self.pendingNavigation.opensSingleGlyph = NO;
            self.pendingNavigation.previousStep = [self currentNavigationStep];
            self.pendingNavigation.selectionBeforeInput = [self sidebarNavigationStep];
        }
        self.pendingLayoutSelection.doubleClick = NO;
        self.pendingLayoutSelection.completion = nil;
        BOOL dependentEdit = NO;
        for (GAGlyphOperation *operation in self.glyphOperations.reverseObjectEnumerator) {
            if (operation.kind == GAGlyphOperationHistory) {
                if (!preserve || !dependentEdit) operation.historyNavigation = nil;
            } else if (operation.kind != GAGlyphOperationRecordNavigation) {
                if (operation.kind == GAGlyphOperationAppend) operation.departure = nil;
                dependentEdit = YES;
            }
        }
        [self recordReadyGlyphDepartures];
        if (preserve && active.kind == GAGlyphOperationHistory && active.historyNavigation) return;
    }
    [self.historyLookup cancel];
    self.historyLookup = nil;
    if (self.pendingFilterNavigationStep) [self cancelGlyphFilterRequest];
    if (active.kind == GAGlyphOperationHistory && active.applied) [self scheduleGlyphOperations];
}

- (void)cancelPendingNavigation {
    self.pendingNavigation = nil;
    [self cancelLayoutNavigation];
}

- (BOOL)showsMetrics {
    return self.detailViewController.showsMetrics;
}

- (void)toggleShowsMetrics {
    if (!GAViewModeSupportsMetrics(_viewMode)) return;
    self.detailViewController.showsMetrics = !self.showsMetrics;
}

- (BOOL)canZoom:(GAZoomTarget)target by:(CGFloat)factor {
    return [self.detailViewController canZoom:target by:factor];
}

- (void)zoomIn {
    [self.detailViewController zoomIn];
}

- (void)zoomOut {
    [self.detailViewController zoomOut];
}

- (void)zoomMetricsIn {
    [self.detailViewController zoomBoundingBoxIn];
}

- (void)zoomMetricsOut {
    [self.detailViewController zoomBoundingBoxOut];
}

- (void)resetZoom {
    [self.detailViewController resetZoom];
}

- (NSMutableDictionary *)currentOpeningSettings {
    NSMutableDictionary *settings = [self.detailViewController.currentPreviewSettings mutableCopy];
    CGFloat sidebarWidth = self.sidebarHidden ? self.sidebarExpandedWidth
        : NSWidth(self.sidebarViewController.view.frame);
    [settings addEntriesFromDictionary:@{
        @"viewMode":@(self.viewMode),
        @"glyphNavigation":@(self.glyphNavigationEnabled),
        @"vertical":@(self.verticalWriting), @"alignment":@(self.textAlignment),
        @"underlined":@(self.underlined), @"struckThrough":@(self.struckThrough),
        @"outlined":@(self.outlined), @"baseWritingDirection":@(self.baseWritingDirection),
        @"typesettingLanguageTag":self.typesettingLanguageTag,
        @"windowSize":NSStringFromSize(self.window.frame.size),
        @"sidebarHidden":@(self.sidebarHidden),
        @"glyphGalleryOpen":@(self.glyphGalleryOpen),
        @"sidebarWidth":@(sidebarWidth),
    }];
    return settings;
}

- (void)saveOpeningSettings {
    NSMutableDictionary *settings = self.currentOpeningSettings;
    BOOL fullScreen = (self.window.styleMask & NSWindowStyleMaskFullScreen) != 0;
    settings[@"fullScreen"] = @(fullScreen);
    if (fullScreen) settings[@"windowSize"] = NSStringFromSize(self.windowedSize);
    [NSUserDefaults.standardUserDefaults setObject:settings forKey:GAOpeningSettingsKey];
}

+ (void)restoreOpeningSettings {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:GAOpeningSettingsKey];
}

- (void)setUnderlined:(BOOL)enabled {
    _underlined = enabled;
    [self.detailViewController setUnderlined:enabled];
}

- (void)setStruckThrough:(BOOL)enabled {
    _struckThrough = enabled;
    [self.detailViewController setStruckThrough:enabled];
}

- (void)setOutlined:(BOOL)enabled {
    _outlined = enabled;
    [self.detailViewController setOutlined:enabled];
}

- (void)setBaseWritingDirection:(NSWritingDirection)direction {
    [self closeGlyphPopover];
    [self cancelLayoutNavigation];
    _baseWritingDirection = direction;
    [self.detailViewController setBaseWritingDirection:direction];
}

- (BOOL)hasRightToLeftLanguages {
    return self.fontDocument.hasRightToLeftLanguages;
}

- (NSArray<NSString *> *)typesettingLanguageTags {
    return self.fontDocument.typesettingLanguageTags ?: @[];
}

- (void)setTypesettingLanguageTag:(NSString *)tag {
    [self closeGlyphPopover];
    NSString *identifier = GAIdentifierForOpenTypeLanguage(tag);
    if (tag.length && (!identifier || ![self.typesettingLanguageTags containsObject:tag])) return;
    [self cancelLayoutNavigation];
    _typesettingLanguageTag = tag.copy;
    [self.detailViewController setTypesettingLanguage:identifier ?: @""];
}

- (void)adjustLineHeight:(NSInteger)steps {
    [self closeGlyphPopover];
    if (GAViewModeSupportsTextLayout(self.viewMode))
        [self.detailViewController adjustLineHeight:steps];
}

- (BOOL)hasFonts { return self.fontURL != nil; }

- (GAPreviewColors *)previewColors {
    return self.detailViewController.previewColors;
}

- (void)applyPreviewColorRepresentation:(NSDictionary<NSString *, NSData *> *)representation {
    [self.detailViewController applyPreviewColorRepresentation:representation];
}

- (void)applyComparisonColors:(GAPreviewColors *)colors {
    [self.previewColors applyComparisonColors:colors];
    [self.detailViewController refreshPreviewColors];
}

- (void)setPreviewColor:(NSColor *)color forRole:(GAPreviewColorRole)role {
    [self.previewColors setColor:color forRole:role];
    [self.detailViewController refreshPreviewColors];
}

- (void)followSystemColors {
    [self.previewColors followSystem];
    [self.detailViewController refreshPreviewColors];
}

- (void)setTextAlignment:(NSTextAlignment)alignment {
    [self closeGlyphPopover];
    _textAlignment = alignment;
    [self.detailViewController setTextAlignment:alignment];
}

- (void)setVerticalWriting:(BOOL)vertical {
    [self closeGlyphPopover];
    [self cancelLayoutNavigation];
    _verticalWriting = vertical;
    [self.detailViewController setWritingDirectionVertical:vertical];
}

- (void)applyFontFeatureChoices {
    [self closeGlyphPopover];
    [self cancelLayoutNavigation];
    [self.detailViewController setFeatureSettings:self.fontFeatures.settings ?: @[]];
}

- (void)appendAllGlyphEntry:(GAAllGlyphEntry *)entry {
    GAGlyphOperation *operation = [GAGlyphOperation new];
    operation.entry = entry;
    if (self.glyphNavigationEnabled) operation.departure = [self currentNavigationStep];
    [self enqueueAppend:operation];
}

- (void)enqueueAppend:(GAGlyphOperation *)operation {
    operation.kind = GAGlyphOperationAppend;
    [self enqueueGlyphOperation:operation];
    if (self.glyphOperations.firstObject.kind == GAGlyphOperationAppend) [self drainGlyphOperations];
}

- (void)applyAllGlyphEntry:(GAAllGlyphEntry *)entry navigationOrigin:(GAGlyphNavigationStep *)origin {
    NSNumber *scalar = GAInputScalarForGlyph(entry.unicodeScalars);
    BOOL needsSelection = scalar == nil;
    if (needsSelection) {
        // The clicked glyph has no Unicode mapping of its own. Borrow the first
        // mapping from its replacement set and pin the clicked glyph with a run.
        scalar = [self.fontDocument unicodeScalarForReplacementOfGlyph:entry.glyphID];
    }
    NSString *string = scalar != nil ? GAStringFromUnicodeScalars(@[scalar]) : @"\uFFFD";
    if (!string.length) return;
    NSArray<NSNumber *> *glyphIDs = @[entry.glyphID];
    GAGlyphSelection *selection;
    if (needsSelection) {
        selection = [[GAGlyphSelection alloc] initWithSourceText:string
                                                        glyphIDs:glyphIDs
                                                        ligature:NO];
    }
    NSUInteger generation = self.workerGeneration;
    if (![self.sidebarViewController appendInputString:string
                                       selection:selection
                               selectingGlyphIDs:glyphIDs
                                      actionName:NSLocalizedString(@"Add Glyph", @"Undo action for adding a glyph")]) return;
    if (!self.glyphNavigationEnabled) [self.sidebarViewController focusInput];
    GAPendingNavigation *pending = self.pendingNavigation;
    if (pending && origin && self.workerGeneration != generation) {
        pending.opensSingleGlyph = YES;
        pending.previousStep = origin.filterChange ||
            (![origin.glyphIDs isEqualToArray:glyphIDs] &&
             ![self.navigation canReplaceGridOrigin:origin]) ? origin : nil;
        pending.selectionBeforeInput = nil;
    }
}

#pragma mark - Window and input focus

- (void)handlePrimaryClick:(NSView *)hit {
    [self closeGlyphPopover];
    if ([hit isDescendantOf:self.backToolbarItem.view]) return;
    BOOL preview = [hit isDescendantOf:self.detailViewController.view];
    BOOL sidebar = [hit isDescendantOf:self.sidebarViewController.view];
    if (!preview && !sidebar) return;
    [self discardPendingGlyphSelection];
    if (self.pendingNavigation.opensSingleGlyph || self.pendingFilterNavigationStep)
        self.pendingNavigation = nil;
    [self cancelLayoutNavigationPreservingGlyphEdits:YES];
    BOOL glyphList = (sidebar && [hit.enclosingScrollView.documentView isKindOfClass:NSTableView.class]) ||
        (self.detailViewController.glyphGalleryView &&
         [hit isDescendantOf:self.detailViewController.glyphGalleryView]);
    if (glyphList) [self.sidebarViewController cancelPendingGlyphSelection];
}

- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldReceiveTouch:(NSTouch *)touch {
    if (touch.type != NSTouchTypeDirect) return NO;
    if (gesture == self.galleryTouchPan) {
        NSView *canvas = self.detailViewController.view;
        NSPoint point = [touch locationInView:canvas];
        return !self.sidebarTransitionInProgress && self.glyphGalleryAvailable &&
            NSPointInRect(point, canvas.bounds);
    }
    GATouchClickObserver *click = (GATouchClickObserver *)gesture;
    NSView *hit = [(GADropWindow *)self.window viewAtWindowPoint:[touch locationInView:nil]];
    if (GAViewOwnsPrimaryClick(hit)) {
        // Keep observing the native drag without preparing a second click path.
        click.onClick = nil;
        return YES;
    }
    BOOL mouseCompatibleTap = [hit isKindOfClass:GAFontTitleField.class];
    // Save the work that predates this touch. A child control may publish a
    // new request before this observer's action runs; that request must survive.
    GAPendingNavigation *pending = self.pendingNavigation;
    GAGlyphNavigationStep *filter = self.pendingFilterNavigationStep;
    NSProgress *lookup = self.historyLookup;
    GAGlyphOperation *operation = self.glyphOperations.lastObject;
    NSUInteger selectionRevision = self.glyphSelectionRevision;
    NSUInteger generation = self.workerGeneration;
    __weak typeof(self) weakSelf = self;
    click.onClick = ^{
        GAMainWindowController *controller = weakSelf;
        if (!controller) return;
        if (!mouseCompatibleTap && controller.pendingNavigation == pending && controller.pendingFilterNavigationStep == filter &&
            controller.historyLookup == lookup &&
            controller.glyphOperations.lastObject == operation && controller.glyphSelectionRevision == selectionRevision &&
            controller.workerGeneration == generation)
            [controller handlePrimaryClick:hit];
        [controller closeGalleryNamePopoverOutsideView:hit];
    };
    return YES;
}

- (void)handleTouchClick:(GATouchClickObserver *)gesture {
    if (gesture.onClick) gesture.onClick();
}

- (BOOL)gestureRecognizerShouldBegin:(NSGestureRecognizer *)gesture {
    if (gesture != self.galleryTouchPan) return YES;
    NSPoint movement = [self.galleryTouchPan translationInView:self.detailViewController.view];
    if (self.detailViewController.view.flipped) movement.y = -movement.y;
    return !self.sidebarTransitionInProgress && self.glyphGalleryAvailable &&
        GAModifiersAre(GAGestureModifierFlags(gesture), 0) && fabs(movement.y) > fabs(movement.x) &&
        (self.glyphGalleryOpen ? movement.y < 0 : movement.y > 0);
}

- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture
    shouldBeRequiredToFailByGestureRecognizer:(NSGestureRecognizer *)other {
    if (gesture != self.galleryTouchPan ||
        (![other isKindOfClass:NSPressGestureRecognizer.class] && ![other isKindOfClass:NSPanGestureRecognizer.class])) return NO;
    // Canvas window dragging waits for the drawer's initial direction. Keep
    // the gallery's own scrolling and information press independent.
    NSView *gallery = self.detailViewController.glyphGalleryView;
    return !gallery || ![other.view isDescendantOf:gallery];
}

- (BOOL)handleGlyphKeyEvent:(NSEvent *)event {
    if ([self.window.firstResponder isKindOfClass:NSText.class]) return NO;
    if ([self navigateGlyphPopoverForEvent:event]) return YES;
    BOOL sideways = event.keyCode == 123 || event.keyCode == 124;
    BOOL vertical = event.keyCode == 125 || event.keyCode == 126;
    BOOL plain = GAModifiersAre(event.modifierFlags, 0);
    BOOL command = GAModifiersAre(event.modifierFlags, NSEventModifierFlagCommand);
    if (sideways && command) {
        if (event.keyCode == 123) [self navigateBack:nil];
        if (event.keyCode == 124 && self.canNavigateForward) [self navigateForward:nil];
        return YES;
    }
    if ([self.glyphPopover.contentViewController isKindOfClass:GAGlyphChoicesController.class]) return NO;
    if (GAIsGlyphDeletionKey(event)) [self requestGlyphDeletionForEvent:event];
    else if (GAIsGlyphActivationKey(event) &&
             (!self.sidebarHidden || self.viewMode == GAViewModeSingleGlyph)) {
        [self.sidebarViewController.galleryCollectionView prepareKeyboardSelection];
        [self requestGlyphActivationInserting:GAModifiersAre(event.modifierFlags, NSEventModifierFlagShift)];
    } else if (GAIsGlyphNavigationKey(event, YES)) {
        BOOL preview = self.sidebarHidden && self.viewMode != GAViewModeSingleGlyph;
        BOOL verticalPage = preview && self.viewMode == GAViewModeMultiCharacter && self.verticalWriting;
        if (preview && (command || (verticalPage ? sideways : vertical))) return NO;
        BOOL gallery = self.sidebarHidden && self.viewMode == GAViewModeSingleGlyph && self.glyphGalleryOpen;
        [self.sidebarViewController.galleryCollectionView prepareKeyboardSelection];
        GAGlyphTarget *previousEdit = self.glyphEditTarget;
        [self.sidebarViewController navigateGlyphForward:event.keyCode == 124 || event.keyCode == 125
            byGroup:plain && ((gallery || verticalPage) ? vertical : sideways) toEdge:command];
        if (self.glyphEditTarget == previousEdit) {
            self.glyphEditTarget = nil;
            self.glyphSelectionRevision++;
            [self discardPendingGlyphSelection];
        }
    } else {
        if (event.keyCode == 49 && plain && self.sidebarHidden && self.viewMode == GAViewModeSingleGlyph) {
            self.glyphGalleryOpen = !self.glyphGalleryOpen;
            [self updateGlyphGalleryAnimated:YES];
            return YES;
        }
        return NO;
    }
    return YES;
}

- (void)copy:(id)sender {
    [self.sidebarViewController copy:sender];
}

- (BOOL)canAppendPastedText {
    return self.fontDocument && ![self.window.firstResponder isKindOfClass:NSText.class];
}

- (void)paste:(id)sender {
    if (!self.canAppendPastedText) return;
    NSString *text = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
    if (!text.length) return;
    [self discardPendingGlyphSelection];
    GAGlyphOperation *operation = [GAGlyphOperation new];
    operation.pastedText = GANormalizeInputLineBreaks(text);
    [self enqueueAppend:operation];
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    if (item.action == @selector(paste:))
        return self.canAppendPastedText &&
            [NSPasteboard.generalPasteboard availableTypeFromArray:@[NSPasteboardTypeString]] != nil;
    if (item.action == @selector(copy:)) {
        return self.sidebarHidden && self.viewMode == GAViewModeSingleGlyph &&
            [self.sidebarViewController validateUserInterfaceItem:item];
    }
    return YES;
}

- (void)keyDown:(NSEvent *)event {
    if ([self.sidebarViewController performGlyphDeletionForEvent:event]) return;
    if (self.sidebarHidden && [self.detailViewController performPreviewScrollCommand:GAPreviewCommandForEvent(event)]) return;
    [super keyDown:event];
}

- (void)windowWillClose:(NSNotification *)notification {
    [self cancelLayoutNavigation];
    if (notification.object == self.window) {
        [self invalidateBackToolbarItem];
        self.sidebarTransitionInProgress = NO;
        [self cancelGlyphFilterRequest];
        self.pendingFontInstallation = nil;
        @synchronized (self) {
            self.fontLoadGeneration += 1;
            self.installedFontGeneration = 0;
        }
        [self invalidateWorkerQueries];
        [self cancelGlyphOperations];
        [self.variationPopover close];
    }
}

- (void)windowDidResize:(NSNotification *)notification {
    [self closeGlyphPopover];
    self.toolbarInputWidthLimit.constant = NSWidth(self.window.frame);
}

- (void)windowWillEnterFullScreen:(NSNotification *)notification {
    self.windowedSize = self.window.frame.size;
    self.opensFullScreen = NO;
}

- (BOOL)windowShouldZoom:(NSWindow *)window toFrame:(NSRect)newFrame {
    NSEvent *event = NSApp.currentEvent;
    BOOL doubleClick = (event.type == NSEventTypeLeftMouseDown ||
                        event.type == NSEventTypeLeftMouseUp) && event.clickCount == 2;
    return !(doubleClick && event.window == window &&
             ((GADropWindow *)window).lastMouseDownWasGlyphDoubleClick);
}

- (void)windowDidBecomeKey:(NSNotification *)notification {
    if (notification.object != self.window) return;
    [self.sidebarViewController setGlyphListDimmed:NO];
    if (self.didFocusInitialField) {
        return;
    }
    self.didFocusInitialField = YES;
    if (!self.duplicateState) [self.sidebarViewController focusInput];
    else if (self.duplicateState.inputSelection.location != NSNotFound)
        [self.sidebarViewController restoreInputSelection:self.duplicateState.inputSelection];
    else [self.sidebarViewController focusGlyphList];
}

- (void)windowDidResignKey:(NSNotification *)notification {
    if (notification.object != self.window) return;
    self.repeatingDeletion = nil;
    if (!self.glyphPopover.shown) [self closeGlyphPopover];
    [self.sidebarViewController setGlyphListDimmed:YES];
}

- (NSText *)windowWillReturnFieldEditor:(NSWindow *)sender toObject:(id)client {
    return [self.sidebarViewController fieldEditorForControl:client];
}

- (void)handleInputBlankClick:(NSNotification *)notification {
    NSEvent *event = notification.object;
    NSWindow *window = event.window;
    if (window == nil) return;
    BOOL mainClick = window == self.window;
    if (mainClick && [[(GADropWindow *)window viewAtWindowPoint:event.locationInWindow]
                         isDescendantOf:self.backToolbarItem.view]) return;
    if (!mainClick && window != self.variationPopover.contentViewController.view.window) return;
    if (!GAEndInputEditingOutsideWindow(window)) return;
    if (mainClick) {
        [self.sidebarViewController focusGlyphList];
    } else {
        [(GAVariationViewController *)self.variationPopover.contentViewController focusWindow];
    }
}

- (void)closeGalleryNamePopoverOutsideView:(NSView *)hit {
    NSScrollView *gallery = self.detailViewController.glyphGalleryView;
    if (gallery && ![hit isDescendantOf:gallery])
        [self.sidebarViewController.galleryCollectionView closeNamePopover];
}

#pragma mark - Toolbar

- (BOOL)isSidebarHidden {
    return self.sidebarItem.isCollapsed;
}

- (void)pinSidebarTitleAtFrame:(NSRect)frame {
    NSView *sidebar = self.sidebarViewController.view;
    [sidebar addSubview:self.fontTitleView];
    self.fontTitleView.translatesAutoresizingMaskIntoConstraints = NO;
    self.pinnedSidebarTitleConstraints = @[
        [self.fontTitleView.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:NSMinX(frame)],
        [self.fontTitleView.topAnchor constraintEqualToAnchor:sidebar.topAnchor constant:GATopOffsetInView(sidebar, frame)],
        [self.fontTitleView.heightAnchor constraintEqualToConstant:NSHeight(frame)],
        [self.fontTitleView.widthAnchor constraintLessThanOrEqualToAnchor:sidebar.widthAnchor
                                                               constant:-NSMinX(frame)],
    ];
    [NSLayoutConstraint activateConstraints:self.pinnedSidebarTitleConstraints];
}

- (void)unpinSidebarTitle {
    [NSLayoutConstraint deactivateConstraints:self.pinnedSidebarTitleConstraints];
    self.pinnedSidebarTitleConstraints = nil;
    [self.fontTitleView removeFromSuperview];
}

- (BOOL)glyphGalleryAvailable {
    BOOL hidden = self.sidebarTransitionInProgress ? self.sidebarTransitionHides : self.sidebarHidden;
    return hidden &&
        self.viewMode == GAViewModeSingleGlyph && self.lastSelectedVariant != nil;
}

- (void)glyphGalleryGeometryDidChange:(NSNotification *)notification {
    CGFloat height = self.detailViewController.glyphGalleryHeight;
    if (fabs(NSHeight(self.detailViewController.glyphGalleryView.frame) - height) <= 0.5) return;
    // Let NSScrollView finish retiling before updating the drawer constraint.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (fabs(NSHeight(self.detailViewController.glyphGalleryView.frame) - self.detailViewController.glyphGalleryHeight) > 0.5)
            [self updateGlyphGallery];
    });
}

- (void)beginGlyphGalleryGesture {
    self.galleryGestureTracking = YES;
    self.galleryGestureStartOpen = self.glyphGalleryOpen;
    self.galleryGestureAxis = NSEventGestureAxisNone;
}

- (void)beginGlyphGalleryVerticalGesture {
    self.galleryGestureAxis = NSEventGestureAxisVertical;
    // Both input paths resume at the current animated position without a jump.
    self.galleryGesturePosition = GAGlyphGalleryElasticPosition(
        self.detailViewController.glyphGalleryReveal, self.detailViewController.glyphGalleryHeight, YES);
}

- (void)moveGlyphGalleryBy:(CGFloat)delta {
    BOOL wasHidden = self.detailViewController.glyphGalleryView.hidden;
    self.galleryGesturePosition += delta;
    self.detailViewController.glyphGalleryReveal = GAGlyphGalleryElasticPosition(
        self.galleryGesturePosition, self.detailViewController.glyphGalleryHeight, NO);
    if (wasHidden) [self.sidebarViewController revealGlyphListSelection];
}

- (void)endGlyphGalleryGestureCancelled:(BOOL)cancelled {
    if (self.galleryGestureAxis == NSEventGestureAxisVertical) {
        self.glyphGalleryOpen = cancelled ? self.galleryGestureStartOpen
            : self.detailViewController.glyphGalleryReveal > self.detailViewController.glyphGalleryHeight * 0.5;
        [self updateGlyphGalleryAnimated:YES];
    }
    self.galleryGestureTracking = NO;
}

- (void)handleGlyphGalleryTouchPan:(NSPanGestureRecognizer *)gesture {
    [self.detailViewController.boundingBoxView cancelTouchWindowDrag];
    if (gesture.state == NSGestureRecognizerStateBegan) {
        [self beginGlyphGalleryGesture];
        [self beginGlyphGalleryVerticalGesture];
        self.galleryTouchTranslation = 0;
    }
    if (!self.galleryGestureTracking) return;
    BOOL cancelled = gesture.state == NSGestureRecognizerStateCancelled ||
        !GAModifiersAre(GAGestureModifierFlags(gesture), 0);
    if (!cancelled) {
        CGFloat translation = [gesture translationInView:self.detailViewController.view].y;
        if (self.detailViewController.view.flipped) translation = -translation;
        [self moveGlyphGalleryBy:translation - self.galleryTouchTranslation];
        self.galleryTouchTranslation = translation;
    }
    if (cancelled || gesture.state == NSGestureRecognizerStateEnded)
        [self endGlyphGalleryGestureCancelled:cancelled];
}

- (BOOL)handleGlyphGalleryScroll:(NSEvent *)event {
    if (self.sidebarTransitionInProgress || !self.glyphGalleryAvailable) return NO;
    if (!GAModifiersAre(event.modifierFlags, 0)) {
        if (self.galleryGestureTracking) [self endGlyphGalleryGestureCancelled:YES];
        return NO;
    }
    if (event.momentumPhase != NSEventPhaseNone)
        return self.galleryGestureAxis == NSEventGestureAxisVertical ||
            (self.galleryGestureAxis == NSEventGestureAxisNone && fabs(event.scrollingDeltaY) > fabs(event.scrollingDeltaX));
    // Follow the system's content scrolling direction, including Natural
    // Scrolling. Upward content motion reveals the drawer.
    CGFloat delta = -event.scrollingDeltaY;
    if (event.hasPreciseScrollingDeltas && event.phase != NSEventPhaseNone) {
        if ((event.phase & NSEventPhaseBegan) ||
            (!self.galleryGestureTracking && (event.phase & NSEventPhaseChanged)))
            [self beginGlyphGalleryGesture];
        if (!self.galleryGestureTracking) return NO;
        if (self.galleryGestureAxis == NSEventGestureAxisNone &&
            (event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0)) {
            if (fabs(event.scrollingDeltaY) > fabs(event.scrollingDeltaX))
                [self beginGlyphGalleryVerticalGesture];
            else self.galleryGestureAxis = NSEventGestureAxisHorizontal;
        }
        BOOL vertical = self.galleryGestureAxis == NSEventGestureAxisVertical;
        if (vertical && !(event.phase & NSEventPhaseCancelled)) [self moveGlyphGalleryBy:delta];
        if (event.phase & (NSEventPhaseEnded | NSEventPhaseCancelled))
            [self endGlyphGalleryGestureCancelled:(event.phase & NSEventPhaseCancelled) != 0];
        return vertical;
    }
    if (fabs(event.scrollingDeltaY) <= fabs(event.scrollingDeltaX)) return NO;
    BOOL visible = delta > 0;
    if (self.glyphGalleryOpen != visible) {
        self.glyphGalleryOpen = visible;
        [self updateGlyphGalleryAnimated:YES];
    }
    return YES;
}

- (void)updateGlyphGallery {
    [self updateGlyphGalleryAnimated:NO];
}

- (void)updateGlyphGalleryAnimated:(BOOL)animated {
    self.galleryGestureTracking = NO;
    BOOL shows = self.glyphGalleryOpen && self.glyphGalleryAvailable;
    NSView *gallery = self.detailViewController.glyphGalleryView;
    BOOL hadFocus = GAResponderIsInView(self.window.firstResponder, gallery);
    BOOL changed = self.detailViewController.showsGlyphGallery != shows;
    [self.detailViewController setShowsGlyphGallery:shows animated:animated];
    if (shows && changed) {
        [self.sidebarViewController revealGlyphListSelection];
        if (!self.sidebarTransitionInProgress && !self.sidebarViewController.inputFocused)
            [self.sidebarViewController focusGlyphList];
    }
    if (!shows && hadFocus) [self.window makeFirstResponder:nil];
}

- (void)toggleSidebar {
    [self closeGlyphPopover];
    if (self.sidebarTransitionInProgress) return;
    BOOL hidden = !self.sidebarHidden;
    NSWindow *window = self.window;
    NSRange selection = self.sidebarViewController.inputFocused
        ? self.sidebarViewController.inputSelectionRange : NSMakeRange(NSNotFound, 0);
    BOOL focusInSidebar = hidden && GAResponderIsInView(window.firstResponder, self.sidebarViewController.view);
    // Release the disappearing list before AppKit advances to the input field.
    if ((selection.location != NSNotFound || focusInSidebar) && ![window makeFirstResponder:nil]) return;

    self.sidebarTransitionHides = hidden;
    self.sidebarTransitionInProgress = YES;
    if (self.variationPopover.shown && !self.variationPopover.detached)
        [self.variationPopover close];

    BOOL animate = window.isVisible && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    NSRect titleFrame = NSZeroRect;
    if (hidden) {
        [window.contentView.superview layoutSubtreeIfNeeded];
        self.sidebarExpandedWidth = NSWidth(self.sidebarViewController.view.frame);
        titleFrame = [self.sidebarViewController.view convertRect:self.fontTitleView.bounds
                                                       fromView:self.fontTitleView];
        [self.sidebarViewController setSidebarContentTopPinned:YES];
    }
    window.toolbarStyle = hidden || GAUsesMacOS26Layout()
        ? NSWindowToolbarStyleUnified : NSWindowToolbarStyleUnifiedCompact;
    [self updateSidebarAccessoryTopInsetForHiddenSidebar:hidden];
    [self.detailViewController setUsesToolbarSafeArea:hidden];
    if (!hidden) [self unpinSidebarTitle];
    [self updateToolbarForHiddenSidebar:hidden];
    if (hidden) [self pinSidebarTitleAtFrame:titleFrame];
    [self updateGlyphGallery];
    [window.contentView.superview layoutSubtreeIfNeeded];
    if (!hidden) [self.sidebarViewController revealGlyphListSelection];
    __weak typeof(self) weakSelf = self;
    void (^finish)(void) = ^{
        GAMainWindowController *controller = weakSelf;
        if (!controller.sidebarTransitionInProgress) return;
        NSWindow *currentWindow = controller.window;
        NSRange restoreSelection = selection;
        if (!hidden) {
            if (selection.location != NSNotFound && controller.sidebarViewController.inputFocused) {
                restoreSelection = controller.sidebarViewController.inputSelectionRange;
                [currentWindow makeFirstResponder:nil];
            }
            [controller.sidebarViewController setSidebarContentTopPinned:NO];
        }
        controller.sidebarTransitionInProgress = NO;
        NSResponder *responder = currentWindow.firstResponder;
        BOOL focusInHiddenSidebar = hidden && GAResponderIsInView(responder, controller.sidebarViewController.view);
        if (responder == currentWindow || focusInHiddenSidebar) {
            if (restoreSelection.location != NSNotFound) {
                [currentWindow.contentView.superview layoutSubtreeIfNeeded];
                [controller.sidebarViewController restoreInputSelection:restoreSelection];
            } else {
                [controller.sidebarViewController focusGlyphList];
            }
        }
        [controller updateGlyphGallery];
        if (!hidden) {
            [currentWindow invalidateCursorRectsForView:controller.titleFontNameField];
        }
    };
    if (animate) {
        [NSAnimationContext runAnimationGroup:^(__unused NSAnimationContext *context) {
            self.sidebarItem.animator.collapsed = hidden;
        } completionHandler:finish];
    } else {
        self.sidebarItem.collapsed = hidden;
        finish();
    }
}

- (void)updateToolbarForHiddenSidebar:(BOOL)hidden {
    NSWindow *window = self.window;
    NSToolbar *toolbar = window.toolbar;
    [self.sidebarViewController useInputInToolbar:hidden];
    if (hidden) {
        if (!self.toolbarInputWidthLimit) {
            self.toolbarInputWidthLimit = [self.sidebarViewController.toolbarInputField.widthAnchor
                constraintLessThanOrEqualToConstant:NSWidth(window.frame)];
            self.toolbarInputWidthLimit.active = YES;
        }
        self.toolbarInputWidthLimit.constant = NSWidth(window.frame);
        [self.sidebarViewController setToolbarInputPlaceholder:self.titleFontNameField.stringValue];
    }
    [self invalidateBackToolbarItem];
    while (toolbar.items.count > 0) [toolbar removeItemAtIndex:toolbar.items.count - 1];
    if (hidden) {
        [toolbar insertItemWithItemIdentifier:GATextInputItem atIndex:0];
        [toolbar insertItemWithItemIdentifier:NSToolbarFlexibleSpaceItemIdentifier atIndex:toolbar.items.count];
    } else {
        [toolbar insertItemWithItemIdentifier:GAFontNameItem atIndex:0];
        [toolbar insertItemWithItemIdentifier:NSToolbarSidebarTrackingSeparatorItemIdentifier atIndex:1];
    }
    if (self.glyphNavigationEnabled)
        [self updateToolbarButton:GABackItem visible:YES];
    if (hidden) [self updateToolbarVariationItem];
    window.initialFirstResponder = hidden ? self.sidebarViewController.toolbarInputField : nil;
}

- (void)updateSidebarAccessoryTopInsetForHiddenSidebar:(BOOL)hidden {
    if (!GAUsesMacOS26Layout()) return;
    // Move the accessory's safe area, rather than clipping its input above
    // the accessory. Keep the detail pane's inherited top safe area unchanged.
    CGFloat offset = hidden ? 0 : GAMacOS26SidebarInputTopOffset;
    self.splitViewController.view.additionalSafeAreaInsets = NSEdgeInsetsMake(offset, 0, 0, 0);
    self.detailViewController.view.additionalSafeAreaInsets = NSEdgeInsetsMake(-offset, 0, 0, 0);
}

- (void)updateToolbarVariationItem {
    [self updateToolbarButton:GAVariationItem visible:self.fontResource.axes.count > 0];
}

- (void)updateToolbarButton:(NSToolbarItemIdentifier)identifier visible:(BOOL)visible {
    NSToolbar *toolbar = self.window.toolbar;
    NSUInteger index = GAIndexOfToolbarItem(toolbar, identifier);
    if (visible == (index != NSNotFound)) return;

    // The toolbar is rebuilt before the sidebar's collapsed state changes.
    NSUInteger inputIndex = GAIndexOfToolbarItem(toolbar, GATextInputItem);
    BOOL hasInput = inputIndex != NSNotFound;
    if (visible) {
        BOOL back = [identifier isEqualToString:GABackItem];
        index = back ? (hasInput ? 0 : 2) : inputIndex;
        [toolbar insertItemWithItemIdentifier:identifier atIndex:index];
    } else {
        [toolbar removeItemAtIndex:index];
    }
    if (hasInput) GAUpdateToolbarGrouping(self.window, GAToolbarGroupCount(NSWidth(self.window.frame)));
}

- (NSArray<NSToolbarItemIdentifier> *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar {
    return @[GAFontNameItem, NSToolbarSidebarTrackingSeparatorItemIdentifier];
}

- (NSArray<NSToolbarItemIdentifier> *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar {
    return @[GAFontNameItem, NSToolbarSidebarTrackingSeparatorItemIdentifier,
             GATextInputItem, GAVariationItem, GABackItem,
             NSToolbarFlexibleSpaceItemIdentifier];
}

- (NSSet<NSToolbarItemIdentifier> *)toolbarImmovableItemIdentifiers:(NSToolbar *)toolbar {
    return [NSSet setWithArray:[self toolbarAllowedItemIdentifiers:toolbar]];
}

- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar
     itemForItemIdentifier:(NSToolbarItemIdentifier)itemIdentifier
 willBeInsertedIntoToolbar:(BOOL)flag {
    if ([itemIdentifier isEqualToString:NSToolbarSidebarTrackingSeparatorItemIdentifier]) {
        return [NSTrackingSeparatorToolbarItem
            trackingSeparatorToolbarItemWithIdentifier:itemIdentifier
                                             splitView:self.splitViewController.splitView
                                          dividerIndex:0];
    }

    NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:itemIdentifier];
    if ([itemIdentifier isEqualToString:GABackItem]) {
        item.label = NSLocalizedString(@"Back", @"Return to the previous glyph or view");
        NSImage *image = [NSImage imageWithSystemSymbolName:@"chevron.backward" accessibilityDescription:item.label];
        if (@available(macOS 27.0, *)) {
            // The toolbar is rebuilt before the sidebar's collapsed state changes.
            if (GAIndexOfToolbarItem(toolbar, GATextInputItem) == NSNotFound) {
                image = [image imageWithSymbolConfiguration:
                    [NSImageSymbolConfiguration configurationWithScale:NSImageSymbolScaleMedium]];
            }
        }
        NSMenu *history = [[NSMenu alloc] initWithTitle:NSLocalizedString(@"Navigation", @"Toggle navigation")];
        history.autoenablesItems = NO;
        history.delegate = self;
        item.view = [[GABackToolbarHostView alloc] initWithImage:image
            history:history target:self action:@selector(navigateBack:)];
        NSMenuItem *overflow = [[NSMenuItem alloc] initWithTitle:item.label action:nil keyEquivalent:@""];
        overflow.submenu = history;
        item.menuFormRepresentation = overflow;
        item.autovalidates = NO;
        self.backToolbarItem = item;
        [self updateNavigationButton];
        return item;
    }
    if ([itemIdentifier isEqualToString:GATextInputItem]) {
        item.label = NSLocalizedString(@"Enter text", @"Enter text");
        item.view = self.sidebarViewController.toolbarInputField;
        if (@available(macOS 26.0, *)) item.bordered = YES;
        item.visibilityPriority = NSToolbarItemVisibilityPriorityHigh;
        return item;
    }
    if ([itemIdentifier isEqualToString:GAVariationItem]) {
        item.label = self.variationButton.accessibilityLabel;
        item.image = self.variationButton.image;
        item.target = self;
        item.action = @selector(showVariations:);
        item.bordered = YES;
        if (@available(macOS 14.0, *)) return item;
        NSButton *button = [NSButton buttonWithImage:item.image target:self action:item.action];
        button.bezelStyle = NSBezelStyleToolbar;
        button.accessibilityLabel = item.label;
        item.view = button;
        return item;
    }
    if (![itemIdentifier isEqualToString:GAFontNameItem]) return nil;
    item.label = NSLocalizedString(@"Font Name", @"Font Name");
    item.view = self.fontTitleView;
    // Explicitly opt out of toolbar glass on macOS 26 and later.
    item.bordered = NO;
    CGFloat titleHeight = MAX(22, self.titleFontNameField.fittingSize.height);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    item.minSize = NSMakeSize(0, titleHeight);
    item.maxSize = NSMakeSize(500, titleHeight);
#pragma clang diagnostic pop
    return item;
}

#pragma mark - Font loading

- (NSURL *)fontURL {
    return self.fontDocument.fontURL;
}

+ (NSDictionary *)defaultPreviewColorRepresentation {
    return [NSUserDefaults.standardUserDefaults dictionaryForKey:GAOpeningSettingsKey][@"colors"] ?: @{};
}

- (GAFontChoice *)fontChoiceForComparison {
    if (!self.fontFileURL || !self.fontResource) return nil;
    NSWindow *axes = self.variationPopover.contentViewController.view.window;
    if ([axes.firstResponder isKindOfClass:NSTextView.class] && ![axes makeFirstResponder:nil]) return nil;
    return [[GAFontChoice alloc] initWithURL:self.fontFileURL reference:self.fontFileReference
        resource:self.fontResource instance:[self.fontResource instanceAtCoordinates:self.variationCoordinates]];
}

- (void)loadChoice:(GAFontChoice *)choice comparisonText:(NSString *)text hit:(GAGlyphLayoutRun *)hit {
    if (text.length) [self replaceInputText:text];
    self.openingGlyphHit = hit && [self.inputText isEqualToString:text] ? hit : nil;
    [self loadChoice:choice usingInstance:text != nil];
}

- (void)loadChoice:(GAFontChoice *)choice usingInstance:(BOOL)useInstance {
    GAFontResource *resource = choice.resource;
    _fontFileURL = choice.currentURL;
    _fontFileReference = choice.fileReference;
    [self cancelGlyphFilterRequest];
    [self clearNavigationHistory];
    [self updateNavigationButton];
    [self.variationPopover close];
    self.fontResource = resource;
    self.variationCoordinates = (useInstance ? choice.instance.coordinates : nil) ?: resource.defaultCoordinates;
    self.variationButton.hidden = resource.axes.count == 0;
    if (self.sidebarHidden) [self updateToolbarVariationItem];
    CTFontDescriptorRef descriptor = useInstance ? [choice copyDescriptor] : (CTFontDescriptorRef)CFRetain(resource.defaultDescriptor);
    [self loadDescriptor:descriptor url:_fontFileURL preservingSelection:NO];
    CFRelease(descriptor);
}

- (void)loadDescriptor:(CTFontDescriptorRef)descriptor
                   url:(NSURL *)url
   preservingSelection:(BOOL)preserve {
    [self closeGlyphPopover];
    [self cancelPendingNavigation];
    self.pendingFontInstallation = nil;
    CTFontDescriptorRef retained = (CTFontDescriptorRef)CFRetain(descriptor);
    NSUInteger request;
    @synchronized (self) { request = ++self.fontLoadGeneration; }
    GAFontDocument *source = preserve ? self.fontDocument : nil;
    __weak typeof(self) weakSelf = self;
    // Serial construction coalesces queued slider events without delaying live previews.
    dispatch_async(self.fontQueue, ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self == nil) { CFRelease(retained); return; }
        @synchronized (self) {
            if (request != self.fontLoadGeneration) { CFRelease(retained); return; }
        }
        GAFontDocument *document = source != nil ? [source documentWithDescriptor:retained]
            : [[GAFontDocument alloc] initWithDescriptor:retained URL:url];
        CFRelease(retained);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (request != self.fontLoadGeneration) return;
            if (document == nil) {
                [self showFontOpenError:url];
                return;
            }
            if (![self hasPendingGlyphDeletion]) {
                [self installFontDocument:document url:url preservingSelection:preserve request:request];
                return;
            }
            self.pendingFontInstallation = ^{
                // Earlier deletions may have recorded new steps in the outgoing font.
                if (!preserve) [weakSelf clearNavigationHistory];
                [weakSelf installFontDocument:document url:url preservingSelection:preserve request:request];
            };
            [self drainGlyphOperations];
        });
    });
}

- (BOOL)hasPendingGlyphDeletion {
    for (GAGlyphOperation *operation in self.glyphOperations)
        if (operation.kind == GAGlyphOperationDelete && !operation.applied) return YES;
    return NO;
}

- (BOOL)installPendingFontIfReady {
    dispatch_block_t install = self.pendingFontInstallation;
    // A pending Delete can still depend on the displayed font's candidate rows.
    if (!install || [self hasPendingGlyphDeletion]) return NO;
    self.pendingFontInstallation = nil;
    install();
    return YES;
}

- (void)installFontDocument:(GAFontDocument *)document url:(NSURL *)url
        preservingSelection:(BOOL)preserve request:(NSUInteger)request {
    GAGlyphVariant *selected = preserve ? self.lastSelectedVariant : nil;
    [self cancelLayoutNavigation];
    [self cancelGlyphOperations];
    self.fontDocument = document;
    @synchronized (self) { self.installedFontGeneration = request; }
    if (!document.hasRightToLeftLanguages)
        [self setBaseWritingDirection:NSWritingDirectionNatural];
    NSString *languageTag = self.typesettingLanguageTag;
    if (![document.typesettingLanguageTags containsObject:languageTag] ||
        !GAIdentifierForOpenTypeLanguage(languageTag)) languageTag = @"";
    [self setTypesettingLanguageTag:languageTag];
    GADuplicateViewState *duplicate = preserve ? nil : self.duplicateState;
    if (!preserve) self.fontFeatures = duplicate.features ?: [[GAFontFeatures alloc] initWithFont:document.fontBox.font];
    [self applyFontFeatureChoices];
    [self invalidateWorkerQueries];
    // Swap all model-owned state on its queue after the old batch yields.
    dispatch_async(self.analysisQueue, ^{
        BOOL (^cancelled)(void) = ^BOOL {
            @synchronized (self) { return request != self.installedFontGeneration; }
        };
        if (cancelled()) return;
        if (preserve && self.queryModel != nil) {
            if (![self.queryModel updateFontDocument:document cancelled:cancelled]) return;
        } else {
            self.queryModel = [[GATextQueryModel alloc] initWithFontDocument:document];
        }
        self.workerFontDocument = document;
        // Schedule from the latest input only after the old worker has
        // yielded and the new model is installed. Otherwise that old
        // worker could consume the pending text before this reset.
        dispatch_async(dispatch_get_main_queue(), ^{
            if (request == self.installedFontGeneration) {
                [self scheduleAnalysisForReason:GAAnalysisRefresh];
            }
        });
    });
    [self.detailViewController setFontDocument:document];
    NSString *filter = self.pendingGlyphFilterTag ?: self.allGlyphFeatureTag;
    if (preserve && (filter.length || self.allGlyphFeatureTag.length)) {
        NSArray<NSString *> *tags = self.allGlyphFeatureTags;
        if (self.allGlyphFeatureTag.length && ![tags containsObject:self.allGlyphFeatureTag])
            [self filterAllGlyphsByFeature:nil recordingNavigation:NO];
        if (filter.length && ![tags containsObject:filter])
            filter = self.allGlyphFeatureTag;
    }
    if (duplicate) {
        [self applyGlyphFilter:duplicate.filterTag outputs:duplicate.filterOutputs];
        // The grid is ready before text analysis. Don't undo a later manual scroll.
        if (duplicate.sidebarAnchor && duplicate.mode == self.viewMode && self.viewMode == GAViewModeAllGlyphs)
            self.detailViewController.previewScrollOrigin = duplicate.previewOrigin;
    } else if (!preserve || filter || self.allGlyphFeatureTag || self.glyphFilterRequest)
        [self filterAllGlyphsByFeature:preserve ? filter : nil recordingNavigation:NO];
    if (!preserve && !duplicate && self.onFontLoaded != nil) self.onFontLoaded(document.fontURL ?: url);
    NSString *displayName = self.fontResource.usesFamilyName ? self.fontResource.name : document.fullName;
    self.window.title = displayName;
    self.window.subtitle = document.fontURL.lastPathComponent ?: @"";
    [self.sidebarViewController setToolbarInputPlaceholder:displayName];
    if (![self.titleFontNameField.stringValue isEqualToString:displayName]) {
        self.titleFontNameField.stringValue = displayName;
        [self.titleFontNameField invalidateIntrinsicContentSize];
        // The native expansion region can stay cached if the title's bounds do not change.
        if (self.titleFontNameField.window == self.window)
            [self.window invalidateCursorRectsForView:self.titleFontNameField];
    }
    if (!preserve && !duplicate) {
        [self.sidebarViewController clearGroupsForFontChange:YES];
        // The font reset clears pending selections. Queue the clicked glyph
        // afterwards so the first published list selects it directly.
        GAGlyphLayoutRun *hit = self.openingGlyphHit;
        self.openingGlyphHit = nil;
        if (hit) [self.sidebarViewController selectGlyphIDsAfterNextReload:hit.glyphIDs textRange:hit.range];
    }
    if (selected != nil) {
        GAGlyphVariant *updated = [document rebindVariant:selected content:self.sidebarViewController.selectedGlyphSourceText cancelled:nil];
        [self updateSelectedVariant:updated];
    }
    if (!self.sidebarViewController.hasInputText) {
        [self.detailViewController setVariant:nil];
    }
    if (!preserve && self.opensFullScreen && self.window.isVisible) {
        self.opensFullScreen = NO;
        [self.window toggleFullScreen:nil];
    }
}

#pragma mark - Variation controls

- (void)showVariations:(id)sender {
    if (self.variationPopover.detached) {
        [self.variationPopover.contentViewController.view.window makeKeyAndOrderFront:nil];
        return;
    }
    if (self.variationPopover.shown) {
        [self.variationPopover close];
        return;
    }
    if (self.fontDocument == nil || self.fontResource.axes.count == 0) return;
    GAVariationViewController *controller = [[GAVariationViewController alloc]
        initWithResource:self.fontResource coordinates:self.variationCoordinates];
    __weak typeof(self) weakSelf = self;
    controller.onCoordinatesChanged = ^(NSDictionary *coordinates) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self == nil) return;
        if ([self.variationCoordinates isEqualToDictionary:coordinates]) return;
        self.variationCoordinates = coordinates;
        CTFontDescriptorRef descriptor = [self.fontResource copyDescriptorWithCoordinates:coordinates];
        [self loadDescriptor:descriptor url:self.fontURL preservingSelection:YES];
        CFRelease(descriptor);
    };
    self.variationPopover = [[NSPopover alloc] init];
    controller.title = @"";
    self.variationPopover.delegate = self;
    self.variationPopover.behavior = NSPopoverBehaviorTransient;
    self.variationPopover.contentViewController = controller;
    if (@available(macOS 14.0, *)) {
        if ([sender isKindOfClass:NSToolbarItem.class]) {
            [self.variationPopover showRelativeToToolbarItem:sender];
            return;
        }
    }
    NSView *anchor = sender;
    [self.variationPopover showRelativeToRect:anchor.bounds ofView:anchor preferredEdge:NSRectEdgeMinY];
}

- (BOOL)popoverShouldDetach:(NSPopover *)popover {
    return popover == self.variationPopover;
}

- (void)popoverWillShow:(NSNotification *)notification {
    if (notification.object != self.glyphPopover) return;
    id<NSPopoverDelegate> content = (id)self.glyphPopover.contentViewController;
    if ([content respondsToSelector:@selector(popoverWillShow:)]) [content popoverWillShow:notification];
}

- (void)popoverWillClose:(NSNotification *)notification {
    NSPopover *popover = notification.object;
    id content = popover.contentViewController;
    if ([content conformsToProtocol:@protocol(GAGlyphPopoverNavigation)] &&
        ((id<GAGlyphPopoverNavigation>)content).onNavigationKey &&
        GAResponderIsInView(self.window.firstResponder, popover.contentViewController.view)) {
        [self.sidebarViewController focusGlyphList];
    }
}

- (void)popoverDidShow:(NSNotification *)notification {
    if (notification.object != self.variationPopover) return;
    NSView *content = self.variationPopover.contentViewController.view;
    self.attachedVariationWindowHeight = NSHeight(content.window.frame);
    [(GAVariationViewController *)self.variationPopover.contentViewController
        prepareWindowFocus];
}

- (void)popoverDidDetach:(NSPopover *)popover {
    if (popover != self.variationPopover) return;
    NSWindow *window = popover.contentViewController.view.window;
    NSRect frame = window.frame;
    frame.origin.y += NSHeight(frame) - self.attachedVariationWindowHeight;
    frame.size.height = self.attachedVariationWindowHeight;
    [window setFrame:frame display:YES];
    [(GAVariationViewController *)popover.contentViewController
        prepareWindowFocus];
}

- (void)popoverDidClose:(NSNotification *)notification {
    if (notification.object == self.glyphPopover) {
        [self closeGlyphPopover];
        return;
    }
    if (notification.object != self.variationPopover) return;
    if ([notification.userInfo[NSPopoverCloseReasonKey]
            isEqual:NSPopoverCloseReasonDetachToWindow]) return;
    if (self.sidebarTransitionInProgress || self.sidebarViewController.inputFocused) return;
    [self.sidebarViewController focusGlyphList];
}

#pragma mark - Selection runs and activation

- (BOOL)canEditFromScanSnapshot {
    return self.scanSnapshotGeneration == self.workerGeneration &&
        [self.scanSnapshot.text isEqualToString:self.inputText];
}

- (void)editGlyphVariant:(GAGlyphVariant *)variant inGroup:(GACharacterGroup *)group insert:(BOOL)insert {
    GAGlyphOperation *operation = [GAGlyphOperation new];
    operation.kind = GAGlyphOperationActivate;
    operation.target = [self glyphTargetForIDs:variant.glyphIDs identity:variant.glyphIdentity range:group.textRange];
    operation.variant = variant;
    operation.insert = insert;
    if (insert) operation.result = [self currentGlyphEditTarget];
    [self enqueueGlyphOperation:operation];
}

- (void)applyGlyphVariant:(GAGlyphVariant *)variant sourceRange:(NSRange)range insert:(BOOL)insert {
    NSMutableAttributedString *attributedText = self.sidebarViewController.attributedText;
    NSString *text = attributedText.string;
    if (range.location == NSNotFound || !range.length || NSMaxRange(range) > text.length) return;
    GAGlyphSelection *selection = nil;
    NSString *sourceText = [text substringWithRange:range];
    NSString *payload = GAActivationPayloadForVariant(variant, sourceText, &selection);
    if (payload == nil) {
        NSBeep();
        return;
    }
    NSRange replacedRange = insert ? NSMakeRange(NSMaxRange(range), 0) : range;
    if (insert) {
        NSMutableAttributedString *inserted = [[NSMutableAttributedString alloc] initWithString:payload];
        if (selection) {
            [inserted addAttribute:GAGlyphSelectionAttributeName value:selection
                             range:NSMakeRange(0, inserted.length)];
        }
        // Shift insertion keeps the current selection.
        [attributedText insertAttributedString:inserted atIndex:replacedRange.location];
    } else {
        // Only ordinary base glyphs that keep the source text need a display-only selection.
        BOOL displayOnly = variant.isBase && !variant.isLigature &&
            !selection && [payload isEqualToString:sourceText];
        NSAttributedStringKey key = displayOnly
            ? GAGlyphDisplaySelectionAttributeName : GAGlyphSelectionAttributeName;
        if (displayOnly) selection = GAGlyphSelectionForVariant(variant, sourceText);
        if (selection) selection = GAReuseUnchangedGlyphSelection(selection, attributedText, key, range);

        NSRange displayRange = GAFullSelectionRange(range, attributedText, GAGlyphDisplaySelectionAttributeName);
        [attributedText removeAttribute:GAGlyphDisplaySelectionAttributeName range:displayRange];
        if (!displayOnly) {
            [attributedText removeAttribute:key range:GAFullSelectionRange(range, attributedText, key)];
        }
        if (selection) {
            [attributedText addAttribute:key value:selection range:range];
        } else {
            [attributedText replaceCharactersInRange:range withString:payload];
            range.length = payload.length;
        }
    }
    NSString *actionName = insert
        ? NSLocalizedString(@"Add Glyph", @"Undo action for adding a glyph")
        : NSLocalizedString(@"Replace Glyph", @"Undo action for replacing a glyph");
    if (![self.sidebarViewController commitGlyphInput:attributedText replacingRange:replacedRange actionName:actionName]) return;
    if (!insert) {
        [self.sidebarViewController selectGlyphIdentityAfterNextReload:variant.glyphIdentity textRange:range
            scroll:GAPendingSelectionScrollSelectedToTopIfNeeded];
    }
    [self scheduleAnalysisForReason:GAAnalysisInput];
}

#pragma mark - Analysis

- (NSUInteger)workerGeneration {
    return _workerGeneration;
}

- (void)clearPendingWorkerInputLocked {
    self.pendingWorkerText = nil;
    self.pendingWorkerSelections = nil;
    self.pendingWorkerDisplaySelections = nil;
    self.pendingWorkerDocument = nil;
}

- (void)invalidateWorkerQueries {
    [self closeGlyphPopover];
    @synchronized (self) {
        [self clearPendingWorkerInputLocked];
        _workerGeneration += 1;
    }
}

- (void)scheduleAnalysisForReason:(GAAnalysisReason)reason {
    [self cancelGlyphLookups];
    [self closeGlyphPopover];
    GAPendingNavigation *previous = self.pendingNavigation.opensSingleGlyph ? nil : self.pendingNavigation;
    [self cancelPendingNavigation];
    if (reason != GAAnalysisRefresh && self.glyphNavigationEnabled && self.fontDocument) {
        GAPendingNavigation *pending = [GAPendingNavigation new];
        pending.selectionBeforeInput = previous.selectionBeforeInput ?: [self sidebarNavigationStep];
        pending.previousStep = previous.previousStep ?: [self currentNavigationStep];
        self.pendingNavigation = pending;
    }
    [self enqueueInputAnalysis];
}

// A retry keeps the pending navigation and selection of the original edit.
- (void)enqueueInputAnalysis {
    NSMutableAttributedString *attributedText = self.sidebarViewController.attributedTextForAnalysis;
    NSRange selectionRange = self.sidebarViewController.inputSelectionRange;
    NSArray<NSValue *> *changedRanges, *displayChanges;
    NSArray<GAGlyphSelectionRun *> *selections = GAValidatedSelectionRuns(
        attributedText, selectionRange, GAGlyphSelectionAttributeName, &changedRanges);
    NSArray<GAGlyphSelectionRun *> *displaySelections = GAValidatedSelectionRuns(
        attributedText, selectionRange, GAGlyphDisplaySelectionAttributeName, &displayChanges);
    changedRanges = [changedRanges arrayByAddingObjectsFromArray:displayChanges];
    if (changedRanges.count) {
        [self.sidebarViewController updateGlyphSelectionsFromText:attributedText ranges:changedRanges];
    }
    NSString *text = attributedText.string;

    if (self.fontDocument == nil) {
        // Editing during the initial font load supersedes the comparison click.
        self.openingGlyphHit = nil;
        return;
    }

    @synchronized (self) {
        self.pendingWorkerText = text;
        self.pendingWorkerSelections = selections;
        self.pendingWorkerDisplaySelections = displaySelections;
        self.pendingWorkerDocument = self.fontDocument;
        self->_workerGeneration += 1;
    }
    [self updateNavigationButton];
    if (text.length == 0) {
        [self clearScanDisplay];
    }
    dispatch_async(self.analysisQueue, ^{
        [self workerRun];
    });
}

/// Main-thread-only reset for an empty input.
- (void)clearScanDisplay {
    [self updateNavigationSourcesForText:@"" rebindOnly:NO];
    [self cancelLayoutNavigation];
    self.scanSnapshot = nil;
    self.historyResolutionContext = nil;
    self.historyResolutions = nil;
    [self.sidebarViewController clearGroupsForFontChange:NO];
    [self.detailViewController setVariant:nil];
    [self.detailViewController setMultiText:@"" groups:@[]];
    [self restoreDuplicatePosition];
}

- (void)restoreDuplicatePosition {
    GADuplicateViewState *state = self.duplicateState;
    if (!state) return;
    self.duplicateState = nil;
    if (!state.sidebarAnchor || state.mode != self.viewMode) return;
    [self.window.contentView.superview layoutSubtreeIfNeeded];
    [self.sidebarViewController restoreScrollAnchor:state.sidebarAnchor];
    if (self.viewMode == GAViewModeMultiCharacter)
        self.detailViewController.previewScrollOrigin = state.previewOrigin;
}

#pragma mark - Worker (analysisQueue only)

- (void)workerRun {
    if (!self.queryModel || !self.workerFontDocument)
        return;
    while (YES) @autoreleasepool {
        NSString *text;
        NSArray<GAGlyphSelectionRun *> *selections, *displaySelections;
        NSUInteger generation;
        @synchronized (self) {
            if (self.pendingWorkerDocument != self.workerFontDocument)
                return;
            text = self.pendingWorkerText;
            selections = self.pendingWorkerSelections ?: @[];
            displaySelections = self.pendingWorkerDisplaySelections ?: @[];
            generation = self->_workerGeneration;
            [self clearPendingWorkerInputLocked];
        }
        if (!text)
            return;
        BOOL (^cancelled)(void) = ^BOOL {
            return generation != self->_workerGeneration;
        };
        if ([self.queryModel analyzeText:text selections:selections cancelled:cancelled])
            [self publishWorkerSnapshotWithText:text selections:selections displaySelections:displaySelections generation:generation
                                       cancelled:cancelled];
    }
}

- (void)publishWorkerSnapshotWithText:(NSString *)text
                           selections:(NSArray<GAGlyphSelectionRun *> *)selections
                    displaySelections:(NSArray<GAGlyphSelectionRun *> *)displaySelections
                           generation:(NSUInteger)generation
                            cancelled:(BOOL (^)(void))cancelled {
    if (cancelled())
        return;
    NSArray<GACharacterGroup *> *display =
        GABuildDisplayGroups(self.queryModel.groups, text, selections, self.workerFontDocument,
                             cancelled);
    if (!display)
        return;
    GAScanDisplaySnapshot *snapshot = GABuildScanDisplaySnapshot(text, display, cancelled);
    if (!snapshot || cancelled())
        return;
    snapshot.selections = selections;
    snapshot.multiGroups = GAApplyDisplaySelections(snapshot.multiGroups, displaySelections, self.workerFontDocument, cancelled);
    if (!snapshot.multiGroups) return;

    dispatch_async(dispatch_get_main_queue(), ^{
        [self applyScanSnapshot:snapshot generation:generation];
    });
}

#pragma mark - Snapshot publication (main thread)

/// Only a complete, single commit may replace the usual last-component target.
/// Candidate discovery is independent of activation; confirm the native GID.
/// Returns YES once multi-text is set, even if no selection matches. The caller
/// must then skip its usual multi-text update; this is not a selection result.
- (BOOL)prepareCommittedGlyphSelectionInSnapshot:(GAScanDisplaySnapshot *)snapshot {
    NSRange inserted = self.sidebarViewController.pendingInputCommitRange;
    if (inserted.length < 2) return NO;
    NSMutableArray<GACharacterGroup *> *candidates = [NSMutableArray array];
    NSRange extent = NSMakeRange(0, 0);
    BOOL hasSingleGlyphCandidate = NO;
    // These complete candidates share the commit's last source position.
    // Their recorded spans already encode the matching suffixes, including
    // direct multi-character substitutions with no intermediate replacement.
    for (GACharacterGroup *group in snapshot.display) {
        NSRange range = group.textRange;
        if (!group.insertedLigature || range.location < inserted.location ||
            NSMaxRange(range) != NSMaxRange(inserted)) continue;
        [candidates addObject:group];
        if (range.length > extent.length) extent = range;
        if (hasSingleGlyphCandidate) continue;
        for (GAGlyphVariant *variant in group.variants) {
            if (variant.glyphIDs.count == 1 && variant.glyphIDs.firstObject.unsignedIntegerValue != 0) {
                hasSingleGlyphCandidate = YES;
                break;
            }
        }
    }
    if (!candidates.count) return NO;
    [self.detailViewController setMultiText:snapshot.text groups:snapshot.multiGroups];
    // Native readback cannot select a multi-GID sequence or a missing glyph.
    if (!hasSingleGlyphCandidate) return YES;
    GAGlyphLayoutRun *hit = [self.detailViewController singleMultiGlyphForSuffixOfRange:extent];
    if (!hit) return YES;
    for (GACharacterGroup *group in candidates) {
        if (!NSEqualRanges(group.textRange, hit.range)) continue;
        for (GAGlyphVariant *variant in group.variants) {
            if (![variant.glyphIDs isEqualToArray:hit.glyphIDs]) continue;
            // Only a command still tied to this input should follow the resolved ligature.
            GAGlyphIdentity *identity = variant.glyphIdentity;
            GAGlyphOperation *operation = self.glyphOperations.firstObject;
            GAGlyphTarget *target = operation.result.inputSelection ? operation.result : operation.target;
            if (target.inputSelection && operation.selectionRevision == self.glyphSelectionRevision)
                [self bindGlyphTarget:target source:group.textRange glyphIDs:identity.glyphIDs identity:identity match:GAGlyphMatchExact];
            [self.sidebarViewController selectGlyphIdentityAfterNextReload:identity
                textRange:group.textRange scroll:GAPendingSelectionScrollGroup];
            return YES;
        }
    }
    return YES;
}

- (void)applyScanSnapshot:(GAScanDisplaySnapshot *)snapshot generation:(NSUInteger)generation {
    if (!self.fontDocument || generation != self.workerGeneration) return;
    if (![snapshot.text isEqualToString:self.inputText]) {
        GAGlyphInputEditor *editor = (GAGlyphInputEditor *)self.window.firstResponder;
        if ([editor isKindOfClass:GAGlyphInputEditor.class] && editor.hasMarkedText) {
            __weak typeof(self) weakSelf = self;
            editor.retryAnalysisOnCancel = ^{
                GAMainWindowController *controller = weakSelf;
                if (generation == controller.workerGeneration) [controller enqueueInputAnalysis];
            };
        }
        return;
    }
    GAGlyphOperation *operation = self.glyphOperations.firstObject;
    if (operation.kind == GAGlyphOperationHistory && operation.historyNavigation) operation.applied = NO;
    self.presentingGlyphState = YES;
    [self cancelLayoutNavigation];
    [self updateNavigationSourcesForText:snapshot.text rebindOnly:NO];
    self.scanSnapshot = snapshot;
    self.scanSnapshotGeneration = generation;
    self.historyResolutionContext = nil;
    self.historyResolutions = nil;
    BOOL didSetMultiText = [self prepareCommittedGlyphSelectionInSnapshot:snapshot];
    void (^publishRows)(void) = ^{
        [self.sidebarViewController updateGroups:snapshot.display sourceText:snapshot.text
                                   fontDocument:self.fontDocument];
    };
    // Return and Shift-Return publish their final selection after analysis.
    GAGlyphGalleryView *gallery = self.sidebarViewController.galleryCollectionView;
    if (operation.kind == GAGlyphOperationActivate && gallery.informationPopoverShown)
        [gallery performSelectionChange:publishRows];
    else publishRows();
    if (!didSetMultiText)
        [self.detailViewController setMultiText:snapshot.text groups:snapshot.multiGroups];
    [self restoreDuplicatePosition];
    GAPendingNavigation *pending = self.pendingNavigation;
    self.pendingNavigation = nil;
    if (pending && self.glyphNavigationEnabled) {
        if (pending.opensSingleGlyph) {
            [self.navigation recordStep:nil];
            // Keep a directly preceding filter's presentation on the new glyph origin.
            if (pending.previousStep && !pending.previousStep.filterChange)
                [self recordNavigationStep:pending.previousStep];
            self.navigationFilterChange = pending.previousStep.filterChange;
            [self setViewMode:GAViewModeSingleGlyph];
        } else if (pending.selectionBeforeInput && self.lastSelectedVariant &&
                   ![[self sidebarNavigationStep] matchesLocation:pending.selectionBeforeInput]) {
            if (pending.previousStep.glyphIDs) [self recordNavigationStep:pending.previousStep];
            self.navigationFilterChange = NO;
            [self revealGlyphForVariant:self.lastSelectedVariant];
        }
    }
    [self updateNavigationButton];
    self.presentingGlyphState = NO;
    [self completePendingLayoutSelection];
    [self drainGlyphOperations];
}

#pragma mark - Errors

- (void)showFontOpenError:(NSURL *)url {
    NSAlert *alert = GAFontOpenAlert(url);
    [alert addButtonWithTitle:NSLocalizedString(@"OK", @"OK")];
    __weak typeof(self) weakSelf = self;
    void (^dismiss)(NSModalResponse) = ^(NSModalResponse response) {
        if (response == NSAlertFirstButtonReturn && weakSelf.fontDocument == nil) {
            [weakSelf.window close];
        }
    };
    if (self.window.isVisible) {
        [alert beginSheetModalForWindow:self.window completionHandler:dismiss];
    } else {
        dismiss([alert runModal]);
    }
}

@end
