#import "GAAppDelegate.h"
#import "GAComparisonPasteboard.h"
#import "GAComparisonWindowController.h"
#import "GAFontBookCopy.h"
#import "GAFontBookCollections.h"
#import "GAFontDropWindow.h"
#import "GAMainWindowController.h"
#import "Font/GAFontResource.h"
#import "Font/GAFontFeatures.h"
#import "Views/GAAppKit.h"
#import "Views/GAInput.h"
#import "Views/GABoundingBoxView.h"
#include <math.h>

typedef NSWindowController<GAWindowContent> GAContentWindowController;

static NSString *const GARecentFontPathsKey = @"GAPersistentRecentFontPaths";
static NSString *const GASavedPalettesKey = @"GASavedPalettes";

static NSMenuItem *GAAddMenuItem(NSMenu *menu, NSString *title, SEL action, NSString *key, id target) {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:key];
    item.target = target;
    return item;
}

static void GAAddDisabledMenuItem(NSMenu *menu, NSString *title) {
    [menu addItemWithTitle:title action:nil keyEquivalent:@""].enabled = NO;
}

static NSMenuItem *GAAddHiddenShortcut(NSMenuItem *item, NSString *keyEquivalent) {
    NSMenuItem *shortcut = [item copy];
    shortcut.keyEquivalent = keyEquivalent;
    shortcut.alternate = NO;
    shortcut.hidden = YES;
    shortcut.allowsKeyEquivalentWhenHidden = YES;
    [item.menu addItem:shortcut];
    return shortcut;
}

static const GAPreviewColorRole GAPaletteRoles[] = {
    GAPreviewColorGlyph, GAPreviewColorBoundingBox, GAPreviewColorBackground,
};
enum { GAPaletteRoleCount = sizeof(GAPaletteRoles) / sizeof(*GAPaletteRoles) };

static NSString *GAPaletteRoleTitle(GAPreviewColorRole role, BOOL ellipsis) {
    NSString *title;
    switch (role) {
        case GAPreviewColorGlyph: title = NSLocalizedString(@"Glyph…", @"Choose preview glyph color"); break;
        case GAPreviewColorBoundingBox: title = NSLocalizedString(@"Bounding Box…", @"Choose shadow color"); break;
        case GAPreviewColorBackground: title = NSLocalizedString(@"Background…", @"Choose preview background color"); break;
    }
    if (ellipsis || (![title hasSuffix:@"…"] && ![title hasSuffix:@"⋯"])) return title;
    return [[title substringToIndex:title.length - 1]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static void GAFillPaletteSwatch(GAPreviewColors *palette, GAPreviewColorRole role, NSRect swatch) {
    if (role == GAPreviewColorBoundingBox) {
        [[palette colorForRole:GAPreviewColorBackground] setFill];
        NSRectFill(swatch);
    }
    [[palette colorForRole:role] setFill];
    NSRectFillUsingOperation(swatch, NSCompositingOperationSourceOver);
}

static NSImage *GAPaletteSwatchImage(GAPreviewColors *palette, NSAppearance *appearance) {
    NSAppearance *light = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    NSAppearance *dark = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    const CGFloat swatchWidth = 15;
    const CGFloat swatchSpacing = 3;
    NSSize size = NSMakeSize(GAPaletteRoleCount * swatchWidth + (GAPaletteRoleCount - 1) * swatchSpacing, 12);
    return [NSImage imageWithSize:size flipped:NO drawingHandler:^BOOL(NSRect rect) {
        [appearance performAsCurrentDrawingAppearance:^{
            CGFloat x = NSMinX(rect);
            for (NSUInteger i = 0; i < GAPaletteRoleCount; i++) {
                GAPreviewColorRole role = GAPaletteRoles[i];
                NSRect swatch = NSMakeRect(x, NSMinY(rect), swatchWidth, NSHeight(rect));
                BOOL usesSystemBackground = role == GAPreviewColorBoundingBox &&
                    [palette followsSystemForRole:GAPreviewColorBackground];
                if ([palette followsSystemForRole:role] || usesSystemBackground) {
                    [light performAsCurrentDrawingAppearance:^{ GAFillPaletteSwatch(palette, role, swatch); }];
                    [NSGraphicsContext saveGraphicsState];
                    NSBezierPath *darkHalf = [NSBezierPath bezierPath];
                    [darkHalf moveToPoint:NSMakePoint(NSMinX(swatch), NSMinY(swatch))];
                    [darkHalf lineToPoint:NSMakePoint(NSMaxX(swatch), NSMinY(swatch))];
                    [darkHalf lineToPoint:NSMakePoint(NSMaxX(swatch), NSMaxY(swatch))];
                    [darkHalf closePath];
                    [darkHalf addClip];
                    [dark performAsCurrentDrawingAppearance:^{ GAFillPaletteSwatch(palette, role, swatch); }];
                    [NSGraphicsContext restoreGraphicsState];
                } else {
                    GAFillPaletteSwatch(palette, role, swatch);
                }
                [NSColor.separatorColor set];
                NSFrameRectWithWidth(swatch, 0.5);
                x += swatchWidth + swatchSpacing;
            }
        }];
        return YES;
    }];
}

typedef NS_ENUM(NSInteger, GAFontFolder) {
    GAFontFolderCurrentUser,
    GAFontFolderAllUsers,
    GAFontFolderSystem,
};

static NSURL *GAFontFolderURL(GAFontFolder folder) {
    switch (folder) {
        case GAFontFolderCurrentUser:
            return [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Fonts"] isDirectory:YES];
        case GAFontFolderAllUsers:
            return [NSURL fileURLWithPath:@"/Library/Fonts" isDirectory:YES];
        case GAFontFolderSystem:
            return [NSURL fileURLWithPath:@"/System/Library/Fonts" isDirectory:YES];
    }
}

@interface GASavedItemsMenu : NSMenu
@property(nonatomic, weak) id<GASavedTextTarget> textTarget;
@property(nonatomic, weak) NSWindowController<GAPreviewColorTarget> *controller;
@property(nonatomic, readonly) BOOL paletteMenu;
@property(nonatomic, readonly) BOOL deleting;
- (instancetype)initWithTitle:(NSString *)title paletteMenu:(BOOL)paletteMenu deleting:(BOOL)deleting;
- (NSString *)defaultsKey;
- (NSMenuItem *)addSavedItemWithTitle:(NSString *)title value:(id)value target:(id)target;
@end

@implementation GASavedItemsMenu

- (instancetype)initWithTitle:(NSString *)title paletteMenu:(BOOL)paletteMenu deleting:(BOOL)deleting {
    self = [super initWithTitle:title];
    if (self) {
        _paletteMenu = paletteMenu;
        _deleting = deleting;
        self.autoenablesItems = NO;
    }
    return self;
}

- (NSString *)defaultsKey {
    return self.paletteMenu ? GASavedPalettesKey : GASavedTextsKey;
}

- (NSMenuItem *)addSavedItemWithTitle:(NSString *)title value:(id)value target:(id)target {
    SEL action = self.deleting ? @selector(deleteSavedItem:)
        : (self.paletteMenu ? @selector(applyPalette:) : @selector(useSavedText:));
    NSMenuItem *item = GAAddMenuItem(self, title, action, @"", target);
    item.representedObject = value;
    item.enabled = self.deleting || (self.paletteMenu ? self.controller.hasFonts : self.textTarget.canUseSavedText);
    return item;
}
@end

@interface GAContextViewMenu : NSMenu
@property(nonatomic, weak) NSView *contextView;
@end
@implementation GAContextViewMenu
@end

/// Menus rebuilt for one window; each subclass marks its menuNeedsUpdate: role.
@interface GAControllerMenu : NSMenu
@property(nonatomic, weak) GAMainWindowController *controller;
@end
@implementation GAControllerMenu
@end
@interface GAFontFeaturesMenu : GAControllerMenu
@end
@implementation GAFontFeaturesMenu
@end
@interface GAGlyphFeatureFilterMenu : GAControllerMenu
@end
@implementation GAGlyphFeatureFilterMenu
@end
@interface GALoclLanguageMenu : GAControllerMenu
@end
@implementation GALoclLanguageMenu
@end

static NSImage *GATextAlignmentMenuItemImage(NSMenuItem *item, NSTextAlignment alignment) {
    NSString *symbol;
    switch (alignment) {
        case NSTextAlignmentLeft: symbol = @"text.alignleft"; break;
        case NSTextAlignmentCenter: symbol = @"text.aligncenter"; break;
        case NSTextAlignmentRight: symbol = @"text.alignright"; break;
        default: symbol = @"text.justify.left"; break;
    }
    return [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:item.title];
}

static void GAApplyMenuItemImage(NSMenuItem *item) {
    if (@available(macOS 26.0, *)) {
        static NSDictionary<NSString *, NSString *> *symbols;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            // Standard equivalents follow AppKit's action images and Finder's menu resources.
            symbols = @{
                @"RecentFonts": @"clock",
                @"WritingDirection": @"arrow.left.arrow.right",
                @"TypesettingLanguage": @"globe",
                @"FontFeatures": @"textformat",
                @"TextDecorations": @"textformat.abc.dottedunderline",
                @"GlyphFeatureFilter": @"line.3.horizontal.decrease",
                @"newBlankCollectionWindow:": @"macwindow.badge.plus",
                @"openFont:": @"arrow.up.forward",
                @"RemoveFromCollection": @"minus.circle",
                @"copyClickedSample:": @"doc.on.doc",
                @"pasteFonts:": @"doc.on.clipboard",
                @"copyFontsForComparison:": @"doc.on.doc",
                @"saveCurrentCollection:": @"square.and.arrow.down",
                @"clearCollections:": @"trash",
                @"duplicateWindow:": @"plus.square.on.square",
                @"pinSample:": @"pin",
                @"UnpinComparisonFont": @"pin.slash",
                @"revealSample:": @"folder",
                @"copyToFontBook:": @"character.book.closed",
                @"clearRecentFonts:": @"trash",
                @"saveCurrentText:": @"square.and.arrow.down",
                @"clearSavedItems:": @"trash",
                @"applyPalette:": @"circle.lefthalf.filled",
                @"saveCurrentPalette:": @"square.and.arrow.down",
                @"toggleGlyphNavigation:": @"signpost.right",
                @"navigateBack:": @"chevron.backward",
                @"navigateForward:": @"chevron.forward",
                @"toggleShowMetrics:": @"square.dashed",
                @"zoomMetricsIn:": @"arrow.up.left.and.arrow.down.right",
                @"zoomMetricsOut:": @"arrow.down.right.and.arrow.up.left",
                @"increaseLineHeight:": @"arrow.up.and.down.text.horizontal",
                @"decreaseLineHeight:": @"arrow.up.and.down.text.horizontal",
                @"resetZoom:": @"1.magnifyingglass",
                @"toggleWritingDirection:": @"arrow.left.and.right.text.vertical",
                @"togglePreviewUnderline:": @"underline",
                @"togglePreviewStrikethrough:": @"strikethrough",
                @"togglePreviewOutline:": @"circle.circle",
                @"saveOpeningSettings:": @"square.and.arrow.down",
                @"restoreOpeningSettings:": @"arrow.counterclockwise",
            };
        });
        // Preserve AppKit's automatic images and the existing view/palette images.
        if (!item.image) {
            NSString *symbol = item.identifier ? symbols[item.identifier] : nil;
            if (!symbol && item.action) symbol = symbols[NSStringFromSelector(item.action)];
            if ([item.submenu isKindOfClass:GASavedItemsMenu.class]) {
                GASavedItemsMenu *saved = (GASavedItemsMenu *)item.submenu;
                symbol = saved.deleting ? @"trash" : (saved.paletteMenu ? @"paintpalette" : @"text.book.closed");
            } else if (item.action == @selector(choosePreviewColor:)) {
                switch ((GAPreviewColorRole)item.tag) {
                    case GAPreviewColorGlyph: symbol = @"character"; break;
                    case GAPreviewColorBoundingBox: symbol = @"square.dashed"; break;
                    case GAPreviewColorBackground: symbol = @"rectangle.fill"; break;
                }
            } else if (item.action == @selector(setBaseWritingDirection:)) {
                symbol = item.tag == NSWritingDirectionLeftToRight ? @"arrow.right"
                    : item.tag == NSWritingDirectionRightToLeft ? @"arrow.left" : @"arrow.left.arrow.right";
            }
            if (symbol) item.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:item.title];
        }
        for (NSMenuItem *child in item.submenu.itemArray) GAApplyMenuItemImage(child);
    }
}

void GAApplyMenuItemImages(NSMenu *menu) {
    for (NSMenuItem *item in menu.itemArray) GAApplyMenuItemImage(item);
}

NSMenuItem *GAAddVerticalLayoutItem(NSMenu *menu, id target) {
    return GAAddMenuItem(menu, NSLocalizedString(@"Vertical Layout", @"Toggle vertical text layout"),
        @selector(toggleWritingDirection:), @"5", target);
}

static NSString *const GAFontCollectionsKey = @"GAFontCollections";
static NSString *const GAFontCollectionOrderKey = @"GAFontCollectionOrder";

// Sidebars only need counts in display order. Build them once per change.
static NSArray<NSNumber *> *GACollectionCounts(NSArray<NSString *> *names, NSDictionary *snapshots) {
    NSMutableArray *counts = [NSMutableArray arrayWithCapacity:names.count];
    for (NSString *name in names) [counts addObject:@([snapshots[name][@"fonts"] count])];
    return counts.copy;
}

@interface GACollectionMenu : NSMenu
@property (nonatomic) BOOL deleting;
@property (nonatomic) BOOL importing;
@property (nonatomic, weak) GAComparisonWindowController *owner;
@end
@implementation GACollectionMenu
@end

@interface GAAppDelegate () <NSMenuDelegate>
@property (nonatomic, strong) NSMutableSet<GAComparisonWindowController *> *comparisons;
@property (nonatomic, strong) NSHashTable<GAFontCollection *> *liveCollections;
@property (nonatomic, strong) NSMutableSet<GAFontCollection *> *editedCollections;
@property (nonatomic, strong) NSMapTable<NSWindow *, GAFontBookCopy *> *fontCopies;
@property (nonatomic, weak) GAComparisonWindowController *panelDestination;
@property (nonatomic, strong) dispatch_queue_t fontOpenQueue;
@property (nonatomic, strong) dispatch_queue_t importQueue;
@property (nonatomic) NSUInteger pendingWindowOpens;
@property (nonatomic, strong) NSMutableArray<GAMainWindowController *> *windowControllers;
@property (nonatomic, strong) NSMutableArray<NSURL *> *pendingFontURLs;
@property (nonatomic, strong, nullable) NSOpenPanel *openPanel;
@property (nonatomic, strong, nullable) NSURL *pendingOpenPanelDirectory;
@property (nonatomic, strong, nullable) NSValue *pendingOpenPanelFrame;
@property (nonatomic, strong, nullable) NSMenu *recentMenu;
@property(nonatomic, strong) NSMenu *editMenu;
@property(nonatomic, strong) NSMenu *viewMenu;
@property(nonatomic, strong) NSMenuItem *savedTextItem;
@property(nonatomic, strong) NSMenuItem *deleteSavedTextItem;
@property(nonatomic, strong) NSMenuItem *colorsItem;
@property(nonatomic, strong) NSMenuItem *deletePalettesItem;
@property(nonatomic, weak, nullable) NSMenu *trackedSavedItemsRootMenu;
@property(nonatomic, strong) NSUserDefaults *preferences;
@property(nonatomic, weak) NSWindowController<GAPreviewColorTarget> *colorOwner;
@property(nonatomic) GAPreviewColorRole editingColorRole;
@property (nonatomic) BOOL launched;
@property (nonatomic) BOOL handlingOpenFiles;
@end

@implementation GAAppDelegate

- (void)applicationWillFinishLaunching:(NSNotification *)notification {
    self.preferences = NSUserDefaults.standardUserDefaults;
    self.comparisons = [NSMutableSet set];
    self.liveCollections = NSHashTable.weakObjectsHashTable;
    self.fontCopies = [NSMapTable weakToStrongObjectsMapTable];
    self.fontOpenQueue = dispatch_queue_create("com.zonz.GlyphAtlas.open", DISPATCH_QUEUE_SERIAL);
    self.windowControllers = [NSMutableArray array];
    self.pendingFontURLs = [NSMutableArray array];
    [self buildMainMenu];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    self.launched = YES;
    if ([self.preferences arrayForKey:GARecentFontPathsKey]) [self restoreSystemRecentDocuments];
    [NSApp activateIgnoringOtherApps:YES];

    if (self.pendingFontURLs.count > 0) {
        NSArray<NSURL *> *urls = [self.pendingFontURLs copy];
        [self.pendingFontURLs removeAllObjects];
        [self readURLs:urls savedCollection:nil addingTo:nil at:nil from:nil];
        return;
    }

    [self openFont:nil];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    return NO;
}

- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app {
    return NO;
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    if (!flag && !self.handlingOpenFiles && self.windowControllers.count == 0 && !self.comparisons.count && !self.pendingWindowOpens) {
        [self openFont:nil];
    }
    return YES;
}

- (void)application:(NSApplication *)application openFiles:(NSArray<NSString *> *)filenames {
    if (filenames.count == 0) {
        [application replyToOpenOrPrint:NSApplicationDelegateReplyFailure];
        return;
    }
    if (!self.launched) {
        for (NSString *filename in filenames) {
            [self.pendingFontURLs addObject:[NSURL fileURLWithPath:filename]];
        }
        [application replyToOpenOrPrint:NSApplicationDelegateReplySuccess];
        return;
    }

    self.handlingOpenFiles = YES;
    NSMutableArray *urls = [NSMutableArray array];
    for (NSString *filename in filenames) [urls addObject:[NSURL fileURLWithPath:filename]];
    [self acceptPanelURLs:urls];
    self.handlingOpenFiles = NO;
    [application replyToOpenOrPrint:NSApplicationDelegateReplySuccess];
}

#pragma mark - Windows

static NSString *GAComparisonSourceName(NSURL *source, NSArray<GAFontChoice *> *choices) {
    NSString *family = choices.firstObject.resource.familyName;
    for (GAFontChoice *choice in choices)
        if (![family isEqualToString:choice.resource.familyName]) return source.lastPathComponent;
    return family.length ? family : source.lastPathComponent;
}

static NSAlert *GAFontBatchAlert(GAFontBatch *batch, NSURL *source, GAFontCollection *collection, BOOL reuseWindow) {
    if (batch.failure == GAFontBatchSingleFileFailure) return GAFontOpenAlert(source);
    NSAlert *alert = [NSAlert new];
    if (batch.failure == GAFontBatchEmptyFolder) {
        alert.messageText = NSLocalizedString(@"No Supported Fonts in Folder", @"Folder scanned successfully");
        if (source) alert.informativeText = source.lastPathComponent;
    } else if (batch.choices.count) {
        alert.messageText = NSLocalizedString(@"Cannot Open Some Fonts", @"Partial font load");
        if (collection) alert.informativeText = [NSString localizedStringWithFormat:
            NSLocalizedString(@"Loaded %lu of %lu items.", @"Loaded and saved collection counts"),
            (unsigned long)batch.choices.count, (unsigned long)[collection.snapshot[@"fonts"] count]];
    } else if (collection) {
        alert.messageText = NSLocalizedString(@"Cannot Open Collection", @"No saved font could be loaded");
        NSString *name = collection.name;
        alert.informativeText = reuseWindow
            ? [name stringByAppendingFormat:@"\n%@", NSLocalizedString(@"The current collection was kept.", @"Failed collection switch")]
            : name;
    } else {
        alert.messageText = NSLocalizedString(@"Cannot Open Any Fonts", @"All fonts failed to load");
    }
    return alert;
}

- (void)readURLs:(NSArray<NSURL *> *)urls savedCollection:(GAFontCollection *)collection
        addingTo:(GAComparisonWindowController *)target at:(GAComparisonInsertion *)insertion
            from:(NSWindowController<GAPreviewColorTarget> *)source {
    [self readURLs:urls savedCollection:collection addingTo:target at:insertion from:source collectionPanel:nil];
}

- (void)readURLs:(NSArray<NSURL *> *)urls savedCollection:(GAFontCollection *)collection
        addingTo:(GAComparisonWindowController *)target at:(GAComparisonInsertion *)insertion
            from:(NSWindowController<GAPreviewColorTarget> *)source collectionPanel:(NSOpenPanel *)panel {
    BOOL reuseWindow = target != nil;
    // Keep the reader independent of windows and of renames on the main thread.
    BOOL fromPanelButton = panel != nil;
    NSScreen *screen = panel.screen ?: source.window.screen;
    NSDictionary *colors = reuseWindow ? nil : (source ?: self.activeMainWindowController).previewColors.representation;
    NSArray *references = collection.snapshot[@"fonts"];
    __weak GAComparisonWindowController *weakTarget = target;
    GAFontBatch *(^read)(NSProgress *) = ^GAFontBatch *(NSProgress *progress) {
        return references ? [GAFontBatch restoreReferences:references progress:progress]
                          : [GAFontBatch readURLs:urls progress:progress];
    };
    void (^finish)(GAFontBatch *) = ^(GAFontBatch *batch) {
        GAComparisonWindowController *destination = weakTarget;
        if (collection.deleted) return;
        if (reuseWindow && ![self.comparisons containsObject:destination]) return;
        BOOL emptyFolder = fromPanelButton && batch.failure == GAFontBatchEmptyFolder;
        if (batch.choices.count || collection.empty || emptyFolder) {
            // A folder can yield a single face and open a regular font window.
            // Record only a directly requested file, regardless of the destination.
            GAFontChoice *first = batch.choices.firstObject;
            BOOL singleFile = !collection && urls.count == 1 &&
                [first.url.path isEqual:urls.firstObject.URLByStandardizingPath.path];
            if (!reuseWindow) {
                // The source display may have disconnected during the read.
                NSScreen *display = screen && ![NSScreen.screens containsObject:screen] ? NSScreen.mainScreen : screen;
                if (batch.compare || fromPanelButton) {
                    NSMutableDictionary *settings = [NSMutableDictionary dictionary];
                    if (collection) settings[@"savedCollection"] = collection;
                    else if (first && urls.count == 1)
                        settings[@"sourceName"] = GAComparisonSourceName(urls.firstObject, batch.choices);
                    if (fromPanelButton) settings[@"fromPanelButton"] = @YES;
                    destination = [self openComparison:batch.choices settings:settings colors:colors onScreen:display];
                } else {
                    [self openChoice:first text:nil hit:nil comparisonColors:nil onScreen:display recordRecent:singleFile];
                }
            }
            if (destination && singleFile) {
                NSURL *source = first.currentURL;
                if (GAFontURLIsFont(source)) [self noteRecentFontURL:source];
            }
        }
        if (batch.failure == GAFontBatchNoFailure || emptyFolder) return;
        NSAlert *alert = GAFontBatchAlert(batch, urls.count == 1 ? urls.firstObject : nil, collection, reuseWindow);
        if (destination.window) [alert beginSheetModalForWindow:destination.window completionHandler:nil];
        else [alert runModal];
    };
    if (target) {
        [target enqueueFontRead:read savedCollection:collection at:insertion completion:finish];
        return;
    }
    self.pendingWindowOpens++;
    dispatch_async(self.fontOpenQueue, ^{
        GAFontBatch *batch = read(nil);
        dispatch_async(dispatch_get_main_queue(), ^{
            self.pendingWindowOpens--;
            if (batch) finish(batch);
        });
    });
}

- (GAComparisonWindowController *)openComparison:(NSArray<GAFontChoice *> *)choices
                                       settings:(NSDictionary *)settings colors:(NSDictionary *)colors
                                       onScreen:(NSScreen *)screen {
    NSMutableDictionary *initial = settings.mutableCopy ?: [NSMutableDictionary dictionary];
    initial[@"colors"] = colors ?: GAMainWindowController.defaultPreviewColorRepresentation;
    GACollectionMenu *menu = [GACollectionMenu new];
    GAComparisonWindowController *controller = [[GAComparisonWindowController alloc]
        initWithChoices:choices settings:initial menu:menu onScreen:screen];
    return [self showComparison:controller menu:menu];
}

- (GAComparisonWindowController *)showComparison:(GAComparisonWindowController *)controller
                                            menu:(GACollectionMenu *)menu {
    menu.delegate = self;
    menu.owner = controller;
    [self.comparisons addObject:controller];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowWillClose:)
        name:NSWindowWillCloseNotification object:controller.window];
    __weak typeof(self) weakSelf = self;
    __weak GAComparisonWindowController *weakController = controller;
    controller.createCollection = ^(NSDictionary *snapshot) {
        [weakSelf createCollectionWithSnapshot:snapshot inComparison:weakController];
    };
    controller.sidebar.renameCollection = ^(NSString *name, NSString *newName) {
        [weakSelf renameCollection:name to:newName];
    };
    controller.sidebar.performAction = ^(GACollectionAction action, NSString *name) {
        [weakSelf performCollectionAction:action named:name inComparison:weakController];
    };
    NSDictionary *snapshots = self.collectionSnapshots;
    NSArray *names = [self orderedCollectionNames:snapshots];
    [controller reloadCollectionNames:names counts:GACollectionCounts(names, snapshots)];
    controller.addFonts = ^(NSArray<NSURL *> *urls, GAComparisonInsertion *insertion) {
        if (urls.count) [weakSelf readURLs:urls savedCollection:nil addingTo:weakController at:insertion from:nil];
        else [weakSelf showFontOpenPanelAddingTo:weakController directory:nil restoringFrame:nil];
    };
    controller.openChoice = ^(GAFontChoice *choice, NSString *text, GAGlyphLayoutRun *hit) {
        [weakSelf openChoice:choice text:text hit:hit comparisonColors:weakController.previewColors
                    onScreen:weakController.window.screen recordRecent:YES];
    };
    [controller showWindow:nil];
    [controller.window makeKeyAndOrderFront:nil];
    return controller;
}

- (void)openChoice:(GAFontChoice *)choice text:(NSString *)text hit:(GAGlyphLayoutRun *)hit
  comparisonColors:(GAPreviewColors *)colors onScreen:(NSScreen *)screen recordRecent:(BOOL)recordRecent {
    GAMainWindowController *controller = [[GAMainWindowController alloc] initWithFontName:choice.resource.name];
    if (colors) [controller applyPreviewColorRepresentation:colors.representation];
    if (recordRecent) {
        __weak typeof(self) weakSelf = self;
        controller.onFontLoaded = ^(NSURL *loadedURL) {
            [weakSelf noteRecentFontURL:loadedURL];
        };
    }
    NSWindow *previous = nil;
    for (GAMainWindowController *candidate in self.windowControllers.reverseObjectEnumerator) {
        if (screen && !GACanCascadeFromWindow(candidate.window, screen)) continue;
        previous = candidate.window;
        break;
    }
    [self showFontWindow:controller onScreen:screen afterWindow:previous];
    [controller loadChoice:choice comparisonText:text hit:hit];
}

- (void)showFontWindow:(GAMainWindowController *)controller onScreen:(NSScreen *)screen afterWindow:(NSWindow *)previous {
    [self.windowControllers addObject:controller];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(windowWillClose:)
                                                 name:NSWindowWillCloseNotification
                                               object:controller.window];
    __weak typeof(self) weakSelf = self;
    __weak GAMainWindowController *weakController = controller;
    controller.onFontDropRequest = ^(NSArray<NSURL *> *urls) {
        [weakSelf readURLs:urls savedCollection:nil addingTo:nil at:nil from:weakController];
    };

    GAPlaceFontWindow(controller.window, screen, previous, NSMinYEdge);
    [controller showWindow:nil];
    [controller.window makeKeyAndOrderFront:nil];
}

- (void)windowWillClose:(NSNotification *)notification {
    NSWindow *window = notification.object;
    [[self.fontCopies objectForKey:window] cancel];
    [self.fontCopies removeObjectForKey:window];
    if ([window.windowController isKindOfClass:GAComparisonWindowController.class]) {
        if (self.panelDestination == window.windowController) {
            self.pendingOpenPanelDirectory = nil;
            [self.openPanel cancel:nil];
        }
        [NSNotificationCenter.defaultCenter removeObserver:self name:NSWindowWillCloseNotification object:window];
        [self.comparisons removeObject:(id)window.windowController];
        if (!self.comparisons.count) self.editedCollections = nil;
        return;
    }
    for (GAMainWindowController *controller in [self.windowControllers copy]) {
        if (controller.window == window) {
            [[NSNotificationCenter defaultCenter] removeObserver:self
                                                            name:NSWindowWillCloseNotification
                                                          object:window];
            [self.windowControllers removeObject:controller];
            break;
        }
    }
}

#pragma mark - Open panel

- (void)openFont:(id)sender {
    [self showFontOpenPanelAddingTo:nil directory:nil restoringFrame:nil];
}

- (void)newBlankCollectionWindow:(id)sender {
    NSScreen *screen = NSApp.keyWindow.screen;
    if (!self.panelDestination) [self.openPanel cancel:nil];
    [self openComparison:@[] settings:nil colors:nil onScreen:screen];
}

- (void)openCollectionWindow:(NSButton *)sender {
    NSOpenPanel *panel = self.openPanel;
    if (!panel || self.panelDestination) return;
    // Capture the selection before dismissing the panel. Virtual locations
    // such as Recents may have neither a selection nor a directory URL.
    NSArray<NSURL *> *urls = panel.URLs;
    if (!urls.count && panel.directoryURL.isFileURL) urls = @[panel.directoryURL];
    NSScreen *screen = panel.screen;
    if (urls.count)
        [self readURLs:urls savedCollection:nil addingTo:nil at:nil from:nil collectionPanel:panel];
    [panel cancel:nil];
    if (!urls.count) [self openComparison:@[] settings:nil colors:nil onScreen:screen];
}

// App Exposé and the File menu can supply the selection instead of the panel.
- (void)acceptPanelURLs:(NSArray<NSURL *> *)urls {
    GAComparisonWindowController *destination = self.panelDestination;
    self.pendingOpenPanelDirectory = nil;
    [self.openPanel cancel:nil];
    [self readURLs:urls savedCollection:nil addingTo:destination at:nil from:nil];
}

- (NSView *)fontPanelAccessoryForAdding:(BOOL)adding {
    NSArray<NSString *> *folderTitles = @[
        NSLocalizedString(@"Current User", @"Current user's Fonts folder button"),
        NSLocalizedString(@"All Users", @"Shared Fonts folder button"),
        NSLocalizedString(@"System Fonts", @"Built-in Fonts folder button"),
    ];
    NSMutableArray<NSButton *> *buttons = [NSMutableArray array];
    for (GAFontFolder folder = GAFontFolderCurrentUser; folder <= GAFontFolderSystem; folder++) {
        NSButton *button = [NSButton buttonWithTitle:folderTitles[folder]
            target:self action:@selector(selectFontFolder:)];
        button.tag = folder;
        [buttons addObject:button];
    }
    NSStackView *row = [[NSStackView alloc] initWithFrame:NSZeroRect];
    [row setViews:buttons inGravity:adding ? NSStackViewGravityCenter : NSStackViewGravityLeading];
    if (!adding) {
        NSButton *create = [NSButton buttonWithTitle:NSLocalizedString(@"Open Collection Window", @"Open panel button")
            target:self action:@selector(openCollectionWindow:)];
        [row addView:create inGravity:NSStackViewGravityTrailing];
    }
    NSView *accessory = [[NSView alloc] initWithFrame:NSZeroRect];
    accessory.autoresizingMask = NSViewWidthSizable;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    row.spacing = 8;
    [accessory addSubview:row];
    NSLayoutGuide *margins = accessory.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [row.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [row.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [row.topAnchor constraintEqualToAnchor:accessory.topAnchor constant:8],
        [row.bottomAnchor constraintEqualToAnchor:accessory.bottomAnchor constant:-8]
    ]];
    [accessory setFrameSize:accessory.fittingSize];
    return accessory;
}

- (void)showFontOpenPanelAddingTo:(GAComparisonWindowController *)destination
                       directory:(NSURL *)directory restoringFrame:(NSValue *)frame {
    BOOL adding = destination != nil;
    BOOL modeChanged = adding != (self.panelDestination != nil);
    self.panelDestination = destination;
    NSOpenPanel *panel = self.openPanel ?: [NSOpenPanel openPanel];
    panel.prompt = adding ? NSLocalizedString(@"Add", @"Add selected fonts to a comparison")
                          : NSLocalizedString(@"Open", @"Open selected fonts");
    if (!self.openPanel || modeChanged) {
        panel.accessoryView = [self fontPanelAccessoryForAdding:adding];
        panel.accessoryViewDisclosed = YES;
    }
    if (self.openPanel) {
        [NSApp activateIgnoringOtherApps:YES];
        [panel makeKeyAndOrderFront:nil];
        return;
    }
    if (@available(macOS 26.0, *)) panel.animationBehavior = NSWindowAnimationBehaviorNone;
    panel.allowsMultipleSelection = YES;
    panel.allowedContentTypes = GAFontContentTypes();
    panel.canChooseDirectories = YES;
    if (directory) panel.directoryURL = directory;
    self.openPanel = panel;
    __block id positionObserver = nil;
    if (frame) {
        positionObserver = [NSNotificationCenter.defaultCenter
            addObserverForName:NSWindowDidBecomeKeyNotification object:panel queue:nil
            usingBlock:^(NSNotification *notification) {
                [NSNotificationCenter.defaultCenter removeObserver:positionObserver];
                positionObserver = nil;
                // Presentation chooses the initial position; restore only after that.
                [(NSWindow *)notification.object setFrameOrigin:frame.rectValue.origin];
            }];
    }

    [NSApp activateIgnoringOtherApps:YES];
    __weak typeof(self) weakSelf = self;
    [panel beginWithCompletionHandler:^(NSModalResponse result) {
        if (positionObserver) {
            [NSNotificationCenter.defaultCenter removeObserver:positionObserver];
            positionObserver = nil;
        }
        __strong typeof(weakSelf) self = weakSelf;
        NSURL *nextDirectory = self.pendingOpenPanelDirectory;
        NSValue *nextFrame = self.pendingOpenPanelFrame;
        self.pendingOpenPanelDirectory = nil;
        self.pendingOpenPanelFrame = nil;
        self.openPanel = nil;
        if (nextDirectory) {
            [self showFontOpenPanelAddingTo:self.panelDestination directory:nextDirectory restoringFrame:nextFrame];
            return;
        }
        GAComparisonWindowController *destination = self.panelDestination;
        self.panelDestination = nil;
        if (result == NSModalResponseOK)
            [self readURLs:[panel.URLs copy] savedCollection:nil addingTo:destination at:nil from:nil];
    }];
}

- (void)selectFontFolder:(NSButton *)sender {
    self.pendingOpenPanelDirectory = GAFontFolderURL(sender.tag);
    self.pendingOpenPanelFrame = [NSValue valueWithRect:self.openPanel.frame];
    [self.openPanel cancel:nil];
}

#pragma mark - Recent files

- (void)noteRecentFontURL:(NSURL *)url {
    if (url.path.length == 0) return;
    NSMutableArray *paths = [[self.preferences arrayForKey:GARecentFontPathsKey] mutableCopy] ?: [NSMutableArray array];
    [paths removeObject:url.path];
    [paths insertObject:url.path atIndex:0];
    NSUInteger limit = NSDocumentController.sharedDocumentController.maximumRecentDocumentCount;
    if (paths.count > limit) [paths removeObjectsInRange:NSMakeRange(limit, paths.count - limit)];
    [self.preferences setObject:paths forKey:GARecentFontPathsKey];
    [NSDocumentController.sharedDocumentController noteNewRecentDocumentURL:url];
    [self rebuildRecentMenu];
}

- (NSArray<NSURL *> *)recentFontURLs {
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (NSString *path in [self.preferences arrayForKey:GARecentFontPathsKey]) {
        NSURL *url = [NSURL fileURLWithPath:path];
        if ([[NSFileManager defaultManager] fileExistsAtPath:url.path] &&
            GAFontURLIsFont(url)) {
            [urls addObject:url];
        }
    }
    return urls;
}

/// Called once after launch; opening a menu never writes recent documents.
- (void)restoreSystemRecentDocuments {
    NSDocumentController *documents = NSDocumentController.sharedDocumentController;
    [documents clearRecentDocuments:nil];
    for (NSURL *url in [self recentFontURLs].reverseObjectEnumerator)
        [documents noteNewRecentDocumentURL:url];
}

- (void)rebuildRecentMenu {
    NSMenu *menu = self.recentMenu;
    if (!menu) return;
    [menu removeAllItems];
    NSArray<NSURL *> *urls = [self recentFontURLs];
    if (!urls.count) {
        GAAddDisabledMenuItem(menu, NSLocalizedString(@"No Recent Fonts", @"No Recent Fonts"));
        if (![self.preferences arrayForKey:GARecentFontPathsKey].count) return;
    }
    for (NSURL *url in urls) {
        NSString *title = url.lastPathComponent.length ? url.lastPathComponent : url.path;
        NSMenuItem *item = GAAddMenuItem(menu, title, @selector(openRecentFont:), @"", self);
        item.representedObject = url;
    }
    [menu addItem:NSMenuItem.separatorItem];
    GAAddMenuItem(menu, NSLocalizedString(@"Clear Menu", @"Clear Menu"),
        @selector(clearRecentFonts:), @"", self);
}

- (void)openRecentFont:(NSMenuItem *)sender {
    [self acceptPanelURLs:@[sender.representedObject]];
}

- (void)clearRecentFonts:(id)sender {
    [self.preferences setObject:@[] forKey:GARecentFontPathsKey];
    [NSDocumentController.sharedDocumentController clearRecentDocuments:sender];
    [self rebuildRecentMenu];
}

#pragma mark - Font collections

- (NSDictionary<NSString *, NSDictionary *> *)collectionSnapshots {
    return [self.preferences dictionaryForKey:GAFontCollectionsKey] ?: @{};
}

- (NSMutableArray<NSString *> *)orderedCollectionNames:(NSDictionary *)snapshots {
    NSMutableArray *names = [NSMutableArray array];
    for (NSString *name in [self.preferences arrayForKey:GAFontCollectionOrderKey])
        if (snapshots[name]) [names addObject:name];
    return names;
}

- (void)storeCollections:(NSDictionary *)collections newest:(NSString *)name {
    NSMutableArray *order = [self orderedCollectionNames:collections];
    if (name) {
        [order removeObject:name];
        [order insertObject:name atIndex:0];
    }
    [self storeCollections:collections order:order];
}

- (void)storeCollections:(NSDictionary *)collections order:(NSArray<NSString *> *)order {
    for (GAFontCollection *collection in self.liveCollections.allObjects) {
        if (!collection.deleted && !collections[collection.name]) [collection detach];
        if (!collection.history.canUndo && !collection.history.canRedo) [self.editedCollections removeObject:collection];
    }
    [self.preferences setObject:collections forKey:GAFontCollectionsKey];
    [self.preferences setObject:order forKey:GAFontCollectionOrderKey];
    if (!self.comparisons.count) return;
    NSArray *names = order.copy;
    NSArray *counts = GACollectionCounts(names, collections);
    for (GAComparisonWindowController *window in self.comparisons)
        [window reloadCollectionNames:names counts:counts];
}

- (void)populateCollectionMenu:(GACollectionMenu *)menu {
    [menu removeAllItems];
    if (menu.importing) {
        NSArray *collections = GAFontBookCollections.collectionNames;
        for (NSString *name in collections)
            GAAddMenuItem(menu, name, @selector(importCollections:), @"", self).representedObject = @[name];
        if (collections.count) [menu addItem:NSMenuItem.separatorItem];
        GAAddMenuItem(menu, NSLocalizedString(@"Import All", @"Import all Font Book collections"),
            @selector(importCollections:), @"", self).representedObject = collections;
        return;
    }
    // Only the two versions of the toolbar plus menu have a window owner.
    BOOL sidebar = menu.owner && !menu.owner.sidebarHidden;
    if (sidebar) {
        GAAddMenuItem(menu, NSLocalizedString(@"Add Fonts…", @"Add fonts to comparison"),
            @selector(chooseFonts:), @"", menu.owner);
    }
    GAComparisonWindowController *owner = menu.owner ?: self.activeComparison;
    NSDictionary *snapshots = self.collectionSnapshots;
    NSArray *names = [self orderedCollectionNames:snapshots];
    if (menu.deleting) {
        if (names.count) GAAddMenuItem(menu, NSLocalizedString(@"Clear All Collections", @"Delete all collections"),
            @selector(clearCollections:), @"", self);
    } else if (owner && !sidebar) {
        NSString *title = owner.savedCollection ? NSLocalizedString(@"Save Collection", @"Save this collection’s preview settings")
                                                : NSLocalizedString(@"Save Collection…", @"Name a temporary collection");
        GAAddMenuItem(menu, title, @selector(saveCurrentCollection:), @"s", self);
    } else if (!owner && self.activeMainWindowController) {
        NSMenuItem *current = GAAddMenuItem(menu, NSLocalizedString(@"Current Font", @"Compare the current font"),
            @selector(compareCurrentFont:), @"n", self);
        current.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    }
    if (!menu.owner && !menu.deleting) {
        // With no document, there is no Current Font or Save item to replace.
        BOOL alternate = menu.numberOfItems > 0;
        NSMenuItem *blank = GAAddMenuItem(menu, NSLocalizedString(@"New Blank Collection Window", @"Open an empty collection window"),
            @selector(newBlankCollectionWindow:), @"", self);
        if (alternate) {
            blank.alternate = YES;
            blank.keyEquivalentModifierMask = NSEventModifierFlagShift;
        }
    }
    if (menu.owner) {
        NSString *title = NSLocalizedString(@"Import from Font Book", @"Import Font Book collections");
        GACollectionMenu *submenu = [[GACollectionMenu alloc] initWithTitle:title];
        submenu.importing = YES;
        submenu.delegate = self;
        submenu.owner = menu.owner;
        [menu addItemWithTitle:title action:nil keyEquivalent:@""].submenu = submenu;
        if (sidebar) return;
    }
    if (!names.count) {
        if (!menu.numberOfItems) GAAddDisabledMenuItem(menu, NSLocalizedString(@"No Saved Collections", @"No saved collections"));
        return;
    }
    if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
    NSString *source = menu.deleting ? nil : owner.savedCollection.name;
    for (NSString *name in names) {
        SEL action = menu.deleting ? @selector(deleteCollection:) : @selector(openCollection:);
        NSMenuItem *item = GAAddMenuItem(menu, name, action, @"", self);
        item.representedObject = name;
        if ([source isEqualToString:name])
            item.state = NSControlStateValueOn;
    }
}

- (void)compareCurrentFont:(id)sender {
    GAMainWindowController *source = self.activeMainWindowController;
    GAFontChoice *choice = [source fontChoiceForComparison];
    if (choice) [self openComparison:@[choice] settings:@{@"text":source.inputText ?: @"", @"fromCurrentFont":@YES}
                              colors:source.previewColors.representation onScreen:source.window.screen];
}

- (void)copyFontsForComparison:(id)sender {
    GAContentWindowController *owner = self.activeContentController;
    GAComparisonWindowController *comparison = GAComparisonController(owner);
    if (comparison) [comparison copyFontsToPasteboard];
    else GACopyComparisonChoice([GAFontController(owner) fontChoiceForComparison]);
}

- (GAComparisonWindowController *)comparisonForItem:(NSMenuItem *)item {
    GACollectionMenu *menu = [item.menu isKindOfClass:GACollectionMenu.class] ? (id)item.menu : nil;
    return menu.owner ?: self.activeComparison;
}

- (NSMutableSet<NSString *> *)occupiedComparisonNames:(NSDictionary *)snapshots except:(GAComparisonWindowController *)owner {
    NSMutableSet *names = [NSMutableSet setWithArray:snapshots.allKeys];
    for (GAComparisonWindowController *controller in self.comparisons)
        if (controller != owner) [names addObject:controller.window.title];
    return names;
}

// Only advance a numeric suffix that we generated. A literal name such as
// "Studio 54" must remain intact, even when another collection already uses it.
static NSString *GAAvailableCollectionName(NSString *name, NSMutableDictionary *value, NSSet *names) {
    if (![names containsObject:name]) return name;
    BOOL numbered = [value[@"numberedTitle"] boolValue];
    value[@"numberedTitle"] = @YES;
    return [GAComparisonWindowController nextTitle:name numbered:numbered avoidingNames:names];
}

- (void)duplicateWindow:(NSMenuItem *)sender {
    GAContentWindowController *owner = self.activeContentController;
    if (!owner.hasFonts) return;
    GAMainWindowController *font = GAFontController(owner);
    if (font) {
        GAMainWindowController *copy = [[GAMainWindowController alloc] initDuplicating:font];
        if (copy) [self showFontWindow:copy onScreen:font.window.screen afterWindow:font.window];
        return;
    }
    GAComparisonWindowController *source = GAComparisonController(owner);
    GACollectionMenu *menu = [GACollectionMenu new];
    NSSet *names = [self occupiedComparisonNames:self.collectionSnapshots except:nil];
    GAComparisonWindowController *copy = [[GAComparisonWindowController alloc] initDuplicating:source
                                                                                         menu:menu avoidingNames:names];
    [self showComparison:copy menu:menu];
}

- (void)saveCurrentCollection:(NSMenuItem *)sender {
    GAComparisonWindowController *owner = [self comparisonForItem:sender];
    BOOL naming = owner.sidebar.namingNewCollection;
    if (!owner.canSaveCollection || ![owner.sidebar commitRenamingForSave] || naming) return;
    if (owner.savedCollection) {
        [owner savePreview];
        return;
    }
    __weak GAComparisonWindowController *weakOwner = owner;
    [owner beginSavingWithName:owner.window.title completion:^(NSString *name) {
        GAComparisonWindowController *window = weakOwner;
        if (![self.comparisons containsObject:window] || !window.canSaveCollection || window.savedCollection) return;
        NSMutableDictionary *collections = self.collectionSnapshots.mutableCopy;
        NSMutableDictionary *value = [window snapshotForName:name];
        NSString *title = GAAvailableCollectionName(name, value, [self occupiedComparisonNames:collections except:window]);
        collections[title] = value;
        [self storeCollections:collections newest:title];
        [self registerCollection:[window nameTemporaryCollection:title snapshot:value]];
    }];
}

// All users of a collection share its identity, including outstanding reads.
// Deleting a collection retires it even when its name is immediately reused.
- (GAFontCollection *)liveCollectionNamed:(NSString *)name snapshot:(NSDictionary *)snapshot {
    for (GAFontCollection *collection in self.liveCollections)
        if (!collection.deleted && [collection.name isEqual:name]) return collection;
    GAFontCollection *collection = [[GAFontCollection alloc] initWithName:name snapshot:snapshot];
    [self registerCollection:collection];
    return collection;
}

// A -> B -> A must retain A's edits even if nobody else is viewing A. Keep
// only undoable collections alive, and only for this comparison-window session.
- (void)keepHistoryForCollection:(GAFontCollection *)collection {
    if (!collection.history.canUndo && !collection.history.canRedo) return;
    if (!self.editedCollections) self.editedCollections = [NSMutableSet set];
    [self.editedCollections addObject:collection];
}

- (void)registerCollection:(GAFontCollection *)collection {
    [self keepHistoryForCollection:collection];
    __weak typeof(self) weakSelf = self;
    collection.persist = ^(GAFontCollection *changed) {
        GAAppDelegate *app = weakSelf;
        [app keepHistoryForCollection:changed];
        NSMutableDictionary *collections = app.collectionSnapshots.mutableCopy;
        NSDictionary *previous = collections[changed.name];
        if (!previous || [previous isEqual:changed.snapshot]) return;
        collections[changed.name] = changed.snapshot;
        // Membership and preview changes never change sidebar order.
        if ([previous[@"fonts"] count] == [changed.snapshot[@"fonts"] count])
            [app.preferences setObject:collections forKey:GAFontCollectionsKey];
        else
            [app storeCollections:collections newest:nil];
    };
    [self.liveCollections addObject:collection];
}

- (void)createCollectionWithSnapshot:(NSDictionary *)snapshot inComparison:(GAComparisonWindowController *)owner {
    if (!owner) return;
    NSMutableDictionary *collections = self.collectionSnapshots.mutableCopy;
    NSString *base = NSLocalizedString(@"Untitled Collection", @"Default name for an empty collection");
    NSMutableDictionary *value = snapshot.mutableCopy;
    NSString *name = GAAvailableCollectionName(base, value, [self occupiedComparisonNames:collections except:nil]);
    collections[name] = value;
    [self storeCollections:collections newest:name];
    [self performCollectionAction:GACollectionSwitch named:name inComparison:owner];
    [owner.sidebar beginRenaming:name];
}

- (void)renameCollection:(NSString *)old to:(NSString *)newName {
    NSMutableDictionary *collections = self.collectionSnapshots.mutableCopy;
    NSMutableArray *order = [self orderedCollectionNames:collections];
    NSUInteger index = [order indexOfObject:old];
    if (index == NSNotFound || !newName.length || [old isEqual:newName]) return;
    NSMutableSet *occupied = [self occupiedComparisonNames:collections except:nil];
    [occupied removeObject:old];
    NSMutableDictionary *value = [collections[old] mutableCopy];
    [value removeObjectsForKeys:@[@"numberedTitle", @"fontBookSource"]];
    newName = GAAvailableCollectionName(newName, value, occupied);
    if ([old isEqual:newName]) return;
    [collections removeObjectForKey:old];
    collections[newName] = value;
    order[index] = newName;
    for (GAFontCollection *collection in self.liveCollections)
        if (!collection.deleted && [collection.name isEqual:old])
            [collection renameTo:newName numbered:[value[@"numberedTitle"] boolValue]];
    [self storeCollections:collections order:order];
}

- (void)performCollectionAction:(GACollectionAction)action named:(NSString *)name
                   inComparison:(GAComparisonWindowController *)owner {
    NSDictionary *snapshots = self.collectionSnapshots;
    NSDictionary *snapshot = snapshots[name];
    if (!snapshot) return;
    if (action == GACollectionDuplicate) {
        NSMutableDictionary *value = snapshot.mutableCopy, *collections = snapshots.mutableCopy;
        [value removeObjectForKey:@"fontBookSource"];
        NSString *copy = GAAvailableCollectionName(name, value, [self occupiedComparisonNames:snapshots except:nil]);
        collections[copy] = value;
        [self storeCollections:collections newest:copy];
        return;
    }
    if (action == GACollectionDelete) {
        NSMutableDictionary *collections = snapshots.mutableCopy;
        [collections removeObjectForKey:name];
        [self storeCollections:collections newest:nil];
        return;
    }
    NSWindowController<GAPreviewColorTarget> *source = owner ? nil : self.activeMainWindowController;
    if (action == GACollectionOpenWindow) {
        source = owner;
        owner = nil;
    }
    if (!self.panelDestination) [self.openPanel cancel:nil];
    GAFontCollection *collection = [self liveCollectionNamed:name snapshot:snapshot];
    [self readURLs:nil savedCollection:collection addingTo:owner at:nil from:source];
}

- (void)openCollection:(NSMenuItem *)sender {
    GAComparisonWindowController *owner = [self comparisonForItem:sender];
    if (owner.sidebar.namingNewCollection && ![owner.sidebar commitRenamingForSave]) return;
    BOOL separate = owner && GAModifiersAre(NSEvent.modifierFlags, NSEventModifierFlagShift);
    [self performCollectionAction:separate ? GACollectionOpenWindow : GACollectionSwitch named:sender.representedObject inComparison:owner];
}

- (void)deleteCollection:(NSMenuItem *)sender {
    [self performCollectionAction:GACollectionDelete named:sender.representedObject inComparison:nil];
}

- (void)clearCollections:(id)sender {
    [self storeCollections:@{} newest:nil];
}

#pragma mark - Import from Font Book

- (void)importCollections:(NSMenuItem *)sender {
    NSArray<NSString *> *names = sender.representedObject;
    GAComparisonWindowController *owner = [self comparisonForItem:sender];
    if (!names.count || !owner || ![owner.sidebar commitRenamingForSave]) return;
    // All requests are saved. Only the latest request may switch this window.
    NSUInteger sequence = ++owner.importSequence;
    __weak GAComparisonWindowController *weakOwner = owner;
    GAFontCollection *original = owner.savedCollection;
    NSString *previewSource = names.count == 1 ? names.firstObject : nil;
    NSMutableSet *previewSources = [NSMutableSet set];
    if (previewSource) [previewSources addObject:previewSource];
    // A saved import can be opened while the batch is being read.
    for (NSDictionary *collection in self.collectionSnapshots.allValues) {
        NSString *source = collection[@"fontBookSource"];
        if (source) [previewSources addObject:source];
    }
    // An undo during the read can make a previously edited import eligible again.
    for (GAFontCollection *collection in self.liveCollections)
        if (!collection.deleted && collection.importSource) [previewSources addObject:collection.importSource];
    if (!self.importQueue)
        self.importQueue = dispatch_queue_create("com.zonz.GlyphAtlas.import", DISPATCH_QUEUE_SERIAL);
    dispatch_async(self.importQueue, ^{
        // Release each collection's font resources unless we need them for the preview.
        NSMutableDictionary *imports = [NSMutableDictionary dictionary];
        NSMutableDictionary *choices = [NSMutableDictionary dictionary];
        for (NSString *name in names) @autoreleasepool {
            GAFontBatch *batch = [GAFontBookCollections readCollectionNamed:name progress:nil];
            if (!batch || batch.failure != GAFontBatchNoFailure) continue;
            NSMutableArray *fonts = [NSMutableArray arrayWithCapacity:batch.choices.count];
            for (GAFontChoice *choice in batch.choices) [fonts addObject:choice.reference];
            imports[name] = fonts.copy;
            if ([previewSources containsObject:name]) choices[name] = batch.choices;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            GAComparisonWindowController *window = weakOwner;
            if (![self.comparisons containsObject:window]) return;
            if (imports.count) {
                NSDictionary *targets = [self storeImports:imports choices:choices inOrder:names owner:window];
                if (previewSource && choices[previewSource] && sequence == window.importSequence &&
                    original == window.savedCollection && !window.busyWithCollection) {
                    NSString *name = targets[previewSource];
                    GAFontCollection *collection = [self liveCollectionNamed:name snapshot:self.collectionSnapshots[name]];
                    if (collection != original)
                        [window openImportedCollection:collection choices:choices[previewSource]];
                }
            }
            if (imports.count == names.count) return;
            NSAlert *alert = [NSAlert new];
            alert.messageText = imports.count
                ? NSLocalizedString(@"Cannot Import Some Collections", @"Partial Font Book import")
                : NSLocalizedString(@"Cannot Import Collections", @"Font Book import failed");
            [alert beginSheetModalForWindow:window.window completionHandler:nil];
        });
    });
}

- (NSDictionary *)storeImports:(NSDictionary *)imports choices:(NSDictionary *)choices inOrder:(NSArray<NSString *> *)names
                         owner:(GAComparisonWindowController *)owner {
    // Reconcile against the latest saves and edits, not the state at menu open.
    NSMutableDictionary *collections = self.collectionSnapshots.mutableCopy;
    NSMutableArray *order = [self orderedCollectionNames:collections];
    NSMutableSet *protected = [NSMutableSet set];
    for (GAComparisonWindowController *window in self.comparisons) {
        if (window.sidebar.renamingName) [protected addObject:window.sidebar.renamingName];
    }
    NSMutableDictionary *targets = [NSMutableDictionary dictionary];
    for (NSString *name in order) {
        NSString *source = collections[name][@"fontBookSource"];
        if (!source || !imports[source]) continue;
        if ([protected containsObject:name]) {
            // The new numbered copy becomes the only future import target.
            NSMutableDictionary *value = [collections[name] mutableCopy];
            [value removeObjectForKey:@"fontBookSource"];
            collections[name] = value;
        } else targets[source] = name;
    }
    NSSet *occupied = [self occupiedComparisonNames:collections except:owner];
    NSMutableSet *reserved = occupied.mutableCopy;
    [reserved addObjectsFromArray:imports.allKeys];
    NSMutableArray *added = [NSMutableArray array];
    for (NSString *source in names) {
        NSArray *fonts = imports[source];
        if (!fonts) continue;
        NSString *name = targets[source];
        NSMutableDictionary *value;
        if (name) {
            value = [collections[name] mutableCopy];
            NSNumber *pin = value[@"pinnedIndex"];
            if (pin) {
                NSUInteger next = GACollectionReplacementIndex(value[@"fonts"], pin.unsignedIntegerValue, fonts,
                                                               ^BOOL(id a, id b) { return [a isEqual:b]; });
                value[@"pinnedIndex"] = next == NSNotFound ? nil : @(next);
            }
        } else {
            value = [@{@"fontBookSource":source} mutableCopy];
            // In Import All, leave a free literal name such as "A 2" for its own collection.
            name = [occupied containsObject:source] ? GAAvailableCollectionName(source, value, reserved) : source;
            [reserved addObject:name];
            [added addObject:name];
            targets[source] = name;
        }
        value[@"fonts"] = fonts;
        collections[name] = value;
    }
    for (GAFontCollection *collection in self.liveCollections.allObjects) {
        if (collection.deleted) continue;
        NSString *source = collection.importSource;
        if (!source || !targets[source]) continue;
        if (![targets[source] isEqual:collection.name]) [collection forgetImport];
        else if (choices[source]) [collection updateImport:collections[collection.name] choices:choices[source]];
    }
    [self storeCollections:collections order:[added arrayByAddingObjectsFromArray:order]];
    return targets;
}

#pragma mark - Saved text

- (NSMenuItem *)savedTextMenuItemForWindow:(NSWindow *)window {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:NSLocalizedString(@"Saved Text", @"Saved text submenu")
                                               action:nil keyEquivalent:@""];
    GASavedItemsMenu *menu = [[GASavedItemsMenu alloc] initWithTitle:item.title paletteMenu:NO deleting:NO];
    menu.delegate = self;
    menu.textTarget = window ? (id<GASavedTextTarget>)window.windowController : self.activeMainWindowController;
    [self rebuildSavedTextMenu:menu];
    item.submenu = menu;
    GAApplyMenuItemImage(item);
    return item;
}

static void GASetSavedTextTitle(NSMenuItem *item, NSString *text) {
    NSMutableAttributedString *label = [[NSMutableAttributedString alloc] initWithString:text];
    BOOL hasMarkers = NO;
    NSCharacterSet *breaks = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    for (NSUInteger end = text.length; end > 0;) {
        NSRange range = [text rangeOfCharacterFromSet:breaks options:NSBackwardsSearch
                                              range:NSMakeRange(0, end)];
        if (range.location == NSNotFound) break;
        end = range.location;
        unichar character = [text characterAtIndex:end];
        unichar marker = character == '\t' ? 0x21E5 : GAInputSeparatorMarker(character);
        if (!marker) continue;
        // Color only generated symbols. The user may also have typed the same glyph.
        [label replaceCharactersInRange:range withString:[NSString stringWithFormat:@" %C ", marker]];
        [label addAttribute:NSForegroundColorAttributeName value:NSColor.secondaryLabelColor
                      range:NSMakeRange(end + 1, 1)];
        hasMarkers = YES;
    }
    if (![text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length)
        [label.mutableString replaceOccurrencesOfString:@" " withString:@"␠" options:0 range:NSMakeRange(0, label.length)];
    if (label.length > 48) {
        NSRange range = [label.string rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 48)];
        [label deleteCharactersInRange:NSMakeRange(range.length, label.length - range.length)];
        [label appendAttributedString:[[NSAttributedString alloc] initWithString:@"…"]];
    }
    item.title = label.string;
    if (hasMarkers) item.attributedTitle = label;
}

static BOOL GACanSaveText(id<GASavedTextTarget> target, NSString *text, NSArray<NSString *> *texts) {
    return target.canUseSavedText && !target.inputEditor.hasMarkedText && text.length && ![texts containsObject:text];
}

- (void)rebuildSavedTextMenu:(GASavedItemsMenu *)menu {
    [menu removeAllItems];
    NSArray<NSString *> *texts = [self.preferences arrayForKey:GASavedTextsKey];
    NSString *current = menu.textTarget.inputText;
    BOOL canSave = GACanSaveText(menu.textTarget, current, texts);
    NSMenuItem *command;
    if (menu.deleting ? texts.count > 0 : canSave) {
        NSString *title = menu.deleting
            ? NSLocalizedString(@"Clear All Saved Text", @"Delete every saved text")
            : NSLocalizedString(@"Save Current Text", @"Save whole sidebar input as plain text");
        SEL action = menu.deleting ? @selector(clearSavedItems:) : @selector(saveCurrentText:);
        command = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
        command.target = self;
    }
    if (command && canSave) {
        [menu addItem:command];
        [menu addItem:NSMenuItem.separatorItem];
    }
    if (!texts.count) {
        GAAddDisabledMenuItem(menu, NSLocalizedString(@"No Saved Text", @"Empty saved text list"));
    }
    for (NSString *text in texts) {
        NSMenuItem *item = [menu addSavedItemWithTitle:@"" value:text target:self];
        GASetSavedTextTitle(item, text);
        if (!menu.deleting && [current isEqualToString:text]) item.state = NSControlStateValueOn;
    }
    if (command && !canSave) {
        [menu addItem:NSMenuItem.separatorItem];
        [menu addItem:command];
    }
}

- (void)saveCurrentText:(NSMenuItem *)sender {
    id<GASavedTextTarget> target = ((GASavedItemsMenu *)sender.menu).textTarget;
    NSString *text = target.inputText;
    NSArray *saved = [self.preferences arrayForKey:GASavedTextsKey];
    if (!GACanSaveText(target, text, saved)) return;
    NSMutableArray *texts = saved.mutableCopy ?: [NSMutableArray array];
    [texts insertObject:text atIndex:0];
    [self.preferences setObject:texts forKey:GASavedTextsKey];
    [target.inputEditor breakUndoCoalescing];
}

- (void)useSavedText:(NSMenuItem *)sender {
    BOOL append = GAModifiersAre(NSEvent.modifierFlags, NSEventModifierFlagShift);
    [((GASavedItemsMenu *)sender.menu).textTarget applyInputText:sender.representedObject append:append];
}

- (void)deleteSavedItem:(NSMenuItem *)sender {
    NSString *key = [(GASavedItemsMenu *)sender.menu defaultsKey];
    NSMutableArray *items = [[self.preferences arrayForKey:key] mutableCopy];
    [items removeObject:sender.representedObject];
    [self.preferences setObject:items forKey:key];
}

- (void)clearSavedItems:(NSMenuItem *)sender {
    [self.preferences setObject:@[] forKey:[(GASavedItemsMenu *)sender.menu defaultsKey]];
}

#pragma mark - Menu delegate

- (NSMenuItem *)addDeleteAlternateToMenu:(NSMenu *)root forItem:(NSMenuItem *)apply {
    GASavedItemsMenu *applyMenu = (GASavedItemsMenu *)apply.submenu;
    NSString *title = applyMenu.paletteMenu
        ? NSLocalizedString(@"Delete Palettes", @"Delete saved palettes submenu")
        : NSLocalizedString(@"Delete Saved Text", @"Delete saved text submenu");
    NSMenuItem *alternate = [root addItemWithTitle:title action:nil keyEquivalent:@""];
    alternate.alternate = YES;
    alternate.keyEquivalentModifierMask = NSEventModifierFlagOption;
    GASavedItemsMenu *deleteMenu = [[GASavedItemsMenu alloc] initWithTitle:title
                                                            paletteMenu:applyMenu.paletteMenu deleting:YES];
    deleteMenu.delegate = self;
    deleteMenu.controller = applyMenu.controller;
    deleteMenu.textTarget = applyMenu.textTarget;
    alternate.submenu = deleteMenu;
    [self rebuildSavedItemsMenu:deleteMenu];
    return alternate;
}

- (void)rebuildSavedItemsMenu:(GASavedItemsMenu *)menu {
    if (menu.paletteMenu) [self rebuildColorMenu:menu];
    else [self rebuildSavedTextMenu:menu];
}

- (void)menuWillOpen:(NSMenu *)menu {
    if (menu == self.editMenu || menu == self.viewMenu) self.trackedSavedItemsRootMenu = menu;
}

- (void)menuDidClose:(NSMenu *)menu {
    if (menu == self.trackedSavedItemsRootMenu) self.trackedSavedItemsRootMenu = nil;
}

- (void)bindSavedItemsInRoot:(NSMenu *)root controller:(GAContentWindowController *)controller {
    if (root == self.trackedSavedItemsRootMenu) return;
    BOOL isEditMenu = root == self.editMenu;
    NSMenuItem *apply = isEditMenu ? self.savedTextItem : self.colorsItem;
    NSMenuItem *alternate = isEditMenu ? self.deleteSavedTextItem : self.deletePalettesItem;
    GASavedItemsMenu *items = (GASavedItemsMenu *)apply.submenu;
    GASavedItemsMenu *deleting = (GASavedItemsMenu *)alternate.submenu;
    if (isEditMenu) {
        items.textTarget = deleting.textTarget = controller;
        apply.enabled = controller.canUseSavedText;
    } else {
        items.controller = deleting.controller = controller;
        apply.enabled = controller.hasFonts;
    }
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [self updateMenu:menu];
    GAApplyMenuItemImages(menu);
    // Submenu parents have no action, so AppKit does not validate their images.
    if (@available(macOS 26.0, *)) {
        GAMainWindowController *controller = [self controllerForViewMenu:menu];
        for (NSMenuItem *item in menu.itemArray) {
            if ([item.identifier isEqualToString:@"TextAlignment"])
                item.image = GATextAlignmentMenuItemImage(item, controller.textAlignment);
        }
    }
}

- (void)updateMenu:(NSMenu *)menu {
    if ([menu isKindOfClass:GACollectionMenu.class]) {
        [self populateCollectionMenu:(GACollectionMenu *)menu];
        return;
    }
    if (menu == self.editMenu) {
        // Keep both native alternatives bound to the window that opened the menu.
        [self bindSavedItemsInRoot:menu controller:self.activeContentController];
        return;
    }
    if ([menu isKindOfClass:GASavedItemsMenu.class]) {
        [self rebuildSavedItemsMenu:(GASavedItemsMenu *)menu];
        return;
    }
    if (menu == self.recentMenu) {
        [self rebuildRecentMenu];
        return;
    }
    if ([menu isKindOfClass:GAFontFeaturesMenu.class]) {
        [self rebuildFontFeaturesMenu:(GAFontFeaturesMenu *)menu];
        return;
    }
    if ([menu isKindOfClass:GAGlyphFeatureFilterMenu.class]) {
        [self rebuildGlyphFeatureFilterMenu:(GAGlyphFeatureFilterMenu *)menu];
        return;
    }
    if ([menu isKindOfClass:GALoclLanguageMenu.class]) {
        [self rebuildLoclLanguageMenu:(GALoclLanguageMenu *)menu];
        return;
    }
    if (menu == self.viewMenu) {
        GAContentWindowController *owner = self.activeContentController;
        [self bindSavedItemsInRoot:menu controller:owner];
        GAMainWindowController *controller = GAFontController(owner);
        BOOL textLayoutAvailable = controller && GAViewModeSupportsTextLayout(controller.viewMode);
        for (NSMenuItem *item in menu.itemArray) {
            if (item.action == @selector(toggleWritingDirection:) ||
                [item.identifier isEqualToString:@"TextAlignment"] ||
                [item.identifier isEqualToString:@"WritingDirection"] ||
                [item.identifier isEqualToString:@"TypesettingLanguage"] ||
                [item.identifier isEqualToString:@"FontFeatures"] ||
                [item.identifier isEqualToString:@"TextDecorations"]) {
                item.enabled = textLayoutAvailable ||
                    (item.action == @selector(toggleWritingDirection:) && GAComparisonController(owner));
            }
            if ([item.identifier isEqualToString:@"WritingDirection"])
                item.hidden = !controller.hasRightToLeftLanguages;
            if ([item.identifier isEqualToString:@"GlyphFeatureFilter"]) {
                BOOL allGlyphs = controller && controller.viewMode == GAViewModeAllGlyphs;
                item.enabled = allGlyphs && controller.fontURL != nil;
            }
        }
        return;
    }
    // Re-evaluate context View menus on every open;
    // the same menu is shared by the three views.
    GAMainWindowController *controller = [self controllerForViewMenu:menu];
    GAViewMode mode = controller.viewMode;
    for (NSMenuItem *item in menu.itemArray) {
        BOOL textOnly = [item.identifier isEqualToString:@"FontFeatures"] ||
                        item.action == @selector(toggleWritingDirection:) ||
                        [item.identifier isEqualToString:@"TextAlignment"];
        item.hidden =
            (textOnly && !GAViewModeSupportsTextLayout(mode)) ||
            (item.action == @selector(toggleShowMetrics:) && !GAViewModeSupportsMetrics(mode));
        if ([item.identifier isEqualToString:@"GlyphFeatureFilter"]) {
            item.hidden = !controller || mode != GAViewModeAllGlyphs;
            item.enabled = !item.hidden && controller.fontURL != nil;
        }
    }
    NSMenuItem *separator;
    BOOL hasVisibleItem = NO;
    for (NSMenuItem *item in menu.itemArray) {
        if (item.separatorItem) {
            item.hidden = YES;
            if (hasVisibleItem)
                separator = item;
        } else if (!item.hidden) {
            separator.hidden = NO;
            separator = nil;
            hasVisibleItem = YES;
        }
    }
}

#pragma mark - Menu construction

- (void)buildMainMenu {
    NSMenu *mainMenu = [[NSMenu alloc] initWithTitle:@"MainMenu"];
    NSString *appName = @"Glyph Atlas";

    NSMenuItem *appItem = [mainMenu addItemWithTitle:appName
                                              action:nil
                                       keyEquivalent:@""];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:appName];
    appItem.submenu = appMenu;

    GAAddMenuItem(appMenu, NSLocalizedString(@"About Glyph Atlas", @"About Glyph Atlas"),
        @selector(orderFrontStandardAboutPanel:), @"", NSApp);
    [appMenu addItem:[NSMenuItem separatorItem]];

    NSMenu *servicesMenu = [[NSMenu alloc] initWithTitle:NSLocalizedString(@"Services", @"Services")];
    NSMenuItem *servicesItem = [appMenu addItemWithTitle:NSLocalizedString(@"Services", @"Services")
                                                  action:nil
                                           keyEquivalent:@""];
    servicesItem.submenu = servicesMenu;
    NSApp.servicesMenu = servicesMenu;

    [appMenu addItem:[NSMenuItem separatorItem]];

    GAAddMenuItem(appMenu, NSLocalizedString(@"Hide Glyph Atlas", @"Hide Glyph Atlas"),
        @selector(hide:), @"h", NSApp);

    NSMenuItem *hideOthers = GAAddMenuItem(appMenu, NSLocalizedString(@"Hide Others", @"Hide Others"),
        @selector(hideOtherApplications:), @"h", NSApp);
    hideOthers.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;

    GAAddMenuItem(appMenu, NSLocalizedString(@"Show All", @"Show All"),
        @selector(unhideAllApplications:), @"", NSApp);

    [appMenu addItem:[NSMenuItem separatorItem]];

    GAAddMenuItem(appMenu, NSLocalizedString(@"Quit Glyph Atlas", @"Quit Glyph Atlas"),
        @selector(terminate:), @"q", NSApp);

    // File
    NSMenuItem *fileItem = [mainMenu addItemWithTitle:NSLocalizedString(@"File", @"File")
                                               action:nil
                                        keyEquivalent:@""];
    NSMenu *fileMenu = [[NSMenu alloc] initWithTitle:NSLocalizedString(@"File", @"File")];
    fileItem.submenu = fileMenu;

    NSMenuItem *open = GAAddMenuItem(fileMenu, NSLocalizedString(@"Open…", @"Open font"),
        @selector(openFont:), @"o", self);
    GAAddHiddenShortcut(open, @"n");

    NSString *recentTitle = NSLocalizedString(@"Open Recent", @"Open Recent");
    NSMenuItem *recentItem = [fileMenu addItemWithTitle:recentTitle
                                                 action:nil
                                          keyEquivalent:@""];
    NSMenu *recentMenu = [[NSMenu alloc] initWithTitle:recentTitle];
    recentMenu.delegate = self;
    recentItem.submenu = recentMenu;
    recentItem.identifier = @"RecentFonts";
    self.recentMenu = recentMenu;
    [self rebuildRecentMenu];

    [fileMenu addItem:NSMenuItem.separatorItem];
    for (NSNumber *deleting in @[@NO, @YES]) {
        NSString *title = deleting.boolValue ? NSLocalizedString(@"Delete Collections", @"Delete saved collections")
                                             : NSLocalizedString(@"Collections", @"Saved font collections");
        GACollectionMenu *menu = [[GACollectionMenu alloc] initWithTitle:title];
        menu.delegate = self;
        menu.deleting = deleting.boolValue;
        [self populateCollectionMenu:menu];
        NSMenuItem *item = GAAddMenuItem(fileMenu, title, nil, @"", nil);
        item.submenu = menu;
        if (menu.deleting) {
            item.alternate = YES;
            item.keyEquivalentModifierMask = NSEventModifierFlagOption;
        }
    }

    GAAddMenuItem(fileMenu, NSLocalizedString(@"Copy to Font Book", @"Copy to Font Book"),
        @selector(copyToFontBook:), @"", self);
    NSMenuItem *copyToAllUsers = GAAddMenuItem(fileMenu, NSLocalizedString(@"Copy to All Users", @"Copy font to the shared Fonts folder"),
        @selector(copyToFontBook:), @"", self);
    copyToAllUsers.tag = GAFontFolderAllUsers;
    copyToAllUsers.alternate = YES;
    copyToAllUsers.keyEquivalentModifierMask = NSEventModifierFlagOption;

    [fileMenu addItem:[NSMenuItem separatorItem]];

    [fileMenu addItemWithTitle:NSLocalizedString(@"Close", @"Close the current window")
                        action:@selector(performClose:)
                 keyEquivalent:@"w"];

    // Edit
    NSMenuItem *editItem = [mainMenu addItemWithTitle:NSLocalizedString(@"Edit", @"Edit")
                                               action:nil
                                        keyEquivalent:@""];
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:NSLocalizedString(@"Edit", @"Edit")];
    editItem.submenu = editMenu;
    self.editMenu = editMenu;
    editMenu.delegate = self;

    [editMenu addItemWithTitle:NSLocalizedString(@"Undo", @"Undo") action:@selector(undo:) keyEquivalent:@"z"];
    NSMenuItem *redo = [editMenu addItemWithTitle:NSLocalizedString(@"Redo", @"Redo") action:@selector(redo:) keyEquivalent:@"z"];
    redo.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    [editMenu addItem:[NSMenuItem separatorItem]];
    [editMenu addItemWithTitle:NSLocalizedString(@"Cut", @"Cut") action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:NSLocalizedString(@"Copy", @"Copy") action:@selector(copy:) keyEquivalent:@"c"];
    [self addCommandAlternateWithTitle:NSLocalizedString(@"Copy Font", @"Copy one comparison font")
        action:@selector(copyFontsForComparison:) keyEquivalent:@"c" modifier:NSEventModifierFlagShift toMenu:editMenu];
    [editMenu addItemWithTitle:NSLocalizedString(@"Paste", @"Paste") action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:NSLocalizedString(@"Delete", @"Delete") action:@selector(delete:) keyEquivalent:@""];
    [editMenu addItemWithTitle:NSLocalizedString(@"Select All", @"Select All") action:@selector(selectAll:) keyEquivalent:@"a"];

    self.savedTextItem = [self savedTextMenuItemForWindow:nil];
    [editMenu addItem:self.savedTextItem];
    self.deleteSavedTextItem = [self addDeleteAlternateToMenu:editMenu forItem:self.savedTextItem];

    // View
    NSMenuItem *viewItem = [mainMenu addItemWithTitle:NSLocalizedString(@"View", @"View")
                                               action:nil
                                        keyEquivalent:@""];
    self.viewMenu = [self buildViewMenuForMainMenu:YES];
    self.viewMenu.delegate = self;
    viewItem.submenu = self.viewMenu;

    // Window
    NSMenuItem *windowItem = [mainMenu addItemWithTitle:NSLocalizedString(@"Window", @"Window")
                                                 action:nil
                                          keyEquivalent:@""];
    NSMenu *windowMenu = [[NSMenu alloc] initWithTitle:NSLocalizedString(@"Window", @"Window")];
    windowItem.submenu = windowMenu;
    NSApp.windowsMenu = windowMenu;

    [windowMenu addItemWithTitle:NSLocalizedString(@"Minimize", @"Minimize") action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [windowMenu addItemWithTitle:NSLocalizedString(@"Zoom", @"Zoom") action:@selector(performZoom:) keyEquivalent:@""];
    GAAddMenuItem(windowMenu, NSLocalizedString(@"Duplicate Window", @"Duplicate the active font or comparison window"),
        @selector(duplicateWindow:), @"d", self);
    [windowMenu addItem:[NSMenuItem separatorItem]];
    [windowMenu addItemWithTitle:NSLocalizedString(@"Bring All to Front", @"Bring All to Front") action:@selector(arrangeInFront:) keyEquivalent:@""];

    // Help
    NSMenuItem *helpItem = [mainMenu addItemWithTitle:NSLocalizedString(@"Help", @"Help")
                                               action:nil
                                        keyEquivalent:@""];
    NSMenu *helpMenu = [[NSMenu alloc] initWithTitle:NSLocalizedString(@"Help", @"Help")];
    helpItem.submenu = helpMenu;
    NSApp.helpMenu = helpMenu;

    GAAddMenuItem(helpMenu, NSLocalizedString(@"Glyph Atlas Help", @"Glyph Atlas Help"),
        @selector(showHelp:), @"?", self);

    NSApp.mainMenu = mainMenu;
    GAApplyMenuItemImages(mainMenu);
}

- (NSString *)accessibilityDescriptionForPalette:(GAPreviewColors *)palette appearance:(NSAppearance *)appearance {
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithCapacity:GAPaletteRoleCount];
    NSString *labelFormat = NSLocalizedString(@"%@: %@", @"Accessible palette color role and value");
    [appearance performAsCurrentDrawingAppearance:^{
        for (NSUInteger i = 0; i < GAPaletteRoleCount; i++) {
            GAPreviewColorRole role = GAPaletteRoles[i];
            NSString *title = GAPaletteRoleTitle(role, NO);
            if ([palette followsSystemForRole:role]) {
                [lines addObject:[NSString stringWithFormat:labelFormat, title,
                    NSLocalizedString(@"Follow System", @"Restore all preview colors")]];
                continue;
            }
            NSColor *color = [[palette colorForRole:role] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
            if (!color) {
                [lines addObject:title];
                continue;
            }
            NSString *hex = [NSString stringWithFormat:@"#%02lX%02lX%02lX",
                (unsigned long)lround(color.redComponent * 255),
                (unsigned long)lround(color.greenComponent * 255),
                (unsigned long)lround(color.blueComponent * 255)];
            if (role == GAPreviewColorBoundingBox)
                hex = [NSString stringWithFormat:NSLocalizedString(@"%@ (%.0f%%)", @"Accessible palette shadow color and opacity"),
                    hex, color.alphaComponent * 100];
            [lines addObject:[NSString stringWithFormat:labelFormat, title, hex]];
        }
    }];
    return [lines componentsJoinedByString:@"\n"];
}

- (void)rebuildColorMenu:(GASavedItemsMenu *)menu {
    [menu removeAllItems];
    NSArray *saved = [self.preferences arrayForKey:GASavedPalettesKey];
    GAPreviewColors *current = menu.controller.previewColors;
    BOOL hasFont = menu.controller.hasFonts;
    NSAppearance *appearance = menu.controller.window.effectiveAppearance ?: NSApp.effectiveAppearance;
    if (menu.deleting) {
        menu.showsStateColumn = NO;
        NSString *title = saved.count
            ? NSLocalizedString(@"Clear All Saved Palettes", @"Delete every saved palette")
            : NSLocalizedString(@"No Saved Palettes", @"Empty saved palettes list");
        NSMenuItem *command = GAAddMenuItem(menu, title, saved.count ? @selector(clearSavedItems:) : NULL, @"", self);
        command.enabled = saved.count > 0;
    } else {
        NSMenuItem *command = GAAddMenuItem(menu, NSLocalizedString(@"Follow System", @"Restore all preview colors"),
            @selector(applyPalette:), @"", self);
        command.representedObject = @{};
        command.enabled = hasFont;
        command.state = current.systemState;
    }
    BOOL currentIsSaved = NO;
    for (NSDictionary *entry in saved) {
        GAPreviewColors *palette = [[GAPreviewColors alloc] initWithRepresentation:entry];
        BOOL matches = !menu.deleting && [current matchesColors:palette];
        currentIsSaved |= matches;
        NSMenuItem *item = [menu addSavedItemWithTitle:@"" value:entry target:self];
        if (matches) item.state = NSControlStateValueOn;
        item.image = GAPaletteSwatchImage(palette, appearance);
        item.image.accessibilityDescription = [self accessibilityDescriptionForPalette:palette appearance:appearance];
        if (@available(macOS 27.0, *)) item.preferredImageVisibility = NSMenuItemImageVisibilityVisible;
    }
    if (!menu.deleting && hasFont && current.systemState != NSControlStateValueOn && !currentIsSaved) {
        GAAddMenuItem(menu, NSLocalizedString(@"Save Current Palette", @"Save the three current preview colors"),
            @selector(saveCurrentPalette:), @"", self);
    }
    [menu addItem:NSMenuItem.separatorItem];
    for (NSUInteger i = 0; i < GAPaletteRoleCount; i++) {
        GAPreviewColorRole role = GAPaletteRoles[i];
        NSMenuItem *item = GAAddMenuItem(menu, GAPaletteRoleTitle(role, !menu.deleting),
            @selector(choosePreviewColor:), @"", self);
        item.tag = role;
        item.enabled = hasFont && (!menu.deleting || ![current followsSystemForRole:role]);
    }
}

- (NSMenuItem *)addCommandAlternateWithTitle:(NSString *)title action:(SEL)action
                           keyEquivalent:(NSString *)key modifier:(NSEventModifierFlags)modifier
                                   toMenu:(NSMenu *)menu {
    NSMenuItem *item = GAAddMenuItem(menu, title, action, key, self);
    item.keyEquivalentModifierMask = NSEventModifierFlagCommand | modifier;
    item.alternate = YES;
    return item;
}

- (NSMenu *)buildViewMenuForMainMenu:(BOOL)mainMenu {
    NSMenu *menu = [[(mainMenu ? NSMenu.class : GAContextViewMenu.class) alloc]
        initWithTitle:NSLocalizedString(@"View", @"View")];
    // Menu order is also the shortcut order: Single ⌘1, Multi ⌘2, All ⌘3.
    const struct {
        GAViewMode mode;
        NSString *key;
    } viewItems[] = {
        {GAViewModeSingleGlyph, @"1"},
        {GAViewModeMultiCharacter, @"2"},
        {GAViewModeAllGlyphs, @"3"},
    };
    for (NSUInteger index = 0; index < sizeof(viewItems) / sizeof(*viewItems); index++) {
        GAViewMode mode = viewItems[index].mode;
        NSMenuItem *item = GAAddMenuItem(menu, GAViewModeTitle(mode),
            @selector(switchViewMode:), viewItems[index].key, self);
        item.tag = mode;
        if (@available(macOS 26.0, *))
            GASetViewModeMenuItemImage(item, mode);
    }
    [menu addItem:[NSMenuItem separatorItem]];
    if (!mainMenu) {
        [self addGlyphFeatureFilterToMenu:menu];
        [menu addItem:NSMenuItem.separatorItem];
    } else {
        NSMenuItem *navigation = GAAddMenuItem(menu, NSLocalizedString(@"Navigation", @"Toggle navigation"),
            @selector(toggleGlyphNavigation:), @"g", self);
        navigation.keyEquivalentModifierMask = NSEventModifierFlagControl | NSEventModifierFlagCommand;
        const struct {
            NSString *title;
            NSString *key;
            SEL action;
            unichar arrow;
        } navigationItems[] = {
            {NSLocalizedString(@"Back", @"Return to the previous navigation location"),
             @"[", @selector(navigateBack:), NSLeftArrowFunctionKey},
            {NSLocalizedString(@"Forward", @"Move to the next navigation location"),
             @"]", @selector(navigateForward:), NSRightArrowFunctionKey},
        };
        for (NSUInteger i = 0; i < sizeof(navigationItems) / sizeof(*navigationItems); i++) {
            NSMenuItem *item = GAAddMenuItem(menu, navigationItems[i].title,
                navigationItems[i].action, navigationItems[i].key, self);
            GAAddHiddenShortcut(item, [NSString stringWithCharacters:&navigationItems[i].arrow length:1]);
        }
        [menu addItem:NSMenuItem.separatorItem];
        NSMenuItem *sidebar = GAAddMenuItem(menu, NSLocalizedString(@"Hide Sidebar", @"Hide the glyph sidebar"),
            @selector(toggleSidebar:), @"s", self);
        sidebar.keyEquivalentModifierMask = NSEventModifierFlagControl | NSEventModifierFlagCommand;
    }

    NSString *metricsTitle = mainMenu
        ? NSLocalizedString(@"Hide Bounding Box", @"Hide the bounding box")
        : NSLocalizedString(@"Bounding Box", @"Toggle the bounding box");
    GAAddMenuItem(menu, metricsTitle, @selector(toggleShowMetrics:), @"4", self);
    if (mainMenu) {
        NSString *title = NSLocalizedString(@"Colors", @"Preview colors");
        self.colorsItem = [menu addItemWithTitle:title action:nil keyEquivalent:@""];
        GASavedItemsMenu *colors = [[GASavedItemsMenu alloc] initWithTitle:title paletteMenu:YES deleting:NO];
        colors.delegate = self;
        [self rebuildColorMenu:colors];
        self.colorsItem.submenu = colors;
        self.deletePalettesItem = [self addDeleteAlternateToMenu:menu forItem:self.colorsItem];
    }
    [menu addItem:[NSMenuItem separatorItem]];

    if (!mainMenu) {
        menu.delegate = self;
        [self addViewAlignmentItemsToMenu:menu];
        return menu;
    }

    GAAddMenuItem(menu, NSLocalizedString(@"Make Text Bigger", @"Increase the preview text size"),
        @selector(zoomIn:), @"+", self);
    [self addCommandAlternateWithTitle:NSLocalizedString(@"Expand Bounding Box", @"Expand the preview bounding box")
        action:@selector(zoomMetricsIn:) keyEquivalent:@"+" modifier:NSEventModifierFlagOption toMenu:menu];
    NSMenuItem *increaseLeading = [self addCommandAlternateWithTitle:NSLocalizedString(@"Increase Leading", @"Increase preview leading")
        action:@selector(increaseLineHeight:) keyEquivalent:@"+" modifier:NSEventModifierFlagControl toMenu:menu];

    GAAddMenuItem(menu, NSLocalizedString(@"Make Text Smaller", @"Decrease the preview text size"),
        @selector(zoomOut:), @"-", self);
    [self addCommandAlternateWithTitle:NSLocalizedString(@"Shrink Bounding Box", @"Shrink the preview bounding box")
        action:@selector(zoomMetricsOut:) keyEquivalent:@"-" modifier:NSEventModifierFlagOption toMenu:menu];
    [self addCommandAlternateWithTitle:NSLocalizedString(@"Decrease Leading", @"Decrease preview leading")
        action:@selector(decreaseLineHeight:) keyEquivalent:@"-" modifier:NSEventModifierFlagControl toMenu:menu];

    GAAddHiddenShortcut(increaseLeading, @"=");

    GAAddMenuItem(menu, NSLocalizedString(@"Default Size", @"Reset the current view to its default size"),
        @selector(resetZoom:), @"0", self);
    [menu addItem:[NSMenuItem separatorItem]];

    [self addViewAlignmentItemsToMenu:menu];
    [menu addItem:NSMenuItem.separatorItem];
    GAAddMenuItem(menu, NSLocalizedString(@"Use as Defaults", @"Save a snapshot for future font windows"),
        @selector(saveOpeningSettings:), @"", self);
    NSMenuItem *restoreOpening = GAAddMenuItem(menu, NSLocalizedString(@"Restore Default", @"Restore factory settings for future font windows"),
        @selector(restoreOpeningSettings:), @"", self);
    restoreOpening.alternate = YES;
    restoreOpening.keyEquivalentModifierMask = NSEventModifierFlagOption;
    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *fullScreen = [menu addItemWithTitle:NSLocalizedString(@"Enter Full Screen", @"Enter full screen")
        action:@selector(toggleFullScreen:) keyEquivalent:@"f"];
    fullScreen.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagControl;
    return menu;
}

- (void)addViewAlignmentItemsToMenu:(NSMenu *)menu {
    GAAddVerticalLayoutItem(menu, self);

    NSMenuItem *alignmentItem = [menu addItemWithTitle:NSLocalizedString(@"Text Alignment", @"Text Alignment")
                                                action:nil
                                         keyEquivalent:@""];
    NSMenu *alignmentMenu = [[NSMenu alloc] initWithTitle:alignmentItem.title];
    const NSTextAlignment alignments[] = {
        NSTextAlignmentLeft, NSTextAlignmentCenter, NSTextAlignmentRight, NSTextAlignmentJustified,
    };
    for (NSUInteger i = 0; i < sizeof(alignments) / sizeof(*alignments); i++) {
        NSTextAlignment alignment = alignments[i];
        NSMenuItem *item = GAAddMenuItem(alignmentMenu, [self alignmentTitle:alignment vertical:NO],
            @selector(setTextAlignment:), @"", self);
        item.tag = alignment;
    }
    alignmentItem.identifier = @"TextAlignment";
    alignmentItem.submenu = alignmentMenu;
    BOOL isMainViewMenu = ![menu isKindOfClass:GAContextViewMenu.class];
    if (isMainViewMenu) {
        NSMenuItem *direction = [menu addItemWithTitle:NSLocalizedString(@"Writing Direction", @"Paragraph writing direction")
            action:nil keyEquivalent:@""];
        direction.identifier = @"WritingDirection";
        direction.hidden = YES;
        NSMenu *directions = [[NSMenu alloc] initWithTitle:direction.title];
        direction.submenu = directions;
        NSArray *titles = @[NSLocalizedString(@"Default", @"Default"),
            NSLocalizedString(@"Left to Right", @"Paragraph writing direction"),
            NSLocalizedString(@"Right to Left", @"Paragraph writing direction")];
        NSArray *values = @[@(NSWritingDirectionNatural), @(NSWritingDirectionLeftToRight),
            @(NSWritingDirectionRightToLeft)];
        for (NSUInteger i = 0; i < titles.count; i++) {
            NSMenuItem *item = GAAddMenuItem(directions, titles[i], @selector(setBaseWritingDirection:), @"", self);
            item.tag = [values[i] integerValue];
        }
        NSMenuItem *language = [menu addItemWithTitle:NSLocalizedString(@"Typesetting Language", @"OpenType localized language systems")
            action:nil keyEquivalent:@""];
        language.identifier = @"TypesettingLanguage";
        GALoclLanguageMenu *languages = [[GALoclLanguageMenu alloc] initWithTitle:language.title];
        languages.delegate = self;
        language.submenu = languages;
        [self rebuildLoclLanguageMenu:languages];
    }
    NSMenuItem *features = [menu addItemWithTitle:NSLocalizedString(@"Typography", @"Native font features") action:nil keyEquivalent:@""];
    features.identifier = @"FontFeatures";
    GAFontFeaturesMenu *featureMenu = [[GAFontFeaturesMenu alloc] initWithTitle:features.title];
    featureMenu.delegate = self;
    features.submenu = featureMenu;
    [self rebuildFontFeaturesMenu:featureMenu];
    if (isMainViewMenu) {
        NSMenuItem *decorations = [menu addItemWithTitle:NSLocalizedString(@"Text Decorations", @"Preview text decoration submenu")
            action:nil keyEquivalent:@""];
        decorations.identifier = @"TextDecorations";
        NSMenu *decorationMenu = [[NSMenu alloc] initWithTitle:decorations.title];
        decorations.submenu = decorationMenu;
        GAAddMenuItem(decorationMenu, NSLocalizedString(@"Underline", @"Text decoration"),
            @selector(togglePreviewUnderline:), @"u", self);
        GAAddMenuItem(decorationMenu, NSLocalizedString(@"Strikethrough", @"Text decoration"),
            @selector(togglePreviewStrikethrough:), @"l", self);
        GAAddMenuItem(decorationMenu, NSLocalizedString(@"Outline", @"Outline text to inspect glyph contours"),
            @selector(togglePreviewOutline:), @"y", self);
        [menu addItem:NSMenuItem.separatorItem];
        [self addGlyphFeatureFilterToMenu:menu];
    }
}

- (void)addGlyphFeatureFilterToMenu:(NSMenu *)menu {
    NSString *title = NSLocalizedString(@"Filter by Feature", @"Glyph Grid feature output filter");
    NSMenuItem *item = [menu addItemWithTitle:title action:nil keyEquivalent:@""];
    item.identifier = @"GlyphFeatureFilter";
    GAGlyphFeatureFilterMenu *choices = [[GAGlyphFeatureFilterMenu alloc] initWithTitle:title];
    choices.delegate = self;
    choices.autoenablesItems = NO;
    item.submenu = choices;
}

- (void)addGlyphFeatureFilterChoiceWithTitle:(NSString *)title tag:(NSString *)tag
                                      toMenu:(GAGlyphFeatureFilterMenu *)menu {
    NSMenuItem *item = GAAddMenuItem(menu, title, @selector(chooseGlyphFeatureFilter:), @"", self);
    item.representedObject = tag;
    NSString *selectedTag = menu.controller.allGlyphFeatureTag;
    BOOL selected = tag ? [tag isEqualToString:selectedTag] : selectedTag == nil;
    item.state = selected ? NSControlStateValueOn : NSControlStateValueOff;
}

- (void)rebuildGlyphFeatureFilterMenu:(GAGlyphFeatureFilterMenu *)menu {
    GAMainWindowController *controller = [self controllerForViewMenu:menu];
    menu.controller = controller;
    [menu removeAllItems];
    if (!controller.fontURL || controller.viewMode != GAViewModeAllGlyphs)
        return;
    NSArray<NSString *> *tags = controller.allGlyphFeatureTags;
    if (!tags.count) {
        GAAddDisabledMenuItem(menu, NSLocalizedString(@"No Features to Filter", @"Empty glyph filter menu"));
        return;
    }
    [self addGlyphFeatureFilterChoiceWithTitle:NSLocalizedString(@"All Glyphs", @"Show every glyph without filtering")
                                          tag:nil toMenu:menu];
    [self addGlyphFeatureFilterChoiceWithTitle:NSLocalizedString(@"No Feature", @"Glyphs outside feature outputs")
                                          tag:@"" toMenu:menu];
    [menu addItem:NSMenuItem.separatorItem];
    for (NSString *tag in tags)
        [self addGlyphFeatureFilterChoiceWithTitle:tag tag:tag toMenu:menu];
}

- (void)chooseGlyphFeatureFilter:(NSMenuItem *)sender {
    GAMainWindowController *controller = ((GAGlyphFeatureFilterMenu *)sender.menu).controller;
    if (controller.viewMode == GAViewModeAllGlyphs)
        [controller filterAllGlyphsByFeature:sender.representedObject];
}

- (NSString *)alignmentTitle:(NSTextAlignment)alignment vertical:(BOOL)vertical {
    switch (alignment) {
        case NSTextAlignmentLeft: return vertical ? NSLocalizedString(@"Top", @"Top") : NSLocalizedString(@"Left", @"Left");
        case NSTextAlignmentCenter: return NSLocalizedString(@"Center", @"Center");
        case NSTextAlignmentRight: return vertical ? NSLocalizedString(@"Bottom", @"Bottom") : NSLocalizedString(@"Right", @"Right");
        default: return NSLocalizedString(@"Justified", @"Justified");
    }
}

- (void)rebuildLoclLanguageMenu:(GALoclLanguageMenu *)menu {
    menu.controller = [self controllerForViewMenu:menu];
    [menu removeAllItems];
    NSArray<NSString *> *tags = menu.controller.typesettingLanguageTags;
    BOOL hasSelectableLanguage = NO;
    for (NSString *tag in tags) {
        if (GAIdentifierForOpenTypeLanguage(tag) != nil) {
            hasSelectableLanguage = YES;
            break;
        }
    }
    if (!hasSelectableLanguage) {
        GAAddDisabledMenuItem(menu, NSLocalizedString(@"No Selectable Languages", @"No applicable typesetting language choices"));
        return;
    }
    NSMenuItem *standard = GAAddMenuItem(menu, NSLocalizedString(@"Default", @"Default"),
        @selector(setTypesettingLanguage:), @"", self);
    standard.representedObject = @"";
    [menu addItem:NSMenuItem.separatorItem];
    NSLocale *locale = [NSLocale localeWithLocaleIdentifier:NSBundle.mainBundle.preferredLocalizations.firstObject];
    NSMutableArray<NSMenuItem *> *items = [NSMutableArray array];
    for (NSString *tag in tags) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:GATitleForOpenTypeLanguage(tag, locale)
            action:@selector(setTypesettingLanguage:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = tag;
        [items addObject:item];
    }
    [items sortUsingComparator:^NSComparisonResult(NSMenuItem *a, NSMenuItem *b) {
        NSComparisonResult order = [a.title compare:b.title options:NSCaseInsensitiveSearch
            range:NSMakeRange(0, a.title.length) locale:locale];
        return order == NSOrderedSame ? [a.representedObject compare:b.representedObject] : order;
    }];
    for (NSMenuItem *item in items) [menu addItem:item];
}

- (NSMenu *)viewMenuForContextInView:(NSView *)view {
    GAContextViewMenu *menu = (GAContextViewMenu *)[self buildViewMenuForMainMenu:NO];
    menu.contextView = view;
    GAApplyMenuItemImages(menu);
    return menu;
}

#pragma mark - Active window

static GAMainWindowController *GAFontController(NSWindowController *owner) {
    return [owner isKindOfClass:GAMainWindowController.class] ? (id)owner : nil;
}

static GAComparisonWindowController *GAComparisonController(NSWindowController *owner) {
    return [owner isKindOfClass:GAComparisonWindowController.class] ? (id)owner : nil;
}

static GAContentWindowController *GAContentController(NSWindow *window) {
    NSWindowController *controller = window.windowController;
    return GAFontController(controller) ?: (id)GAComparisonController(controller);
}

// A contextual menu belongs to the clicked window even when another window
// remains key. A detached context must not forward its actions elsewhere.
- (GAContentWindowController *)contentForViewMenu:(NSMenu *)menu {
    for (NSMenu *ancestor = menu; ancestor; ancestor = ancestor.supermenu) {
        if ([ancestor isKindOfClass:GAContextViewMenu.class])
            return GAContentController([(GAContextViewMenu *)ancestor contextView].window);
    }
    return self.activeContentController;
}

- (GAMainWindowController *)controllerForViewMenu:(NSMenu *)menu {
    return GAFontController([self contentForViewMenu:menu]);
}

- (GAContentWindowController *)activeContentController {
    NSWindow *key = NSApp.keyWindow;
    // A sheet or the modeless chooser must not pass commands to the window behind it.
    if (key.sheetParent || (self.openPanel && (!key || key == self.openPanel))) return nil;

    // Floating panels can take keyboard focus without changing the main document.
    GAContentWindowController *owner = GAContentController(key) ?: GAContentController(NSApp.mainWindow);
    if (owner) return owner.window.attachedSheet ? nil : owner;

    // Preserve the font-only fallback without guessing between window types.
    if (!self.comparisons.count) {
        for (GAMainWindowController *candidate in self.windowControllers)
            if (candidate.window.isVisible && !candidate.window.attachedSheet) return candidate;
    }
    return nil;
}

- (NSWindowController *)fontCopyWindowController {
    NSWindowController *owner = self.activeContentController;
    // Keep the original font window as the owner of a nested font prompt.
    for (NSWindow *window = NSApp.keyWindow; !owner && window; window = window.sheetParent) {
        if ([window.windowController isKindOfClass:GAMainWindowController.class])
            owner = window.windowController;
    }
    if (!owner || [self.fontCopies objectForKey:owner.window]) return nil;
    if ([owner isKindOfClass:GAMainWindowController.class])
        return [(GAMainWindowController *)owner fontFileURL] ? owner : nil;
    return [(GAComparisonWindowController *)owner canCopyFonts] ? owner : nil;
}

- (GAMainWindowController *)activeMainWindowController {
    return GAFontController(self.activeContentController);
}

- (GAComparisonWindowController *)activeComparison {
    return GAComparisonController(self.activeContentController);
}

- (Class)openingSettingsClass {
    // The app still offers the font defaults command when no documents are open.
    if (!self.windowControllers.count && !self.comparisons.count) return GAMainWindowController.class;
    return self.activeContentController.class;
}

#pragma mark - View actions

- (void)switchViewMode:(NSMenuItem *)sender {
    [[self controllerForViewMenu:sender.menu] setViewMode:(GAViewMode)sender.tag];
}

- (void)navigateBack:(NSMenuItem *)sender {
    [[self controllerForViewMenu:sender.menu] navigateBack:sender];
}

- (void)navigateForward:(NSMenuItem *)sender {
    [[self controllerForViewMenu:sender.menu] navigateForward:sender];
}

- (void)toggleGlyphNavigation:(NSMenuItem *)sender {
    GAMainWindowController *controller = [self controllerForViewMenu:sender.menu];
    [controller setGlyphNavigationEnabled:!controller.glyphNavigationEnabled];
}

- (void)toggleSidebar:(NSMenuItem *)sender {
    [[self contentForViewMenu:sender.menu] toggleSidebar];
}

- (void)toggleShowMetrics:(id)sender {
    [[self controllerForViewMenu:[sender menu]] toggleShowsMetrics];
}

- (void)zoomIn:(id)sender {
    [self.activeContentController zoomIn];
}

- (void)zoomOut:(id)sender {
    [self.activeContentController zoomOut];
}

- (void)zoomMetricsIn:(id)sender {
    [self.activeMainWindowController zoomMetricsIn];
}

- (void)zoomMetricsOut:(id)sender {
    [self.activeMainWindowController zoomMetricsOut];
}

- (void)increaseLineHeight:(id)sender {
    [self.activeMainWindowController adjustLineHeight:1];
}

- (void)decreaseLineHeight:(id)sender {
    [self.activeMainWindowController adjustLineHeight:-1];
}

- (void)saveCurrentPalette:(NSMenuItem *)sender {
    NSWindowController<GAPreviewColorTarget> *controller = ((GASavedItemsMenu *)sender.menu).controller;
    if (!controller.hasFonts) return;
    GAPreviewColors *current = controller.previewColors;
    NSDictionary *representation = current.representation;
    if (representation.count == 0) return;
    NSMutableArray *palettes = [[self.preferences arrayForKey:GASavedPalettesKey] mutableCopy]
        ?: [NSMutableArray array];
    for (NSDictionary *entry in palettes) {
        GAPreviewColors *palette = [[GAPreviewColors alloc] initWithRepresentation:entry];
        if ([current matchesColors:palette]) return;
    }
    [palettes addObject:representation];
    [self.preferences setObject:palettes forKey:GASavedPalettesKey];
}

- (void)applyPalette:(NSMenuItem *)sender {
    GASavedItemsMenu *menu = (GASavedItemsMenu *)sender.menu;
    [menu.controller applyPreviewColorRepresentation:sender.representedObject];
    [self syncColorPanelFor:menu.controller opening:NO];
}

- (void)choosePreviewColor:(NSMenuItem *)sender {
    GASavedItemsMenu *menu = (GASavedItemsMenu *)sender.menu;
    GAPreviewColorRole role = (GAPreviewColorRole)sender.tag;
    if (menu.deleting) {
        [menu.controller setPreviewColor:nil forRole:role];
        if (role == self.editingColorRole) [self syncColorPanelFor:menu.controller opening:NO];
        return;
    }
    self.colorOwner = menu.controller;
    self.editingColorRole = role;
    [self syncColorPanelFor:menu.controller opening:YES];
}

- (void)syncColorPanelFor:(NSWindowController<GAPreviewColorTarget> *)controller opening:(BOOL)opening {
    if (!controller || controller != self.colorOwner) return;
    NSColorPanel *panel = NSColorPanel.sharedColorPanel;
    if (!opening && !panel.visible) return;
    // A programmatic refresh must not turn a system color into a fixed override.
    panel.action = NULL;
    panel.showsAlpha = self.editingColorRole == GAPreviewColorBoundingBox;
    GAPreviewColors *colors = controller.previewColors;
    NSColor *color = [colors colorForRole:self.editingColorRole];
    if (panel.showsAlpha && [colors followsSystemForRole:self.editingColorRole]) {
        // Alpha edits on the dynamic system color produce an unarchivable color.
        [controller.window.effectiveAppearance performAsCurrentDrawingAppearance:^{
            panel.color = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        }];
    } else {
        panel.color = color;
    }
    panel.target = self;
    panel.action = @selector(changePreviewColor:);
    panel.continuous = YES;
    if (opening) [panel makeKeyAndOrderFront:nil];
}

- (void)changePreviewColor:(NSColorPanel *)sender {
    if (self.colorOwner.window.isVisible)
        [self.colorOwner setPreviewColor:sender.color forRole:self.editingColorRole];
}

- (void)resetZoom:(id)sender {
    [self.activeContentController resetZoom];
}

- (void)saveOpeningSettings:(NSMenuItem *)sender {
    [[self contentForViewMenu:sender.menu] saveOpeningSettings];
}

- (void)restoreOpeningSettings:(id)sender {
    [self.openingSettingsClass restoreOpeningSettings];
}

- (void)togglePreviewUnderline:(NSMenuItem *)sender {
    GAMainWindowController *controller = [self controllerForViewMenu:sender.menu];
    [controller setUnderlined:!controller.underlined];
}

- (void)togglePreviewStrikethrough:(NSMenuItem *)sender {
    GAMainWindowController *controller = [self controllerForViewMenu:sender.menu];
    [controller setStruckThrough:!controller.struckThrough];
}

- (void)togglePreviewOutline:(NSMenuItem *)sender {
    GAMainWindowController *controller = [self controllerForViewMenu:sender.menu];
    [controller setOutlined:!controller.outlined];
}

- (void)setBaseWritingDirection:(NSMenuItem *)sender {
    [[self controllerForViewMenu:sender.menu] setBaseWritingDirection:(NSWritingDirection)sender.tag];
}

- (void)setTypesettingLanguage:(NSMenuItem *)sender {
    [((GALoclLanguageMenu *)sender.menu).controller setTypesettingLanguageTag:sender.representedObject];
}

- (void)setTextAlignment:(NSMenuItem *)sender {
    [[self controllerForViewMenu:sender.menu] setTextAlignment:(NSTextAlignment)sender.tag];
}

- (void)changeFontFeature:(NSMenuItem *)sender {
    GAMainWindowController *controller = ((GAFontFeaturesMenu *)sender.menu).controller;
    NSDictionary *choice = sender.representedObject;
    [controller.fontFeatures chooseSelector:choice[@"selector"] inGroup:choice[@"group"]];
    [controller applyFontFeatureChoices];
}

- (void)addFeatureSelector:(NSDictionary *)selector group:(GAFontFeatureGroup *)group
                     title:(NSString *)title toMenu:(GAFontFeaturesMenu *)menu {
    NSMenuItem *item = GAAddMenuItem(menu, title, @selector(changeFontFeature:), @"", self);
    item.representedObject = @{@"group":group, @"selector":selector};
}

- (void)rebuildFontFeaturesMenu:(GAFontFeaturesMenu *)menu {
    menu.controller = [self controllerForViewMenu:menu];
    [menu removeAllItems];
    GAFontFeatures *features = menu.controller.fontFeatures;
    if (!features.groups.count) {
        GAAddDisabledMenuItem(menu, NSLocalizedString(@"No Typographic Features", @"Empty native feature catalogue"));
    } else {
        // Preserve the native catalogue order within radio groups and checkbox groups.
        NSMutableArray<GAFontFeatureGroup *> *grouped = [NSMutableArray array], *other = [NSMutableArray array];
        for (GAFontFeatureGroup *group in features.groups) {
            if (group.booleanChoice || (!group.exclusive && group.selectors.count == 1)) [other addObject:group];
            else if (group.exclusive) [grouped addObject:group];
        }
        for (GAFontFeatureGroup *group in features.groups)
            if (!group.exclusive && group.selectors.count > 1) [grouped addObject:group];
        for (GAFontFeatureGroup *group in grouped) {
            NSMenuItem *parent = [menu addItemWithTitle:group.name action:nil keyEquivalent:@""];
            GAFontFeaturesMenu *choices = [[GAFontFeaturesMenu alloc] initWithTitle:group.name];
            choices.controller = menu.controller;
            parent.submenu = choices;
            for (NSDictionary *selector in group.selectors)
                [self addFeatureSelector:selector group:group
                    title:selector[(__bridge NSString *)kCTFontFeatureSelectorNameKey] toMenu:choices];
        }
        if (other.count) {
            NSMenuItem *parent = [menu addItemWithTitle:NSLocalizedString(@"Other", @"Other native font features") action:nil keyEquivalent:@""];
            GAFontFeaturesMenu *choices = [[GAFontFeaturesMenu alloc] initWithTitle:parent.title];
            choices.controller = menu.controller;
            parent.submenu = choices;
            for (GAFontFeatureGroup *group in other) {
                NSDictionary *selector = group.selectors[group.booleanChoice ? 1 : 0];
                [self addFeatureSelector:selector group:group title:group.name toMenu:choices];
            }
        }
    }
}

- (void)toggleWritingDirection:(NSMenuItem *)sender {
    GAContentWindowController *owner = [self contentForViewMenu:sender.menu];
    GAMainWindowController *font = GAFontController(owner);
    if (font) [font setVerticalWriting:!font.verticalWriting];
    else [GAComparisonController(owner) toggleWritingDirection:sender];
}

#pragma mark - Menu validation

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL action = item.action;
    // Application-level commands do not require an open font window.
    if (action == @selector(showHelp:) || action == @selector(openFont:) || action == @selector(newBlankCollectionWindow:) ||
        action == @selector(openRecentFont:) || action == @selector(clearRecentFonts:)) return YES;
    if (action == @selector(restoreOpeningSettings:)) return self.openingSettingsClass != Nil;
    if (action == @selector(copyToFontBook:)) return self.fontCopyWindowController != nil;
    if (action == @selector(compareCurrentFont:))
        return self.activeMainWindowController.fontURL != nil;
    if (action == @selector(clearCollections:)) return YES;
    if (action == @selector(importCollections:)) return [item.representedObject count] > 0;
    if (action == @selector(openCollection:) || action == @selector(deleteCollection:)) return YES;
    if (action == @selector(saveCurrentCollection:))
        return [self comparisonForItem:item].canSaveCollection;
    GAContentWindowController *owner = [self contentForViewMenu:item.menu];
    GAMainWindowController *controller = GAFontController(owner);
    GAComparisonWindowController *comparison = GAComparisonController(owner);
    if (action == @selector(duplicateWindow:)) return owner.hasFonts;
    if (action == @selector(copyFontsForComparison:)) {
        item.title = comparison ? NSLocalizedString(@"Copy Fonts in Collection", @"Copy the fonts in the collection")
                                : NSLocalizedString(@"Copy Font", @"Copy one comparison font");
        return comparison ? comparison.canCopyFonts : controller.fontURL != nil;
    }
    if (comparison && action == @selector(toggleWritingDirection:)) {
        item.state = comparison.vertical ? NSControlStateValueOn : NSControlStateValueOff;
        return YES;
    }
    if (action == @selector(zoomIn:) || action == @selector(zoomOut:)) {
        CGFloat factor = action == @selector(zoomIn:) ? GAGlyphZoomStep : 1 / GAGlyphZoomStep;
        return comparison ? [comparison canZoomBy:factor]
                          : [controller canZoom:GAZoomPreview by:factor];
    }
    if (action == @selector(resetZoom:) || action == @selector(saveOpeningSettings:)) return owner != nil;
    if (action == @selector(toggleSidebar:)) {
        item.title = owner.isSidebarHidden
            ? NSLocalizedString(@"Show Sidebar", @"Show the glyph sidebar")
            : NSLocalizedString(@"Hide Sidebar", @"Hide the glyph sidebar");
        return owner != nil;
    }
    if (action == @selector(toggleGlyphNavigation:)) {
        item.state = controller.glyphNavigationEnabled ? NSControlStateValueOn : NSControlStateValueOff;
        return controller.fontURL != nil;
    }
    if (controller == nil) {
        return NO;
    }
    if (action == @selector(navigateBack:) || action == @selector(navigateForward:)) {
        NSResponder *responder = NSApp.keyWindow.firstResponder;
        NSString *key = item.keyEquivalent;
        unichar character = key.length == 1 ? [key characterAtIndex:0] : 0;
        BOOL arrowShortcut = character == NSLeftArrowFunctionKey || character == NSRightArrowFunctionKey;
        if (arrowShortcut && [responder isKindOfClass:NSTextView.class] &&
            [(NSTextView *)responder isFieldEditor]) return NO;
        return action == @selector(navigateBack:) ? controller.canNavigateBack : controller.canNavigateForward;
    }
    if (action == @selector(increaseLineHeight:) || action == @selector(decreaseLineHeight:))
        return [controller canZoom:GAZoomLeading by:action == @selector(increaseLineHeight:) ? GAGlyphZoomStep : 1 / GAGlyphZoomStep];
    if (action == @selector(zoomMetricsIn:) || action == @selector(zoomMetricsOut:))
        return [controller canZoom:GAZoomBoundingBox by:action == @selector(zoomMetricsIn:) ? GAGlyphZoomStep : 1 / GAGlyphZoomStep];
    if (action == @selector(switchViewMode:)) {
        item.state = controller.viewMode == (GAViewMode)item.tag
            ? NSControlStateValueOn : NSControlStateValueOff;
        return YES;
    }
    if (action == @selector(changeFontFeature:)) {
        GAMainWindowController *owner = ((GAFontFeaturesMenu *)item.menu).controller;
        NSDictionary *choice = item.representedObject;
        item.state = [owner.fontFeatures isSelectorSelected:choice[@"selector"] inGroup:choice[@"group"]]
            ? NSControlStateValueOn : NSControlStateValueOff;
        return GAViewModeSupportsTextLayout(owner.viewMode);
    }
    if (action == @selector(togglePreviewUnderline:) || action == @selector(togglePreviewStrikethrough:) ||
        action == @selector(togglePreviewOutline:)) {
        BOOL selected = action == @selector(togglePreviewUnderline:) ? controller.underlined
            : action == @selector(togglePreviewStrikethrough:) ? controller.struckThrough : controller.outlined;
        item.state = selected ? NSControlStateValueOn : NSControlStateValueOff;
        return GAViewModeSupportsTextLayout(controller.viewMode);
    }
    if (action == @selector(setBaseWritingDirection:)) {
        item.state = controller.baseWritingDirection == item.tag ? NSControlStateValueOn : NSControlStateValueOff;
        return controller.hasRightToLeftLanguages && GAViewModeSupportsTextLayout(controller.viewMode);
    }
    if (action == @selector(setTypesettingLanguage:)) {
        GAMainWindowController *owner = ((GALoclLanguageMenu *)item.menu).controller;
        NSString *tag = item.representedObject;
        item.state = [owner.typesettingLanguageTag isEqualToString:tag]
            ? NSControlStateValueOn : NSControlStateValueOff;
        return owner != nil && GAViewModeSupportsTextLayout(owner.viewMode) &&
            (!tag.length || GAIdentifierForOpenTypeLanguage(tag) != nil);
    }
    if (action == @selector(toggleShowMetrics:)) {
        if (item.menu == self.viewMenu) {
            item.title = controller.showsMetrics
                ? NSLocalizedString(@"Hide Bounding Box", @"Hide the bounding box")
                : NSLocalizedString(@"Show Bounding Box", @"Show the bounding box");
        } else {
            item.state = controller.showsMetrics ? NSControlStateValueOn : NSControlStateValueOff;
        }
        return GAViewModeSupportsMetrics(controller.viewMode);
    }
    if (action == @selector(setTextAlignment:)) {
        item.state = controller.textAlignment == (NSTextAlignment)item.tag
            ? NSControlStateValueOn : NSControlStateValueOff;
        item.title = [self alignmentTitle:item.tag vertical:controller.verticalWriting];
        if (@available(macOS 26.0, *))
            item.image = GATextAlignmentMenuItemImage(item, item.tag);
        return GAViewModeSupportsTextLayout(controller.viewMode);
    }
    if (action == @selector(toggleWritingDirection:)) {
        item.state = controller.verticalWriting
            ? NSControlStateValueOn : NSControlStateValueOff;
        return GAViewModeSupportsTextLayout(controller.viewMode);
    }
    return YES;
}

#pragma mark - File and application actions

- (void)copyToFontBook:(NSMenuItem *)sender {
    NSWindowController *owner = self.fontCopyWindowController;
    if (!owner) return;
    GAFontBookCopy *copy = [[GAFontBookCopy alloc] initWithDirectory:GAFontFolderURL(sender.tag)
                                                           allUsers:sender.tag == GAFontFolderAllUsers];
    if ([owner isKindOfClass:GAMainWindowController.class]) {
        GAMainWindowController *font = (id)owner;
        [copy addFile:font.fontFileURL reference:font.fontFileReference];
    } else {
        [(GAComparisonWindowController *)owner addFilesToCopy:copy];
    }
    [self.fontCopies setObject:copy forKey:owner.window];
    __weak NSWindow *window = owner.window;
    [copy beginForWindow:owner.window completion:^{
        if (window) [self.fontCopies removeObjectForKey:window];
    }];
}

- (void)showHelp:(id)sender {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Glyph Atlas";
    NSArray<NSString *> *paragraphs = @[
        NSLocalizedString(@"Help.01", @"Usage paragraph 1"),
        NSLocalizedString(@"Help.02", @"Usage paragraph 2"),
        NSLocalizedString(@"Help.03", @"Usage paragraph 3"),
        NSLocalizedString(@"Help.04", @"Usage paragraph 4"),
        NSLocalizedString(@"Help.04a", @"Related glyphs when the sidebar is hidden"),
        NSLocalizedString(@"Help.05", @"Usage paragraph 5"),
        NSLocalizedString(@"Help.06", @"Usage paragraph 6"),
        NSLocalizedString(@"Help.07", @"Unicode character name and encoded characters"),
        NSLocalizedString(@"Help.08", @"Usage paragraph 8"),
        NSLocalizedString(@"Help.09", @"Navigation"),
        NSLocalizedString(@"Help.10", @"Usage paragraph 10"),
        NSLocalizedString(@"Help.11", @"Usage paragraph 11"),
        NSLocalizedString(@"Help.12", @"Usage paragraph 12"),
        NSLocalizedString(@"Help.13", @"Usage paragraph 13"),
        NSLocalizedString(@"Help.14", @"Usage paragraph 14"),
        NSLocalizedString(@"Help.15", @"Usage paragraph 15")
    ];
    alert.informativeText = [@"• " stringByAppendingString:[paragraphs componentsJoinedByString:@"\n• "]];
    [alert addButtonWithTitle:NSLocalizedString(@"OK", @"OK")];

    NSWindow *window = NSApp.keyWindow ?: self.windowControllers.lastObject.window;
    if (window != nil) {
        [alert beginSheetModalForWindow:window completionHandler:nil];
    } else {
        [alert runModal];
    }
}

@end
