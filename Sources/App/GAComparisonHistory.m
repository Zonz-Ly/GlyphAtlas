#import "GAComparisonHistory.h"

// NSUndoManager owns all actions, invocation targets and inverse operations.
// Only the ordering of nonempty top-level groups needs to cross managers.
@interface GAHistoryGroup : NSObject
@property (nonatomic) NSUInteger order;
@property (nonatomic, strong) NSHashTable *targets;
@end
@implementation GAHistoryGroup
@end

@implementation GAComparisonHistory {
    NSMutableArray<GAHistoryGroup *> *_past;
    NSMutableArray<GAHistoryGroup *> *_future;
    GAHistoryGroup *_current;
    NSObject *_emptyMarker;
    BOOL _emptyNestedGroup;
}

- (instancetype)init {
    if ((self = [super init])) {
        _past = [NSMutableArray array];
        _future = [NSMutableArray array];
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserver:self selector:@selector(willReplay:) name:NSUndoManagerWillUndoChangeNotification object:self];
        [center addObserver:self selector:@selector(willReplay:) name:NSUndoManagerWillRedoChangeNotification object:self];
        [center addObserver:self selector:@selector(didReplay:) name:NSUndoManagerDidUndoChangeNotification object:self];
        [center addObserver:self selector:@selector(didReplay:) name:NSUndoManagerDidRedoChangeNotification object:self];
    }
    return self;
}

- (void)willReplay:(NSNotification *)note {
    [([note.name isEqual:NSUndoManagerWillUndoChangeNotification] ? _past : _future) removeLastObject];
    _current = nil;
}

- (void)didReplay:(NSNotification *)note {
    // Foundation closes the inverse undo group internally during Undo.
    _current = nil;
}

// Multiple reads can finish in one event. Keep each edit independent while
// letting Foundation group inverse operations and native text edits itself.
- (void)recordAction:(NSString *)name target:(id)target handler:(void (^)(id))handler {
    if (!self.undoRegistrationEnabled) return;
    BOOL group = !self.groupingLevel && !self.isUndoing && !self.isRedoing;
    BOOL automatic = group && self.groupsByEvent;
    if (automatic) self.groupsByEvent = NO;
    if (group) [self beginUndoGrouping];
    [self registerUndoWithTarget:target handler:handler];
    [self setActionName:name];
    if (group) [self endUndoGrouping];
    if (automatic) self.groupsByEvent = YES;
}

- (void)recordTarget:(id)target {
    if (!self.undoRegistrationEnabled) return;
    _emptyNestedGroup = NO;
    static NSUInteger sequence;
    if (!_current) {
        if (!self.isUndoing && !self.isRedoing) [_future removeAllObjects];
        _current = [GAHistoryGroup new];
        _current.targets = [NSHashTable hashTableWithOptions:NSPointerFunctionsWeakMemory |
                                                            NSPointerFunctionsObjectPointerPersonality];
        NSMutableArray *stack = self.isUndoing ? _future : _past;
        [stack addObject:_current];
    }
    [_current.targets addObject:target];
    _current.order = ++sequence;
}

- (void)registerUndoWithTarget:(id)target handler:(void (^)(id))handler {
    [super registerUndoWithTarget:target handler:handler];
    [self recordTarget:target];
}

- (void)registerUndoWithTarget:(id)target selector:(SEL)selector object:(id)object {
    [super registerUndoWithTarget:target selector:selector object:object];
    [self recordTarget:target];
}

- (id)prepareWithInvocationTarget:(id)target {
    id proxy = [super prepareWithInvocationTarget:target];
    [self recordTarget:target];
    return proxy;
}

- (void)beginUndoGrouping {
    [super beginUndoGrouping];
    _emptyNestedGroup = self.groupingLevel > 1;
}

- (void)endUndoGrouping {
    if (!self.undoRegistrationEnabled) return;
    BOOL top = self.groupingLevel == 1;
    // Foundation keeps a group even when it closes without any operations.
    // Give it a unique removable target so it cannot consume the next Undo.
    if ((!_current || _emptyNestedGroup) && !self.isUndoing) {
        if (!_emptyMarker) _emptyMarker = [NSObject new];
        [super registerUndoWithTarget:_emptyMarker handler:^(__unused id target) {}];
        if (!self.isRedoing) [_future removeAllObjects];
    }
    [super endUndoGrouping];
    _emptyNestedGroup = NO;
    if (top) {
        if (_emptyMarker) [super removeAllActionsWithTarget:_emptyMarker];
        _emptyMarker = nil;
        _current = nil;
    }
}

- (void)removeAllActions {
    [super removeAllActions];
    [_past removeAllObjects];
    [_future removeAllObjects];
    _current = nil;
    _emptyMarker = nil;
}

- (void)removeAllActionsWithTarget:(id)target {
    [super removeAllActionsWithTarget:target];
    for (NSMutableArray *stack in @[_past, _future]) {
        for (NSUInteger i = stack.count; i > 0; i--) {
            GAHistoryGroup *group = stack[i - 1];
            if (![group.targets containsObject:target]) continue;
            [group.targets removeObject:target];
            if (group.targets.count) continue;
            if (group == _current) _current = nil;
            [stack removeObjectAtIndex:i - 1];
        }
    }
}

- (GAComparisonHistory *)newerSharedUndo {
    return self.sharedHistory && self.sharedHistory->_past.lastObject.order > _past.lastObject.order
        ? self.sharedHistory : nil;
}

- (GAComparisonHistory *)newerSharedRedo {
    return self.sharedHistory && self.sharedHistory->_future.lastObject.order > _future.lastObject.order
        ? self.sharedHistory : nil;
}

- (BOOL)canUndo { return super.canUndo || self.sharedHistory.canUndo; }
- (BOOL)canRedo { return super.canRedo || self.sharedHistory.canRedo; }
- (NSString *)undoActionName { return self.newerSharedUndo.undoActionName ?: super.undoActionName; }
- (NSString *)redoActionName { return self.newerSharedRedo.redoActionName ?: super.redoActionName; }
- (NSString *)undoMenuItemTitle { return self.newerSharedUndo.undoMenuItemTitle ?: super.undoMenuItemTitle; }
- (NSString *)redoMenuItemTitle { return self.newerSharedRedo.redoMenuItemTitle ?: super.redoMenuItemTitle; }

- (void)undo {
    GAComparisonHistory *history = self.newerSharedUndo;
    if (history) [history undo];
    else [super undo];
}

- (void)redo {
    GAComparisonHistory *history = self.newerSharedRedo;
    if (history) [history redo];
    else [super redo];
}
@end
