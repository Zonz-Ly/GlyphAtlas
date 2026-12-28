#import "GAWindowContent.h"

static NSString *const GAPreviewColorDefaultsKey = @"GAPreviewColorDefaults";

@implementation GAPreviewWindowController {
    NSSize _sizeBeforeFullScreen;
}

- (instancetype)initWithWindow:(NSWindow *)window colors:(GAPreviewColorRepresentation *)colors {
    self = [super initWithWindow:window];
    if (self) {
        if (!colors) colors = [NSUserDefaults.standardUserDefaults dictionaryForKey:GAPreviewColorDefaultsKey];
        _previewColors = [[GAPreviewColors alloc] initWithRepresentation:colors];
    }
    return self;
}

- (void)saveOpeningLayout:(NSDictionary *)layout forKey:(NSString *)key {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:layout forKey:key];
    [defaults setObject:self.previewColors.representation forKey:GAPreviewColorDefaultsKey];
}

+ (void)restoreOpeningLayoutForKey:(NSString *)key {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults removeObjectForKey:key];
    [defaults removeObjectForKey:GAPreviewColorDefaultsKey];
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
