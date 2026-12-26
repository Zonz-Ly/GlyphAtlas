#import "GAFontBookCollections.h"
#import <CoreServices/CoreServices.h>

@interface GAFontBookCollection ()
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSArray<NSFontDescriptor *> *descriptors;
@property (nonatomic, copy) NSURL *fileReference;
@end
@implementation GAFontBookCollection
@end

@implementation GAFontBookCollections {
    dispatch_block_t _update;
    NSURL *_folder;
    FSEventStreamRef _events;
    NSDictionary<NSString *, GAFontBookCollection *> *_byName;
    NSMutableArray<NSDictionary *> *_changes;
    BOOL _reading, _readAgain;
}

- (instancetype)initWithUpdate:(dispatch_block_t)update {
    if ((self = [super init])) {
        _update = [update copy];
        _changes = [NSMutableArray array];
        NSURL *library = [NSFileManager.defaultManager URLsForDirectory:NSLibraryDirectory inDomains:NSUserDomainMask].firstObject;
        _folder = [library URLByAppendingPathComponent:@"FontCollections" isDirectory:YES];
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        for (NSString *name in @[NSFontCollectionDidChangeNotification, NSApplicationDidBecomeActiveNotification])
            [center addObserver:self selector:@selector(changed:) name:name object:nil];
        [NSDistributedNotificationCenter.defaultCenter addObserver:self selector:@selector(changed:)
            name:(__bridge NSString *)kCTFontManagerRegisteredFontsChangedNotification object:nil
            suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
        [self watchDirectory];
        [self refresh];
    }
    return self;
}

- (void)dealloc {
    [NSDistributedNotificationCenter.defaultCenter removeObserver:self];
    if (_events) {
        FSEventStreamStop(_events);
        FSEventStreamInvalidate(_events);
        FSEventStreamRelease(_events);
    }
}

// AppKit's notification is local. Watch just this directory, including
// in-place edits to existing collections, while Font Book is in front.
static void GADirectoryChanged(__unused ConstFSEventStreamRef stream, void *context,
    __unused size_t count, __unused void *paths, __unused const FSEventStreamEventFlags flags[],
    __unused const FSEventStreamEventId ids[]) {
    [(__bridge GAFontBookCollections *)context refresh];
}

- (void)watchDirectory {
    FSEventStreamContext context = {.info = (__bridge void *)self};
    _events = FSEventStreamCreate(NULL, GADirectoryChanged, &context, (__bridge CFArrayRef)@[_folder.path],
        kFSEventStreamEventIdSinceNow, 0.12, kFSEventStreamCreateFlagNoDefer);
    if (!_events) return;
    FSEventStreamSetDispatchQueue(_events, dispatch_get_main_queue());
    if (!FSEventStreamStart(_events)) {
        FSEventStreamInvalidate(_events);
        FSEventStreamRelease(_events);
        _events = NULL;
    }
}

- (void)changed:(NSNotification *)note {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self changed:note]; });
        return;
    }
    if ([note.name isEqual:NSFontCollectionDidChangeNotification] && note.userInfo)
        [_changes addObject:note.userInfo];
    [self refresh];
}

- (GAFontBookCollection *)collectionNamed:(NSString *)name {
    return _byName[name];
}

// AppKit enumerates new names, but a lookup by name can keep returning the
// first version after another process saves. Let NSFontCollection itself
// decode its archive. For other storage formats use the normal named lookup.
+ (NSArray *)descriptorsForCollectionNamed:(NSString *)name file:(NSURL *)file {
    NSFontCollection *collection;
    NSData *data = file ? [NSData dataWithContentsOfURL:file] : nil;
    if (data) {
        NSKeyedUnarchiver *decoder = [[NSKeyedUnarchiver alloc] initForReadingFromData:data error:NULL];
        if (decoder) {
            collection = [[NSFontCollection alloc] initWithCoder:decoder];
            [decoder finishDecoding];
            if (decoder.error) collection = nil;
        }
    }
    if (!collection) collection = [NSFontCollection fontCollectionWithName:name];
    if (!collection) return nil;
    NSArray *matches = [collection matchingDescriptorsWithOptions:@{NSFontCollectionDisallowAutoActivationOption:@YES}];
    NSMutableArray *available = [NSMutableArray arrayWithCapacity:matches.count];
    for (NSFontDescriptor *descriptor in matches) {
        NSURL *url = [descriptor objectForKey:(__bridge NSString *)kCTFontURLAttribute];
        NSString *face = [descriptor objectForKey:NSFontNameAttribute];
        if (url.isFileURL && face.length) [available addObject:descriptor];
    }
    return available.copy;
}

- (void)refresh {
    if (_reading) {
        _readAgain = YES;
        return;
    }
    _reading = YES;
    __weak typeof(self) weakSelf = self;
    NSURL *folder = _folder;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // Exclude the font panel's special lists, including All Fonts.
        NSArray *special = @[NSFontCollectionAllFonts, NSFontCollectionUser,
                             NSFontCollectionFavorites, NSFontCollectionRecentlyUsed];
        NSMutableDictionary *matches = [NSMutableDictionary dictionary];
        NSMutableDictionary *files = [NSMutableDictionary dictionary];
        NSArray *urls = [NSFileManager.defaultManager contentsOfDirectoryAtURL:folder
            includingPropertiesForKeys:@[NSURLIsRegularFileKey] options:0 error:NULL];
        for (NSURL *url in urls) {
            if (![url.pathExtension isEqual:@"collection"]) continue;
            NSNumber *regular;
            if ([url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:NULL] && regular.boolValue)
                files[url.lastPathComponent.stringByDeletingPathExtension] = url;
        }
        NSMutableDictionary *references = [NSMutableDictionary dictionary];
        for (NSString *name in NSFontCollection.allFontCollectionNames) @autoreleasepool {
            if ([special containsObject:name]) continue;
            NSURL *file = files[name];
            matches[name] = [GAFontBookCollections descriptorsForCollectionNamed:name file:file];
            if (file) references[name] = file.fileReferenceURL;
        }
        NSArray *names = [matches.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf publish:matches names:names references:references]; });
    });
}

- (void)publish:(NSDictionary *)matches names:(NSArray *)names references:(NSDictionary *)references {
    _reading = NO;
    if (_readAgain) {
        _readAgain = NO;
        [self refresh];
        return;
    }
    NSMutableDictionary *previous = _byName.mutableCopy;
    // Preserve explicit identity changes even if several notifications were
    // coalesced into one read. Never infer a rename from identical contents.
    for (NSDictionary *change in _changes) {
        NSString *action = change[NSFontCollectionActionKey], *name = change[NSFontCollectionNameKey];
        if (!name) continue;
        if ([action isEqual:NSFontCollectionWasHidden]) {
            GAFontBookCollection *removed = previous[name];
            removed.descriptors = nil;
            [previous removeObjectForKey:name];
        } else if ([action isEqual:NSFontCollectionWasRenamed]) {
            NSString *old = change[NSFontCollectionOldNameKey];
            if (!old || !previous[old] || previous[name]) continue;
            previous[name] = previous[old];
            [previous removeObjectForKey:old];
        }
    }
    [_changes removeAllObjects];
    // A filesystem rename can arrive without an AppKit rename notification.
    NSMutableDictionary *moved = [NSMutableDictionary dictionary];
    for (NSString *name in previous) {
        GAFontBookCollection *entry = previous[name];
        if (entry.fileReference && !matches[name]) moved[entry.fileReference] = name;
    }
    BOOL changed = ![_names isEqual:names];
    NSMutableDictionary *current = [NSMutableDictionary dictionaryWithCapacity:names.count];
    NSMutableArray *counts = [NSMutableArray arrayWithCapacity:names.count];
    for (NSString *name in names) {
        NSURL *reference = references[name];
        NSString *key = previous[name] || !reference ? name : (moved[reference] ?: name);
        GAFontBookCollection *collection = previous[key] ?: [GAFontBookCollection new];
        [previous removeObjectForKey:key];
        collection.fileReference = reference;
        if (collection != _byName[name]) changed = YES;
        collection.name = name;
        // Keep the same immutable array for an unchanged version, including
        // when an unrelated collection changes or the application reactivates.
        if (![collection.descriptors isEqual:matches[name]]) {
            collection.descriptors = matches[name];
            changed = YES;
        }
        current[name] = collection;
        [counts addObject:@(collection.descriptors.count)];
    }
    for (GAFontBookCollection *removed in previous.allValues) removed.descriptors = nil;
    if (!changed) return;
    _byName = current.copy;
    _names = names.copy;
    _counts = counts.copy;
    _update();
}
@end
