#import <AppKit/AppKit.h>

@class GAGlyphVariant;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *GAVariantDisplayName(GAGlyphVariant *variant);
/// Both list presentations send commands to the same selection owner.
@protocol GAGlyphListActions <NSObject, NSUserInterfaceValidations>
- (void)copy:(nullable id)sender;
- (BOOL)performGlyphListKeyEvent:(NSEvent *)event horizontal:(BOOL)horizontal;
- (void)activateSelectedVariantWithModifiers:(NSEventModifierFlags)modifiers;
- (void)selectGlyphGalleryItemAtIndex:(NSUInteger)index;
@end

/// Draws only the glyph itself. List presentations provide selection and
/// background; this view deliberately does not draw chrome.
@interface GAGlyphView : NSView
@property (nonatomic, strong, nullable) GAGlyphVariant *variant;
@property (nonatomic, strong, nullable) NSColor *foregroundColor;
@property (nonatomic) CGFloat emSize;
- (void)setBackgroundStyle:(NSBackgroundStyle)backgroundStyle;
@end

@interface GAVariantRowView : NSTableRowView
@end

@interface GAVariantCellView : NSTableCellView
@property (nonatomic) BOOL showsGlyphThumbnail;
- (void)configureWithVariant:(GAGlyphVariant *)variant;
+ (CGFloat)rowHeightForVariant:(GAGlyphVariant *)variant;
@property (nonatomic, readonly) NSSize fullyExpandedSize;
@end

FOUNDATION_EXPORT const CGFloat GAGlyphPopoverMaximumWidth;

/// Shared content and sizing for gallery and grid information popovers.
@interface GAGlyphInformationController : NSViewController
- (void)setVariant:(GAGlyphVariant *)variant;
@end

NS_ASSUME_NONNULL_END
