#import "GAInputSidebarController.h"
#import "GAAppKit.h"
#import "GAListSupport.h"

// Each window needs its own identifier so AppKit keeps toolbar changes local.
NSToolbar *GAInputToolbar(id<NSToolbarDelegate> delegate) {
    NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:NSUUID.UUID.UUIDString];
    toolbar.delegate = delegate;
    toolbar.displayMode = NSToolbarDisplayModeIconOnly;
    if (@available(macOS 15.0, *)) toolbar.allowsDisplayModeCustomization = NO;
    return toolbar;
}

NSUInteger GAIndexOfToolbarItem(NSToolbar *toolbar, NSToolbarItemIdentifier identifier) {
    NSUInteger index = 0;
    for (NSToolbarItem *item in toolbar.items) {
        if ([item.itemIdentifier isEqualToString:identifier]) return index;
        index++;
    }
    return NSNotFound;
}

void GAReplaceToolbarItems(NSToolbar *toolbar, NSArray<NSToolbarItemIdentifier> *identifiers) {
    while (toolbar.items.count) [toolbar removeItemAtIndex:toolbar.items.count - 1];
    for (NSToolbarItemIdentifier identifier in identifiers)
        [toolbar insertItemWithItemIdentifier:identifier atIndex:toolbar.items.count];
}

NSWindowToolbarStyle GAInputToolbarStyle(BOOL hidden) {
    return hidden || GAUsesMacOS26Layout()
        ? NSWindowToolbarStyleUnified : NSWindowToolbarStyleUnifiedCompact;
}

void GAConfigureInputItem(NSToolbarItem *item, NSTextField *field) {
    item.label = GAInputPlaceholder();
    item.view = field;
    if (@available(macOS 26.0, *)) item.bordered = YES;
    item.visibilityPriority = NSToolbarItemVisibilityPriorityHigh;
}

@interface GAInputSidebarController ()
@property (nonatomic, weak) NSSplitViewItem *splitItem;
@property (nonatomic) CGFloat lastExpandedWidth;
@property (nonatomic) GASearchField *sidebarInputField;
@property (nonatomic) NSLayoutConstraint *sidebarListTopConstraint;
@property (nonatomic, nullable) NSLayoutConstraint *pinnedSidebarListTopConstraint;
@property (nonatomic, copy) NSArray<NSLayoutConstraint *> *sidebarInputConstraints;
@property (nonatomic, copy, nullable) NSArray<NSLayoutConstraint *> *pinnedSidebarInputConstraints;
@property (nonatomic, nullable) NSLayoutConstraint *pinnedAccessoryHeightConstraint;
@property (nonatomic) BOOL sidebarAdjustsContentInsets;
@property (nonatomic) NSTableView *tableView;
@property (nonatomic) NSScrollView *scrollView;
@property (nonatomic) NSViewController *inputAccessory;
@property (nonatomic, nullable) NSLayoutConstraint *searchTopConstraint;
@end

NSSplitViewController *GAInputSidebarSplit(GAInputSidebarController *sidebar, NSViewController *detail,
                                          BOOL hidden, CGFloat width) {
    // AppKit restores this frame on first expansion, even if the window opened narrower.
    sidebar.lastExpandedWidth = width;
    [sidebar.view setFrameSize:NSMakeSize(width, NSHeight(sidebar.view.frame))];
    NSSplitViewController *split = [NSSplitViewController new];
    NSSplitViewItem *item = [NSSplitViewItem sidebarWithViewController:sidebar];
    sidebar.splitItem = item;
    item.minimumThickness = GAMinimumSidebarWidth;
    item.maximumThickness = GAMaximumSidebarWidth;
    item.canCollapse = NO;
    item.collapseBehavior = NSSplitViewItemCollapseBehaviorPreferResizingSiblingsWithFixedSplitView;
    item.collapsed = hidden;
    [split addSplitViewItem:item];
    NSSplitViewItem *content = [NSSplitViewItem splitViewItemWithViewController:detail];
    if (GAUsesMacOS26Layout()) {
        if (@available(macOS 26.0, *)) content.automaticallyAdjustsSafeAreaInsets = YES;
    }
    [split addSplitViewItem:content];
    return split;
}

void GALayoutOpeningSidebar(NSSplitViewController *split) {
    NSSplitViewItem *item = split.splitViewItems.firstObject;
    GAInputSidebarController *sidebar = (id)item.viewController;
    [sidebar prepareInputLayout];
    [split.view.window.contentView.superview layoutSubtreeIfNeeded];
    if (!item.collapsed) [split.splitView setPosition:sidebar.lastExpandedWidth ofDividerAtIndex:0];
}

void GAUpdateSidebarInsets(NSSplitViewController *split, BOOL hidden) {
    if (!GAUsesMacOS26Layout()) return;
    // Offset the accessory without changing the detail pane's safe area.
    CGFloat offset = hidden ? 0 : -8;
    split.view.additionalSafeAreaInsets = NSEdgeInsetsMake(offset, 0, 0, 0);
    split.splitViewItems.lastObject.viewController.view.additionalSafeAreaInsets = NSEdgeInsetsMake(-offset, 0, 0, 0);
}

void GASetSidebarCollapsed(NSWindow *window, NSSplitViewItem *item, BOOL hidden, dispatch_block_t completion) {
    if (window.isVisible && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
        [NSAnimationContext runAnimationGroup:^(__unused NSAnimationContext *context) {
            item.animator.collapsed = hidden;
        } completionHandler:completion];
    } else {
        item.collapsed = hidden;
        completion();
    }
}

// NSTableView can receive the first mouse-down only after touch-up. Record
// the original row without claiming the tap, scrolling or the context menu.
@interface GASidebarContact : NSGestureRecognizer
@property (nonatomic) id item;
@property (nonatomic) NSTimeInterval touchStart;
@property (nonatomic) NSTimeInterval touchEnd;
@property (nonatomic) BOOL nativePress;
@end

@implementation GASidebarContact
- (void)touchesBeganWithEvent:(NSEvent *)event {
    GAInputSidebarTable *table = (id)self.view;
    NSTouch *touch = [event touchesMatchingPhase:NSTouchPhaseBegan inView:nil].anyObject;
    self.nativePress = NO;
    self.touchStart = event.timestamp;
    self.touchEnd = 0;
    self.item = [table pressTargetAtRow:[table rowAtPoint:[touch locationInView:table]]];
}
- (BOOL)canBePreventedByGestureRecognizer:(NSGestureRecognizer *)other {
    // A table's own press takes over before asking for its context menu.
    self.nativePress = other.view == self.view && [other isKindOfClass:NSPressGestureRecognizer.class];
    return [super canBePreventedByGestureRecognizer:other];
}
- (void)touchesEndedWithEvent:(NSEvent *)event {
    self.touchEnd = event.timestamp;
    self.state = NSGestureRecognizerStateFailed;
}
- (void)touchesCancelledWithEvent:(NSEvent *)event {
    self.state = NSGestureRecognizerStateFailed;
}
- (void)reset {
    if (!self.touchEnd && !self.nativePress) self.item = nil;
    [super reset];
}
@end

@implementation GAInputSidebarTable {
    GASidebarContact *_contact;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        if (@available(macOS 27.0, *)) {
            _contact = [[GASidebarContact alloc] initWithTarget:nil action:NULL];
            _contact.allowedTouchTypes = NSTouchTypeMaskDirect;
            _contact.cancellableByScrollGesture = YES;
            [self addGestureRecognizer:_contact];
        }
    }
    return self;
}

- (id)pressTargetAtRow:(NSInteger)row { return nil; }

- (id)pressTargetForEvent:(NSEvent *)event previous:(id)previous {
    id item = _contact.item;
    _contact.item = nil;
    if (!GAEventIsContextClick(event) && event.clickCount == 2) return previous;
    // A hold is dated at the initial contact, before the enclosing touch event.
    if (GAMouseDownFromTouch(event, _contact.touchEnd) ||
        (_contact.nativePress && event.timestamp <= _contact.touchStart)) return item;
    return [self pressTargetAtRow:[self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]]];
}

- (void)selectAll:(id)sender {
    GAInputSidebarController *sidebar = self.target;
    [sidebar.sidebarInputField selectText:sender];
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    return item.action == @selector(selectAll:) || [super validateUserInterfaceItem:item];
}
@end

@implementation GAInputPreviewList
- (void)selectAll:(id)sender {
    [self.window.windowController tryToPerform:_cmd with:sender];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(selectAll:)) return YES;
    return ![self respondsToSelector:@selector(validateUserInterfaceItem:)] ||
        [(id<NSUserInterfaceValidations>)self validateUserInterfaceItem:item];
}
@end

static const CGFloat GASidebarInputSpacing = 9;

@implementation GAInputSidebarController

- (void)loadView {
    // The sidebar item + NSTableView Source List style provide the material.
    self.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 280, 760)];
}

- (void)setToolbarInputPlaceholder:(NSString *)placeholder {
    _toolbarInputPlaceholder = [placeholder copy];
    self.toolbarInputField.placeholderString = placeholder;
}

- (void)useInputInToolbar:(BOOL)toolbar windowWidth:(CGFloat)width {
    if (toolbar) {
        if (!_toolbarInputField) {
            _toolbarInputField = [GAGlyphInputField toolbarInputWithDelegate:self.sidebarInputField.delegate];
            _toolbarInputField.placeholderString = self.toolbarInputPlaceholder;
        }
        [_toolbarInputField limitWidthTo:width];
    }
    NSTextField *input = toolbar ? self.toolbarInputField : self.sidebarInputField;
    if (input == _inputField) return;
    // Both controls share one editor and undo history, one at a time.
    _inputField.selectable = NO;
    _inputField = input;
    _inputField.editable = YES;
}

- (void)updateToolbarInputWidthForWindow:(NSWindow *)window {
    if (_inputField == _toolbarInputField) [_toolbarInputField limitWidthTo:NSWidth(window.frame)];
}

- (void)installTable:(NSTableView *)table inputDelegate:(id<NSSearchFieldDelegate>)delegate {
    self.sidebarInputField = [GASearchField sidebarInputWithDelegate:delegate];
    _inputField = self.sidebarInputField;
    self.tableView = table;
    GAConfigureListTable(table, self);
    self.scrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrollView.hasVerticalScroller = YES;
    self.scrollView.autohidesScrollers = YES;
    self.scrollView.documentView = self.tableView;
    // Preserve AppKit's native Source List background setup before automatic inset adjustment.
    self.scrollView.contentInsets = NSEdgeInsetsMake(4, 0, 14, 0);
    CGFloat selectionBottomInset;
    if (@available(macOS 26.0, *)) {
        selectionBottomInset = 9;
        self.scrollView.drawsBackground = NO;
        self.tableView.backgroundColor = NSColor.clearColor;
    } else {
        selectionBottomInset = 10;
    }
    self.scrollView.contentView.additionalSafeAreaInsets = NSEdgeInsetsMake(0, 0, selectionBottomInset, 0);

    [self.view addSubview:self.sidebarInputField];
    [self.view addSubview:self.scrollView];

    BOOL tahoeLayout = GAUsesMacOS26Layout();
    NSLayoutGuide *safeArea = self.view.safeAreaLayoutGuide;
    self.sidebarListTopConstraint =
        [self.scrollView.topAnchor constraintEqualToAnchor:self.sidebarInputField.bottomAnchor
                                                  constant:GASidebarInputSpacing];
    [NSLayoutConstraint activateConstraints:@[
        [self.sidebarInputField.leadingAnchor constraintEqualToAnchor:
            tahoeLayout ? safeArea.leadingAnchor : self.view.leadingAnchor
                                                        constant:tahoeLayout ? 12 : 9],
        [self.sidebarInputField.trailingAnchor constraintEqualToAnchor:
            tahoeLayout ? safeArea.trailingAnchor : self.view.trailingAnchor
                                                         constant:tahoeLayout ? -12 : -9],
        self.sidebarListTopConstraint,
        [self.scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.scrollView.bottomAnchor constraintEqualToAnchor:
            tahoeLayout ? safeArea.bottomAnchor : self.view.bottomAnchor],
    ]];
}

- (void)viewDidAppear {
    [super viewDidAppear];
    [self prepareInputLayout];
}

- (void)prepareForOpeningInSplitView:(NSSplitViewController *)split hidden:(BOOL)hidden {
    if (@available(macOS 26.0, *)) [self enableScrollEdgeEffectForSplitViewItem:self.splitItem];
    GAUpdateSidebarInsets(split, hidden);
}

- (void)enableScrollEdgeEffectForSplitViewItem:(NSSplitViewItem *)item API_AVAILABLE(macos(26.0)) {
    [self view];
    self.searchTopConstraint.active = NO;
    self.searchTopConstraint = nil;
    self.sidebarListTopConstraint.active = NO;
    [self.sidebarInputField removeFromSuperview];

    NSView *content = [[NSView alloc] initWithFrame:
        NSMakeRect(0, 0, NSWidth(self.view.bounds),
                   self.sidebarInputField.fittingSize.height + GASidebarInputSpacing)];
    [content addSubview:self.sidebarInputField];
    self.sidebarInputConstraints = @[
        [self.sidebarInputField.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:12],
        [self.sidebarInputField.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
        [self.sidebarInputField.topAnchor constraintEqualToAnchor:content.topAnchor],
        [self.sidebarInputField.bottomAnchor constraintEqualToAnchor:content.bottomAnchor
                                                          constant:-GASidebarInputSpacing],
    ];
    [NSLayoutConstraint activateConstraints:self.sidebarInputConstraints];

    // Resolve at runtime so builds with an older SDK can use the public class.
    NSSplitViewItemAccessoryViewController *accessory =
        [NSClassFromString(@"NSSplitViewItemAccessoryViewController") new];
    accessory.automaticallyAppliesContentInsets = NO;
    if (@available(macOS 26.1, *)) {
        accessory.preferredScrollEdgeEffectStyle =
            [NSClassFromString(@"NSScrollEdgeEffectStyle") softStyle];
    }
    accessory.view = content;
    self.inputAccessory = accessory;
    self.sidebarListTopConstraint =
        [self.scrollView.topAnchor constraintEqualToAnchor:self.view.topAnchor];
    self.sidebarListTopConstraint.active = YES;
    [item addTopAlignedAccessoryViewController:accessory];
}

- (void)prepareInputLayout {
    self.searchTopConstraint.active = NO;
    self.searchTopConstraint = nil;
    if (self.inputAccessory) return;
    NSLayoutGuide *guide = (NSLayoutGuide *)self.view.window.contentLayoutGuide;
    if (!guide) return;

    self.searchTopConstraint = [self.sidebarInputField.topAnchor constraintEqualToAnchor:guide.topAnchor constant:-1];
    self.searchTopConstraint.active = YES;
}

- (CGFloat)expandedWidth {
    return self.splitItem.collapsed ? self.lastExpandedWidth : NSWidth(self.view.frame);
}

- (void)setSidebarContentTopPinned:(BOOL)pinned {
    if (pinned == (self.pinnedSidebarInputConstraints != nil)) return;
    if (pinned) self.lastExpandedWidth = NSWidth(self.view.frame);
    self.pinnedSidebarListTopConstraint.active = NO;
    self.pinnedSidebarListTopConstraint = nil;
    self.sidebarListTopConstraint.active = !pinned;
    if (pinned) {
        NSEdgeInsets insets = self.scrollView.contentInsets;
        NSPoint origin = self.scrollView.contentView.bounds.origin;
        self.sidebarAdjustsContentInsets = self.scrollView.automaticallyAdjustsContentInsets;
        self.scrollView.automaticallyAdjustsContentInsets = NO;
        self.scrollView.contentInsets = insets;
        [self.scrollView tile];
        [self.scrollView.contentView scrollToPoint:origin];
        [self.scrollView reflectScrolledClipView:self.scrollView.contentView];
        NSRect inputFrame = [self.view convertRect:self.sidebarInputField.bounds fromView:self.sidebarInputField];
        self.searchTopConstraint.active = NO;
        if (self.inputAccessory) {
            NSView *host = self.inputAccessory.view;
            self.pinnedAccessoryHeightConstraint =
                [host.heightAnchor constraintEqualToConstant:NSHeight(host.frame)];
            self.pinnedAccessoryHeightConstraint.active = YES;
            [NSLayoutConstraint deactivateConstraints:self.sidebarInputConstraints];
            [self.sidebarInputField removeFromSuperview];
            [self.view addSubview:self.sidebarInputField positioned:NSWindowAbove relativeTo:self.scrollView];
        }
        CGFloat inputTop = GATopOffsetInView(self.view, inputFrame);
        NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
            [self.sidebarInputField.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:inputTop],
            [self.sidebarInputField.heightAnchor constraintEqualToConstant:NSHeight(inputFrame)],
        ]];
        if (self.inputAccessory) {
            [constraints addObjectsFromArray:@[
                [self.sidebarInputField.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor
                                                                   constant:NSMinX(inputFrame)],
                [self.sidebarInputField.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor
                                                                    constant:NSMaxX(inputFrame) - NSWidth(self.view.bounds)],
            ]];
        }
        self.pinnedSidebarInputConstraints = constraints;
        [NSLayoutConstraint activateConstraints:constraints];
        NSRect frame = self.scrollView.frame;
        CGFloat top = GATopOffsetInView(self.view, frame);
        self.pinnedSidebarListTopConstraint =
            [self.scrollView.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:top];
        self.pinnedSidebarListTopConstraint.active = YES;
    } else {
        [NSLayoutConstraint deactivateConstraints:self.pinnedSidebarInputConstraints];
        self.pinnedSidebarInputConstraints = nil;
        if (self.inputAccessory) {
            [self.sidebarInputField removeFromSuperview];
            [self.inputAccessory.view addSubview:self.sidebarInputField];
            [NSLayoutConstraint activateConstraints:self.sidebarInputConstraints];
            self.pinnedAccessoryHeightConstraint.active = NO;
            self.pinnedAccessoryHeightConstraint = nil;
        } else {
            [self prepareInputLayout];
        }
        NSPoint origin = self.scrollView.contentView.bounds.origin;
        self.scrollView.automaticallyAdjustsContentInsets = self.sidebarAdjustsContentInsets;
        [self.scrollView tile];
        [self.scrollView.contentView scrollToPoint:origin];
        [self.scrollView reflectScrolledClipView:self.scrollView.contentView];
    }
}

- (void)viewDidLayout {
    [super viewDidLayout];
    [self.tableView sizeLastColumnToFit];
}

@end
