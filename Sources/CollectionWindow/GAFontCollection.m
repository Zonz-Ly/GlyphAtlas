#import "GAFontCollection.h"
#import "GACollectionWindowController.h"
#import "GACollectionLayout.h"

NSUInteger GACollectionReplacementIndex(NSArray *before, NSUInteger index, NSArray *after, BOOL (^same)(id, id)) {
    if (index >= before.count) return NSNotFound;
    id font = before[index];
    NSUInteger earlier = 0;
    for (NSUInteger i = 0; i < index; i++) if (same(before[i], font)) earlier++;
    for (NSUInteger i = 0; i < after.count; i++) {
        if (!same(after[i], font)) continue;
        if (!earlier) return i;
        earlier--;
    }
    return NSNotFound;
}

#pragma mark - Collection member

// A history record identifies an occurrence, not a file. Its initial choice or
// missing reference is immutable. Each list resolves it to a local live member.
@interface GACollectionOccurrence : NSObject
@property (nonatomic) GAFontChoice *choice;
@property (nonatomic) NSDictionary *missing;
@end
@implementation GACollectionOccurrence
@end

@interface GAFontCollectionMember ()
@property (nonatomic, weak) GACollectionOccurrence *occurrence;
@property (nonatomic, readonly) NSDictionary *reference;
@property (nonatomic, nullable) GAFontChoice *choice;
@end

@implementation GAFontCollectionMember {
    NSDictionary *_missingReference;
}
- (instancetype)initWithChoice:(GAFontChoice *)choice {
    if ((self = [super init])) _choice = choice;
    return self;
}

- (instancetype)initWithMissingReference:(NSDictionary *)reference {
    if ((self = [super init])) _missingReference = reference;
    return self;
}

- (void)resolveWithChoice:(GAFontChoice *)choice {
    if ([_missingReference isEqual:choice.reference]) {
        _choice = choice;
        _missingReference = nil;
    }
}

- (NSDictionary *)reference { return self.choice.reference ?: _missingReference; }
@end

#pragma mark - Membership history

NSString *GACollectionChangeName(GACollectionChange change) {
    switch (change) {
        case GACollectionChangeCopyFont:
        case GACollectionChangeAddFonts: return NSLocalizedString(@"Add Fonts", @"Undo adding collection fonts");
        case GACollectionChangeRemoveFont: return NSLocalizedString(@"Remove from Collection", @"Remove a font from the collection only");
        case GACollectionChangeUnpin: return NSLocalizedString(@"Unpin", @"Unpin reference font");
        case GACollectionChangePlacePin:
        case GACollectionChangeMoveFont: return NSLocalizedString(@"Move Font", @"Undo moving a collection font");
        case GACollectionChangeSwitch: return NSLocalizedString(@"Switch Collection", @"Return to an unsaved collection");
    }
}

@interface GACollectionEdit ()
@property (nonatomic) NSUInteger order;
@property (nonatomic) GACollectionChange change;
@property (nonatomic) NSArray<GACollectionOccurrence *> *members;
@property (nonatomic) GACollectionOccurrence *pin;
@property (nonatomic) NSObject *previewRevision;
@property (nonatomic) GACollectionEdit *next;
@end
@implementation GACollectionEdit
- (NSString *)action { return GACollectionChangeName(_change); }
@end

// Viewing state belongs to one collection only, never to the shared history.
@interface GACollectionViews : NSObject
@property (nonatomic, weak) NSObject *origin;
@property (nonatomic) NSMapTable<NSObject *, dispatch_block_t> *restores;
@end
@implementation GACollectionViews
@end

#pragma mark - Collection identity

@implementation GAFontCollection {
    NSArray<GAFontCollectionMember *> *_importedMembers;
    NSMapTable<GACollectionOccurrence *, GAFontCollectionMember *> *_liveMembers;
    NSMapTable<GACollectionEdit *, GACollectionViews *> *_views;
    NSObject *_previewRevision;
    __weak GAFontCollection *_source;
    NSUInteger _sourceDeletion;
    NSArray<GACollectionOccurrence *> *_originalOrder;
    BOOL _hasMissing;
}

- (instancetype)init {
    if ((self = [super init])) {
        _windows = NSHashTable.weakObjectsHashTable;
        _previewRevision = [NSObject new];
        _snapshot = @{};
    }
    return self;
}

- (instancetype)initWithSamples:(NSArray<GACollectionSample *> *)samples {
    if ((self = [self init])) _members = [samples valueForKey:@"member"];
    return self;
}

- (instancetype)initWithName:(NSString *)name snapshot:(NSDictionary *)snapshot {
    if ((self = [self init])) {
        _name = name.copy;
        _snapshot = snapshot.copy;
        _importSource = snapshot[@"fontBookSource"];
    }
    return self;
}

- (void)removeWindow:(GACollectionWindowController *)window {
    [_windows removeObject:window];
    // A weak key alone can leave its value (including all the rows) alive.
    if (!_windows.count) _views = nil;
    for (GACollectionViews *views in _views.objectEnumerator)
        [views.restores removeObjectForKey:window.viewSession];
}

- (void)advancePreviewRevision {
    _previewRevision = [NSObject new];
    _views = nil;
}

// Naming a temporary collection keeps its existing undo and redo on the same stack.
// In particular, a later edit in another window invalidates any pre-save redo.
- (void)nameTemporaryCollection:(NSString *)name snapshot:(NSDictionary *)snapshot {
    _source = nil;
    _originalOrder = nil;
    _name = name.copy;
    _snapshot = snapshot.copy;
    [self advancePreviewRevision];
    NSNumber *pin = snapshot[@"pinnedIndex"];
    if (pin && pin.unsignedIntegerValue < _members.count) _savedPin = _members[pin.unsignedIntegerValue];
}

- (BOOL)hasMemberHistory { return _undoStep || _redoStep; }
- (BOOL)isEmpty { return [self.snapshot[@"fonts"] count] == 0; }

- (void)forgetImport {
    _importSource = nil;
    _importedMembers = nil;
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

- (void)discardDeletionRedo {
    if (!_cancelDeletionRedo) return;
    _cancelDeletionRedo();
    _cancelDeletionRedo = nil;
}

- (void)detach {
    [self discardDeletionRedo];
    _deleted = YES;
    _deletionCount++;
    _persist = nil;
    for (GACollectionWindowController *window in self.windows.allObjects) [window detachSavedCollection];
}

- (void)restoreWithName:(NSString *)name snapshot:(NSDictionary *)snapshot {
    // Keep the original imported members even when an edit hid the import marker.
    _name = name.copy;
    _snapshot = snapshot.copy;
    _deleted = NO;
}

#pragma mark - File references

+ (BOOL)refreshFileLocations:(NSArray<GACollectionSample *> *)samples {
    NSMutableDictionary *locations = [NSMutableDictionary dictionary];
    BOOL changed = NO;
    for (GACollectionSample *sample in samples) {
        GAFontChoice *choice = sample.choice;
        NSURL *source = [choice currentURLUsingCache:locations];
        if (source == choice.url || [choice.url.path isEqual:source.path]) continue;
        sample.member.choice = [[GAFontChoice alloc] initWithURL:source reference:choice.fileReference
                                               resource:choice.resource instance:choice.instance];
        changed = YES;
    }
    return changed;
}

- (NSArray<NSDictionary *> *)memberReferences { return [_members valueForKey:@"reference"]; }

- (GACollectionReferenceReader)referenceReader {
    NSArray<NSDictionary *> *saved = _snapshot[@"fonts"];
    // Capture immutable choices before another window can edit the order.
    // Missing occurrences keep their slots as NSNull.
    NSArray *choices = [_members valueForKey:@"choice"];
    return ^NSArray *(NSProgress *progress) {
        if (!choices.count) return saved;
        NSMutableDictionary *locations = [NSMutableDictionary dictionary];
        NSMutableArray<NSDictionary *> *updated;
        for (NSUInteger i = 0; i < choices.count; i++) {
            if (progress.cancelled) return nil;
            if (choices[i] == NSNull.null) continue;
            NSString *path = [[choices[i] currentURLUsingCache:locations] path];
            if ([path isEqual:saved[i][@"file"]]) continue;
            if (!updated) updated = saved.mutableCopy;
            NSMutableDictionary *ref = saved[i].mutableCopy;
            ref[@"file"] = path;
            updated[i] = ref;
        }
        return updated ?: saved;
    };
}

#pragma mark - Membership

// restoreReferences returns successful occurrences in order. Identical references
// either all resolve or all fail. Keep missing slots out of the visible samples.
- (void)loadIfNeeded:(NSArray<GACollectionSample *> *)samples {
    if (_members && _hasMissing) {
        // A file may have moved or another window edited the order during
        // the read. Resolve only missing occurrences, keeping their identities.
        NSMutableDictionary<NSDictionary *, GAFontChoice *> *choices = GAFontChoiceIndex();
        for (GACollectionSample *sample in samples) choices[sample.choice.reference] = sample.choice;
        BOOL recovered = NO;
        _hasMissing = NO;
        for (GAFontCollectionMember *member in _members) {
            if (member.choice) continue;
            GAFontChoice *choice = choices[member.reference];
            if (choice) {
                [member resolveWithChoice:choice];
                recovered = YES;
            } else _hasMissing = YES;
        }
        if (recovered) for (GACollectionWindowController *window in self.windows)
            [window refreshCollectionMembersAdopting:NO];
    }
    if (_members) return;
    NSArray *fonts = _snapshot[@"fonts"];
    NSMutableArray *members = [NSMutableArray arrayWithCapacity:fonts.count];
    NSUInteger next = 0;
    for (NSDictionary *ref in fonts) {
        GAFontCollectionMember *member = next < samples.count ? samples[next].member : nil;
        if (member && (samples.count == fonts.count || [ref isEqual:member.reference])) next++;
        else member = [[GAFontCollectionMember alloc] initWithMissingReference:ref];
        [members addObject:member];
    }
    _members = members.copy;
    if (_importSource) _importedMembers = _members;
    _hasMissing = next < fonts.count;
    NSNumber *index = _snapshot[@"pinnedIndex"];
    _savedPin = index && index.unsignedIntegerValue < members.count ? members[index.unsignedIntegerValue] : nil;
}

// A view owns the rendered rows. Only the occurrence and order are shared.
- (NSArray *)rowsReusing:(NSArray<GACollectionSample *> *)rows {
    if (!_members.count) return @[];
    if (_members.count == rows.count) {
        NSUInteger i = 0;
        while (i < rows.count && rows[i].member == _members[i]) i++;
        if (i == rows.count) return rows;
    }
    NSMapTable *local = rows.count ? NSMapTable.strongToStrongObjectsMapTable : nil;
    for (GACollectionSample *row in rows) [local setObject:row forKey:row.member];
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:_members.count];
    for (GAFontCollectionMember *member in _members) {
        if (!member.choice) continue;
        GACollectionSample *row = [local objectForKey:member];
        [result addObject:row ?: [[GACollectionSample alloc] initWithMember:member]];
    }
    return result.copy;
}

- (void)updateImport:(NSDictionary *)snapshot choices:(NSArray<GAFontChoice *> *)choices {
    if ([_snapshot[@"fonts"] isEqual:snapshot[@"fonts"]] && _members && !_hasMissing) return;
    [self discardDeletionRedo];
    // A fresh import replaces the base contents. An old edit must never restore
    // a previous version of that collection over the new import.
    _undoStep = _redoStep = nil;
    _liveMembers = nil;
    _views = nil;
    _snapshot = snapshot.copy;
    _importSource = snapshot[@"fontBookSource"];
    _members = nil;
    [self loadIfNeeded:[GACollectionSample samplesForChoices:choices]];
    for (GACollectionWindowController *window in self.windows) [window refreshCollectionMembersAdopting:NO];
}

#pragma mark - Publishing and saving

- (void)publish:(NSMutableDictionary *)value {
    if (!_name || _deleted) return;
    NSUInteger pin = _savedPin ? [_members indexOfObjectIdenticalTo:_savedPin] : NSNotFound;
    value[@"pinnedIndex"] = pin == NSNotFound ? nil : @(pin);
    NSMutableArray *fonts = [NSMutableArray arrayWithCapacity:_members.count];
    // The original occurrences track file moves too. Resolving a path is
    // not a collection edit, and an equivalent replacement can still match by value.
    BOOL original = _importSource && _members.count == _importedMembers.count;
    for (GAFontCollectionMember *member in _members) {
        if (original && ![member.reference isEqual:_importedMembers[fonts.count].reference]) original = NO;
        [fonts addObject:member.reference];
    }
    value[@"fonts"] = fonts.copy;
    value[@"fontBookSource"] = original ? _importSource : nil;
    _snapshot = value.copy;
    if (self.persist) self.persist(self);
}

- (void)savePreview:(NSDictionary *)preview pin:(GAFontCollectionMember *)pin from:(GACollectionWindowController *)owner {
    [self discardDeletionRedo];
    NSMutableDictionary *value = _snapshot.mutableCopy;
    [value addEntriesFromDictionary:preview];
    [self advancePreviewRevision];
    // A pin that couldn't be loaded cannot be explicitly unpinned here.
    if (pin || _savedPin.choice) _savedPin = pin;
    [self publish:value];
    for (GACollectionWindowController *window in self.windows)
        if (window != owner) [window receiveSavedPreview];
}

#pragma mark - Undo and membership changes

// The step retains occurrences. The weak-key index keeps a local resolution
// alive for as long as an occurrence can be restored, including missing fonts.
- (void)registerMember:(GAFontCollectionMember *)member occurrence:(GACollectionOccurrence *)occurrence {
    member.occurrence = occurrence;
    if (!_liveMembers) _liveMembers = NSMapTable.weakToStrongObjectsMapTable;
    [_liveMembers setObject:member forKey:occurrence];
}

- (GACollectionOccurrence *)occurrenceForMember:(GAFontCollectionMember *)member {
    if (!member) return nil;
    GACollectionOccurrence *occurrence = member.occurrence;
    if (!occurrence) {
        occurrence = [GACollectionOccurrence new];
        occurrence.choice = member.choice;
        if (!member.choice) occurrence.missing = member.reference;
    }
    if ([_liveMembers objectForKey:occurrence] != member) [self registerMember:member occurrence:occurrence];
    return occurrence;
}

- (GAFontCollectionMember *)memberForOccurrence:(GACollectionOccurrence *)occurrence {
    GAFontCollectionMember *member = [_liveMembers objectForKey:occurrence];
    if (!member) {
        member = occurrence.choice ? [[GAFontCollectionMember alloc] initWithChoice:occurrence.choice]
                                   : [[GAFontCollectionMember alloc] initWithMissingReference:occurrence.missing];
        [self registerMember:member occurrence:occurrence];
    }
    return member;
}

- (NSArray<GACollectionOccurrence *> *)memberOrder {
    NSMutableArray *order = [NSMutableArray arrayWithCapacity:_members.count];
    for (GAFontCollectionMember *member in _members) [order addObject:[self occurrenceForMember:member]];
    return order.copy;
}

// The original order holds the occurrence keys while a temporary list can
// still return to its source. Cached rows remain local to their own window.
- (void)rebindRows:(NSArray<GACollectionSample *> *)rows {
    for (GACollectionSample *row in rows) {
        GACollectionOccurrence *key = row.member.occurrence;
        GAFontCollectionMember *member = key ? [_liveMembers objectForKey:key] : nil;
        if (member.choice) row.member = member;
    }
}

// When branching, copy the current resolutions, including files recovered
// after a previous deletion. Ordinary replay uses only this list's resolutions.
- (void)restoreOrder:(NSArray<GACollectionOccurrence *> *)order from:(GAFontCollection *)source {
    NSMutableArray *members = [NSMutableArray arrayWithCapacity:order.count];
    _hasMissing = NO;
    for (GACollectionOccurrence *key in order) {
        GAFontCollectionMember *member = [self memberForOccurrence:key];
        if (source) member.choice = source.members[members.count].choice;
        [members addObject:member];
        if (!member.choice) _hasMissing = YES;
    }
    _members = members.copy;
}

- (void)detachFrom:(GAFontCollection *)source inheritingEdits:(BOOL)inherit {
    NSArray *order = source.memberOrder;
    if (inherit) {
        _undoStep = source.undoStep;
        _redoStep = source.redoStep;
        [self awaitRestorationOf:source];
    } else {
        // The initiating window retains its private redo only for the same base order.
        _source = nil;
        if (![_originalOrder isEqualToArray:order]) _redoStep = nil;
    }
    _originalOrder = order;
    [self restoreOrder:order from:source];
}

- (void)awaitRestorationOf:(GAFontCollection *)source {
    _source = source;
    _sourceDeletion = source.deletionCount;
}

// A private edit, even an undo of an inherited step, ends automatic rejoining.
- (void)separateFromSource {
    if (_source) _originalOrder = nil;
    _source = nil;
}

- (GAFontCollection *)restoredSource {
    GAFontCollection *source = _source;
    return source && !source.deleted && source.deletionCount == _sourceDeletion ? source : nil;
}

- (GACollectionEdit *)captureChange:(GACollectionChange)change inSession:(NSObject *)session next:(GACollectionEdit *)next {
    GACollectionEdit *step = [GACollectionEdit new];
    step.order = GANextCollectionEditOrder();
    step.change = change;
    step.next = next;
    step.previewRevision = _previewRevision;
    step.pin = [self occurrenceForMember:_savedPin];
    step.members = self.memberOrder;
    if (self.windows.count) {
        GACollectionViews *views = [GACollectionViews new];
        views.origin = session;
        views.restores = NSMapTable.weakToStrongObjectsMapTable;
        for (GACollectionWindowController *window in self.windows) {
            NSObject *visit = window.viewSession;
            [views.restores setObject:[window restoreViewForChange:change originatingHere:visit == session] forKey:visit];
        }
        if (!_views) _views = NSMapTable.weakToStrongObjectsMapTable;
        [_views setObject:views forKey:step];
    }
    return step;
}

- (void)recordChange:(GACollectionChange)change inSession:(NSObject *)session {
    _undoStep = [self captureChange:change inSession:session next:_undoStep];
    _redoStep = nil;
}

- (void)replayUndo:(BOOL)undo {
    GACollectionEdit *step = undo ? _undoStep : _redoStep;
    if (!step) return;
    [self separateFromSource];
    GACollectionViews *views = [_views objectForKey:step];
    [_views removeObjectForKey:step];
    GACollectionEdit *inverse = [self captureChange:step.change inSession:views.origin
                                              next:undo ? _redoStep : _undoStep];
    _undoStep = undo ? step.next : inverse;
    _redoStep = undo ? inverse : step.next;
    [self restoreOrder:step.members from:nil];
    if (step.previewRevision == _previewRevision) _savedPin = step.pin ? [self memberForOccurrence:step.pin] : nil;
    for (GACollectionWindowController *window in self.windows) {
        dispatch_block_t restore = [views.restores objectForKey:window.viewSession];
        if (restore) restore();
        else [window refreshCollectionMembersAdopting:NO];
    }
    [self publish:_snapshot.mutableCopy];
}

- (void)commitRows:(NSArray<GACollectionSample *> *)samples from:(GACollectionWindowController *)owner adopting:(BOOL)adopt {
    NSMutableArray<GAFontCollectionMember *> *next = [NSMutableArray arrayWithCapacity:samples.count];
    for (GACollectionSample *sample in samples) [next addObject:sample.member];
    // Missing fonts remain immediately before their next surviving neighbour.
    // Undo restores the exact full order, even when all visible rows were removed.
    if (_hasMissing) {
        NSSet *survivors = [NSSet setWithArray:next];
        NSMapTable *gaps = NSMapTable.strongToStrongObjectsMapTable;
        NSMutableArray *missing = [NSMutableArray array];
        for (GAFontCollectionMember *member in _members) {
            if (!member.choice) [missing addObject:member];
            else if (missing.count && [survivors containsObject:member]) {
                [gaps setObject:missing forKey:member];
                missing = [NSMutableArray array];
            }
        }
        NSMutableArray *full = [NSMutableArray array];
        for (GAFontCollectionMember *member in next) {
            NSArray *gap = [gaps objectForKey:member];
            if (gap) [full addObjectsFromArray:gap];
            [full addObject:member];
        }
        [full addObjectsFromArray:missing];
        next = full;
    }
    if ([_members isEqual:next]) return;
    [self separateFromSource];
    [self discardDeletionRedo];
    _members = next.copy;
    [self publish:_snapshot.mutableCopy];
    for (GACollectionWindowController *window in self.windows)
        if (window != owner) [window refreshCollectionMembersAdopting:adopt];
}
@end
