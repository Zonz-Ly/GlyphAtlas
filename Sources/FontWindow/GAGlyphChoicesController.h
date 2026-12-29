#import "GAGlyphList.h"

NS_ASSUME_NONNULL_BEGIN

/// A temporary native list with its own highlight, sizing and command routing.
/// Source selection and edits stay with the caller through these callbacks.
@interface GAGlyphChoicesController : NSViewController <NSPopoverDelegate, GAGlyphPopoverNavigation>
@property (nonatomic, copy, nullable) BOOL (^onNavigationKey)(NSEvent *event);
@property (nonatomic, readonly, getter=isTrackingSelection) BOOL trackingSelection;
@property (nonatomic, copy, nullable) void (^onTrackingSelectionEnded)(void);
/// Bind the initial rows or update an open popover in place.
- (void)updateRows:(NSArray<GAGlyphListRow *> *)rows appliedRow:(NSInteger)appliedRow
     maximumHeight:(CGFloat)height
        onActivate:(void (^)(GACharacterGroup *, GAGlyphVariant *, BOOL insert))activate
          onDelete:(void (^)(GAGlyphListRow *, NSEvent *event))deleteRow;
- (BOOL)performCandidateNavigationForEvent:(NSEvent *)event;
@end

NS_ASSUME_NONNULL_END
