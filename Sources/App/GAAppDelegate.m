#import "GAAppDelegate.h"
#import "CollectionWindow/GACollectionWindowController.h"
#import "GAFontBookCopy.h"
#import "GAFontBookCollections.h"
#import "SharedUI/GAFontDropWindow.h"
#import "FontWindow/GAFontWindowController.h"
#import "Font/GAFontResource.h"
#import "Font/GAFontFeatures.h"
#import "SharedUI/GAAppKit.h"
#import "SharedUI/GAInput.h"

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

/// The parent item takes its title from the submenu.
static NSMenuItem *GAAddSubmenu(NSMenu *menu, NSMenu *submenu) {
    NSMenuItem *item = [menu addItemWithTitle:submenu.title action:nil keyEquivalent:@""];
    item.submenu = submenu;
    return item;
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

// Let AppKit resolve Shift while tracking the menu. The key may already
// be up when the action runs. Both choices share the title and checkmark.
static void GAAddShiftAlternate(NSMenuItem *item) {
    NSMenuItem *alternate = [item copy];
    alternate.keyEquivalentModifierMask = NSEventModifierFlagShift;
    alternate.alternate = YES;
    [item.menu addItem:alternate];
}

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
@property (nonatomic, weak) GAContentWindowController *controller;
@property (nonatomic, readonly) BOOL paletteMenu;
@property (nonatomic, readonly) BOOL deleting;
@property (nonatomic, readonly) BOOL canApply;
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

- (BOOL)canApply {
    return self.paletteMenu ? self.controller.hasFonts : self.controller.canAcceptInputText;
}

- (NSMenuItem *)addSavedItemWithTitle:(NSString *)title value:(id)value target:(id)target {
    SEL action = self.deleting ? @selector(deleteSavedItem:)
        : (self.paletteMenu ? @selector(applyPalette:) : @selector(useSavedText:));
    NSMenuItem *item = GAAddMenuItem(self, title, action, @"", target);
    item.representedObject = value;
    item.enabled = self.deleting || self.canApply;
    return item;
}
@end

@implementation GAContextViewMenu
@end

/// Menus rebuilt for one window; each subclass marks its menuNeedsUpdate: role.
@interface GAControllerMenu : NSMenu
@property (nonatomic, weak) GAFontWindowController *controller;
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

@interface GACollectionMenu : NSMenu
@property (nonatomic) BOOL deleting;
@property (nonatomic) BOOL importing;
@property (nonatomic, weak) GACollectionWindowController *owner;
@end
@implementation GACollectionMenu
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
                @"openFont:": @"arrow.up.forward",
                @"openCollectionWithCurrentFont:": @"character.square",
                @"newCollection:": @"rectangle.stack.badge.plus",
                @"chooseFonts:": @"plus",
                @"saveCurrentCollection:": @"square.and.arrow.down",
                @"ImportAllCollections": @"square.and.arrow.down",
                @"RenameCollection": @"pencil",
                @"DuplicateCollection": @"plus.square.on.square",
                @"DeleteCollection": @"trash",
                @"clearCollections:": @"trash",
                @"RemoveFromCollection": @"minus.circle",
                @"copyClickedSample:": @"doc.on.doc",
                @"pasteFonts:": @"doc.on.clipboard",
                @"pasteWithoutLineBreaks:": @"doc.on.clipboard",
                @"copyFonts:": @"doc.on.doc",
                @"duplicateWindow:": @"plus.square.on.square",
                @"pinSample:": @"pin",
                @"UnpinCollectionFont": @"pin.slash",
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
                @"saveOpeningSettings:": @"square.and.arrow.down",
                @"restoreOpeningSettings:": @"arrow.counterclockwise",
            };
        });
        NSMenu *submenu = item.submenu;
        // Preserve AppKit's automatic images and the existing view/palette images.
        if (!item.image) {
            NSString *symbol = item.identifier ? symbols[item.identifier] : nil;
            if (!symbol && item.action) symbol = symbols[NSStringFromSelector(item.action)];
            if ([submenu isKindOfClass:GASavedItemsMenu.class]) {
                GASavedItemsMenu *saved = (GASavedItemsMenu *)submenu;
                symbol = saved.deleting ? @"trash" : (saved.paletteMenu ? @"paintpalette" : @"text.book.closed");
            } else if ([submenu isKindOfClass:GACollectionMenu.class]) {
                GACollectionMenu *collections = (GACollectionMenu *)submenu;
                symbol = collections.deleting ? @"trash"
                    : (collections.importing ? @"character.book.closed" : @"rectangle.stack");
            } else if (item.action == @selector(choosePreviewColor:)) {
                switch ((GAPreviewColorRole)item.tag) {
                    case GAPreviewColorGlyph: symbol = @"character"; break;
                    case GAPreviewColorBoundingBox: symbol = @"square.dashed"; break;
                    case GAPreviewColorBackground: symbol = @"rectangle.fill"; break;
                }
            } else if (item.action == @selector(togglePreviewDecoration:)) {
                switch (item.tag) {
                    case GATextDecorationUnderline: symbol = @"underline"; break;
                    case GATextDecorationStrikethrough: symbol = @"strikethrough"; break;
                    case GATextDecorationOutline: symbol = @"circle.circle"; break;
                }
            } else if (item.action == @selector(setBaseWritingDirection:)) {
                symbol = item.tag == NSWritingDirectionLeftToRight ? @"arrow.right"
                    : item.tag == NSWritingDirectionRightToLeft ? @"arrow.left" : @"arrow.left.arrow.right";
            }
            if (symbol) item.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:item.title];
        }
        for (NSMenuItem *child in submenu.itemArray) GAApplyMenuItemImage(child);
    }
}

static void GAApplyMenuItemImages(NSMenu *menu) {
    for (NSMenuItem *item in menu.itemArray) GAApplyMenuItemImage(item);
}

static NSString *const GAFontCollectionsKey = @"GAFontCollections";
static NSString *const GAFontCollectionOrderKey = @"GAFontCollectionOrder";

// Sidebars only need counts in display order. Build them once per change.
static NSArray<NSNumber *> *GACollectionCounts(NSArray<NSString *> *names, NSDictionary *snapshots) {
    NSMutableArray *counts = [NSMutableArray arrayWithCapacity:names.count];
    for (NSString *name in names) [counts addObject:@([snapshots[name][@"fonts"] count])];
    return counts.copy;
}

@interface GAAppDelegate () <NSMenuDelegate>
@property (nonatomic) NSMutableSet<GACollectionWindowController *> *collectionWindows;
@property (nonatomic) NSHashTable<GAFontCollection *> *liveCollections;
@property (nonatomic) NSMutableSet<GAFontCollection *> *editedCollections;
@property (nonatomic) NSUndoManager *windowlessHistory;
@property (nonatomic) NSMapTable<NSWindow *, GAFontBookCopy *> *fontCopies;
@property (nonatomic, weak) GACollectionWindowController *panelDestination;
@property (nonatomic) dispatch_queue_t fontOpenQueue;
@property (nonatomic) dispatch_queue_t importQueue;
@property (nonatomic) NSUInteger pendingWindowOpens;
@property (nonatomic) NSMutableArray<GAFontWindowController *> *fontWindows;
@property (nonatomic) NSMutableArray<NSURL *> *pendingFontURLs;
@property (nonatomic, nullable) NSOpenPanel *openPanel;
@property (nonatomic, nullable) NSURL *pendingOpenPanelDirectory;
@property (nonatomic, nullable) NSValue *pendingOpenPanelFrame;
@property (nonatomic, nullable) NSMenu *recentMenu;
@property (nonatomic) NSMenu *editMenu;
@property (nonatomic) NSMenu *viewMenu;
@property (nonatomic) NSMenuItem *savedTextItem;
@property (nonatomic) NSMenuItem *deleteSavedTextItem;
@property (nonatomic) NSMenuItem *colorsItem;
@property (nonatomic) NSMenuItem *deletePalettesItem;
@property (nonatomic, weak, nullable) NSMenu *trackedSavedItemsRootMenu;
@property (nonatomic) NSUserDefaults *preferences;
@property (nonatomic, weak) GAContentWindowController *colorOwner;
@property (nonatomic) GAPreviewColorRole editingColorRole;
@property (nonatomic) BOOL launched;
@property (nonatomic) BOOL handlingOpenFiles;
@end

@implementation GAAppDelegate

- (void)applicationWillFinishLaunching:(NSNotification *)notification {
    self.preferences = NSUserDefaults.standardUserDefaults;
    self.collectionWindows = [NSMutableSet set];
    self.liveCollections = NSHashTable.weakObjectsHashTable;
    self.fontCopies = [NSMapTable weakToStrongObjectsMapTable];
    self.fontOpenQueue = dispatch_queue_create("com.zonz.GlyphAtlas.open", DISPATCH_QUEUE_SERIAL);
    self.fontWindows = [NSMutableArray array];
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
        [self readURLs:urls addingTo:nil at:nil onScreen:nil];
        return;
    }

    [self openFont:nil];
}

- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app {
    return NO;
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    if (!flag && !self.handlingOpenFiles && self.fontWindows.count == 0 && !self.collectionWindows.count && !self.pendingWindowOpens) {
        [self openFont:nil];
    }
    return YES;
}

- (void)application:(NSApplication *)application openFiles:(NSArray<NSString *> *)filenames {
    if (filenames.count == 0) {
        [application replyToOpenOrPrint:NSApplicationDelegateReplyFailure];
        return;
    }
    NSMutableArray *urls = [NSMutableArray arrayWithCapacity:filenames.count];
    for (NSString *filename in filenames) [urls addObject:[NSURL fileURLWithPath:filename]];
    if (!self.launched) {
        [self.pendingFontURLs addObjectsFromArray:urls];
    } else {
        self.handlingOpenFiles = YES;
        [self acceptPanelURLs:urls];
        self.handlingOpenFiles = NO;
    }
    [application replyToOpenOrPrint:NSApplicationDelegateReplySuccess];
}

#pragma mark - Opening files

static NSString *GACollectionSourceName(NSURL *source, NSArray<GAFontChoice *> *choices) {
    NSString *family = choices.firstObject.resource.familyName;
    for (GAFontChoice *choice in choices)
        if (![family isEqualToString:choice.resource.familyName]) return source.lastPathComponent;
    return family.length ? family : source.lastPathComponent;
}

static NSAlert *GAFontBatchAlert(GAFontBatch *batch, NSURL *source, GAFontCollection *collection,
                                 BOOL reuseWindow, NSUInteger loadedMemberCount) {
    if (batch.failure == GAFontBatchSingleFileFailure) return GAFontOpenAlert(source);
    NSAlert *alert = [NSAlert new];
    if (batch.failure == GAFontBatchEmptyFolder) {
        alert.messageText = NSLocalizedString(@"No Supported Fonts in Folder", @"Folder scanned successfully");
        if (source) alert.informativeText = source.lastPathComponent;
    } else if (batch.choices.count) {
        alert.messageText = NSLocalizedString(@"Cannot Open Some Fonts", @"Partial font load");
        // A live collection can retain cached faces or change while the batch is reading.
        if (collection && loadedMemberCount == batch.choices.count) {
            alert.informativeText = [NSString localizedStringWithFormat:
                NSLocalizedString(@"Loaded %lu of %lu items.", @"Loaded and saved collection counts"),
                (unsigned long)batch.choices.count, (unsigned long)batch.referenceCount];
        }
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

- (void)readURLs:(NSArray<NSURL *> *)urls addingTo:(GACollectionWindowController *)target
              at:(GACollectionInsertion *)insertion onScreen:(NSScreen *)screen {
    [self readURLs:urls savedCollection:nil addingTo:target at:insertion
          onScreen:screen colors:nil fromPanelButton:NO];
}

- (void)readURLs:(NSArray<NSURL *> *)urls savedCollection:(GAFontCollection *)collection
        addingTo:(GACollectionWindowController *)target at:(GACollectionInsertion *)insertion
        onScreen:(NSScreen *)screen colors:(GAPreviewColorRepresentation *)colors fromPanelButton:(BOOL)fromPanelButton {
    BOOL reuseWindow = target != nil;
    // Keep the reader independent of windows and of renames on the main thread.
    NSUInteger deletionCount = collection.deletionCount;
    GACollectionReferenceReader references = collection.referenceReader;
    __weak GACollectionWindowController *weakTarget = target;
    GAFontBatch *(^read)(NSProgress *) = ^GAFontBatch *(NSProgress *progress) {
        if (!references) return [GAFontBatch readURLs:urls progress:progress];
        NSArray *fonts = references(progress);
        return fonts ? [GAFontBatch restoreReferences:fonts progress:progress] : nil;
    };
    void (^finish)(GAFontBatch *) = ^(GAFontBatch *batch) {
        GACollectionWindowController *destination = weakTarget;
        if (collection.deleted || collection.deletionCount != deletionCount) return;
        if (reuseWindow && ![self.collectionWindows containsObject:destination]) return;
        BOOL emptyFolder = fromPanelButton && batch.failure == GAFontBatchEmptyFolder;
        if (batch.choices.count || collection.empty || emptyFolder) {
            // A folder can yield a single face and open a regular font window.
            // Record only a directly requested file, regardless of the destination.
            GAFontChoice *first = batch.choices.firstObject;
            BOOL singleFile = [first.url.path isEqual:batch.sourceURL.path];
            if (!reuseWindow) {
                // The source display may have disconnected during the read.
                NSScreen *display = screen && ![NSScreen.screens containsObject:screen] ? NSScreen.mainScreen : screen;
                if (batch.compare || fromPanelButton) {
                    NSMutableDictionary *settings = [NSMutableDictionary dictionary];
                    if (collection) settings[@"savedCollection"] = collection;
                    else if (first && batch.sourceURL)
                        settings[@"sourceName"] = GACollectionSourceName(batch.sourceURL, batch.choices);
                    if (fromPanelButton) settings[@"fromPanelButton"] = @YES;
                    destination = [self openCollectionWithChoices:batch.choices settings:settings colors:colors onScreen:display];
                } else {
                    [self openChoice:first text:nil hit:nil colors:nil onScreen:display recordRecent:singleFile];
                }
            }
            if (destination && singleFile) [self noteRecentFontURL:first.trackedURL];
        }
        if (batch.failure == GAFontBatchNoFailure || emptyFolder) return;
        NSAlert *alert = GAFontBatchAlert(batch, urls.count == 1 ? urls.firstObject : nil, collection,
                                          reuseWindow, destination.loadedMemberCount);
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

#pragma mark - Windows

- (GACollectionWindowController *)openCollectionWithChoices:(NSArray<GAFontChoice *> *)choices
                                                   settings:(NSDictionary *)settings colors:(GAPreviewColorRepresentation *)colors
                                                   onScreen:(NSScreen *)screen {
    GACollectionMenu *menu = [GACollectionMenu new];
    GACollectionWindowController *controller = [[GACollectionWindowController alloc]
        initWithChoices:choices settings:settings colors:colors menu:menu onScreen:screen];
    return [self showCollectionWindow:controller menu:menu];
}

- (GACollectionWindowController *)showCollectionWindow:(GACollectionWindowController *)controller
                                                  menu:(GACollectionMenu *)menu {
    menu.delegate = self;
    menu.owner = controller;
    [self.collectionWindows addObject:controller];
    __weak typeof(self) weakSelf = self;
    __weak GACollectionWindowController *weakController = controller;
    controller.sidebar.collectionNamed = ^GAFontCollection *(NSString *name) {
        return [weakSelf liveCollectionNamed:name snapshot:nil];
    };
    controller.sidebar.renameCollection = ^(NSString *name, NSString *newName) {
        [weakSelf renameCollection:name to:newName];
    };
    controller.sidebar.performAction = ^(GACollectionAction action, NSString *name) {
        [weakSelf performCollectionAction:action named:name inCollectionWindow:weakController];
    };
    NSDictionary *snapshots = self.collectionSnapshots;
    NSArray *names = [self orderedCollectionNames:snapshots];
    [controller reloadCollectionNames:names counts:GACollectionCounts(names, snapshots)];
    controller.addFonts = ^(NSArray<NSURL *> *urls, GACollectionInsertion *insertion) {
        if (urls.count) [weakSelf readURLs:urls addingTo:weakController at:insertion onScreen:nil];
        else [weakSelf showFontOpenPanelAddingTo:weakController directory:nil restoringFrame:nil];
    };
    controller.openChoice = ^(GAFontChoice *choice, NSString *text, GAGlyphLayoutRun *hit) {
        [weakSelf openChoice:choice text:text hit:hit colors:weakController.previewColors.representation
                    onScreen:weakController.window.screen recordRecent:YES];
    };
    [self presentWindowOf:controller];
    return controller;
}

- (void)presentWindowOf:(NSWindowController *)controller {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowWillClose:)
        name:NSWindowWillCloseNotification object:controller.window];
    [controller showWindow:nil];
}

- (void)openChoice:(GAFontChoice *)choice text:(NSString *)text hit:(GAGlyphLayoutRun *)hit
            colors:(GAPreviewColorRepresentation *)colors onScreen:(NSScreen *)screen recordRecent:(BOOL)recordRecent {
    GAFontWindowController *controller = [[GAFontWindowController alloc] initWithFontName:choice.resource.name colors:colors];
    if (recordRecent) {
        __weak typeof(self) weakSelf = self;
        controller.onFontLoaded = ^{ [weakSelf noteRecentFontURL:choice.trackedURL]; };
    }
    [self showFontWindow:controller onScreen:screen duplicating:nil];
    [controller loadChoice:choice collectionText:text hit:hit];
}

- (void)showFontWindow:(GAFontWindowController *)controller onScreen:(NSScreen *)screen duplicating:(NSWindow *)sourceWindow {
    [self.fontWindows addObject:controller];
    __weak typeof(self) weakSelf = self;
    __weak GAFontWindowController *weakController = controller;
    GAFontDropWindow *window = (GAFontDropWindow *)controller.window;
    window.onFontDrop = ^(NSArray<NSURL *> *urls) {
        GAFontWindowController *source = weakController;
        if (source) [weakSelf readURLs:urls addingTo:nil at:nil onScreen:source.window.screen];
    };

    [window placeOnScreen:screen duplicating:sourceWindow];
    [self presentWindowOf:controller];
}

- (void)windowWillClose:(NSNotification *)notification {
    NSWindow *window = notification.object;
    [[self.fontCopies objectForKey:window] cancel];
    [self.fontCopies removeObjectForKey:window];
    [NSNotificationCenter.defaultCenter removeObserver:self name:NSWindowWillCloseNotification object:window];
    GACollectionWindowController *collectionWindow = GACollectionController(window.windowController);
    if (!collectionWindow) {
        [self.fontWindows removeObject:window.windowController];
        return;
    }
    if (self.panelDestination == collectionWindow) [self dismissOpenPanel];
    [self.collectionWindows removeObject:collectionWindow];
    if (!self.collectionWindows.count) self.editedCollections = nil;
}

- (void)duplicateWindow:(NSMenuItem *)sender {
    __weak typeof(self) weakSelf = self;
    [self.activeContentController afterSidebarTransition:^(GAContentWindowController *owner) {
        [weakSelf duplicateContentWindow:owner];
    }];
}

- (void)duplicateContentWindow:(GAContentWindowController *)owner {
    if (!owner.hasFonts) return;
    GAFontWindowController *font = GAFontController(owner);
    if (font) {
        GAFontWindowController *copy = [[GAFontWindowController alloc] initDuplicating:font];
        if (copy) [self showFontWindow:copy onScreen:font.window.screen duplicating:font.window];
        return;
    }
    GACollectionWindowController *source = GACollectionController(owner);
    GACollectionMenu *menu = [GACollectionMenu new];
    NSSet *names = [self occupiedCollectionNames:self.collectionSnapshots except:nil];
    GACollectionWindowController *copy = [[GACollectionWindowController alloc] initDuplicating:source
                                                                                         menu:menu avoidingNames:names];
    [self showCollectionWindow:copy menu:menu];
}

#pragma mark - Open panel

- (void)openFont:(id)sender {
    [self showFontOpenPanelAddingTo:nil directory:nil restoringFrame:nil];
}

- (void)newWindow:(id)sender {
    // Only a focused Open or Add panel changes the meaning of Command-N.
    if (!self.openPanel.isKeyWindow) {
        [self openFont:sender];
        return;
    }
    NSScreen *screen = self.openPanel.screen;
    [self dismissOpenPanel];
    [self createCollectionOnScreen:screen];
}

- (void)dismissOpenPanel {
    // A pending folder shortcut must not reopen a panel we no longer need.
    self.pendingOpenPanelDirectory = nil;
    [self.openPanel cancel:nil];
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
        [self readURLs:urls savedCollection:nil addingTo:nil at:nil onScreen:screen colors:nil fromPanelButton:YES];
    [self dismissOpenPanel];
    if (!urls.count) [self openCollectionWithChoices:@[] settings:nil colors:nil onScreen:screen];
}

// App Exposé and the File menu can supply the selection instead of the panel.
- (void)acceptPanelURLs:(NSArray<NSURL *> *)urls {
    GACollectionWindowController *destination = self.panelDestination;
    NSScreen *screen = self.openPanel.screen;
    [self dismissOpenPanel];
    [self readURLs:urls addingTo:destination at:nil onScreen:screen];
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
    [row setViews:buttons inGravity:NSStackViewGravityLeading];
    if (!adding) {
        NSButton *create = [NSButton buttonWithTitle:NSLocalizedString(@"Open Collection Window", @"Open panel button")
            target:self action:@selector(openCollectionWindow:)];
        [row addView:create inGravity:NSStackViewGravityTrailing];
    }
    NSView *accessory = [[NSView alloc] initWithFrame:NSZeroRect];
    accessory.autoresizingMask = NSViewWidthSizable;
    row.translatesAutoresizingMaskIntoConstraints = NO;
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

- (void)showFontOpenPanelAddingTo:(GACollectionWindowController *)destination
                       directory:(NSURL *)directory restoringFrame:(NSValue *)frame {
    BOOL adding = destination != nil;
    BOOL modeChanged = adding != (self.panelDestination != nil);
    self.panelDestination = destination;
    NSOpenPanel *panel = self.openPanel ?: [NSOpenPanel openPanel];
    panel.prompt = adding ? NSLocalizedString(@"Add", @"Add selected fonts to a collection")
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
    __block id positionObserver;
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
        GACollectionWindowController *destination = self.panelDestination;
        self.panelDestination = nil;
        if (result == NSModalResponseOK)
            [self readURLs:[panel.URLs copy] addingTo:destination at:nil onScreen:panel.screen];
    }];
}

- (void)selectFontFolder:(NSButton *)sender {
    self.pendingOpenPanelDirectory = GAFontFolderURL(sender.tag);
    self.pendingOpenPanelFrame = [NSValue valueWithRect:self.openPanel.frame];
    [self.openPanel cancel:nil];
}

#pragma mark - Recent files

// Inspect the target, but keep the opened link for both the menu and macOS.
static BOOL GAIsRecentFontURL(NSURL *url) {
    return url && GAFontURLIsFont(url.URLByResolvingSymlinksInPath);
}

- (void)noteRecentFontURL:(NSURL *)url {
    if (!GAIsRecentFontURL(url)) return;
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
        if (GAIsRecentFontURL(url)) [urls addObject:url];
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
        GAAddMenuItem(menu, url.lastPathComponent, @selector(openRecentFont:), @"", self).representedObject = url;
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

#pragma mark - Collection storage

- (NSDictionary<NSString *, NSDictionary *> *)collectionSnapshots {
    return [self.preferences dictionaryForKey:GAFontCollectionsKey] ?: @{};
}

- (NSMutableArray<NSString *> *)orderedCollectionNames:(NSDictionary *)snapshots {
    NSMutableArray *names = [NSMutableArray array];
    for (NSString *name in [self.preferences arrayForKey:GAFontCollectionOrderKey])
        if (snapshots[name]) [names addObject:name];
    return names;
}

- (void)storeCollections:(NSDictionary *)collections order:(NSArray<NSString *> *)order {
    if (!order) order = [self orderedCollectionNames:collections];
    for (GAFontCollection *collection in self.liveCollections.allObjects) {
        if (!collection.deleted && !collections[collection.name]) [collection detach];
        if (collection.deleted || !collection.hasMemberHistory)
            [self.editedCollections removeObject:collection];
    }
    [self.preferences setObject:collections forKey:GAFontCollectionsKey];
    [self.preferences setObject:order forKey:GAFontCollectionOrderKey];
    if (!self.collectionWindows.count) return;
    NSArray *names = order.copy;
    NSArray *counts = GACollectionCounts(names, collections);
    for (GACollectionWindowController *window in self.collectionWindows)
        [window reloadCollectionNames:names counts:counts];
}

- (NSMutableSet<NSString *> *)occupiedCollectionNames:(NSDictionary *)snapshots except:(GACollectionWindowController *)owner {
    NSMutableSet *names = [NSMutableSet setWithArray:snapshots.allKeys];
    for (GACollectionWindowController *controller in self.collectionWindows)
        if (controller != owner) [names addObject:controller.window.title];
    return names;
}

// Only advance a numeric suffix that we generated. A literal name such as
// "Studio 54" must remain intact, even when another collection already uses it.
static NSString *GAAvailableCollectionName(NSString *name, NSMutableDictionary *value, NSSet *names) {
    if (![names containsObject:name]) return name;
    BOOL numbered = [value[@"numberedTitle"] boolValue];
    value[@"numberedTitle"] = @YES;
    return [GACollectionWindowController nextTitle:name numbered:numbered avoidingNames:names];
}

// A new entry always goes first. Only a first save can reuse its own window title.
- (NSString *)insertCollection:(NSMutableDictionary *)value named:(NSString *)name
                          into:(NSDictionary *)snapshots excludingWindow:(GACollectionWindowController *)owner {
    name = GAAvailableCollectionName(name, value, [self occupiedCollectionNames:snapshots except:owner]);
    NSMutableDictionary *collections = snapshots.mutableCopy;
    NSMutableArray *order = [self orderedCollectionNames:snapshots];
    collections[name] = value;
    [order insertObject:name atIndex:0];
    [self storeCollections:collections order:order];
    return name;
}

#pragma mark - Live collections and history

// All users of a collection share its identity, including outstanding reads.
// A deleted identity stays out of lookup until its own deletion is undone.
- (GAFontCollection *)liveCollectionNamed:(NSString *)name {
    for (GAFontCollection *collection in self.liveCollections)
        if (!collection.deleted && [collection.name isEqual:name]) return collection;
    return nil;
}

- (NSArray<NSDictionary *> *)currentFontsForName:(NSString *)name snapshot:(NSDictionary *)snapshot {
    GACollectionReferenceReader references = [self liveCollectionNamed:name].referenceReader;
    return references ? references(nil) : snapshot[@"fonts"];
}

- (GAFontCollection *)liveCollectionNamed:(NSString *)name snapshot:(NSDictionary *)snapshot {
    GAFontCollection *live = [self liveCollectionNamed:name];
    if (live) return live;
    if (!snapshot) snapshot = self.collectionSnapshots[name];
    if (!snapshot) return nil;
    GAFontCollection *collection = [[GAFontCollection alloc] initWithName:name snapshot:snapshot];
    [self registerCollection:collection];
    return collection;
}

// A -> B -> A must retain A's edits even if nobody else is viewing A. Keep
// only undoable collections alive, and only for this collection-window session.
- (void)keepHistoryForCollection:(GAFontCollection *)collection {
    if (!collection.hasMemberHistory) return;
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
            [app storeCollections:collections order:nil];
    };
    [self.liveCollections addObject:collection];
}

#pragma mark - Collection menu

static void GAAddCollectionCommand(NSMenu *menu, GACollectionCommand command) {
    NSString *key = command.action == @selector(saveCurrentCollection:) ? @"s" : @"";
    GAAddMenuItem(menu, command.title, command.action, key, command.target);
}

- (void)addDuplicateCollectionItemToMenu:(GACollectionMenu *)menu {
    NSMenuItem *item = GAAddMenuItem(menu, NSLocalizedString(@"Duplicate Collection", @"Duplicate this collection"),
        @selector(duplicateCurrentCollection:), @"s", self);
    item.identifier = @"DuplicateCollection";
    item.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    // Only the menu bar pairs Duplicate with Save as a Shift alternate.
    item.alternate = !menu.owner;
}

- (void)populateCollectionMenu:(GACollectionMenu *)menu {
    [menu removeAllItems];
    if (menu.importing) {
        NSArray *collections = GAFontBookCollections.collectionNames;
        for (NSString *name in collections)
            GAAddMenuItem(menu, name, @selector(importCollections:), @"", self).representedObject = @[name];
        if (collections.count) [menu addItem:NSMenuItem.separatorItem];
        NSMenuItem *all = GAAddMenuItem(menu, NSLocalizedString(@"Import All", @"Import all Font Book collections"),
            @selector(importCollections:), @"", self);
        all.identifier = @"ImportAllCollections";
        all.representedObject = collections;
        return;
    }
    GACollectionWindowController *owner = menu.owner ?: self.activeCollectionWindow;
    // Only the toolbar plus menu has a window owner.
    if (menu.owner) {
        BOOL sidebar = !owner.sidebarHidden;
        GAAddCollectionCommand(menu, sidebar ? owner.createCollectionCommand : owner.addFontsCommand);
        GAAddCollectionCommand(menu, sidebar ? owner.addFontsCommand : owner.createCollectionCommand);
        [menu addItem:NSMenuItem.separatorItem];
        if (owner.savedCollection) [self addDuplicateCollectionItemToMenu:menu];
        else GAAddCollectionCommand(menu, owner.saveCollectionCommand);
        GACollectionMenu *submenu = [[GACollectionMenu alloc]
            initWithTitle:NSLocalizedString(@"Import from Font Book", @"Import Font Book collections")];
        submenu.importing = YES;
        submenu.delegate = self;
        submenu.owner = owner;
        GAAddSubmenu(menu, submenu);
        if (sidebar) return;
    } else if (!menu.deleting) {
        if (owner) {
            GACollectionCommand save = owner.saveCollectionCommand;
            GAAddCollectionCommand(menu, save);
            if (owner.savedCollection) [self addDuplicateCollectionItemToMenu:menu];
            else [self addCommandAlternateWithTitle:save.title action:save.action
                keyEquivalent:@"s" modifier:NSEventModifierFlagShift toMenu:menu];
        } else if (self.activeFontWindow) {
            NSMenuItem *current = GAAddMenuItem(menu, NSLocalizedString(@"Current Font", @"Open the current font in a collection window"),
                @selector(openCollectionWithCurrentFont:), @"n", self);
            current.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
        }
    }
    NSArray *names = [self orderedCollectionNames:self.collectionSnapshots];
    if (!names.count) {
        if (!menu.numberOfItems) GAAddDisabledMenuItem(menu, NSLocalizedString(@"No Saved Collections", @"No saved collections"));
        return;
    }
    if (menu.deleting) GAAddMenuItem(menu, NSLocalizedString(@"Clear All Collections", @"Delete all collections"),
        @selector(clearCollections:), @"", self);
    if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
    NSString *source = menu.deleting ? nil : owner.savedCollection.name;
    for (NSString *name in names) {
        SEL action = menu.deleting ? @selector(deleteCollection:) : @selector(openCollection:);
        NSMenuItem *item = GAAddMenuItem(menu, name, action, @"", self);
        item.representedObject = name;
        if ([source isEqualToString:name]) item.state = NSControlStateValueOn;
        if (owner && !menu.deleting) GAAddShiftAlternate(item);
    }
}

- (void)openCollectionWithCurrentFont:(id)sender {
    [self openCollectionFromFontWindow:self.activeFontWindow addingFonts:@[]];
}

- (void)openCollectionFromFontWindow:(GAFontWindowController *)source addingFonts:(NSArray<GAFontChoice *> *)fonts {
    GAFontChoice *choice = [source currentFontChoice];
    if (!choice) return;
    [self openCollectionWithChoices:[@[choice] arrayByAddingObjectsFromArray:fonts]
                           settings:@{@"text":source.inputText ?: @"", @"fromCurrentFont":@YES}
                             colors:source.previewColors.representation onScreen:source.window.screen];
}

- (GACollectionWindowController *)collectionWindowForItem:(id)sender {
    // The sidebar button and its menu items share the same window-owned menu.
    GACollectionMenu *menu = (id)[sender menu];
    if ([menu isKindOfClass:GACollectionMenu.class] && menu.owner) return menu.owner;
    return self.activeCollectionWindow;
}

#pragma mark - Collection actions

- (void)saveCurrentCollection:(id)sender {
    GACollectionWindowController *owner = [self collectionWindowForItem:sender];
    BOOL naming = owner.sidebar.namingNewCollection;
    if (!owner.canSaveCollection || ![owner.sidebar commitRenamingForSave] || naming) return;
    if (owner.savedCollection) {
        [owner savePreview];
        return;
    }
    // End existing edits at command time. A later sidebar animation must not end a new one.
    if (!GAEndInputEditingOutsideWindow(owner.window)) return;
    __weak GACollectionWindowController *weakOwner = owner;
    [owner beginSavingWithName:owner.window.title completion:^(NSString *name) {
        GACollectionWindowController *window = weakOwner;
        if (![self.collectionWindows containsObject:window]) return;
        NSDictionary *snapshots = self.collectionSnapshots;
        NSMutableDictionary *value = [window snapshotForName:name];
        NSString *title = [self insertCollection:value named:name into:snapshots excludingWindow:window];
        [self registerCollection:[window nameTemporaryCollection:title snapshot:value]];
    }];
}

- (GACollectionWindowController *)collectionWindowForDuplication:(id)sender {
    GACollectionWindowController *owner = [self collectionWindowForItem:sender];
    return owner.savedCollection && owner.canSaveCollection ? owner : nil;
}

- (void)duplicateCurrentCollection:(id)sender {
    GACollectionWindowController *owner = [self collectionWindowForDuplication:sender];
    if (![owner.sidebar commitRenamingForSave]) return;
    [self performCollectionAction:GACollectionDuplicate named:owner.savedCollection.name inCollectionWindow:owner];
}

- (void)newCollection:(id)sender {
    GACollectionWindowController *owner = [self collectionWindowForItem:sender];
    if (!owner) return;
    if (owner.sidebarHidden) [self createCollectionOnScreen:owner.window.screen];
    else [self createCollectionInWindow:owner];
}

- (void)createCollectionOnScreen:(NSScreen *)screen {
    GACollectionWindowController *owner = [self openCollectionWithChoices:@[] settings:nil colors:nil onScreen:screen];
    [self createCollectionInWindow:owner];
}

- (void)createCollectionInWindow:(GACollectionWindowController *)owner {
    if (!GAEndInputEditingOutsideWindow(owner.window) || ![owner.window makeFirstResponder:owner.sidebar.tableView]) return;
    NSString *base = NSLocalizedString(@"Untitled Collection", @"Default name for an empty collection");
    NSString *name = [self insertCollection:[@{@"fonts":@[]} mutableCopy] named:base
                                       into:self.collectionSnapshots excludingWindow:nil];
    [self performCollectionAction:GACollectionSwitch named:name inCollectionWindow:owner];
    [owner.sidebar beginRenaming:name];
}

- (void)renameCollection:(NSString *)old to:(NSString *)newName {
    NSMutableDictionary *collections = self.collectionSnapshots.mutableCopy;
    NSMutableArray *order = [self orderedCollectionNames:collections];
    NSUInteger index = [order indexOfObject:old];
    if (index == NSNotFound || !newName.length || [old isEqual:newName]) return;
    NSMutableSet *occupied = [self occupiedCollectionNames:collections except:nil];
    [occupied removeObject:old];
    NSMutableDictionary *value = [collections[old] mutableCopy];
    [value removeObjectsForKeys:@[@"numberedTitle", @"fontBookSource"]];
    newName = GAAvailableCollectionName(newName, value, occupied);
    if ([old isEqual:newName]) return;
    [collections removeObjectForKey:old];
    collections[newName] = value;
    order[index] = newName;
    [[self liveCollectionNamed:old] renameTo:newName numbered:[value[@"numberedTitle"] boolValue]];
    [self storeCollections:collections order:order];
}

- (void)performCollectionAction:(GACollectionAction)action named:(NSString *)name
                   inCollectionWindow:(GACollectionWindowController *)owner {
    NSDictionary *snapshots = self.collectionSnapshots;
    NSDictionary *snapshot = snapshots[name];
    if (!snapshot) return;
    if (action == GACollectionDelete) {
        [self deleteCollections:@[name] snapshots:snapshots from:owner ?: self.activeContentController
                         action:NSLocalizedString(@"Delete Collection", @"Delete this collection")];
        return;
    }
    if (action == GACollectionDuplicate) {
        NSMutableDictionary *value = snapshot.mutableCopy;
        value[@"fonts"] = [self currentFontsForName:name snapshot:snapshot];
        [value removeObjectForKey:@"fontBookSource"];
        [self insertCollection:value named:name into:snapshots excludingWindow:nil];
        return;
    }
    GAContentWindowController *source = owner ? nil : self.activeFontWindow;
    if (action == GACollectionOpenWindow) {
        source = owner;
        owner = nil;
    }
    // A saved collection can replace the Open panel without a source document.
    NSOpenPanel *panel = self.panelDestination ? nil : self.openPanel;
    NSScreen *screen = (source.window ?: panel).screen;
    if (panel) [self dismissOpenPanel];
    GAFontCollection *collection = [self liveCollectionNamed:name snapshot:snapshot];
    [self readURLs:nil savedCollection:collection addingTo:owner at:nil
          onScreen:screen colors:source.previewColors.representation fromPanelButton:NO];
}

- (void)openCollection:(NSMenuItem *)sender {
    GACollectionWindowController *owner = [self collectionWindowForItem:sender];
    if (owner.sidebar.namingNewCollection && ![owner.sidebar commitRenamingForSave]) return;
    GACollectionAction action = sender.isAlternate ? GACollectionOpenWindow : GACollectionSwitch;
    [self performCollectionAction:action named:sender.representedObject inCollectionWindow:owner];
}

#pragma mark - Collection deletion

- (void)deleteCollection:(NSMenuItem *)sender {
    [self performCollectionAction:GACollectionDelete named:sender.representedObject inCollectionWindow:nil];
}

- (void)clearCollections:(id)sender {
    NSDictionary *snapshots = self.collectionSnapshots;
    [self deleteCollections:snapshots.allKeys snapshots:snapshots from:self.activeContentController
                     action:NSLocalizedString(@"Clear All Collections", @"Delete all collections")];
}

// The window's own history survives detaching its saved collection. The File
// menu is also available with only the Open panel, or no windows at all.
- (void)deleteCollections:(NSArray<NSString *> *)names snapshots:(NSDictionary *)snapshots
                     from:(GAContentWindowController *)owner action:(NSString *)action {
    NSMutableArray *targets = [NSMutableArray arrayWithCapacity:names.count];
    for (NSString *key in names) {
        GAFontCollection *collection = [self liveCollectionNamed:key snapshot:snapshots[key]];
        if (collection) [targets addObject:collection];
    }
    if (!targets.count) return;
    [owner.inputEditor breakUndoCoalescing];
    NSUndoManager *history = (owner.window ?: NSApp.keyWindow).undoManager;
    if (!history) {
        if (!self.windowlessHistory) self.windowlessHistory = [NSUndoManager new];
        history = self.windowlessHistory;
    }
    GACollectionDeletionTransition transition = [owner isKindOfClass:GACollectionWindowController.class]
        ? [(GACollectionWindowController *)owner deletionTransitionForCollections:targets] : nil;
    [self removeCollections:targets history:history action:action transition:transition];
}

- (void)removeCollections:(NSArray<GAFontCollection *> *)targets history:(NSUndoManager *)history
                   action:(NSString *)action transition:(GACollectionDeletionTransition)transition {
    NSMutableDictionary *snapshots = self.collectionSnapshots.mutableCopy;
    NSArray *order = [self orderedCollectionNames:snapshots];
    NSMutableDictionary *removed = [NSMutableDictionary dictionary];
    // Redo follows the same identities through renames, never a new namesake.
    for (GAFontCollection *collection in targets) {
        if (collection.deleted || !snapshots[collection.name]) continue;
        removed[collection.name] = collection;
        [snapshots removeObjectForKey:collection.name];
    }
    if (!removed.count) return;
    if (transition) transition(YES);
    [self storeCollections:snapshots order:nil];
    __weak NSUndoManager *weakHistory = history;
    GARecordHistoryAction(history, action, self, ^(GAAppDelegate *app) {
        [app restoreCollections:removed order:order history:weakHistory action:action transition:transition];
    });
}

- (void)restoreCollections:(NSDictionary<NSString *, GAFontCollection *> *)removed order:(NSArray<NSString *> *)before
                   history:(NSUndoManager *)history action:(NSString *)action
                transition:(GACollectionDeletionTransition)transition {
    NSMutableDictionary *snapshots = self.collectionSnapshots.mutableCopy;
    NSMutableArray *order = [self orderedCollectionNames:snapshots];
    NSMutableSet *reserved = [NSMutableSet setWithArray:snapshots.allKeys];
    [reserved addObjectsFromArray:removed.allKeys];
    NSMutableSet *imports = [NSMutableSet set];
    for (NSDictionary *value in snapshots.allValues)
        if (value[@"fontBookSource"]) [imports addObject:value[@"fontBookSource"]];

    // A batch can be redone only until one of its restored collections is edited.
    __weak NSUndoManager *weakHistory = history;
    __weak NSDictionary *weakBatch = removed;
    dispatch_block_t cancelRedo = ^{
        NSDictionary *batch = weakBatch;
        if (batch && !weakHistory.isRedoing) [weakHistory removeAllActionsWithTarget:batch];
    };
    // Insert before the next surviving neighbour. Keep newer entries and edits intact.
    NSString *neighbour;
    for (NSString *name in before.reverseObjectEnumerator) {
        GAFontCollection *collection = removed[name];
        if (!collection) {
            if (snapshots[name]) neighbour = name;
            continue;
        }
        if (collection.importSource && [imports containsObject:collection.importSource]) [collection forgetImport];
        NSMutableDictionary *value = collection.snapshot.mutableCopy;
        NSString *title = snapshots[name] ? GAAvailableCollectionName(name, value, reserved) : name;
        [reserved addObject:title];
        [collection restoreWithName:title snapshot:value];
        collection.cancelDeletionRedo = cancelRedo;
        [self registerCollection:collection];
        snapshots[title] = value;
        [order insertObject:title atIndex:neighbour ? [order indexOfObject:neighbour] : order.count];
        neighbour = title;
    }
    if (transition) transition(NO);
    [self storeCollections:snapshots order:order];
    __weak typeof(self) weakSelf = self;
    GARecordHistoryAction(history, action, removed, ^(__unused id target) {
        [weakSelf removeCollections:removed.allValues history:weakHistory action:action transition:transition];
    });
}

// NSWindow handles these selectors whenever a window is present.
- (void)undo:(id)sender { [self.windowlessHistory undo]; }
- (void)redo:(id)sender { [self.windowlessHistory redo]; }

#pragma mark - Import from Font Book

- (void)importCollections:(NSMenuItem *)sender {
    NSArray<NSString *> *names = sender.representedObject;
    GACollectionWindowController *owner = [self collectionWindowForItem:sender];
    if (!names.count || !owner || ![owner.sidebar commitRenamingForSave]) return;
    // All requests are saved. Only the latest request may switch this window.
    NSUInteger sequence = ++owner.importSequence;
    __weak GACollectionWindowController *weakOwner = owner;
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
            GACollectionWindowController *window = weakOwner;
            if (![self.collectionWindows containsObject:window]) return;
            if (imports.count) {
                NSDictionary *targets = [self storeImports:imports choices:choices inOrder:names owner:window];
                if (previewSource && choices[previewSource] && sequence == window.importSequence &&
                    original == window.savedCollection && !window.busyWithCollection) {
                    NSString *name = targets[previewSource];
                    GAFontCollection *collection = [self liveCollectionNamed:name snapshot:nil];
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
                         owner:(GACollectionWindowController *)owner {
    // Reconcile against the latest saves and edits, not the state at menu open.
    NSMutableDictionary *collections = self.collectionSnapshots.mutableCopy;
    NSMutableArray *order = [self orderedCollectionNames:collections];
    NSMutableSet *protected = [NSMutableSet set];
    for (GACollectionWindowController *window in self.collectionWindows) {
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
    NSSet *occupied = [self occupiedCollectionNames:collections except:owner];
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
                NSArray *previous = [self currentFontsForName:name snapshot:value];
                NSUInteger next = GACollectionReplacementIndex(previous, pin.unsignedIntegerValue, fonts,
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
    // The main menu binds when opened. A context menu always belongs to its editor.
    menu.controller = GAContentController(window);
    [self rebuildSavedTextMenu:menu];
    item.submenu = menu;
    GAApplyMenuItemImage(item);
    return item;
}

static void GASetSavedTextTitle(NSMenuItem *item, NSString *text) {
    NSRange limit = NSMakeRange(0, 48);
    NSString *prefix = text.length > limit.length
        ? [text substringWithRange:[text rangeOfComposedCharacterSequencesForRange:limit]] : text;
    NSMutableAttributedString *label = [[NSMutableAttributedString alloc] initWithString:prefix];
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
        // A hidden marker still selects the attributed title. Only expand visible candidates.
        hasMarkers = YES;
        if (end >= prefix.length) {
            end = prefix.length;
            continue;
        }
        // Color only generated symbols. The user may also have typed the same glyph.
        [label replaceCharactersInRange:range withString:[NSString stringWithFormat:@" %C ", marker]];
        [label addAttribute:NSForegroundColorAttributeName value:NSColor.secondaryLabelColor
                      range:NSMakeRange(end + 1, 1)];
    }
    if (![text stringByTrimmingCharactersInSet:breaks].length)
        [label.mutableString replaceOccurrencesOfString:@" " withString:@"␠" options:0 range:NSMakeRange(0, label.length)];
    if (text.length > limit.length || label.length > limit.length) {
        NSRange range = [label.string rangeOfComposedCharacterSequencesForRange:limit];
        [label deleteCharactersInRange:NSMakeRange(range.length, label.length - range.length)];
        [label appendAttributedString:[[NSAttributedString alloc] initWithString:@"…"]];
    }
    item.title = label.string;
    if (hasMarkers) item.attributedTitle = label;
}

static BOOL GACanSaveText(id<GASavedTextTarget> target, NSString *text, NSArray<NSString *> *texts) {
    return target.canAcceptInputText && !target.inputEditor.hasMarkedText && text.length && ![texts containsObject:text];
}

- (void)rebuildSavedTextMenu:(GASavedItemsMenu *)menu {
    [menu removeAllItems];
    NSArray<NSString *> *texts = [self.preferences arrayForKey:GASavedTextsKey];
    NSString *current = menu.controller.inputText;
    BOOL canSave = GACanSaveText(menu.controller, current, texts);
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
        if (!menu.deleting) {
            if ([current isEqualToString:text]) item.state = NSControlStateValueOn;
            GAAddShiftAlternate(item);
        }
    }
    if (command && !canSave) {
        [menu addItem:NSMenuItem.separatorItem];
        [menu addItem:command];
    }
}

- (void)saveCurrentText:(NSMenuItem *)sender {
    id<GASavedTextTarget> target = ((GASavedItemsMenu *)sender.menu).controller;
    NSString *text = target.inputText;
    NSArray *saved = [self.preferences arrayForKey:GASavedTextsKey];
    if (!GACanSaveText(target, text, saved)) return;
    NSMutableArray *texts = saved.mutableCopy ?: [NSMutableArray array];
    [texts insertObject:text atIndex:0];
    [self.preferences setObject:texts forKey:GASavedTextsKey];
    [target.inputEditor breakUndoCoalescing];
}

- (void)useSavedText:(NSMenuItem *)sender {
    [((GASavedItemsMenu *)sender.menu).controller applyInputText:sender.representedObject append:sender.isAlternate];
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
    GASavedItemsMenu *deleteMenu = [[GASavedItemsMenu alloc] initWithTitle:title
                                                            paletteMenu:applyMenu.paletteMenu deleting:YES];
    deleteMenu.delegate = self;
    deleteMenu.controller = applyMenu.controller;
    [self rebuildSavedItemsMenu:deleteMenu];
    NSMenuItem *alternate = GAAddSubmenu(root, deleteMenu);
    alternate.alternate = YES;
    alternate.keyEquivalentModifierMask = NSEventModifierFlagOption;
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
    items.controller = deleting.controller = controller;
    apply.enabled = items.canApply;
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [self updateMenu:menu];
    if (menu.propertiesToUpdate & NSMenuPropertyItemImage) [self updateMenuImages:menu];
}

- (void)updateMenuImages:(NSMenu *)menu {
    GAApplyMenuItemImages(menu);
    // Submenu parents have no action, so AppKit does not validate their images.
    if (@available(macOS 26.0, *)) {
        for (NSMenuItem *item in menu.itemArray) {
            if ([item.identifier isEqualToString:@"TextAlignment"])
                item.image = GATextAlignmentMenuItemImage(item, [self contentForViewMenu:menu].textAlignment);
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
        GAFontWindowController *controller = GAFontController(owner);
        BOOL previewLayout = owner.supportsTextLayout;
        for (NSMenuItem *item in menu.itemArray) {
            if (item.action == @selector(toggleWritingDirection:) ||
                [item.identifier isEqualToString:@"TextAlignment"] ||
                [item.identifier isEqualToString:@"TextDecorations"]) {
                item.enabled = previewLayout;
            } else if ([item.identifier isEqualToString:@"WritingDirection"] ||
                       [item.identifier isEqualToString:@"TypesettingLanguage"] ||
                       [item.identifier isEqualToString:@"FontFeatures"]) {
                item.enabled = controller && previewLayout;
            }
            if ([item.identifier isEqualToString:@"WritingDirection"])
                item.hidden = !controller.hasRightToLeftLanguages;
            if ([item.identifier isEqualToString:@"GlyphFeatureFilter"])
                item.enabled = controller.canFilterAllGlyphs;
        }
        return;
    }
    // Re-evaluate context View menus on every open;
    // the same menu is shared by the three views.
    GAFontWindowController *controller = [self controllerForViewMenu:menu];
    GAViewMode mode = controller.viewMode;
    for (NSMenuItem *item in menu.itemArray) {
        BOOL textOnly = [item.identifier isEqualToString:@"FontFeatures"] ||
                        item.action == @selector(toggleWritingDirection:) ||
                        [item.identifier isEqualToString:@"TextAlignment"];
        item.hidden =
            (textOnly && !controller.supportsTextLayout) ||
            (item.action == @selector(toggleShowMetrics:) && !GAViewModeSupportsMetrics(mode));
        if ([item.identifier isEqualToString:@"GlyphFeatureFilter"]) {
            item.hidden = !controller || mode != GAViewModeAllGlyphs;
            item.enabled = controller.canFilterAllGlyphs;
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

    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:appName];
    GAAddSubmenu(mainMenu, appMenu);

    GAAddMenuItem(appMenu, NSLocalizedString(@"About Glyph Atlas", @"About Glyph Atlas"),
        @selector(orderFrontStandardAboutPanel:), @"", NSApp);
    [appMenu addItem:[NSMenuItem separatorItem]];

    NSMenu *servicesMenu = [[NSMenu alloc] initWithTitle:NSLocalizedString(@"Services", @"Services")];
    GAAddSubmenu(appMenu, servicesMenu);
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
    NSMenu *fileMenu = [[NSMenu alloc] initWithTitle:NSLocalizedString(@"File", @"File")];
    GAAddSubmenu(mainMenu, fileMenu);

    NSMenuItem *open = GAAddMenuItem(fileMenu, NSLocalizedString(@"Open…", @"Open font"),
        @selector(openFont:), @"o", self);
    GAAddHiddenShortcut(open, @"n").action = @selector(newWindow:);

    NSMenu *recentMenu = [[NSMenu alloc] initWithTitle:NSLocalizedString(@"Open Recent", @"Open Recent")];
    recentMenu.delegate = self;
    GAAddSubmenu(fileMenu, recentMenu).identifier = @"RecentFonts";
    self.recentMenu = recentMenu;
    [self rebuildRecentMenu];

    for (NSNumber *deleting in @[@NO, @YES]) {
        NSString *title = deleting.boolValue ? NSLocalizedString(@"Delete Collections", @"Delete saved collections")
                                             : NSLocalizedString(@"Collections", @"Saved font collections");
        GACollectionMenu *menu = [[GACollectionMenu alloc] initWithTitle:title];
        menu.delegate = self;
        menu.deleting = deleting.boolValue;
        [self populateCollectionMenu:menu];
        NSMenuItem *item = GAAddSubmenu(fileMenu, menu);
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
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:NSLocalizedString(@"Edit", @"Edit")];
    GAAddSubmenu(mainMenu, editMenu);
    self.editMenu = editMenu;
    editMenu.delegate = self;

    [editMenu addItemWithTitle:NSLocalizedString(@"Undo", @"Undo") action:@selector(undo:) keyEquivalent:@"z"];
    NSMenuItem *redo = [editMenu addItemWithTitle:NSLocalizedString(@"Redo", @"Redo") action:@selector(redo:) keyEquivalent:@"z"];
    redo.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    [editMenu addItem:[NSMenuItem separatorItem]];
    [editMenu addItemWithTitle:NSLocalizedString(@"Cut", @"Cut") action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:NSLocalizedString(@"Copy", @"Copy") action:@selector(copy:) keyEquivalent:@"c"];
    [self addCommandAlternateWithTitle:NSLocalizedString(@"Copy Font", @"Copy one collection font")
        action:@selector(copyFonts:) keyEquivalent:@"c" modifier:NSEventModifierFlagShift toMenu:editMenu];
    [editMenu addItemWithTitle:NSLocalizedString(@"Paste", @"Paste") action:@selector(paste:) keyEquivalent:@"v"];
    [self addCommandAlternateWithTitle:NSLocalizedString(@"Paste Without Line Breaks", @"Paste text with line breaks removed")
        action:@selector(pasteWithoutLineBreaks:) keyEquivalent:@"v"
        modifier:NSEventModifierFlagShift | NSEventModifierFlagOption toMenu:editMenu];
    [editMenu addItemWithTitle:NSLocalizedString(@"Delete", @"Delete") action:@selector(delete:) keyEquivalent:@""];
    [editMenu addItemWithTitle:NSLocalizedString(@"Select All", @"Select All") action:@selector(selectAll:) keyEquivalent:@"a"];

    self.savedTextItem = [self savedTextMenuItemForWindow:nil];
    [editMenu addItem:self.savedTextItem];
    self.deleteSavedTextItem = [self addDeleteAlternateToMenu:editMenu forItem:self.savedTextItem];

    // View
    self.viewMenu = [self buildViewMenuForMainMenu:YES];
    self.viewMenu.delegate = self;
    GAAddSubmenu(mainMenu, self.viewMenu);

    // Window
    NSMenu *windowMenu = [[NSMenu alloc] initWithTitle:NSLocalizedString(@"Window", @"Window")];
    GAAddSubmenu(mainMenu, windowMenu);
    NSApp.windowsMenu = windowMenu;

    [windowMenu addItemWithTitle:NSLocalizedString(@"Minimize", @"Minimize") action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [windowMenu addItemWithTitle:NSLocalizedString(@"Zoom", @"Zoom") action:@selector(performZoom:) keyEquivalent:@""];
    GAAddMenuItem(windowMenu, NSLocalizedString(@"Duplicate Window", @"Duplicate the active font or collection window"),
        @selector(duplicateWindow:), @"d", self);
    [windowMenu addItem:[NSMenuItem separatorItem]];
    [windowMenu addItemWithTitle:NSLocalizedString(@"Bring All to Front", @"Bring All to Front") action:@selector(arrangeInFront:) keyEquivalent:@""];

    // Help
    NSMenu *helpMenu = [[NSMenu alloc] initWithTitle:NSLocalizedString(@"Help", @"Help")];
    GAAddSubmenu(mainMenu, helpMenu);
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
    BOOL hasFont = menu.canApply;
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
        GAAlwaysShowMenuItemImage(item);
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
        GASavedItemsMenu *colors = [[GASavedItemsMenu alloc]
            initWithTitle:NSLocalizedString(@"Colors", @"Preview colors") paletteMenu:YES deleting:NO];
        colors.delegate = self;
        [self rebuildColorMenu:colors];
        self.colorsItem = GAAddSubmenu(menu, colors);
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

- (void)finishCollectionContextMenu:(GAContextViewMenu *)menu {
    [self addTextLayoutItemsToMenu:menu];
    [self updateMenuImages:menu];
}

- (void)addTextLayoutItemsToMenu:(NSMenu *)menu {
    GAAddMenuItem(menu, NSLocalizedString(@"Vertical Layout", @"Toggle vertical text layout"),
        @selector(toggleWritingDirection:), @"5", self);
    NSMenu *alignmentMenu = [[NSMenu alloc]
        initWithTitle:NSLocalizedString(@"Text Alignment", @"Text Alignment")];
    GAAddSubmenu(menu, alignmentMenu).identifier = @"TextAlignment";
    const NSTextAlignment alignments[] = {
        NSTextAlignmentLeft, NSTextAlignmentCenter, NSTextAlignmentRight, NSTextAlignmentJustified,
    };
    for (NSUInteger i = 0; i < sizeof(alignments) / sizeof(*alignments); i++) {
        NSTextAlignment alignment = alignments[i];
        NSMenuItem *item = GAAddMenuItem(alignmentMenu, [self alignmentTitle:alignment vertical:NO],
            @selector(setTextAlignment:), @"", self);
        item.tag = alignment;
    }
}

- (void)addViewAlignmentItemsToMenu:(NSMenu *)menu {
    [self addTextLayoutItemsToMenu:menu];
    BOOL isMainViewMenu = ![menu isKindOfClass:GAContextViewMenu.class];
    if (isMainViewMenu) {
        NSMenu *directions = [[NSMenu alloc]
            initWithTitle:NSLocalizedString(@"Writing Direction", @"Paragraph writing direction")];
        NSMenuItem *direction = GAAddSubmenu(menu, directions);
        direction.identifier = @"WritingDirection";
        direction.hidden = YES;
        NSArray *titles = @[NSLocalizedString(@"Default", @"Default"),
            NSLocalizedString(@"Left to Right", @"Paragraph writing direction"),
            NSLocalizedString(@"Right to Left", @"Paragraph writing direction")];
        NSArray *values = @[@(NSWritingDirectionNatural), @(NSWritingDirectionLeftToRight),
            @(NSWritingDirectionRightToLeft)];
        for (NSUInteger i = 0; i < titles.count; i++) {
            NSMenuItem *item = GAAddMenuItem(directions, titles[i], @selector(setBaseWritingDirection:), @"", self);
            item.tag = [values[i] integerValue];
        }
        GALoclLanguageMenu *languages = [[GALoclLanguageMenu alloc]
            initWithTitle:NSLocalizedString(@"Typesetting Language", @"OpenType localized language systems")];
        languages.delegate = self;
        GAAddSubmenu(menu, languages).identifier = @"TypesettingLanguage";
        [self rebuildLoclLanguageMenu:languages];
    }
    GAFontFeaturesMenu *featureMenu = [[GAFontFeaturesMenu alloc]
        initWithTitle:NSLocalizedString(@"Typography", @"Native font features")];
    featureMenu.delegate = self;
    GAAddSubmenu(menu, featureMenu).identifier = @"FontFeatures";
    [self rebuildFontFeaturesMenu:featureMenu];
    if (isMainViewMenu) {
        NSMenu *decorationMenu = [[NSMenu alloc]
            initWithTitle:NSLocalizedString(@"Text Decorations", @"Preview text decoration submenu")];
        GAAddSubmenu(menu, decorationMenu).identifier = @"TextDecorations";
        GAAddMenuItem(decorationMenu, NSLocalizedString(@"Underline", @"Text decoration"),
            @selector(togglePreviewDecoration:), @"u", self).tag = GATextDecorationUnderline;
        GAAddMenuItem(decorationMenu, NSLocalizedString(@"Strikethrough", @"Text decoration"),
            @selector(togglePreviewDecoration:), @"l", self).tag = GATextDecorationStrikethrough;
        GAAddMenuItem(decorationMenu, NSLocalizedString(@"Outline", @"Outline text to inspect glyph contours"),
            @selector(togglePreviewDecoration:), @"y", self).tag = GATextDecorationOutline;
        [menu addItem:NSMenuItem.separatorItem];
        [self addGlyphFeatureFilterToMenu:menu];
    }
}

- (void)addGlyphFeatureFilterToMenu:(NSMenu *)menu {
    GAGlyphFeatureFilterMenu *choices = [[GAGlyphFeatureFilterMenu alloc]
        initWithTitle:NSLocalizedString(@"Filter by Feature", @"Glyph Grid feature output filter")];
    choices.delegate = self;
    choices.autoenablesItems = NO;
    GAAddSubmenu(menu, choices).identifier = @"GlyphFeatureFilter";
}

- (void)addGlyphFeatureFilterChoiceWithTitle:(NSString *)title tag:(NSString *)tag
                                      toMenu:(GAGlyphFeatureFilterMenu *)menu {
    NSMenuItem *item = GAAddMenuItem(menu, title, @selector(chooseGlyphFeatureFilter:), @"", self);
    item.representedObject = tag;
    NSString *selectedTag = menu.controller.allGlyphFeatureTag;
    item.state = GACheckmark(tag ? [tag isEqualToString:selectedTag] : selectedTag == nil);
}

- (void)rebuildGlyphFeatureFilterMenu:(GAGlyphFeatureFilterMenu *)menu {
    GAFontWindowController *controller = [self controllerForViewMenu:menu];
    menu.controller = controller;
    [menu removeAllItems];
    if (!controller.canFilterAllGlyphs) return;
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
    GAFontWindowController *controller = ((GAGlyphFeatureFilterMenu *)sender.menu).controller;
    if (controller.canFilterAllGlyphs)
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

static GAFontWindowController *GAFontController(NSWindowController *owner) {
    return [owner isKindOfClass:GAFontWindowController.class] ? (id)owner : nil;
}

static GACollectionWindowController *GACollectionController(NSWindowController *owner) {
    return [owner isKindOfClass:GACollectionWindowController.class] ? (id)owner : nil;
}

static GAContentWindowController *GAContentController(NSWindow *window) {
    NSWindowController *controller = window.windowController;
    return GAFontController(controller) ?: (id)GACollectionController(controller);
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

- (GAFontWindowController *)controllerForViewMenu:(NSMenu *)menu {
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
    if (!self.collectionWindows.count) {
        for (GAFontWindowController *candidate in self.fontWindows)
            if (candidate.window.isVisible && !candidate.window.attachedSheet) return candidate;
    }
    return nil;
}

- (GAContentWindowController *)fontCopyWindowController {
    GAContentWindowController *owner = self.activeContentController;
    // Keep the original font window as the owner of a nested font prompt.
    for (NSWindow *window = NSApp.keyWindow; !owner && window; window = window.sheetParent)
        owner = GAFontController(window.windowController);
    if (!owner || [self.fontCopies objectForKey:owner.window]) return nil;
    return owner.canCopyToFontBook ? owner : nil;
}

- (GAFontWindowController *)activeFontWindow {
    return GAFontController(self.activeContentController);
}

- (GACollectionWindowController *)activeCollectionWindow {
    return GACollectionController(self.activeContentController);
}

- (Class)openingSettingsClass {
    // The app still offers the font defaults command when no documents are open.
    if (!self.fontWindows.count && !self.collectionWindows.count) return GAFontWindowController.class;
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
    GAFontWindowController *controller = [self controllerForViewMenu:sender.menu];
    [controller setGlyphNavigationEnabled:!controller.glyphNavigationEnabled];
}

- (void)toggleSidebar:(NSMenuItem *)sender {
    [[self contentForViewMenu:sender.menu] toggleSidebar];
}

- (void)toggleShowMetrics:(id)sender {
    [[self controllerForViewMenu:[sender menu]] toggleShowsMetrics];
}

- (void)zoomIn:(id)sender {
    [self.activeContentController stepZoom:GAZoomPreview increasing:YES apply:YES];
}

- (void)zoomOut:(id)sender {
    [self.activeContentController stepZoom:GAZoomPreview increasing:NO apply:YES];
}

- (void)zoomMetricsIn:(id)sender {
    [self.activeContentController stepZoom:GAZoomBoundingBox increasing:YES apply:YES];
}

- (void)zoomMetricsOut:(id)sender {
    [self.activeContentController stepZoom:GAZoomBoundingBox increasing:NO apply:YES];
}

- (void)increaseLineHeight:(id)sender {
    [self.activeContentController stepZoom:GAZoomLeading increasing:YES apply:YES];
}

- (void)decreaseLineHeight:(id)sender {
    [self.activeContentController stepZoom:GAZoomLeading increasing:NO apply:YES];
}

- (void)saveCurrentPalette:(NSMenuItem *)sender {
    GAContentWindowController *controller = ((GASavedItemsMenu *)sender.menu).controller;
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

- (void)syncColorPanelFor:(GAContentWindowController *)controller opening:(BOOL)opening {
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

- (void)togglePreviewDecoration:(NSMenuItem *)sender {
    GAContentWindowController *controller = [self contentForViewMenu:sender.menu];
    controller.textDecorations ^= sender.tag;
}

- (void)setBaseWritingDirection:(NSMenuItem *)sender {
    [[self controllerForViewMenu:sender.menu] setBaseWritingDirection:(NSWritingDirection)sender.tag];
}

- (void)setTypesettingLanguage:(NSMenuItem *)sender {
    [((GALoclLanguageMenu *)sender.menu).controller setTypesettingLanguageTag:sender.representedObject];
}

- (void)setTextAlignment:(NSMenuItem *)sender {
    [[self contentForViewMenu:sender.menu] setTextAlignment:(NSTextAlignment)sender.tag];
}

- (void)changeFontFeature:(NSMenuItem *)sender {
    GAFontWindowController *controller = ((GAFontFeaturesMenu *)sender.menu).controller;
    NSDictionary *choice = sender.representedObject;
    [controller.fontFeatures chooseSelector:choice[@"selector"] inGroup:choice[@"group"]];
    [controller applyFontFeatureChoices];
}

- (void)addFeatureSelector:(NSDictionary *)selector group:(GAFontFeatureGroup *)group
                     title:(NSString *)title toMenu:(GAFontFeaturesMenu *)menu {
    NSMenuItem *item = GAAddMenuItem(menu, title, @selector(changeFontFeature:), @"", self);
    item.representedObject = @{@"group":group, @"selector":selector};
}

- (GAFontFeaturesMenu *)addFeatureChoicesWithTitle:(NSString *)title toMenu:(GAFontFeaturesMenu *)menu {
    GAFontFeaturesMenu *choices = [[GAFontFeaturesMenu alloc] initWithTitle:title];
    choices.controller = menu.controller;
    GAAddSubmenu(menu, choices);
    return choices;
}

- (void)rebuildFontFeaturesMenu:(GAFontFeaturesMenu *)menu {
    menu.controller = [self controllerForViewMenu:menu];
    [menu removeAllItems];
    GAFontFeatures *features = menu.controller.fontFeatures;
    if (!features.groups.count) {
        GAAddDisabledMenuItem(menu, NSLocalizedString(@"No Typographic Features", @"Empty native feature catalogue"));
        return;
    }
    // Preserve the native catalogue order within radio groups and checkbox groups.
    NSMutableArray<GAFontFeatureGroup *> *grouped = [NSMutableArray array], *other = [NSMutableArray array];
    for (GAFontFeatureGroup *group in features.groups) {
        if (group.booleanChoice || (!group.exclusive && group.selectors.count == 1)) [other addObject:group];
        else if (group.exclusive) [grouped addObject:group];
    }
    for (GAFontFeatureGroup *group in features.groups)
        if (!group.exclusive && group.selectors.count > 1) [grouped addObject:group];
    for (GAFontFeatureGroup *group in grouped) {
        GAFontFeaturesMenu *choices = [self addFeatureChoicesWithTitle:group.name toMenu:menu];
        for (NSDictionary *selector in group.selectors)
            [self addFeatureSelector:selector group:group
                title:selector[(__bridge NSString *)kCTFontFeatureSelectorNameKey] toMenu:choices];
    }
    if (!other.count) return;
    GAFontFeaturesMenu *choices = [self addFeatureChoicesWithTitle:
        NSLocalizedString(@"Other", @"Other native font features") toMenu:menu];
    for (GAFontFeatureGroup *group in other) {
        NSDictionary *selector = group.selectors[group.booleanChoice ? 1 : 0];
        [self addFeatureSelector:selector group:group title:group.name toMenu:choices];
    }
}

- (void)toggleWritingDirection:(NSMenuItem *)sender {
    [[self contentForViewMenu:sender.menu] toggleWritingDirection:sender];
}

#pragma mark - Menu validation

- (id<GAInputPasteTarget>)textPasteTarget {
    // Resolve the same responder as ⌘V. Rename fields and VF controls own their edits.
    GAContentWindowController *owner = self.activeContentController;
    id target = [NSApp targetForAction:@selector(paste:)];
    if (target == owner.inputEditor) return owner.inputEditor;
    return target == owner && owner.canAcceptInputText ? owner : nil;
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL action = item.action;
    if (action == @selector(undo:)) return self.windowlessHistory.canUndo;
    if (action == @selector(redo:)) return self.windowlessHistory.canRedo;
    if (action == @selector(pasteWithoutLineBreaks:))
        return self.textPasteTarget && GACanPasteInputText(NSPasteboard.generalPasteboard, GAInputPasteWithoutLineBreaks);
    // Application-level commands do not require an open font window.
    if (action == @selector(showHelp:) || action == @selector(openFont:) || action == @selector(newWindow:) ||
        action == @selector(openRecentFont:) || action == @selector(clearRecentFonts:) ||
        action == @selector(openCollection:) || action == @selector(deleteCollection:) ||
        action == @selector(clearCollections:)) return YES;
    if (action == @selector(restoreOpeningSettings:)) return self.openingSettingsClass != Nil;
    if (action == @selector(copyToFontBook:)) return self.fontCopyWindowController != nil;
    if (action == @selector(openCollectionWithCurrentFont:)) return self.activeFontWindow.hasFonts;
    if (action == @selector(importCollections:)) return [item.representedObject count] > 0;
    if (action == @selector(newCollection:)) return [self collectionWindowForItem:item] != nil;
    if (action == @selector(saveCurrentCollection:))
        return [self collectionWindowForItem:item].canSaveCollection;
    if (action == @selector(duplicateCurrentCollection:)) return [self collectionWindowForDuplication:item] != nil;
    GAContentWindowController *owner = [self contentForViewMenu:item.menu];
    if (action == @selector(duplicateWindow:)) return owner.hasFonts;
    if (action == @selector(toggleWritingDirection:)) {
        item.state = GACheckmark(owner.vertical);
        return owner.supportsTextLayout;
    }
    if (action == @selector(setTextAlignment:)) {
        item.state = GACheckmark(owner && owner.textAlignment == (NSTextAlignment)item.tag);
        item.title = [self alignmentTitle:item.tag vertical:owner.vertical];
        if (@available(macOS 26.0, *))
            item.image = GATextAlignmentMenuItemImage(item, item.tag);
        return owner.supportsTextLayout;
    }
    if (action == @selector(togglePreviewDecoration:)) {
        item.state = GACheckmark((owner.textDecorations & item.tag) != 0);
        return owner.supportsTextLayout;
    }
    if (action == @selector(zoomIn:) || action == @selector(zoomOut:))
        return [owner stepZoom:GAZoomPreview increasing:action == @selector(zoomIn:) apply:NO];
    if (action == @selector(increaseLineHeight:) || action == @selector(decreaseLineHeight:))
        return [owner stepZoom:GAZoomLeading increasing:action == @selector(increaseLineHeight:) apply:NO];
    if (action == @selector(zoomMetricsIn:) || action == @selector(zoomMetricsOut:))
        return [owner stepZoom:GAZoomBoundingBox increasing:action == @selector(zoomMetricsIn:) apply:NO];
    if (action == @selector(resetZoom:) || action == @selector(saveOpeningSettings:)) return owner != nil;
    if (action == @selector(toggleSidebar:)) {
        item.title = owner.isSidebarHidden
            ? NSLocalizedString(@"Show Sidebar", @"Show the glyph sidebar")
            : NSLocalizedString(@"Hide Sidebar", @"Hide the glyph sidebar");
        return owner != nil;
    }
    if (action == @selector(copyFonts:)) {
        item.title = GACollectionController(owner)
            ? NSLocalizedString(@"Copy Fonts in Collection", @"Copy the fonts in the collection")
            : NSLocalizedString(@"Copy Font", @"Copy one collection font");
        return owner.canCopyFonts;
    }
    GAFontWindowController *controller = GAFontController(owner);
    if (action == @selector(toggleGlyphNavigation:)) {
        item.state = GACheckmark(controller.glyphNavigationEnabled);
        return controller.hasFonts;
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
    if (action == @selector(switchViewMode:)) {
        item.state = GACheckmark(controller.viewMode == (GAViewMode)item.tag);
        return YES;
    }
    if (action == @selector(changeFontFeature:)) {
        GAFontWindowController *owner = ((GAFontFeaturesMenu *)item.menu).controller;
        NSDictionary *choice = item.representedObject;
        item.state = GACheckmark([owner.fontFeatures isSelectorSelected:choice[@"selector"] inGroup:choice[@"group"]]);
        return owner.supportsTextLayout;
    }
    if (action == @selector(setBaseWritingDirection:)) {
        item.state = GACheckmark(controller.baseWritingDirection == item.tag);
        return controller.hasRightToLeftLanguages && controller.supportsTextLayout;
    }
    if (action == @selector(setTypesettingLanguage:)) {
        GAFontWindowController *owner = ((GALoclLanguageMenu *)item.menu).controller;
        NSString *tag = item.representedObject;
        item.state = GACheckmark([owner.typesettingLanguageTag isEqualToString:tag]);
        return owner.supportsTextLayout &&
            (!tag.length || GAIdentifierForOpenTypeLanguage(tag) != nil);
    }
    if (action == @selector(toggleShowMetrics:)) {
        if (item.menu == self.viewMenu) {
            item.title = controller.showsMetrics
                ? NSLocalizedString(@"Hide Bounding Box", @"Hide the bounding box")
                : NSLocalizedString(@"Show Bounding Box", @"Show the bounding box");
        } else {
            item.state = GACheckmark(controller.showsMetrics);
        }
        return GAViewModeSupportsMetrics(controller.viewMode);
    }
    return YES;
}

#pragma mark - File and application actions

- (void)pasteWithoutLineBreaks:(id)sender {
    id<GAInputPasteTarget> target = self.textPasteTarget;
    if (target) GAPasteInputText(NSPasteboard.generalPasteboard, GAInputPasteWithoutLineBreaks, target);
}

- (void)copyFonts:(id)sender {
    [self.activeContentController copyFontsToPasteboard];
}

- (void)copyToFontBook:(NSMenuItem *)sender {
    GAContentWindowController *owner = self.fontCopyWindowController;
    if (!owner) return;
    GAFontBookCopy *copy = [[GAFontBookCopy alloc] initWithDirectory:GAFontFolderURL(sender.tag)
                                                           allUsers:sender.tag == GAFontFolderAllUsers];
    [owner addFilesToCopy:copy];
    [self.fontCopies setObject:copy forKey:owner.window];
    __weak NSWindow *window = owner.window;
    [copy beginForWindow:owner.window completion:^{
        if (window) [self.fontCopies removeObjectForKey:window];
    }];
}

- (void)showHelp:(id)sender {
    NSArray<NSString *> *paragraphs = @[
        NSLocalizedString(@"Help.01", @"Opening fonts"),
        NSLocalizedString(@"Help.02", @"Opening collections and copying fonts between windows"),
        NSLocalizedString(@"Help.03", @"Comparing fonts and managing collections"),
        NSLocalizedString(@"Help.04", @"Copying fonts to Font Book"),
        NSLocalizedString(@"Help.05", @"Variable fonts"),
        NSLocalizedString(@"Help.06", @"Entering and saving text"),
        NSLocalizedString(@"Help.07", @"Related glyphs when the sidebar is hidden"),
        NSLocalizedString(@"Help.08", @"Replacing, adding and deleting characters"),
        NSLocalizedString(@"Help.09", @"Selecting glyphs with the arrow keys"),
        NSLocalizedString(@"Help.10", @"Unicode character names and encoded characters"),
        NSLocalizedString(@"Help.11", @"Switching views and toggling the sidebar"),
        NSLocalizedString(@"Help.12", @"Navigation"),
        NSLocalizedString(@"Help.13", @"Text layout and typography"),
        NSLocalizedString(@"Help.14", @"Glyph grid"),
        NSLocalizedString(@"Help.15", @"Text size, margins and line spacing"),
        NSLocalizedString(@"Help.16", @"Bounding boxes"),
        NSLocalizedString(@"Help.17", @"Colors and palettes"),
        NSLocalizedString(@"Help.18", @"Saving and restoring defaults")
    ];

    NSWindow *window = NSApp.keyWindow ?: self.fontWindows.lastObject.window;
    NSRect visible = (window.screen ?: NSScreen.mainScreen).visibleFrame;
    NSScrollView *scroll = [NSTextView scrollableTextView];
    scroll.borderType = NSNoBorder;
    scroll.drawsBackground = NO;
    scroll.autohidesScrollers = YES;
    NSSize size = NSMakeSize(MIN(600, floor(NSWidth(visible) * 0.8)), 540);
    [scroll setFrameSize:size];

    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Glyph Atlas";
    alert.accessoryView = scroll;
    [alert addButtonWithTitle:NSLocalizedString(@"OK", @"OK")];
    // Measure the native alert, including the icon and button, before limiting the text area.
    [alert layout];
    CGFloat excess = NSHeight(alert.window.frame) - floor(NSHeight(visible) * 0.9);
    if (excess > 0) {
        size.height = MAX(80, size.height - excess);
        [scroll setFrameSize:size];
        [alert layout];
    }

    NSTextView *text = scroll.documentView;
    text.editable = NO;
    text.drawsBackground = NO;
    text.textContainerInset = NSMakeSize(0, 4);
    NSFont *font = [NSFont systemFontOfSize:NSFont.systemFontSize];
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.paragraphSpacing = 6;
    style.headIndent = [@"• " sizeWithAttributes:@{NSFontAttributeName: font}].width;
    NSString *help = [@"• " stringByAppendingString:[paragraphs componentsJoinedByString:@"\n• "]];
    [text.textStorage setAttributedString:[[NSAttributedString alloc] initWithString:help attributes:@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: NSColor.labelColor,
        NSParagraphStyleAttributeName: style
    }]];
    text.selectedRange = NSMakeRange(0, 0);

    if (window != nil) {
        [alert beginSheetModalForWindow:window completionHandler:nil];
    } else {
        [alert runModal];
    }
}

@end
