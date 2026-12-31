#import "GACollectionHistory.h"

// Multiple reads can finish in one event. Keep each edit independent while
// letting Foundation group inverse operations and native text edits itself.
void GARecordHistoryAction(NSUndoManager *history, NSString *name, id target, void (^handler)(id)) {
    if (!history.undoRegistrationEnabled) return;
    BOOL group = !history.groupingLevel && !history.isUndoing && !history.isRedoing;
    BOOL automatic = group && history.groupsByEvent;
    if (automatic) history.groupsByEvent = NO;
    if (group) [history beginUndoGrouping];
    [history registerUndoWithTarget:target handler:handler];
    [history setActionName:name];
    if (group) [history endUndoGrouping];
    if (automatic) history.groupsByEvent = YES;
}

// NSUndoManager owns all actions, invocation targets and inverse operations.
// Only the order of nonempty top-level groups is shared between managers.
@interface GAHistoryGroup : NSObject
@property (nonatomic) NSUInteger order;
@property (nonatomic) NSHashTable *targets;
@property (nonatomic) GACollectionHistory *returnStep;
@end
@implementation GAHistoryGroup
@end

@implementation GACollectionHistory {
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

// Foundation can only append a group, which would also clear unrelated redo.
// Keep this one operation in its own manager and merge it at its original order.
- (void)insertReturnStep:(GACollectionHistory *)step {
    GAHistoryGroup *action = step->_past.lastObject;
    if (!action) return;
    GAHistoryGroup *group = [GAHistoryGroup new];
    group.returnStep = step;
    group.targets = action.targets;
    group.order = action.order;
    NSUInteger index = _past.count;
    while (index && _past[index - 1].order > group.order) index--;
    [_past insertObject:group atIndex:index];
}

- (GACollectionHistory *)externalUndoHistory {
    return self.sharedHistory && self.sharedHistory->_past.lastObject.order > _past.lastObject.order
        ? self.sharedHistory : _past.lastObject.returnStep;
}

- (GACollectionHistory *)externalRedoHistory {
    return self.sharedHistory && self.sharedHistory->_future.lastObject.order > _future.lastObject.order
        ? self.sharedHistory : _future.lastObject.returnStep;
}

- (BOOL)canUndo { return super.canUndo || self.externalUndoHistory.canUndo; }
- (BOOL)canRedo { return super.canRedo || self.externalRedoHistory.canRedo; }
- (NSString *)undoActionName { return self.externalUndoHistory.undoActionName ?: super.undoActionName; }
- (NSString *)redoActionName { return self.externalRedoHistory.redoActionName ?: super.redoActionName; }
- (NSString *)undoMenuItemTitle { return self.externalUndoHistory.undoMenuItemTitle ?: super.undoMenuItemTitle; }
- (NSString *)redoMenuItemTitle { return self.externalRedoHistory.redoMenuItemTitle ?: super.redoMenuItemTitle; }

// An isolated step stays in the window’s ordering through both directions of replay.
- (void)replayReturnStep:(GACollectionHistory *)step undo:(BOOL)undo {
    NSMutableArray<GAHistoryGroup *> *from = undo ? _past : _future;
    NSMutableArray<GAHistoryGroup *> *to = undo ? _future : _past;
    GAHistoryGroup *group = from.lastObject;
    [from removeLastObject];
    if (undo) [step undo];
    else [step redo];
    GAHistoryGroup *inverse = (undo ? step->_future : step->_past).lastObject;
    group.order = inverse.order;
    group.targets = inverse.targets;
    [to addObject:group];
}

- (void)undo {
    GACollectionHistory *history = self.externalUndoHistory;
    if (!history) [super undo];
    else if (history == self.sharedHistory) [history undo];
    else [self replayReturnStep:history undo:YES];
}

- (void)redo {
    GACollectionHistory *history = self.externalRedoHistory;
    if (!history) [super redo];
    else if (history == self.sharedHistory) [history redo];
    else [self replayReturnStep:history undo:NO];
}
@end
