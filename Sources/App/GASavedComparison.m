#import "GASavedComparison.h"
#import "GAComparisonWindowController.h"
#import "Views/GAComparisonLayout.h"

@implementation GASavedComparison {
    NSArray *_importedFonts;
    NSUInteger _previewRevision;
    BOOL _hasMissing;
}

- (instancetype)init {
    if ((self = [super init])) {
        _windows = NSHashTable.weakObjectsHashTable;
        _history = [GAComparisonHistory new];
        _history.groupsByEvent = NO;
        _snapshot = @{};
    }
    return self;
}

- (instancetype)initWithSamples:(NSArray<GAComparisonSample *> *)samples {
    if ((self = [self init])) _members = [samples valueForKey:@"member"];
    return self;
}

- (instancetype)initWithName:(NSString *)name snapshot:(NSDictionary *)snapshot {
    if ((self = [self init])) {
        _name = name.copy;
        _snapshot = snapshot.copy;
        _importSource = snapshot[@"fontBookSource"];
        if (_importSource) _importedFonts = snapshot[@"fonts"];
    }
    return self;
}

// Naming a temporary list keeps its existing undo and redo on the same stack.
// In particular, a later edit in another window invalidates any pre-save redo.
- (void)nameTemporaryList:(NSString *)name snapshot:(NSDictionary *)snapshot {
    _name = name.copy;
    _snapshot = snapshot.copy;
    _previewRevision++;
    NSNumber *pin = snapshot[@"pinnedIndex"];
    if (pin && pin.unsignedIntegerValue < _members.count) _savedPin = _members[pin.unsignedIntegerValue];
}

- (BOOL)isEmpty { return [self.snapshot[@"fonts"] count] == 0; }

- (void)forgetImport {
    _importSource = nil;
    _importedFonts = nil;
    NSMutableDictionary *value = _snapshot.mutableCopy;
    [value removeObjectForKey:@"fontBookSource"];
    _snapshot = value.copy;
}

- (void)renameTo:(NSString *)name numbered:(BOOL)numbered {
    _name = name.copy;
    if (_importSource) [self forgetImport];
    NSMutableDictionary *value = _snapshot.mutableCopy;
    value[@"numberedTitle"] = numbered ? @YES : nil;
    _snapshot = value.copy;
}

- (void)detach {
    _deleted = YES;
    [self.history removeAllActions];
    for (GAComparisonWindowController *window in self.windows.allObjects) [window detachSavedList];
}

// restoreReferences returns successful occurrences in order. Identical references
// either all resolve or all fail. Keep missing slots out of the visible samples.
- (void)loadIfNeeded:(NSArray<GAComparisonSample *> *)samples {
    if (_members && _hasMissing) {
        // Another opening may make a formerly missing file available. Reuse
        // its occurrence so that pins and history continue to refer to it.
        BOOL recovered = NO;
        _hasMissing = NO;
        NSUInteger index = 0;
        for (GAComparisonMember *member in _members) {
            if (index < samples.count && [member.reference isEqual:samples[index].choice.reference]) {
                if (!member.choice) {
                    [member resolveWithChoice:samples[index].choice];
                    recovered = YES;
                }
                index++;
            }
            if (!member.choice) _hasMissing = YES;
        }
        if (recovered) for (GAComparisonWindowController *window in self.windows)
            [window refreshListMembersAdopting:NO];
    }
    if (_members) return;
    NSArray *fonts = _snapshot[@"fonts"];
    NSMutableArray *members = [NSMutableArray arrayWithCapacity:fonts.count];
    NSUInteger next = 0;
    for (NSDictionary *ref in fonts) {
        GAComparisonMember *member = next < samples.count ? samples[next].member : nil;
        if (member && (samples.count == fonts.count || [ref isEqual:member.reference])) next++;
        else member = [[GAComparisonMember alloc] initWithMissingReference:ref];
        [members addObject:member];
    }
    _members = members.copy;
    _hasMissing = next < fonts.count;
    NSNumber *index = _snapshot[@"pinnedIndex"];
    _savedPin = index && index.unsignedIntegerValue < members.count ? members[index.unsignedIntegerValue] : nil;
}

- (void)updateImport:(NSDictionary *)snapshot choices:(NSArray<GAFontChoice *> *)choices {
    if ([_snapshot[@"fonts"] isEqual:snapshot[@"fonts"]] && _members && !_hasMissing) return;
    // A fresh import replaces the base contents. An old edit must never restore
    // a previous version of that collection over the new import.
    [self.history removeAllActions];
    _snapshot = snapshot.copy;
    _importSource = snapshot[@"fontBookSource"];
    _importedFonts = snapshot[@"fonts"];
    _members = nil;
    [self loadIfNeeded:[GAComparisonSample samplesForChoices:choices]];
    for (GAComparisonWindowController *window in self.windows) [window refreshListMembersAdopting:NO];
}

- (void)publish:(NSMutableDictionary *)value {
    if (!_name || _deleted) return;
    NSUInteger pin = _savedPin ? [_members indexOfObjectIdenticalTo:_savedPin] : NSNotFound;
    value[@"pinnedIndex"] = pin == NSNotFound ? nil : @(pin);
    NSMutableArray *fonts = [NSMutableArray arrayWithCapacity:_members.count];
    for (GAComparisonMember *member in _members) [fonts addObject:member.reference];
    value[@"fonts"] = fonts.copy;
    if (_importSource) value[@"fontBookSource"] = [_importedFonts isEqual:fonts] ? _importSource : nil;
    _snapshot = value.copy;
    if (self.persist) self.persist(self);
}

- (void)savePreview:(NSDictionary *)preview pin:(GAComparisonMember *)pin from:(GAComparisonWindowController *)owner {
    NSMutableDictionary *value = _snapshot.mutableCopy;
    [value addEntriesFromDictionary:preview];
    _previewRevision++;
    // A pin that couldn't be loaded cannot be explicitly unpinned here.
    if (pin || _savedPin.choice) _savedPin = pin;
    [self publish:value];
    for (GAComparisonWindowController *window in self.windows)
        if (window != owner) [window receiveSavedPreview];
}

// Only membership belongs to the shared undo stack. Each viewer captures its
// own pin, selection and reading position, with no strong reference to a window.
- (void)recordChange:(GAComparisonChange)change action:(NSString *)action inWindow:(GAComparisonWindowController *)owner {
    NSArray *before = _members;
    GAComparisonMember *pin = _savedPin;
    NSUInteger revision = _previewRevision;
    NSMapTable *views = NSMapTable.weakToStrongObjectsMapTable;
    for (GAComparisonWindowController *window in self.windows)
        [views setObject:[window restoreViewForChange:change originatingHere:window == owner] forKey:window];
    __weak GAComparisonWindowController *origin = owner;
    GAComparisonHistory *history = self.history;
    BOOL group = !history.isUndoing && !history.isRedoing;
    if (group) [history beginUndoGrouping];
    [history registerUndoWithTarget:self handler:^(GASavedComparison *list) {
        [list recordChange:change action:action inWindow:origin];
        list->_members = before;
        if (list->_previewRevision == revision) list->_savedPin = pin;
        [list publish:list.snapshot.mutableCopy];
        for (GAComparisonWindowController *window in list.windows) {
            dispatch_block_t restore = [views objectForKey:window];
            if (restore) restore();
            else [window refreshListMembersAdopting:NO];
        }
    }];
    [history setActionName:action];
    if (group) [history endUndoGrouping];
}

- (void)commitRows:(NSArray<GAComparisonSample *> *)samples from:(GAComparisonWindowController *)owner adopting:(BOOL)adopt {
    NSMutableArray<GAComparisonMember *> *next = [NSMutableArray arrayWithCapacity:samples.count];
    for (GAComparisonSample *sample in samples) [next addObject:sample.member];
    // Missing fonts remain immediately before their next surviving neighbour.
    // Undo restores the exact full order, even when all visible rows were removed.
    if (_hasMissing) {
        NSSet *survivors = [NSSet setWithArray:next];
        NSMapTable *gaps = NSMapTable.strongToStrongObjectsMapTable;
        NSMutableArray *missing = [NSMutableArray array];
        for (GAComparisonMember *member in _members) {
            if (!member.choice) [missing addObject:member];
            else if (missing.count && [survivors containsObject:member]) {
                [gaps setObject:missing forKey:member];
                missing = [NSMutableArray array];
            }
        }
        NSMutableArray *full = [NSMutableArray array];
        for (GAComparisonMember *member in next) {
            NSArray *gap = [gaps objectForKey:member];
            if (gap) [full addObjectsFromArray:gap];
            [full addObject:member];
        }
        [full addObjectsFromArray:missing];
        next = full;
    }
    if ([_members isEqual:next]) return;
    _members = next.copy;
    [self publish:_snapshot.mutableCopy];
    for (GAComparisonWindowController *window in self.windows)
        if (window != owner) [window refreshListMembersAdopting:adopt];
}
@end
