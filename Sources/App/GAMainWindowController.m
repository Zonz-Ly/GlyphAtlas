#import "GAMainWindowController.h"
#import "GAGlyphNavigation.h"
#import "Views/GADetailViewController.h"
#import "Views/GASidebarViewController.h"
#import "Font/GAFontEngine.h"
#import "Font/GATextQueryModel.h"
#import "Font/GAUnicode.h"
#import "Font/GAFontResource.h"
#import "Views/GAVariationViewController.h"
#import "Views/GABackToolbarHostView.h"
#import "Views/GAInput.h"
#import "Font/GAFontFeatures.h"
#import <CoreText/CoreText.h>

static NSString *const GAOpeningSettingsKey = @"GAOpeningSettings";
static NSToolbarItemIdentifier const GAFontNameItem = @"GAFontName";
static NSToolbarItemIdentifier const GATextInputItem = @"GATextInput";
static NSToolbarItemIdentifier const GAVariationItem = @"GAVariation";
static NSToolbarItemIdentifier const GABackItem = @"GABack";
static const CGFloat GAMacOS26SidebarInputTopOffset = -8;

static BOOL GAResponderIsInView(NSResponder *responder, NSView *view) {
    return view && [responder isKindOfClass:NSView.class] && [(NSView *)responder isDescendantOf:view];
}

static NSUInteger GAIndexOfToolbarItem(NSToolbar *toolbar, NSToolbarItemIdentifier identifier) {
    return [toolbar.items indexOfObjectPassingTest:^BOOL(NSToolbarItem *item, NSUInteger index, BOOL *stop) {
        (void)index; (void)stop;
        return [item.itemIdentifier isEqualToString:identifier];
    }];
}

/// Prefer a non-C0/DEL mapping for input, keeping the first if none qualifies.
static NSNumber *GAInputScalarForGlyph(NSArray<NSNumber *> *scalars) {
    for (NSNumber *scalar in scalars) {
        uint32_t value = scalar.unsignedIntValue;
        if (value > 0x1F && value != 0x7F) {
            return scalar;
        }
    }
    return scalars.firstObject;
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

#pragma mark - Preview key bindings

// Read AppKit's key binding without applying text commands to the current responder.
@interface GAPreviewKeyBinding : NSResponder
@property (nonatomic) SEL command;
@end

@implementation GAPreviewKeyBinding
- (void)doCommandBySelector:(SEL)command {
    self.command = command;
}

- (void)insertText:(id)text {
    (void)text;
}
@end

#pragma mark - Drop window

@interface GADropWindow : NSWindow
@property (nonatomic, copy, nullable) void (^onFontDrop)(NSURL *url);
@property (nonatomic, copy, nullable) void (^onPrimaryClick)(NSView *hitView);
@property (nonatomic, copy, nullable) BOOL (^onGlyphKey)(NSEvent *event);
@property (nonatomic, copy, nullable) BOOL (^glyphDoubleClickHitTest)(NSPoint point);
@property (nonatomic, readonly) BOOL lastMouseDownWasGlyphDoubleClick;
@end

@implementation GADropWindow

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
    BOOL contextClick = event.type == NSEventTypeRightMouseDown ||
        (event.type == NSEventTypeLeftMouseDown && (event.modifierFlags & NSEventModifierFlagControl));
    if (contextClick) {
        NSToolbar *toolbar = self.toolbar;
        NSUInteger index = GAIndexOfToolbarItem(toolbar, GABackItem);
        if (index != NSNotFound) {
            NSView *back = toolbar.items[index].view;
            NSView *hit = [self viewAtWindowPoint:event.locationInWindow];
            if (back && [hit isDescendantOf:back]) {
                [back rightMouseDown:event];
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
            if (hit) handleClick(hit);
        }
    }
    [super sendEvent:event];
}

- (instancetype)initWithContentRect:(NSRect)contentRect
                           styleMask:(NSWindowStyleMask)style
                             backing:(NSBackingStoreType)backingStoreType
                               defer:(BOOL)flag {
    self = [super initWithContentRect:contentRect
                            styleMask:style
                              backing:backingStoreType
                                defer:flag];
    if (self) {
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    }
    return self;
}

- (NSArray<NSURL *> *)fontURLsFromDraggingInfo:(id<NSDraggingInfo>)sender {
    NSPasteboard *pasteboard = sender.draggingPasteboard;
    NSArray<NSURL *> *urls = [pasteboard readObjectsForClasses:@[NSURL.class]
                                                       options:@{
        NSPasteboardURLReadingFileURLsOnlyKey: @YES,
    }];
    NSMutableArray<NSURL *> *fonts = [NSMutableArray array];
    for (NSURL *url in urls) {
        if (GAFontURLIsFont(url)) {
            [fonts addObject:url];
        }
    }
    return fonts;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return [self fontURLsFromDraggingInfo:sender].count > 0
        ? NSDragOperationCopy
        : NSDragOperationNone;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray<NSURL *> *urls = [self fontURLsFromDraggingInfo:sender];
    if (urls.count == 0) {
        return NO;
    }
    for (NSURL *url in urls) {
        if (self.onFontDrop) {
            self.onFontDrop(url);
        }
    }
    return YES;
}

@end

#pragma mark - Selection run

/// Finds needle in haystack only when it occurs exactly once. Used to trim a
/// selection attribute back after standard field-editor insertion at a run
/// boundary (typing there inherits the run's attributes).
static NSRange GAFindUniqueSubstring(NSString *haystack, NSString *needle) {
    if (needle.length == 0 || haystack.length < needle.length) {
        return NSMakeRange(NSNotFound, 0);
    }
    NSRange search = NSMakeRange(0, haystack.length);
    NSRange found = NSMakeRange(NSNotFound, 0);
    while (search.length > 0) {
        NSRange candidate = [haystack rangeOfString:needle options:0 range:search];
        if (candidate.location == NSNotFound) {
            break;
        }
        if (found.location != NSNotFound) {
            return NSMakeRange(NSNotFound, 0);
        }
        found = candidate;
        // Advance one UTF-16 unit so overlapping occurrences are also
        // detected and treated as ambiguous.
        NSUInteger next = candidate.location + 1;
        if (next >= haystack.length) {
            break;
        }
        search = NSMakeRange(next, haystack.length - next);
    }
    return found;
}

#pragma mark - Main window

typedef NS_ENUM(NSUInteger, GAAnalysisReason) {
    GAAnalysisRefresh,
    GAAnalysisInput,
    GAAnalysisUndoRedo,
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
/// Original-text coordinates in the still-displayed snapshot.
@property (nonatomic, strong, nullable) NSValue *layoutSourceRange;
@end
@implementation GAPendingNavigation
@end

@interface GAPendingGlyphEdit : NSObject
@property (nonatomic, strong) GACharacterGroup *group;
@property (nonatomic, strong) GAGlyphVariant *variant;
@property (nonatomic) BOOL insert;
@end
@implementation GAPendingGlyphEdit
@end

/// A completed lookup in the current input/layout context; nil means unavailable.
@interface GAHistoryGlyphResolution : NSObject
@property (nonatomic, strong, nullable) GAGlyphResolution *resolution;
@end
@implementation GAHistoryGlyphResolution
@end

@interface GAMainWindowController () <NSWindowDelegate, NSToolbarDelegate, NSPopoverDelegate, NSMenuDelegate>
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
@property (nonatomic, strong, nullable) GAFontResource *fontResource;
@property (nonatomic, copy) NSDictionary<NSNumber *, NSNumber *> *variationCoordinates;
@property (nonatomic) NSUInteger fontLoadGeneration;
/// Owned by analysisQueue, independently of the main-thread display document.
@property (nonatomic, strong, nullable) GAFontDocument *workerFontDocument;
@property (nonatomic, strong) dispatch_queue_t fontQueue;
@property (nonatomic, strong) dispatch_queue_t analysisQueue;
@property (nonatomic, strong) dispatch_queue_t glyphFilterQueue;
@property (nonatomic, strong, nullable) NSProgress *glyphFilterRequest;
@property (nonatomic, copy, nullable) NSString *pendingGlyphFilterTag;
@property (nonatomic, strong, nullable) GAGlyphNavigationStep *pendingFilterNavigationStep;
@property (nonatomic, copy, readwrite, nullable) NSString *allGlyphFeatureTag;
@property (nonatomic, weak, nullable) GAFontDocument *appliedGlyphFilterDocument;
@property(nonatomic, strong, nullable) GATextQueryModel *queryModel;
@property (nonatomic, copy, nullable) NSString *pendingWorkerText;
@property (nonatomic, copy, nullable) NSArray<GAGlyphSelectionRun *> *pendingWorkerSelections;
@property (nonatomic, strong, nullable) GAFontDocument *pendingWorkerDocument;
@property (nonatomic) BOOL didFocusInitialField;
@property (nonatomic) BOOL opensFullScreen;
@property (nonatomic) NSSize windowedSize;
@property (nonatomic, strong, nullable) GAScanDisplaySnapshot *scanSnapshot;
@property (nonatomic) NSUInteger scanSnapshotGeneration;
@property (nonatomic, strong, nullable) GAPendingGlyphEdit *pendingGlyphEdit;
@property (nonatomic, strong, nullable) NSProgress *layoutLookup;
@property (nonatomic) NSTextAlignment textAlignment;
@property (nonatomic) BOOL verticalWriting;
@property(nonatomic, strong) GAFontFeatures *fontFeatures;
@property(nonatomic) BOOL underlined;
@property(nonatomic) BOOL struckThrough;
@property(nonatomic) BOOL outlined;
@property(nonatomic) NSWritingDirection baseWritingDirection;
@property(nonatomic, copy) NSString *typesettingLanguageTag;
@property (nonatomic, strong, nullable) GAGlyphVariant *lastSelectedVariant;
@property (nonatomic) BOOL glyphNavigationEnabled;
@property (nonatomic) BOOL glyphGalleryOpen;
@property (nonatomic) BOOL galleryGestureTracking;
@property (nonatomic) BOOL galleryGestureStartOpen;
@property (nonatomic) NSEventGestureAxis galleryGestureAxis;
@property (nonatomic, strong) GAGlyphNavigationHistory *navigation;
@property (nonatomic, copy, nullable) dispatch_block_t pendingHistoryNavigation;
@property (nonatomic, copy, nullable) NSArray *historyResolutionContext;
@property (nonatomic, strong) NSMutableDictionary<NSArray *, GAHistoryGlyphResolution *> *historyResolutions;
/// A fresh filter action awaiting its navigation record, not a restored history item.
@property (nonatomic) BOOL navigationFilterChange;
@property (nonatomic, strong, nullable) NSToolbarItem *backToolbarItem;
@property (nonatomic) BOOL suppressNavigationRecording;
@property (nonatomic, strong, nullable) GAPendingNavigation *pendingNavigation;
@property (nonatomic) BOOL navigationInputReplay;
@end

@implementation GAMainWindowController {
    _Atomic(NSUInteger) _workerGeneration;
}

- (instancetype)init {
    NSRect frame = NSMakeRect(0, 0, 600, 400);
    GADropWindow *window = [[GADropWindow alloc] initWithContentRect:frame
                                                          styleMask:(NSWindowStyleMaskTitled |
                                                                     NSWindowStyleMaskClosable |
                                                                     NSWindowStyleMaskMiniaturizable |
                                                                     NSWindowStyleMaskResizable |
                                                                     NSWindowStyleMaskFullSizeContentView)
                                                            backing:NSBackingStoreBuffered
                                                              defer:NO];
    window.restorable = NO;
    window.tabbingMode = NSWindowTabbingModeDisallowed;
    window.titleVisibility = NSWindowTitleHidden;
    window.titlebarAppearsTransparent = YES;
    window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;

    self = [super initWithWindow:window];
    if (self) {
        NSDictionary *settings = [NSUserDefaults.standardUserDefaults dictionaryForKey:GAOpeningSettingsKey];
        _navigation = [GAGlyphNavigationHistory new];
        _opensFullScreen = [settings[@"fullScreen"] boolValue];
        _viewMode = (GAViewMode)[settings[@"viewMode"] integerValue];
        _showsMetrics = settings[@"showsMetrics"] ? [settings[@"showsMetrics"] boolValue] : YES;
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
        [self.detailViewController setShowsMetrics:_showsMetrics];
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
        window.onFontDrop = ^(NSURL *url) {
            if (weakSelf.onFontDropRequest != nil) {
                weakSelf.onFontDropRequest(url);
            }
        };

        NSRect windowFrame = window.frame;
        windowFrame.size = settings[@"windowSize"]
            ? NSSizeFromString(settings[@"windowSize"]) : NSMakeSize(600, 400);
        [window setFrame:windowFrame display:NO];
        CGFloat sidebarWidth = settings[@"sidebarWidth"] ? [settings[@"sidebarWidth"] doubleValue] : 200;
        [self initializeSidebarWithWidth:sidebarWidth];
        if ([settings[@"sidebarHidden"] boolValue]) [self toggleSidebar];
        [self setGlyphNavigationEnabled:[settings[@"glyphNavigation"] boolValue]];
        [window center];
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)initializeSidebarWithWidth:(CGFloat)width {
    NSWindow *window = self.window;
    [self.sidebarViewController prepareInputLayout];
    [window.contentView.superview layoutSubtreeIfNeeded];
    [self.splitViewController.splitView setPosition:width ofDividerAtIndex:0];
    [window recalculateKeyViewLoop];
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
    split.splitView.dividerStyle = NSSplitViewDividerStyleThin;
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
    ((GADropWindow *)window).onPrimaryClick = ^(NSView *hit) {
        GAMainWindowController *controller = weakSelf;
        if (!controller) return;
        if ([hit isDescendantOf:controller.backToolbarItem.view]) return;
        BOOL preview = [hit isDescendantOf:controller.detailViewController.view];
        BOOL sidebar = [hit isDescendantOf:controller.sidebarViewController.view];
        BOOL layoutJump = controller.pendingNavigation.layoutSourceRange != nil;
        if (!preview && !sidebar && !layoutJump) return;
        if (controller.pendingNavigation.opensSingleGlyph || controller.pendingFilterNavigationStep)
            [controller cancelPendingNavigation];
        else
            [controller cancelLayoutNavigation];
        BOOL glyphList = (sidebar && [hit.enclosingScrollView.documentView isKindOfClass:NSTableView.class]) ||
            (controller.detailViewController.glyphGalleryView &&
             [hit isDescendantOf:controller.detailViewController.glyphGalleryView]);
        if (glyphList)
            [controller.sidebarViewController selectGlyphIDsAfterNextReload:nil
                textRange:NSMakeRange(NSNotFound, 0) scroll:GAPendingSelectionScrollGroup];
    };
    ((GADropWindow *)window).glyphDoubleClickHitTest = ^BOOL(NSPoint point) {
        return [weakSelf.detailViewController containsAllGlyphAtWindowPoint:point];
    };
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(handleInputBlankClick:)
                                              name:GAInputBlankClickNotification object:nil];
    self.detailViewController.onGalleryScroll = ^BOOL(NSEvent *event) {
        return [weakSelf handleGlyphGalleryScroll:event];
    };
    self.sidebarViewController.onTextChanged = ^{
        [weakSelf scheduleAnalysisForReason:GAAnalysisInput];
    };
    self.sidebarViewController.onInputUndoRedo = ^{
        GAMainWindowController *controller = weakSelf;
        controller.pendingGlyphEdit = nil;
        [controller scheduleAnalysisForReason:GAAnalysisUndoRedo];
    };
    self.sidebarViewController.onWillNavigate = ^{
        [weakSelf recordNavigation];
    };
    self.sidebarViewController.onSelectionChanged = ^(GAGlyphVariant *variant, BOOL quickReveal) {
        GAMainWindowController *controller = weakSelf;
        [controller cancelLayoutNavigation];
        controller.navigationFilterChange = NO;
        controller.lastSelectedVariant = variant;
        [controller.detailViewController setVariant:variant];
        [controller updateGlyphGallery];
        [controller revealGlyphForVariant:variant quick:quickReveal];
        if (!controller.pendingNavigation) [controller updateNavigationButton];
    };
    self.sidebarViewController.onGlyphActivated = ^(GACharacterGroup *group,
                                                     GAGlyphVariant *variant, BOOL insert) {
        [weakSelf editGlyphVariant:variant inGroup:group insert:insert];
    };
    self.detailViewController.onAllGlyphDoubleClick = ^(GAAllGlyphEntry *entry) {
        [weakSelf appendAllGlyphEntry:entry];
    };
    self.detailViewController.onGlyphSelected = ^BOOL(NSArray<NSNumber *> *glyphIDs, NSRange range,
                                                   NSArray<NSNumber *> *leadingGlyphIDs, NSRange leadingRange,
                                                   BOOL doubleClick) {
        GAMainWindowController *controller = weakSelf;
        [controller selectLayoutGlyphIDs:glyphIDs multiRange:range
                       leadingGlyphIDs:leadingGlyphIDs leadingRange:leadingRange
                           doubleClick:doubleClick];
        return doubleClick && controller.glyphNavigationEnabled;
    };
}

#pragma mark - View actions

- (NSString *)inputText {
    return self.sidebarViewController.text;
}

- (void)replaceInputText:(NSString *)text {
    if (!GAEndInputEditingOutsideWindow(self.window)) return;
    [self.window makeKeyAndOrderFront:nil];
    [self.sidebarViewController replaceInputText:text];
}

- (void)revealGlyphForVariant:(GAGlyphVariant *)variant {
    [self revealGlyphForVariant:variant quick:NO];
}

- (void)revealGlyphForVariant:(GAGlyphVariant *)variant quick:(BOOL)quick {
    if (self.viewMode != GAViewModeAllGlyphs) return;
    NSNumber *glyphID = self.navigation.restoredStep.mode == GAViewModeAllGlyphs
        ? self.navigation.restoredStep.glyphIDs.firstObject : nil;
    glyphID = glyphID ?: variant.glyphIDs.firstObject;
    if (glyphID) [self.detailViewController revealAllGlyphID:glyphID quick:quick];
}

- (NSArray<NSString *> *)allGlyphFeatureTags {
    return self.fontDocument.glyphFeatureTags ?: @[];
}

- (BOOL)glyphFilterMatchesTag:(NSString *)tag {
    return (tag == self.allGlyphFeatureTag || [tag isEqualToString:self.allGlyphFeatureTag]) &&
        (!tag || self.appliedGlyphFilterDocument == self.fontDocument);
}

- (void)cancelGlyphFilterRequest {
    [self.glyphFilterRequest cancel];
    self.glyphFilterRequest = nil;
    self.pendingGlyphFilterTag = nil;
    self.pendingFilterNavigationStep = nil;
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
            [self cancelGlyphFilterRequest];
            // Retain the current grid if this font's query cannot provide a result.
            if (!outputs && (!self.allGlyphFeatureTag || self.appliedGlyphFilterDocument == document))
                return;
            completion(outputs ? tag : nil, outputs);
        });
    });
}

- (void)applyGlyphFilter:(NSString *)tag outputs:(NSIndexSet *)outputs {
    self.allGlyphFeatureTag = tag;
    self.appliedGlyphFilterDocument = tag ? self.fontDocument : nil;
    [self.detailViewController setAllGlyphVisibleIDs:outputs];
}

- (void)filterAllGlyphsByFeature:(NSString *)tag {
    [self filterAllGlyphsByFeature:tag recordingNavigation:YES];
}

- (void)filterAllGlyphsByFeature:(NSString *)tag recordingNavigation:(BOOL)recording {
    [self cancelPendingGlyphJump];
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
    }];
}

- (void)setViewMode:(GAViewMode)viewMode {
    // Record before changing mode: a glyph jump saves its selected glyph in the old view.
    if (_viewMode != viewMode) [self recordNavigation];
    [self cancelPendingNavigation];
    _viewMode = viewMode;
    self.detailViewController.viewMode = viewMode;
    [self updateGlyphGallery];
    [self revealGlyphForVariant:self.lastSelectedVariant];
    if (!self.suppressNavigationRecording)
        [self.navigation finishAtStep:[self currentNavigationStep]];
    [self updateNavigationButton];
}

- (void)selectLayoutGlyphIDs:(NSArray<NSNumber *> *)glyphIDs multiRange:(NSRange)range
              leadingGlyphIDs:(NSArray<NSNumber *> *)leadingGlyphIDs leadingRange:(NSRange)leadingRange
                   doubleClick:(BOOL)doubleClick {
    BOOL current = [self canEditFromScanSnapshotForText:self.sidebarViewController.text];
    if (!current && (!doubleClick || !self.glyphNavigationEnabled || self.viewMode != GAViewModeMultiCharacter)) return;
    GAScanDisplaySnapshot *snapshot = self.scanSnapshot;
    GAFontDocument *document = self.fontDocument;
    if (!snapshot || !document) return;
    [self cancelLayoutNavigation];
    // Preview hits already use original-text coordinates, including .notdef.
    NSRange source = range;
    if (source.location == NSNotFound || !source.length || NSMaxRange(source) > snapshot.text.length) return;
    NSRange leadingSource = leadingGlyphIDs.count && leadingRange.length < range.length
        ? leadingRange : NSMakeRange(NSNotFound, 0);
    if (!current) {
        if (!self.pendingNavigation) self.pendingNavigation = [GAPendingNavigation new];
        self.pendingNavigation.layoutSourceRange = [NSValue valueWithRange:source];
        return;
    }
    if ([self.sidebarViewController selectGlyphIDs:glyphIDs textRange:source]) {
        [self finishLayoutNavigationForDoubleClick:doubleClick];
        return;
    }
    BOOL vertical = self.verticalWriting;
    NSWritingDirection direction = self.baseWritingDirection;
    NSString *languageTag = self.typesettingLanguageTag;
    NSArray *features = self.fontFeatures.replaySettings ?: @[];
    NSProgress *progress = [NSProgress discreteProgressWithTotalUnitCount:1];
    self.layoutLookup = progress;
    dispatch_async(self.analysisQueue, ^{
        if (progress.cancelled) return;
        GAGlyphResolution *resolution = [document resolveGlyphIDs:glyphIDs matchingIdentity:nil textRange:source
            text:snapshot.text selections:snapshot.selections groups:snapshot.display
            vertical:vertical featureSettings:features
            baseWritingDirection:direction
            languageTag:languageTag
            cancelled:^BOOL { return progress.cancelled; }];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (progress.cancelled || self.scanSnapshot != snapshot ||
                ![self canEditFromScanSnapshotForText:self.sidebarViewController.text] ||
                self.fontDocument != document || self.viewMode != GAViewModeMultiCharacter ||
                self.verticalWriting != vertical ||
                self.baseWritingDirection != direction ||
                ![self.typesettingLanguageTag isEqualToString:languageTag] ||
                ![(self.fontFeatures.replaySettings ?: @[]) isEqualToArray:features]) return;
            if (resolution)
                [self.sidebarViewController showGlyphResolution:resolution];
            else if (leadingSource.location == NSNotFound ||
                     ![self.sidebarViewController selectGlyphIDs:leadingGlyphIDs textRange:leadingSource])
                [self.sidebarViewController selectBaseForTextRange:source];
            if (self.layoutLookup == progress) self.layoutLookup = nil;
            [self finishLayoutNavigationForDoubleClick:doubleClick];
        });
    });
}

- (void)finishLayoutNavigationForDoubleClick:(BOOL)doubleClick {
    if (doubleClick && self.glyphNavigationEnabled && self.lastSelectedVariant)
        [self setViewMode:GAViewModeSingleGlyph];
}

#pragma mark - Glyph navigation

- (GAGlyphNavigationStep *)currentNavigationStep {
    GAGlyphNavigationStep *step = [self.navigation restoredOrigin] ?: [self sidebarNavigationStep];
    step.filterChange = step.filterChange || self.navigationFilterChange;
    return step;
}

// Input change detection needs the sidebar selection even when a historical
// grid location remains visible after its source has disappeared.
- (GAGlyphNavigationStep *)sidebarNavigationStep {
    GAGlyphNavigationStep *step = [GAGlyphNavigationStep new];
    step.mode = self.viewMode;
    if (self.viewMode == GAViewModeAllGlyphs) step.filterTag = self.allGlyphFeatureTag;
    step.glyphIDs = self.lastSelectedVariant.glyphIDs;
    step.glyphIdentity = self.lastSelectedVariant.glyphIdentity;
    NSNumber *scalar = GAInputScalarForGlyph([self.fontDocument unicodeScalarsForGlyphIDs:step.glyphIDs]);
    step.glyphLabel = scalar ? GAStringFromUnicodeScalars(@[scalar]) : self.lastSelectedVariant.glyphName;
    step.range = self.sidebarViewController.selectedGlyphTextRange;
    NSString *text = self.scanSnapshot.text;
    if (step.glyphIDs && step.range.location != NSNotFound && NSMaxRange(step.range) <= text.length)
        step.sourceText = [text substringWithRange:step.range];
    return step;
}

- (void)recordNavigation {
    if (self.suppressNavigationRecording) return;
    [self cancelPendingNavigation];
    [self recordNavigationStep:nil];
    self.navigationFilterChange = NO;
}

- (void)recordNavigationStep:(nullable GAGlyphNavigationStep *)step {
    if (!self.glyphNavigationEnabled || !self.fontDocument) return;
    [self.navigation recordStep:step ?: [self currentNavigationStep]];
}

- (BOOL)navigationAnalysisPending {
    return self.fontDocument && ![self canEditFromScanSnapshotForText:self.sidebarViewController.text];
}

- (NSArray *)currentHistoryResolutionContext {
    if (!self.fontDocument || !self.scanSnapshot) return nil;
    return @[self.fontDocument, self.scanSnapshot, @(self.verticalWriting),
        self.fontFeatures.replaySettings ?: @[], @(self.baseWritingDirection), self.typesettingLanguageTag];
}

- (NSArray *)historyResolutionKeyForStep:(GAGlyphNavigationStep *)step {
    return @[step.glyphIdentity, [NSValue valueWithRange:step.range]];
}

- (GAHistoryGlyphResolution *)historyResolutionForStep:(GAGlyphNavigationStep *)step {
    NSArray *context = [self currentHistoryResolutionContext];
    if (![self.historyResolutionContext isEqual:context]) {
        self.historyResolutionContext = context;
        self.historyResolutions = [NSMutableDictionary dictionary];
    }
    return self.historyResolutions[[self historyResolutionKeyForStep:step]];
}

- (GANavigationAvailability)navigationAvailabilityForStep:(GAGlyphNavigationStep *)step {
    if (!step || !self.glyphNavigationEnabled || !self.fontDocument) return GANavigationUnavailable;
    if (step.mode == GAViewModeAllGlyphs && step.filterTag.length &&
        ![self.allGlyphFeatureTags containsObject:step.filterTag]) return GANavigationUnavailable;
    if (step.allowsViewOnly) return GANavigationReady;
    if ([self navigationAnalysisPending]) return GANavigationPending;
    if (![self navigationSelectionMatchesCurrentText:step]) return GANavigationUnavailable;
    if (!step.glyphIdentity)
        return [self.sidebarViewController containsGlyphIDs:step.glyphIDs textRange:step.range]
            ? GANavigationReady : GANavigationUnavailable;
    if ([self.sidebarViewController containsGlyphIdentity:step.glyphIdentity textRange:step.range])
        return GANavigationReady;
    GAHistoryGlyphResolution *known = [self historyResolutionForStep:step];
    return known ? (known.resolution ? GANavigationReady : GANavigationUnavailable) : GANavigationPending;
}

- (BOOL)canNavigateToStep:(GAGlyphNavigationStep *)step {
    return [self navigationAvailabilityForStep:step] == GANavigationReady;
}

- (BOOL)navigationSelectionMatchesCurrentText:(GAGlyphNavigationStep *)step {
    return step.glyphIDs && [step matchesSourceInText:self.scanSnapshot.text] &&
        [self canEditFromScanSnapshotForText:self.sidebarViewController.text];
}

- (nullable GAGlyphNavigationStep *)nextNavigationStepForward:(BOOL)forward {
    NSArray<GAGlyphNavigationStep *> *history = forward ? self.navigation.forwardSteps : self.navigation.backSteps;
    BOOL skipMulti = self.viewMode == GAViewModeMultiCharacter;
    BOOL lastMulti = forward && ![self currentNavigationStep].glyphIDs.count &&
        self.viewMode != GAViewModeMultiCharacter;
    GAGlyphNavigationStep *target = nil;
    for (GAGlyphNavigationStep *step in history.reverseObjectEnumerator) {
        if (target && step.mode != GAViewModeMultiCharacter) break;
        if (skipMulti && step.mode == GAViewModeMultiCharacter) continue;
        if ([self navigationAvailabilityForStep:step] == GANavigationUnavailable) continue;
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
    (void)sender;
    if (!self.canNavigateBack) return;
    __weak typeof(self) weakSelf = self;
    [self performHistoryNavigation:^{
        [weakSelf navigateToStep:[weakSelf nextNavigationStepForward:NO]];
    }];
}

- (void)navigateForward:(id)sender {
    (void)sender;
    __weak typeof(self) weakSelf = self;
    [self performHistoryNavigation:^{
        [weakSelf navigateToStep:[weakSelf nextNavigationStepForward:YES]];
    }];
}

- (void)navigateToStep:(GAGlyphNavigationStep *)step {
    GANavigationAvailability availability = [self navigationAvailabilityForStep:step];
    if (availability == GANavigationUnavailable) {
        [self cancelLayoutNavigation];
        return;
    }
    if ([self navigationAnalysisPending]) {
        __weak typeof(self) weakSelf = self;
        [self performHistoryNavigation:^{ [weakSelf navigateToStep:step]; }];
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

- (void)performHistoryNavigation:(dispatch_block_t)navigation {
    [self cancelPendingGlyphJump];
    self.pendingHistoryNavigation = navigation;
    if (![self navigationAnalysisPending]) navigation();
}

- (void)resolveHistoryStep:(GAGlyphNavigationStep *)step {
    dispatch_block_t retry = self.pendingHistoryNavigation;
    [self cancelPendingNavigation];
    [self cancelGlyphFilterRequest];
    NSArray *context = [self currentHistoryResolutionContext];
    NSArray *key = [self historyResolutionKeyForStep:step];
    GAFontDocument *document = self.fontDocument;
    GAScanDisplaySnapshot *snapshot = self.scanSnapshot;
    GAGlyphIdentity *identity = step.glyphIdentity;
    NSRange range = step.range;
    BOOL vertical = self.verticalWriting;
    NSInteger direction = self.baseWritingDirection;
    NSString *language = self.typesettingLanguageTag;
    NSArray *features = self.fontFeatures.replaySettings ?: @[];
    NSProgress *progress = [NSProgress discreteProgressWithTotalUnitCount:1];
    self.layoutLookup = progress;
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.analysisQueue, ^{
        if (progress.cancelled) return;
        GAGlyphResolution *resolution = [document resolveGlyphIDs:identity.glyphIDs matchingIdentity:identity
            textRange:range text:snapshot.text selections:snapshot.selections groups:snapshot.display
            vertical:vertical featureSettings:features baseWritingDirection:direction languageTag:language
            cancelled:^BOOL { return progress.cancelled; }];
        dispatch_async(dispatch_get_main_queue(), ^{
            GAMainWindowController *controller = weakSelf;
            if (!controller || progress.cancelled || controller.layoutLookup != progress ||
                ![context isEqual:[controller currentHistoryResolutionContext]]) return;
            controller.layoutLookup = nil;
            [controller historyResolutionForStep:step];
            GAHistoryGlyphResolution *known = [GAHistoryGlyphResolution new];
            known.resolution = resolution;
            controller.historyResolutions[key] = known;
            if (resolution) {
                [controller restoreNavigationToStep:step filterOutputs:nil];
            } else {
                if (retry) [controller performHistoryNavigation:retry];
                [controller updateNavigationButton];
            }
        });
    });
}

- (void)restoreNavigationToStep:(GAGlyphNavigationStep *)step filterOutputs:(NSIndexSet *)outputs {
    if (![self canNavigateToStep:step]) return;
    if (![self.navigation moveToStep:step leavingStep:[self currentNavigationStep]]) return;
    self.suppressNavigationRecording = YES;
    [self cancelPendingNavigation];
    if (step.mode == GAViewModeAllGlyphs && ![self glyphFilterMatchesTag:step.filterTag])
        [self applyGlyphFilter:step.filterTag outputs:outputs];
    if ([self navigationSelectionMatchesCurrentText:step]) {
        if (step.glyphIdentity) {
            if (![self.sidebarViewController selectGlyphIdentity:step.glyphIdentity textRange:step.range]) {
                GAGlyphResolution *resolution = [self historyResolutionForStep:step].resolution;
                if (resolution) [self.sidebarViewController showGlyphResolution:resolution];
            }
        }
        else [self.sidebarViewController selectGlyphIDs:step.glyphIDs textRange:step.range];
    }
    [self setViewMode:step.mode];
    self.navigationFilterChange = NO;
    self.suppressNavigationRecording = NO;
}

- (void)chooseNavigationStep:(NSMenuItem *)item {
    __weak typeof(self) weakSelf = self;
    GAGlyphNavigationStep *step = item.representedObject;
    [self performHistoryNavigation:^{ [weakSelf navigateToStep:step]; }];
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];
    BOOL canNavigate = self.glyphNavigationEnabled && self.fontDocument != nil;
    NSString *text = canNavigate && [self canEditFromScanSnapshotForText:self.sidebarViewController.text]
        ? self.scanSnapshot.text : nil;
    NSMutableArray<NSMenuItem *> *glyphItems = [NSMutableArray array];
    NSMutableSet<NSValue *> *ranges = [NSMutableSet set];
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
            item.enabled = step.allowsViewOnly && [self canNavigateToStep:step];
            if (!step.allowsViewOnly && [step matchesSourceInText:text]) {
                [glyphItems addObject:item];
                [ranges addObject:[NSValue valueWithRange:step.range]];
            }
        }
    }
    NSDictionary *sequences = glyphItems.count > 1
        ? [self.sidebarViewController glyphSequencesForTextRanges:ranges] : nil;
    for (NSMenuItem *item in glyphItems) {
        GAGlyphNavigationStep *step = item.representedObject;
        item.enabled = step.glyphIdentity
            ? [self navigationAvailabilityForStep:step] != GANavigationUnavailable
            : sequences
            ? [sequences[[NSValue valueWithRange:step.range]] containsObject:step.glyphIDs]
            : [self.sidebarViewController containsGlyphIDs:step.glyphIDs textRange:step.range];
    }
}

- (void)clearNavigationHistory {
    [self cancelPendingNavigation];
    [self.navigation clear];
    self.navigationFilterChange = NO;
    self.historyResolutionContext = nil;
    self.historyResolutions = nil;
    self.navigationInputReplay = NO;
}

- (void)setGlyphNavigationEnabled:(BOOL)enabled {
    if (_glyphNavigationEnabled == enabled) return;
    _glyphNavigationEnabled = enabled;
    [self clearNavigationHistory];
    NSToolbar *toolbar = self.window.toolbar;
    if (enabled) {
        [toolbar insertItemWithItemIdentifier:GABackItem atIndex:self.sidebarHidden ? 0 : 2];
    } else {
        NSUInteger index = [toolbar.items indexOfObject:self.backToolbarItem];
        if (index != NSNotFound) [toolbar removeItemAtIndex:index];
        [(GABackToolbarHostView *)self.backToolbarItem.view invalidate];
        self.backToolbarItem = nil;
    }
}

/// Remember exact input locations while analysis is pending, then publish the mapped ranges.
- (void)updateNavigationSourcesForText:(NSString *)text publishing:(BOOL)publishing {
    NSString *previousText = self.scanSnapshot.text;
    NSMutableArray<GAGlyphNavigationStep *> *steps = [self.navigation.backSteps mutableCopy];
    [steps addObjectsFromArray:self.navigation.forwardSteps];
    if (self.navigation.restoredStep) [steps addObject:self.navigation.restoredStep];
    if (self.pendingNavigation.previousStep) [steps addObject:self.pendingNavigation.previousStep];
    GAGlyphNavigationStep *selection = self.pendingNavigation.selectionBeforeInput;
    if (selection && selection != self.pendingNavigation.previousStep) [steps addObject:selection];
    for (GAGlyphNavigationStep *step in steps) {
        if (!step.glyphIDs) continue;
        NSValue *recovered = self.navigationInputReplay ? step.sourceRecoveryRanges[text] : nil;
        GAInputSourceAnchor *anchor = step.pendingSourceAnchor;
        NSRange range = anchor ? anchor.range : step.range;
        if (recovered) {
            range = recovered.rangeValue;
        } else if ((!anchor || (anchor.needsRecovery && self.navigationInputReplay)) &&
                   step.range.location != NSNotFound) {
            range = [self.sidebarViewController navigationRangeForDisplayedRange:step.range];
        }
        // An edit and its undo can both finish before a new snapshot is displayed.
        if (range.location == NSNotFound && self.navigationInputReplay && [text isEqualToString:previousText])
            range = step.range;
        if ([step matchesSourceAtRange:range inText:text]) {
            if (publishing) {
                step.range = range;
                step.sourceRecoveryRanges = nil;
            } else {
                [step rememberSourceRange:range inText:text];
                if (!step.pendingSourceAnchor || !NSEqualRanges(step.pendingSourceAnchor.range, range))
                    step.pendingSourceAnchor = [self.sidebarViewController trackInputSourceRange:range];
            }
        } else if (publishing && step.range.location != NSNotFound) {
            if ([step matchesSourceInText:previousText])
                [step rememberSourceRange:step.range inText:previousText];
            step.range = NSMakeRange(NSNotFound, 0);
        }
        if (publishing) step.pendingSourceAnchor = nil;
    }
}

- (void)cancelLayoutNavigation {
    self.pendingHistoryNavigation = nil;
    self.pendingNavigation.layoutSourceRange = nil;
    [self.layoutLookup cancel];
    self.layoutLookup = nil;
}

/// Cancel an old jump while preserving the ordinary input that still needs publication.
- (void)cancelPendingGlyphJump {
    if (self.pendingNavigation.opensSingleGlyph) {
        self.pendingNavigation.opensSingleGlyph = NO;
        self.pendingNavigation.previousStep = [self currentNavigationStep];
        self.pendingNavigation.selectionBeforeInput = [self sidebarNavigationStep];
    }
    [self cancelLayoutNavigation];
}

- (void)cancelPendingNavigation {
    if (self.pendingFilterNavigationStep) [self cancelGlyphFilterRequest];
    self.pendingNavigation = nil;
    [self cancelLayoutNavigation];
}

- (void)toggleShowsMetrics {
    if (!GAViewModeSupportsMetrics(_viewMode)) return;
    _showsMetrics = !_showsMetrics;
    [self.detailViewController setShowsMetrics:_showsMetrics];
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

- (void)saveOpeningSettings {
    NSMutableDictionary *settings = [self.detailViewController.currentPreviewSettings mutableCopy];
    BOOL fullScreen = (self.window.styleMask & NSWindowStyleMaskFullScreen) != 0;
    NSSize windowSize = fullScreen ? self.windowedSize : self.window.frame.size;
    CGFloat sidebarWidth = self.sidebarHidden ? self.sidebarExpandedWidth
        : NSWidth(self.sidebarViewController.view.frame);
    [settings addEntriesFromDictionary:@{
        @"viewMode":@(self.viewMode), @"showsMetrics":@(self.showsMetrics),
        @"glyphNavigation":@(self.glyphNavigationEnabled),
        @"vertical":@(self.verticalWriting), @"alignment":@(self.textAlignment),
        @"underlined":@(self.underlined), @"struckThrough":@(self.struckThrough),
        @"outlined":@(self.outlined), @"baseWritingDirection":@(self.baseWritingDirection),
        @"typesettingLanguageTag":self.typesettingLanguageTag,
        @"windowSize":NSStringFromSize(windowSize), @"fullScreen":@(fullScreen),
        @"sidebarHidden":@(self.sidebarHidden),
        @"glyphGalleryOpen":@(self.glyphGalleryOpen),
        @"sidebarWidth":@(sidebarWidth),
    }];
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
    NSString *identifier = GAIdentifierForOpenTypeLanguage(tag);
    if (tag.length && (!identifier || ![self.typesettingLanguageTags containsObject:tag])) return;
    [self cancelLayoutNavigation];
    _typesettingLanguageTag = tag.copy;
    [self.detailViewController setTypesettingLanguage:identifier ?: @""];
}

- (void)adjustLineHeight:(NSInteger)steps {
    if (GAViewModeSupportsTextLayout(self.viewMode))
        [self.detailViewController adjustLineHeight:steps];
}

- (GAPreviewColors *)previewColors {
    return self.detailViewController.previewColors;
}

- (void)applyPreviewColorRepresentation:(NSDictionary<NSString *, NSData *> *)representation {
    [self.detailViewController applyPreviewColorRepresentation:representation];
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
    _textAlignment = alignment;
    [self.detailViewController setTextAlignment:alignment];
}

- (void)setVerticalWriting:(BOOL)vertical {
    [self cancelLayoutNavigation];
    _verticalWriting = vertical;
    [self.detailViewController setWritingDirectionVertical:vertical];
}

- (void)applyFontFeatureChoices {
    [self cancelLayoutNavigation];
    [self.detailViewController setFeatureSettings:self.fontFeatures.settings ?: @[]];
}

- (void)appendAllGlyphEntry:(GAAllGlyphEntry *)entry {
    NSNumber *scalar = GAInputScalarForGlyph(entry.unicodeScalars);
    BOOL needsSelection = scalar == nil;
    if (scalar == nil) {
        // The clicked glyph has no Unicode mapping of its own. Borrow the first
        // mapping from its replacement set and pin the clicked glyph with a run.
        NSArray<GAGlyphVariant *> *variants =
            [self.fontDocument variantsForGlyphIDs:@[entry.glyphID] cancelled:nil];
        for (GAGlyphVariant *variant in variants) {
            if (variant.unicodeScalars.count > 0) {
                scalar = variant.unicodeScalars.firstObject;
                break;
            }
        }
    }
    NSString *string = scalar != nil ? GAStringFromUnicodeScalars(@[scalar]) : @"\uFFFD";
    if (string.length == 0) {
        return;
    }
    GAGlyphSelection *selection;
    if (needsSelection) {
        selection = [[GAGlyphSelection alloc] initWithSourceText:string
                                                        glyphIDs:@[entry.glyphID]
                                                  featureSources:@[]
                                                        ligature:NO];
    }
    NSUInteger generation = self.workerGeneration;
    if (![self.sidebarViewController appendInputString:string
                                       selection:selection
                               selectingGlyphIDs:@[entry.glyphID]
                                      actionName:NSLocalizedString(@"Add Glyph", @"Undo action for adding a glyph")]) return;
    if (!self.glyphNavigationEnabled) [self.sidebarViewController focusInput];
    GAPendingNavigation *pending = self.pendingNavigation;
    if (pending && self.workerGeneration != generation) {
        GAGlyphNavigationStep *origin = pending.previousStep;
        pending.opensSingleGlyph = YES;
        pending.previousStep = origin.filterChange ||
            (![origin.glyphIDs isEqualToArray:@[entry.glyphID]] &&
             ![self.navigation canReplaceGridOrigin:origin]) ? origin : nil;
        pending.selectionBeforeInput = nil;
    }
}

#pragma mark - Window and input focus

- (BOOL)handleGlyphKeyEvent:(NSEvent *)event {
    if ([self.window.firstResponder isKindOfClass:NSText.class]) return NO;
    BOOL sideways = event.keyCode == 123 || event.keyCode == 124;
    if (self.viewMode != GAViewModeSingleGlyph) return NO;
    if ([self.sidebarViewController performGlyphActivationForEvent:event]) return YES;
    if (event.keyCode == 49 && self.sidebarHidden && GAModifiersAre(event.modifierFlags, 0)) {
        self.glyphGalleryOpen = !self.glyphGalleryOpen;
        [self updateGlyphGalleryAnimated:YES];
        return YES;
    }
    if (sideways && GAModifiersAre(event.modifierFlags, NSEventModifierFlagCommand)) {
        // Keep history keys out of NSCollectionView's own arrow handling,
        // including when the corresponding history command is unavailable.
        if (event.keyCode == 123 && self.canNavigateBack) [self navigateBack:nil];
        if (event.keyCode == 124 && self.canNavigateForward) [self navigateForward:nil];
        return YES;
    }
    return self.sidebarHidden &&
        [self.sidebarViewController performGlyphNavigationForEvent:event horizontal:YES];
}

- (void)keyDown:(NSEvent *)event {
    if ([self.sidebarViewController performGlyphDeletionForEvent:event]) return;
    if (self.sidebarHidden) {
        GAPreviewKeyBinding *binding = [GAPreviewKeyBinding new];
        [binding interpretKeyEvents:@[event]];
        SEL command = binding.command;
        if ([self.detailViewController performPreviewScrollCommand:command]) return;
    }
    [super keyDown:event];
}

- (void)windowDidResize:(NSNotification *)notification {
    (void)notification;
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
    [self.sidebarViewController focusInput];
}

- (void)windowDidResignKey:(NSNotification *)notification {
    if (notification.object != self.window) return;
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

- (void)prepareGlyphGallery {
    if (!self.detailViewController.glyphGalleryView) {
        self.detailViewController.glyphGalleryView = self.sidebarViewController.glyphGalleryView;
        self.detailViewController.glyphGalleryView.contentView.postsFrameChangedNotifications = YES;
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(glyphGalleryGeometryDidChange:)
            name:NSViewFrameDidChangeNotification object:self.detailViewController.glyphGalleryView.contentView];
    }
}

- (void)glyphGalleryGeometryDidChange:(NSNotification *)notification {
    (void)notification;
    CGFloat height = self.detailViewController.glyphGalleryHeight;
    if (fabs(NSHeight(self.detailViewController.glyphGalleryView.frame) - height) <= 0.5) return;
    // Let NSScrollView finish retiling before updating the drawer constraint.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (fabs(NSHeight(self.detailViewController.glyphGalleryView.frame) - self.detailViewController.glyphGalleryHeight) > 0.5)
            [self updateGlyphGallery];
    });
}

- (BOOL)handleGlyphGalleryScroll:(NSEvent *)event {
    if (self.sidebarTransitionInProgress || !self.glyphGalleryAvailable) return NO;
    if (!GAModifiersAre(event.modifierFlags, 0)) {
        if (self.galleryGestureTracking && self.galleryGestureAxis == NSEventGestureAxisVertical) {
            self.glyphGalleryOpen = self.galleryGestureStartOpen;
            [self updateGlyphGalleryAnimated:YES];
        }
        self.galleryGestureTracking = NO;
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
            (!self.galleryGestureTracking && (event.phase & NSEventPhaseChanged))) {
            self.galleryGestureTracking = YES;
            self.galleryGestureStartOpen = self.glyphGalleryOpen;
            self.galleryGestureAxis = NSEventGestureAxisNone;
        }
        if (!self.galleryGestureTracking) return NO;
        if (self.galleryGestureAxis == NSEventGestureAxisNone &&
            (event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0)) {
            self.galleryGestureAxis = fabs(event.scrollingDeltaY) > fabs(event.scrollingDeltaX)
                ? NSEventGestureAxisVertical : NSEventGestureAxisHorizontal;
            if (self.galleryGestureAxis == NSEventGestureAxisVertical) {
                [self prepareGlyphGallery];
                if (!self.glyphGalleryOpen) [self.sidebarViewController revealGlyphListSelection];
            }
        }
        BOOL vertical = self.galleryGestureAxis == NSEventGestureAxisVertical;
        if (vertical && !(event.phase & NSEventPhaseCancelled))
            self.detailViewController.glyphGalleryReveal += delta;
        if (event.phase & (NSEventPhaseEnded | NSEventPhaseCancelled)) {
            if (vertical) {
                self.glyphGalleryOpen = event.phase & NSEventPhaseCancelled
                    ? self.galleryGestureStartOpen
                    : self.detailViewController.glyphGalleryReveal > self.detailViewController.glyphGalleryHeight * 0.5;
                [self updateGlyphGalleryAnimated:YES];
            }
            self.galleryGestureTracking = NO;
        }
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
    if (shows) [self prepareGlyphGallery];
    [self.detailViewController setShowsGlyphGallery:shows animated:animated];
    if (shows && changed) {
        [self.sidebarViewController revealGlyphListSelection];
        if (!self.sidebarTransitionInProgress && !self.sidebarViewController.inputFocused)
            [self.sidebarViewController focusGlyphList];
    }
    if (!shows && hadFocus) [self.window makeFirstResponder:nil];
}

- (void)toggleSidebar {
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
    [(GABackToolbarHostView *)self.backToolbarItem.view invalidate];
    self.backToolbarItem = nil;
    while (toolbar.items.count > 0) [toolbar removeItemAtIndex:toolbar.items.count - 1];
    if (hidden) {
        [toolbar insertItemWithItemIdentifier:GATextInputItem atIndex:0];
        if (@available(macOS 26.0, *)) {
            [toolbar insertItemWithItemIdentifier:NSToolbarSpaceItemIdentifier atIndex:1];
            if (@available(macOS 27.0, *)) {
                [toolbar insertItemWithItemIdentifier:NSToolbarSpaceItemIdentifier atIndex:2];
            }
        } else {
            [toolbar insertItemWithItemIdentifier:NSToolbarFlexibleSpaceItemIdentifier atIndex:1];
        }
        [self updateToolbarVariationItem];
    } else {
        [toolbar insertItemWithItemIdentifier:GAFontNameItem atIndex:0];
        [toolbar insertItemWithItemIdentifier:NSToolbarSidebarTrackingSeparatorItemIdentifier atIndex:1];
    }
    if (self.glyphNavigationEnabled)
        [toolbar insertItemWithItemIdentifier:GABackItem atIndex:hidden ? 0 : 2];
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
    NSToolbar *toolbar = self.window.toolbar;
    NSUInteger index = GAIndexOfToolbarItem(toolbar, GAVariationItem);
    BOOL hasItem = index != NSNotFound;
    BOOL needsItem = self.fontResource.axes.count > 0;
    if (hasItem == needsItem) return;

    NSToolbarItem *leadingItem = toolbar.items.firstObject;
    BOOL hasBack = [leadingItem.itemIdentifier isEqualToString:GABackItem];
    if (@available(macOS 26.0, *)) {
        if (hasBack) leadingItem.navigational = needsItem;
    }
    if (needsItem) {
        [toolbar insertItemWithItemIdentifier:GAVariationItem atIndex:hasBack ? 1 : 0];
    } else {
        [toolbar removeItemAtIndex:index];
    }
}

- (NSArray<NSToolbarItemIdentifier> *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar {
    return @[GAFontNameItem, NSToolbarSidebarTrackingSeparatorItemIdentifier];
}

- (NSArray<NSToolbarItemIdentifier> *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar {
    return @[GAFontNameItem, NSToolbarSidebarTrackingSeparatorItemIdentifier,
             GATextInputItem, GAVariationItem, GABackItem,
             NSToolbarSpaceItemIdentifier, NSToolbarFlexibleSpaceItemIdentifier];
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

    if ([itemIdentifier isEqualToString:GABackItem]) {
        // The toolbar is rebuilt before the sidebar's collapsed state changes.
        BOOL hasToolbarInput = GAIndexOfToolbarItem(toolbar, GATextInputItem) != NSNotFound;

        NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:itemIdentifier];
        item.label = NSLocalizedString(@"Back", @"Return to the previous glyph or view");
        NSImage *image = [NSImage imageWithSystemSymbolName:@"chevron.backward" accessibilityDescription:item.label];
        if (@available(macOS 27.0, *)) {
            if (!hasToolbarInput) {
                image = [image imageWithSymbolConfiguration:
                    [NSImageSymbolConfiguration configurationWithScale:NSImageSymbolScaleMedium]];
            }
        }
        NSMenu *history = [[NSMenu alloc] initWithTitle:NSLocalizedString(@"Navigation", @"Toggle navigation")];
        history.autoenablesItems = NO;
        history.delegate = self;
        GABackToolbarHostView *host = [[GABackToolbarHostView alloc] initWithImage:image
            history:history target:self action:@selector(navigateBack:)];
        NSInteger systemVersion = NSProcessInfo.processInfo.operatingSystemVersion.majorVersion;
        if (@available(macOS 26.0, *)) {
            item.navigational = hasToolbarInput && self.fontResource.axes.count > 0;
        } else if (hasToolbarInput && systemVersion <= 15) {
            [host.control setWidth:21 forSegment:0];
        }
        item.view = host;
        NSMenuItem *overflow = [[NSMenuItem alloc] initWithTitle:item.label action:nil keyEquivalent:@""];
        overflow.submenu = history;
        item.menuFormRepresentation = overflow;
        item.autovalidates = NO;
        self.backToolbarItem = item;
        [self updateNavigationButton];
        return item;
    }
    NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:itemIdentifier];
    if ([itemIdentifier isEqualToString:GATextInputItem]) {
        item.label = NSLocalizedString(@"Enter text", @"Enter text");
        item.view = self.sidebarViewController.toolbarInputField;
        if (@available(macOS 26.0, *)) item.bordered = YES;
        else item.bordered = NO;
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

#pragma mark - Opening fonts

- (NSURL *)fontURL {
    return self.fontDocument.fontURL;
}

- (void)loadFontAtURL:(NSURL *)url {
    NSURL *fileReference = url.URLByResolvingSymlinksInPath.fileReferenceURL;
    CFArrayRef array = CTFontManagerCreateFontDescriptorsFromURL((__bridge CFURLRef)url);
    NSArray *descriptors = array ? CFBridgingRelease(array) : @[];
    if (descriptors.count == 0) {
        [self showErrorWithTitle:NSLocalizedString(@"Cannot Open Font", @"Cannot Open Font")
                         message:NSLocalizedString(@"This file does not contain a font that CoreText can read.", @"Cannot read font file")];
        return;
    }
    NSArray<GAFontResource *> *resources = [GAFontResource resourcesFromDescriptors:descriptors];
    // File operations do not depend on choosing a style or constructing its model.
    _fontFileURL = [url copy];
    _fontFileReference = fileReference;
    if (resources.count == 1) {
        [self loadResource:resources.firstObject url:url];
        return;
    }
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = NSLocalizedString(@"Choose Font Style", @"Choose Font Style");
    alert.informativeText = [NSString localizedStringWithFormat:
        NSLocalizedString(@"“%@” contains %lu styles.", @"Number of styles in the font collection"),
        url.lastPathComponent, (unsigned long)resources.count];
    [alert addButtonWithTitle:NSLocalizedString(@"Open", @"Open")];
    [alert addButtonWithTitle:NSLocalizedString(@"Cancel", @"Cancel")];
    NSPopUpButton *popup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 290, 26) pullsDown:NO];
    for (GAFontResource *resource in resources) {
        NSMenuItem *item = [popup.menu addItemWithTitle:resource.name action:nil keyEquivalent:@""];
        item.representedObject = resource;
    }
    alert.accessoryView = popup;
    alert.window.preventsApplicationTerminationWhenModal = NO;
    __weak typeof(self) weakSelf = self;
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response != NSAlertFirstButtonReturn) {
            [weakSelf.window close];
            return;
        }
        [weakSelf loadResource:popup.selectedItem.representedObject url:url];
    }];
}

- (void)loadResource:(GAFontResource *)resource url:(NSURL *)url {
    [self cancelGlyphFilterRequest];
    [self clearNavigationHistory];
    [self updateNavigationButton];
    [self.variationPopover close];
    self.fontResource = resource;
    self.variationCoordinates = resource.defaultCoordinates;
    self.variationButton.hidden = resource.axes.count == 0;
    if (self.sidebarHidden) [self updateToolbarVariationItem];
    [self loadDescriptor:resource.defaultDescriptor url:url preservingSelection:NO];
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
    if (notification.object != self.variationPopover) return;
    if ([notification.userInfo[NSPopoverCloseReasonKey]
            isEqual:NSPopoverCloseReasonDetachToWindow]) return;
    if (self.sidebarTransitionInProgress || self.sidebarViewController.inputFocused) return;
    [self.sidebarViewController focusGlyphList];
}

- (void)windowWillClose:(NSNotification *)notification {
    [self cancelLayoutNavigation];
    if (notification.object == self.window) {
        [(GABackToolbarHostView *)self.backToolbarItem.view invalidate];
        self.backToolbarItem = nil;
        self.sidebarTransitionInProgress = NO;
        [self cancelGlyphFilterRequest];
        @synchronized (self) {
            self.fontLoadGeneration += 1;
        }
        [self invalidateWorkerQueries];
        self.pendingGlyphEdit = nil;
        [self.variationPopover close];
    }
}

#pragma mark - Font loading

- (void)loadDescriptor:(CTFontDescriptorRef)descriptor
                   url:(NSURL *)url
   preservingSelection:(BOOL)preserve {
    [self cancelPendingNavigation];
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
                [self showErrorWithTitle:NSLocalizedString(@"Cannot Read Font", @"Cannot Read Font")
                                 message:NSLocalizedString(@"CoreText could not create this font.", @"Cannot create font")];
                return;
            }
            GAGlyphVariant *selected = preserve ? self.lastSelectedVariant : nil;
            [self cancelLayoutNavigation];
            self.pendingGlyphEdit = nil;
            self.fontDocument = document;
            if (!document.hasRightToLeftLanguages)
                [self setBaseWritingDirection:NSWritingDirectionNatural];
            NSString *languageTag = self.typesettingLanguageTag;
            if (![document.typesettingLanguageTags containsObject:languageTag] ||
                !GAIdentifierForOpenTypeLanguage(languageTag)) languageTag = @"";
            [self setTypesettingLanguageTag:languageTag];
            if (!preserve) self.fontFeatures = [[GAFontFeatures alloc] initWithFont:document.fontBox.font];
            [self applyFontFeatureChoices];
            [self invalidateWorkerQueries];
            // Swap all model-owned state on its queue after the old batch yields.
            dispatch_async(self.analysisQueue, ^{
                BOOL (^cancelled)(void) = ^BOOL {
                    @synchronized (self) { return request != self.fontLoadGeneration; }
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
                    if (request == self.fontLoadGeneration && self.fontDocument == document) {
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
            if (!preserve || filter || self.allGlyphFeatureTag || self.glyphFilterRequest)
                [self filterAllGlyphsByFeature:preserve ? filter : nil recordingNavigation:NO];
            if (!preserve && self.onFontLoaded != nil) self.onFontLoaded(document.fontURL ?: url);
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
            if (!preserve) [self.sidebarViewController clearGroups];
            if (selected != nil) {
                GAGlyphVariant *updated = [document rebindVariant:selected content:self.sidebarViewController.selectedGlyphSourceText];
                self.lastSelectedVariant = updated;
                [self.detailViewController setVariant:updated];
            }
            if (self.sidebarViewController.text.length == 0) {
                [self.detailViewController setVariant:nil];
            }
            if (!preserve && self.opensFullScreen && self.window.isVisible) {
                self.opensFullScreen = NO;
                [self.window toggleFullScreen:nil];
            }
        });
    });
}

#pragma mark - Selection runs and activation

- (NSArray<GAGlyphSelectionRun *> *)selectionRunsInAttributedText:(NSMutableAttributedString *)text
                                                   changedRanges:(NSArray<NSValue *> **)changedRanges {
    NSMutableArray<GAGlyphSelectionRun *> *runs = [NSMutableArray array];
    NSMutableArray<NSValue *> *rangesToClear = [NSMutableArray array];
    NSMutableArray<GAGlyphSelectionRun *> *trimmedRuns = [NSMutableArray array];
    NSRange inputSelection = self.sidebarViewController.inputSelectionRange;
    [text enumerateAttribute:GAGlyphSelectionAttributeName
                     inRange:NSMakeRange(0, text.length)
                     options:0
                  usingBlock:^(id value, NSRange range, BOOL *stop) {
        (void)stop;
        if (value == nil) {
            return;
        }
        if (![value isKindOfClass:[GAGlyphSelection class]] ||
            range.length == 0) {
            [rangesToClear addObject:[NSValue valueWithRange:range]];
            return;
        }
        GAGlyphSelection *selection = value;
        if (selection.sourceText.length == 0 || selection.glyphIDs.count == 0) {
            [rangesToClear addObject:[NSValue valueWithRange:range]];
            return;
        }

        NSString *current = [text.string substringWithRange:range];
        GAGlyphSelectionRun *run = [[GAGlyphSelectionRun alloc] init];
        run.selection = selection;
        if ([current isEqualToString:selection.sourceText]) {
            run.range = range;
            [runs addObject:run];
            return;
        }

        if (current.length > selection.sourceText.length) {
            // The field editor extends the run's attributes when text is
            // inserted at a run boundary. Use the caret to tell which side
            // grew; this disambiguates duplicate source strings such as "11".
            NSString *source = selection.sourceText;
            NSUInteger insertedLength = current.length - source.length;
            BOOL caretAtStart = inputSelection.location != NSNotFound &&
                inputSelection.length == 0 &&
                inputSelection.location == range.location + insertedLength;
            BOOL caretAtEnd = inputSelection.location != NSNotFound &&
                inputSelection.length == 0 &&
                inputSelection.location == NSMaxRange(range);

            NSRange match;
            if (caretAtEnd && [current hasPrefix:source]) {
                match = NSMakeRange(range.location, source.length);
            } else if (caretAtStart && [current hasSuffix:source]) {
                match = NSMakeRange(NSMaxRange(range) - source.length,
                                    source.length);
            } else {
                match = GAFindUniqueSubstring(current, source);
                if (match.location != NSNotFound) {
                    match.location += range.location;
                }
            }
            if (match.location != NSNotFound) {
                run.range = match;
                [runs addObject:run];
                [trimmedRuns addObject:run];
                [rangesToClear addObject:[NSValue valueWithRange:range]];
                return;
            }
        }

        // The user edited inside the run. The stored source text no longer
        // matches this range, so dissolve the run instead of guessing.
        [rangesToClear addObject:[NSValue valueWithRange:range]];
    }];

    for (NSValue *value in rangesToClear) {
        [text removeAttribute:GAGlyphSelectionAttributeName
                        range:value.rangeValue];
    }
    for (GAGlyphSelectionRun *run in trimmedRuns) {
        [text addAttribute:GAGlyphSelectionAttributeName
                     value:run.selection
                     range:run.range];
    }
    *changedRanges = rangesToClear;
    return runs;
}

- (NSRange)fullSelectionRangeCoveringRange:(NSRange)range
                          inAttributedText:(NSAttributedString *)text {
    if (range.location == NSNotFound || range.length == 0 || text.length == 0) {
        return range;
    }
    __block NSRange expanded = range;
    [text enumerateAttribute:GAGlyphSelectionAttributeName
                     inRange:NSMakeRange(0, text.length)
                     options:0
                  usingBlock:^(id value, NSRange candidate, BOOL *stop) {
        (void)stop;
        if (value != nil && NSIntersectionRange(candidate, expanded).length > 0) {
            expanded = NSUnionRange(expanded, candidate);
        }
    }];
    return expanded;
}

- (NSRange)sourceRangeForVariant:(GAGlyphVariant *)variant
                         inGroup:(GACharacterGroup *)group
                            text:(NSString *)text {
    NSRange range = GAExactGlyphSourceRange(variant, group);
    if (range.location == NSNotFound || range.length == 0 ||
        NSMaxRange(range) > text.length) {
        range = group.textRange;
    }
    if (range.location == NSNotFound || range.length == 0 ||
        NSMaxRange(range) > text.length) {
        if (group.text.length > 0) {
            range = [text rangeOfString:group.text];
        }
    }
    return range;
}

/// Returns the text that activation puts at the source range. An encoded glyph
/// contributes its preferred input scalar; an unencoded glyph contributes the
/// existing source text and a run through `outSelection`.
/// The caller must provide a variable to receive the optional selection.
- (NSString *)activationPayloadForVariant:(GAGlyphVariant *)variant
                               sourceText:(NSString *)sourceText
                                selection:(GAGlyphSelection **)outSelection {
    NSArray<NSNumber *> *scalars = variant.unicodeScalars;
    if (variant.glyphIDs.count == 1 && scalars.count > 0) {
        NSString *replacement =
            GAStringFromUnicodeScalars(@[GAInputScalarForGlyph(scalars)]);
        if (replacement.length == 0) {
            return nil;
        }
        *outSelection = nil;
        return replacement;
    }
    if (variant.glyphIDs.count == 0) {
        *outSelection = nil;
        return @""; // A multiple-substitution deletion removes its source.
    }
    GAGlyphSelection *selection = [[GAGlyphSelection alloc]
        initWithSourceText:sourceText
                  glyphIDs:variant.glyphIDs
            markComponents:variant.markComponents markLigatures:variant.markLigatures
            ligatureStructures:variant.ligatureStructures
            featureSources:variant.featureSources
                  ligature:variant.isLigature || sourceText.length > 1];
    *outSelection = selection;
    return sourceText;
}

- (BOOL)canEditFromScanSnapshotForText:(NSString *)text {
    return self.scanSnapshotGeneration == self.workerGeneration &&
        [self.scanSnapshot.text isEqualToString:text];
}

- (void)deferGlyphEditForVariant:(GAGlyphVariant *)variant inGroup:(GACharacterGroup *)group
                         insert:(BOOL)insert {
    GAPendingGlyphEdit *edit = [[GAPendingGlyphEdit alloc] init];
    edit.group = group;
    edit.variant = variant;
    edit.insert = insert;
    self.pendingGlyphEdit = edit;
}

/// Map a surviving source before publication resets the sidebar's edit baseline.
- (NSRange)mappedSourceRange:(NSRange)source inText:(NSString *)text {
    if (source.location == NSNotFound || !source.length ||
        NSMaxRange(source) > self.scanSnapshot.text.length) {
        return NSMakeRange(NSNotFound, 0);
    }
    NSRange mapped = [self.sidebarViewController currentInputRangeForDisplayedRange:source];
    if (mapped.location == NSNotFound || NSMaxRange(mapped) > text.length ||
        ![[self.scanSnapshot.text substringWithRange:source]
            isEqualToString:[text substringWithRange:mapped]]) {
        return NSMakeRange(NSNotFound, 0);
    }
    return mapped;
}

- (GAPendingGlyphEdit *)resolvedGlyphEditInSnapshot:(GAScanDisplaySnapshot *)snapshot {
    GAPendingGlyphEdit *edit = self.pendingGlyphEdit;
    self.pendingGlyphEdit = nil;
    if (!edit) return nil;
    NSRange mapped = [self mappedSourceRange:GAExactGlyphSourceRange(edit.variant, edit.group) inText:snapshot.text];
    if (mapped.location == NSNotFound) return nil;

    GAPendingGlyphEdit *match;
    for (GACharacterGroup *group in snapshot.display) {
        if (!NSIntersectionRange(group.textRange, mapped).length ||
            group.seeded != edit.group.seeded ||
            group.insertedLigature != edit.group.insertedLigature) continue;
        for (GAGlyphVariant *variant in group.variants) {
            if (variant.isLigature != edit.variant.isLigature ||
                !NSEqualRanges(GAExactGlyphSourceRange(variant, group), mapped) ||
                ![variant.glyphIdentity isEqual:edit.variant.glyphIdentity]) continue;
            if (match) return nil;
            match = [[GAPendingGlyphEdit alloc] init];
            match.group = group;
            match.variant = variant;
            match.insert = edit.insert;
        }
    }
    return match;
}

- (void)editGlyphVariant:(GAGlyphVariant *)variant inGroup:(GACharacterGroup *)group insert:(BOOL)insert {
    NSAttributedString *currentText = self.sidebarViewController.attributedText;
    NSString *text = currentText.string;
    if (![self canEditFromScanSnapshotForText:text]) {
        [self deferGlyphEditForVariant:variant inGroup:group insert:insert];
        return;
    }
    NSRange range = [self sourceRangeForVariant:variant inGroup:group text:text];
    if (range.location == NSNotFound || !range.length || NSMaxRange(range) > text.length) {
        NSBeep();
        return;
    }

    GAGlyphSelection *selection;
    NSString *payload = [self activationPayloadForVariant:variant sourceText:[text substringWithRange:range]
                                               selection:&selection];
    if (payload == nil) {
        NSBeep();
        return;
    }
    NSRange replacedRange = insert ? NSMakeRange(NSMaxRange(range), 0) : range;
    NSMutableAttributedString *attributedText = [currentText mutableCopy];
    if (insert) {
        NSMutableAttributedString *inserted = [[NSMutableAttributedString alloc] initWithString:payload];
        if (selection) {
            [inserted addAttribute:GAGlyphSelectionAttributeName value:selection
                             range:NSMakeRange(0, inserted.length)];
        }
        // Shift insertion keeps the current selection.
        [attributedText insertAttributedString:inserted atIndex:NSMaxRange(range)];
    } else {
        NSRange removalRange = [self fullSelectionRangeCoveringRange:range inAttributedText:attributedText];
        if (removalRange.location != NSNotFound && removalRange.length > 0 &&
            NSMaxRange(removalRange) <= attributedText.length) {
            [attributedText removeAttribute:GAGlyphSelectionAttributeName range:removalRange];
        }
        if (selection) {
            [attributedText addAttribute:GAGlyphSelectionAttributeName value:selection range:range];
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

- (void)invalidateWorkerQueries {
    @synchronized (self) {
        self.pendingWorkerText = nil;
        self.pendingWorkerSelections = nil;
        self.pendingWorkerDocument = nil;
        _workerGeneration += 1;
    }
}

- (void)scheduleAnalysisForReason:(GAAnalysisReason)reason {
    GAPendingNavigation *previous = self.pendingNavigation.opensSingleGlyph ? nil : self.pendingNavigation;
    [self cancelPendingNavigation];
    if (reason != GAAnalysisRefresh && self.glyphNavigationEnabled && self.fontDocument) {
        GAPendingNavigation *pending = [GAPendingNavigation new];
        pending.selectionBeforeInput = previous.selectionBeforeInput ?: [self sidebarNavigationStep];
        pending.previousStep = previous.previousStep ?: [self currentNavigationStep];
        self.pendingNavigation = pending;
    }
    self.navigationInputReplay = reason == GAAnalysisUndoRedo;
    NSMutableAttributedString *attributedText =
        [self.sidebarViewController.attributedText mutableCopy];
    NSArray<NSValue *> *changedRanges;
    NSArray<GAGlyphSelectionRun *> *selections =
        [self selectionRunsInAttributedText:attributedText
                             changedRanges:&changedRanges];
    if (changedRanges.count) {
        [self.sidebarViewController updateGlyphSelectionsFromText:attributedText ranges:changedRanges];
    }
    NSString *text = attributedText.string;

    if (self.fontDocument == nil) {
        return;
    }

    [self updateNavigationSourcesForText:text publishing:NO];
    @synchronized (self) {
        self.pendingWorkerText = text;
        self.pendingWorkerSelections = selections;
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
    [self updateNavigationSourcesForText:@"" publishing:YES];
    [self cancelLayoutNavigation];
    self.pendingGlyphEdit = nil;
    self.scanSnapshot = nil;
    self.historyResolutionContext = nil;
    self.historyResolutions = nil;
    [self.sidebarViewController clearGroups];
    [self.detailViewController setVariant:nil];
    [self.detailViewController setMultiText:@"" groups:@[]];
}

#pragma mark - Worker (analysisQueue only)

- (void)workerRun {
    if (!self.queryModel || !self.workerFontDocument)
        return;
    while (YES) @autoreleasepool {
        NSString *text;
        NSArray<GAGlyphSelectionRun *> *selections;
        NSUInteger generation;
        @synchronized (self) {
            if (self.pendingWorkerDocument != self.workerFontDocument)
                return;
            text = self.pendingWorkerText;
            selections = self.pendingWorkerSelections ?: @[];
            generation = self->_workerGeneration;
            self.pendingWorkerText = nil;
            self.pendingWorkerSelections = nil;
            self.pendingWorkerDocument = nil;
        }
        if (!text)
            return;
        BOOL (^cancelled)(void) = ^BOOL {
            return generation != self->_workerGeneration;
        };
        if ([self.queryModel analyzeText:text selections:selections cancelled:cancelled])
            [self publishWorkerSnapshotWithText:text selections:selections generation:generation
                                       cancelled:cancelled];
    }
}

- (void)publishWorkerSnapshotWithText:(NSString *)text
                           selections:(NSArray<GAGlyphSelectionRun *> *)selections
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

    dispatch_async(dispatch_get_main_queue(), ^{
        [self applyScanSnapshot:snapshot generation:generation];
    });
}

- (void)applyScanSnapshot:(GAScanDisplaySnapshot *)snapshot generation:(NSUInteger)generation {
    if (self.fontDocument == nil || generation != self.workerGeneration ||
        ![snapshot.text isEqualToString:self.sidebarViewController.text]) {
        return;
    }
    dispatch_block_t historyNavigation = self.pendingHistoryNavigation;
    NSValue *layoutSource = self.pendingNavigation.layoutSourceRange;
    NSRange layoutTarget = layoutSource
        ? [self mappedSourceRange:layoutSource.rangeValue inText:snapshot.text] : NSMakeRange(NSNotFound, 0);
    [self cancelLayoutNavigation];
    GAPendingGlyphEdit *edit = [self resolvedGlyphEditInSnapshot:snapshot];
    [self updateNavigationSourcesForText:snapshot.text publishing:YES];
    self.navigationInputReplay = NO;
    self.scanSnapshot = snapshot;
    self.scanSnapshotGeneration = generation;
    self.historyResolutionContext = nil;
    self.historyResolutions = nil;
    [self.sidebarViewController updateGroups:snapshot.display sourceText:snapshot.text
                                  fontDocument:self.fontDocument];
    [self.detailViewController setMultiText:snapshot.text groups:snapshot.multiGroups];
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
    if (edit) {
        [self editGlyphVariant:edit.variant inGroup:edit.group insert:edit.insert];
    } else if (layoutTarget.location != NSNotFound && self.glyphNavigationEnabled &&
               self.viewMode == GAViewModeMultiCharacter) {
        [self.detailViewController activateMultiGlyphInTextRange:layoutTarget];
    }
    if (historyNavigation) [self performHistoryNavigation:historyNavigation];
}

#pragma mark - Errors

- (void)showErrorWithTitle:(NSString *)title message:(NSString *)message {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = title;
    alert.informativeText = message;
    [alert addButtonWithTitle:NSLocalizedString(@"OK", @"OK")];
    __weak typeof(self) weakSelf = self;
    void (^dismiss)(NSModalResponse) = ^(NSModalResponse response) {
        if (response == NSAlertFirstButtonReturn && weakSelf.fontDocument == nil) {
            [weakSelf.window close];
        }
    };
    if (self.window != nil && self.window.isVisible) {
        [alert beginSheetModalForWindow:self.window completionHandler:dismiss];
    } else {
        dismiss([alert runModal]);
    }
}

@end
