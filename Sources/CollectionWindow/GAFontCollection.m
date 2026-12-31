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

@interface GAFontCollectionMember ()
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

#pragma mark - Collection identity

@implementation GAFontCollection {
    NSArray<GAFontCollectionMember *> *_importedMembers;
    // Each undo or redo action owns its map. Keep only a weak index for cleanup.
    NSHashTable<NSMapTable *> *_viewRestores;
    NSMutableArray<dispatch_block_t> *_reconnections;
    NSUInteger _previewRevision;
    BOOL _hasMissing;
}

- (instancetype)init {
    if ((self = [super init])) {
        _windows = NSHashTable.weakObjectsHashTable;
        _history = [GACollectionHistory new];
        _history.groupsByEvent = NO;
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
    for (NSMapTable *views in _viewRestores) [views removeObjectForKey:window.viewSession];
}

- (void)advancePreviewRevision {
    _previewRevision++;
    for (NSMapTable *views in _viewRestores) [views removeAllObjects];
    _viewRestores = nil;
}

// Naming a temporary collection keeps its existing undo and redo on the same stack.
// In particular, a later edit in another window invalidates any pre-save redo.
- (void)nameTemporaryCollection:(NSString *)name snapshot:(NSDictionary *)snapshot {
    _name = name.copy;
    _snapshot = snapshot.copy;
    [self advancePreviewRevision];
    NSNumber *pin = snapshot[@"pinnedIndex"];
    if (pin && pin.unsignedIntegerValue < _members.count) _savedPin = _members[pin.unsignedIntegerValue];
}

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
    // The deletion's undo step keeps earlier member edits with this identity.
    for (GACollectionWindowController *window in self.windows.allObjects) {
        dispatch_block_t reconnect = [window detachSavedCollection];
        if (!reconnect) continue;
        if (!_reconnections) _reconnections = [NSMutableArray array];
        [_reconnections addObject:reconnect];
    }
}

- (void)restoreWithName:(NSString *)name snapshot:(NSDictionary *)snapshot {
    // Keep the original imported members even when an edit hid the import marker.
    _name = name.copy;
    _snapshot = snapshot.copy;
    _deleted = NO;
    for (dispatch_block_t reconnect in _reconnections) reconnect();
    _reconnections = nil;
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
    [self.history removeAllActions];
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

// Only membership belongs to the shared undo stack. Each viewer captures its
// own pin, selection and reading position, with no strong reference to a window.
- (void)recordChange:(GACollectionChange)change action:(NSString *)action inSession:(NSObject *)session {
    NSArray *before = _members;
    GAFontCollectionMember *pin = _savedPin;
    NSUInteger revision = _previewRevision;
    NSMapTable *views = NSMapTable.weakToStrongObjectsMapTable;
    for (GACollectionWindowController *window in self.windows) {
        NSObject *visit = window.viewSession;
        [views setObject:[window restoreViewForChange:change originatingHere:visit == session] forKey:visit];
    }
    if (views.count) {
        if (!_viewRestores) _viewRestores = NSHashTable.weakObjectsHashTable;
        [_viewRestores addObject:views];
    }
    __weak NSObject *origin = session;
    GARecordHistoryAction(self.history, action, self, ^(GAFontCollection *collection) {
        [collection recordChange:change action:action inSession:origin];
        collection->_members = before;
        BOOL samePreview = collection->_previewRevision == revision;
        if (samePreview) collection->_savedPin = pin;
        for (GACollectionWindowController *window in collection.windows) {
            // A subsequent Save supersedes the old view as well as the stored pin.
            dispatch_block_t restore = samePreview ? [views objectForKey:window.viewSession] : nil;
            if (restore) restore();
            else [window refreshCollectionMembersAdopting:NO];
        }
        // Loading the restored rows resolves files moved while they were absent.
        [collection publish:collection.snapshot.mutableCopy];
    });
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
    [self discardDeletionRedo];
    _members = next.copy;
    [self publish:_snapshot.mutableCopy];
    for (GACollectionWindowController *window in self.windows)
        if (window != owner) [window refreshCollectionMembersAdopting:adopt];
}
@end
