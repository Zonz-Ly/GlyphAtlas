#import <AppKit/AppKit.h>

@class GAGlyphVariant;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *GAVariantDisplayName(GAGlyphVariant *variant);
/// Draws only the glyph itself. List presentations provide selection and
/// background; this view deliberately does not draw chrome.
@interface GAGlyphView : NSView
@property (nonatomic, strong, nullable) GAGlyphVariant *variant;
@property (nonatomic, strong, nullable) NSColor *foregroundColor;
@property (nonatomic) CGFloat emSize;
- (void)setBackgroundStyle:(NSBackgroundStyle)backgroundStyle;
@end

@interface GASourceListRowView : NSTableRowView
@end

@interface GAVariantRowView : GASourceListRowView
@end

@interface GAVariantCellView : NSTableCellView
- (void)configureWithVariant:(GAGlyphVariant *)variant;
/// Update an already bound row after its identity and labels have been verified.
- (void)updateThumbnail:(GAGlyphVariant *)variant;
+ (CGFloat)rowHeightForVariant:(GAGlyphVariant *)variant;
/// For an offscreen sizing cell only. Updates its labels without building the thumbnail or badges.
- (NSSize)measureVariant:(GAGlyphVariant *)variant;
@end

FOUNDATION_EXPORT const CGFloat GAGlyphPopoverMaximumWidth;
FOUNDATION_EXPORT const CGFloat GAGlyphPopoverHeightFraction;

/// Host-owned navigation; each popover retains its local commands.
@protocol GAGlyphPopoverNavigation <NSObject>
@property (nonatomic, copy, nullable) BOOL (^onNavigationKey)(NSEvent *event);
@end

/// Shared content and sizing for gallery and grid information popovers.
@interface GAGlyphInformationController : NSViewController <GAGlyphPopoverNavigation>
@property (nonatomic, copy, nullable) BOOL (^onNavigationKey)(NSEvent *event);
@property (nonatomic, readonly, getter=isScrollable) BOOL scrollable;
- (void)setVariant:(GAGlyphVariant *)variant inWindow:(NSWindow *)window;
@end

NS_ASSUME_NONNULL_END
