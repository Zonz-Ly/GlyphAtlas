#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, GAPreviewColorRole) {
    GAPreviewColorGlyph,
    GAPreviewColorBackground,
    GAPreviewColorBoundingBox,
};

/// Per-window preview overrides. Sidebar controls retain their system colors.
@interface GAPreviewColors : NSObject
@property(nonatomic, readonly) NSControlStateValue systemState;
@property(nonatomic, copy, readonly) NSDictionary<NSString *, NSData *> *representation;
@property(nonatomic, readonly) NSColor *comparisonTitleColor;
@property(nonatomic, readonly) NSColor *comparisonSourceColor;
@property(nonatomic, readonly) NSColor *comparisonSeparatorColor;
- (instancetype)initWithRepresentation:(nullable NSDictionary<NSString *, NSData *> *)representation;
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

@protocol GAPreviewColorTarget <NSObject>
@property(nonatomic, readonly) BOOL hasFonts;
@property(nonatomic, readonly) GAPreviewColors *previewColors;

- (void)applyPreviewColorRepresentation:(NSDictionary<NSString *, NSData *> *)representation;

- (void)setPreviewColor:(nullable NSColor *)color forRole:(GAPreviewColorRole)role;

@end
NS_ASSUME_NONNULL_END
