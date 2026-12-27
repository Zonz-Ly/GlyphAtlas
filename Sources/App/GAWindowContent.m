#import "GAWindowContent.h"

@implementation GAPreviewWindowController {
    NSSize _sizeBeforeFullScreen;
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

- (void)loadTextStyle:(NSDictionary *)settings defaults:(NSDictionary *)defaults {
    _textAlignment = [(settings[@"alignment"] ?: defaults[@"alignment"]) integerValue];
    _underlined = [(settings[@"underlined"] ?: defaults[@"underlined"]) boolValue];
    _struckThrough = [(settings[@"struckThrough"] ?: defaults[@"struckThrough"]) boolValue];
    _outlined = [(settings[@"outlined"] ?: defaults[@"outlined"]) boolValue];
}

- (NSMutableDictionary *)textSettingsForVertical:(BOOL)vertical {
    return [@{@"vertical":@(vertical), @"alignment":@(self.textAlignment),
              @"underlined":@(self.underlined), @"struckThrough":@(self.struckThrough),
              @"outlined":@(self.outlined)} mutableCopy];
}

@end
