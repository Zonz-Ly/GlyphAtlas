#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, GAPreviewColorRole) {
    GAPreviewColorGlyph,
    GAPreviewColorBackground,
    GAPreviewColorBoundingBox,
};

/// Only explicitly chosen colors are archived. Missing roles follow the system.
typedef NSDictionary<NSString *, NSData *> GAPreviewColorRepresentation;

/// Per-window preview overrides. Sidebar controls retain their system colors.
@interface GAPreviewColors : NSObject
@property(nonatomic, readonly) NSControlStateValue systemState;
@property(nonatomic, copy, readonly) GAPreviewColorRepresentation *representation;
@property(nonatomic, readonly) NSColor *comparisonTitleColor;
@property(nonatomic, readonly) NSColor *comparisonSourceColor;
@property(nonatomic, readonly) NSColor *comparisonSeparatorColor;
- (instancetype)initWithRepresentation:(nullable GAPreviewColorRepresentation *)representation;
- (BOOL)matchesColors:(GAPreviewColors *)colors;
- (BOOL)followsSystemForRole:(GAPreviewColorRole)role;
- (NSColor *)colorForRole:(GAPreviewColorRole)role;
/// Passing nil restores the adaptive system color for this role.
- (void)setColor:(nullable NSColor *)color forRole:(GAPreviewColorRole)role;
@end

/// Fill the detail pane behind the preview without tinting the window chrome.
@interface GAPreviewBackgroundView : NSView
@property(nonatomic, strong) GAPreviewColors *previewColors;
@end

NS_ASSUME_NONNULL_END
