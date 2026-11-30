#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

/// Contains the full native control frame and owns its disabled mouse sequence.
@interface GABackToolbarHostView : NSView
@property (nonatomic, strong, readonly) NSSegmentedControl *control;
@property (nonatomic, strong, readonly) NSMenu *history;
/// Allow the toolbar to select its native size through the transparent host.
@property (nonatomic) NSControlSize controlSize;
/// Target native alignment width, or zero for automatic segment sizing.
@property (nonatomic) CGFloat alignmentWidth;
- (instancetype)initWithImage:(NSImage *)image history:(NSMenu *)history
                       target:(id)target action:(SEL)action;
- (void)invalidate;
@end

NS_ASSUME_NONNULL_END
