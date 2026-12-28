#import "GAWindowContent.h"

static NSString *const GAPreviewColorDefaultsKey = @"GAPreviewColorDefaults";

// A delayed save may finish after a newer save or reset in another window.
// The two layouts are independent, but both write the same palette.
static NSUInteger GAOpeningSettingsOrder;
static void GAWriteOpeningDefault(NSString *key, NSDictionary *value, NSUInteger order) {
    static NSMutableDictionary<NSString *, NSNumber *> *lastWrite;
    if (!lastWrite) lastWrite = [NSMutableDictionary dictionary];
    if (order < lastWrite[key].unsignedIntegerValue) return;
    lastWrite[key] = @(order);
    [NSUserDefaults.standardUserDefaults setObject:value forKey:key];
}

@implementation GAPreviewWindowController {
    NSSize _sizeBeforeFullScreen;
    NSMutableArray<GAPreviewWindowAction> *_pendingWindowActions;
}

- (instancetype)initWithWindow:(NSWindow *)window colors:(GAPreviewColorRepresentation *)colors {
    self = [super initWithWindow:window];
    if (self) {
        if (!colors) colors = [NSUserDefaults.standardUserDefaults dictionaryForKey:GAPreviewColorDefaultsKey];
        _previewColors = [[GAPreviewColors alloc] initWithRepresentation:colors];
    }
    return self;
}

- (void)saveOpeningLayoutForKey:(NSString *)key
                      snapshot:(NSDictionary *(^)(__kindof GAPreviewWindowController *))snapshot {
    NSUInteger order = ++GAOpeningSettingsOrder;
    [self afterSidebarTransition:^(GAPreviewWindowController *owner) {
        GAWriteOpeningDefault(key, snapshot(owner), order);
        GAWriteOpeningDefault(GAPreviewColorDefaultsKey, owner.previewColors.representation, order);
    }];
}

+ (void)restoreOpeningLayoutForKey:(NSString *)key {
    NSUInteger order = ++GAOpeningSettingsOrder;
    GAWriteOpeningDefault(key, nil, order);
    GAWriteOpeningDefault(GAPreviewColorDefaultsKey, nil, order);
}

- (void)applyPreviewColorRepresentation:(GAPreviewColorRepresentation *)representation {
    _previewColors = [[GAPreviewColors alloc] initWithRepresentation:representation];
    [self previewColorsDidChange];
}

- (void)setPreviewColor:(NSColor *)color forRole:(GAPreviewColorRole)role {
    [self.previewColors setColor:color forRole:role];
    if (role == GAPreviewColorBackground) [self previewBackgroundDidChange];
    else [self previewColorsDidChange];
}

- (void)previewColorsDidChange {
    // Each preview updates its own views.
}

- (void)previewBackgroundDidChange {
    [self previewColorsDidChange];
}

- (NSSet<NSToolbarItemIdentifier> *)toolbarImmovableItemIdentifiers:(NSToolbar *)toolbar {
    return [NSSet setWithArray:[self toolbarAllowedItemIdentifiers:toolbar]];
}

- (NSSize)windowedSize {
    return self.window.styleMask & NSWindowStyleMaskFullScreen ? _sizeBeforeFullScreen : self.window.frame.size;
}

- (void)beginSidebarTransition {
    _sidebarTransition = YES;
}

- (void)afterSidebarTransition:(GAPreviewWindowAction)action {
    if (!_sidebarTransition) {
        action(self);
        return;
    }
    if (!_pendingWindowActions) _pendingWindowActions = [NSMutableArray array];
    [_pendingWindowActions addObject:[action copy]];
}

- (void)finishSidebarTransition:(dispatch_block_t)restoreFocus {
    _sidebarTransition = NO;
    restoreFocus();
    // Naming a collection can immediately reopen the sidebar.
    if (_sidebarTransition) return;
    NSArray<GAPreviewWindowAction> *actions = _pendingWindowActions;
    _pendingWindowActions = nil;
    for (GAPreviewWindowAction action in actions) action(self);
}

- (void)windowWillClose:(NSNotification *)notification {
    _sidebarTransition = NO;
    _pendingWindowActions = nil;
}

// The style mask can still reflect the old state while AppKit lays out the new one.
- (void)setFullScreenLayout:(BOOL)fullScreen {
    _fullScreenLayout = fullScreen;
    [self updateToolbarClearance];
}

- (void)windowWillEnterFullScreen:(NSNotification *)notification {
    _sizeBeforeFullScreen = self.window.frame.size;
    [self setFullScreenLayout:YES];
}

- (void)windowWillExitFullScreen:(NSNotification *)notification {
    [self setFullScreenLayout:NO];
}

- (void)windowDidFailToEnterFullScreen:(NSWindow *)window {
    [self setFullScreenLayout:NO];
}

- (void)windowDidFailToExitFullScreen:(NSWindow *)window {
    [self setFullScreenLayout:YES];
}

- (void)updateToolbarClearance {
    // Each preview owns its scroll view and sidebar rules.
}

BOOL GAPreviewVertical(NSDictionary *settings, NSDictionary *defaults) {
    return [(settings[@"vertical"] ?: defaults[@"vertical"]) boolValue];
}

- (void)setTextAlignment:(NSTextAlignment)alignment {
    if (_textAlignment == alignment) return;
    _textAlignment = alignment;
    [self textStyleDidChange];
}

- (void)setTextDecorations:(GATextDecorations)decorations {
    if (_textDecorations == decorations) return;
    _textDecorations = decorations;
    [self textStyleDidChange];
}

- (void)textStyleDidChange {
    // Subclasses decide whether the change affects text measurement.
}

- (void)loadTextStyle:(NSDictionary *)settings defaults:(NSDictionary *)defaults {
    _textAlignment = [(settings[@"alignment"] ?: defaults[@"alignment"]) integerValue];
    _textDecorations = 0;
    if ([(settings[@"underlined"] ?: defaults[@"underlined"]) boolValue])
        _textDecorations |= GATextDecorationUnderline;
    if ([(settings[@"struckThrough"] ?: defaults[@"struckThrough"]) boolValue])
        _textDecorations |= GATextDecorationStrikethrough;
    if ([(settings[@"outlined"] ?: defaults[@"outlined"]) boolValue])
        _textDecorations |= GATextDecorationOutline;
}

- (NSMutableDictionary *)textSettingsForVertical:(BOOL)vertical {
    return [@{@"vertical":@(vertical), @"alignment":@(self.textAlignment),
              @"underlined":(self.textDecorations & GATextDecorationUnderline) ? @YES : @NO,
              @"struckThrough":(self.textDecorations & GATextDecorationStrikethrough) ? @YES : @NO,
              @"outlined":(self.textDecorations & GATextDecorationOutline) ? @YES : @NO} mutableCopy];
}

@end
