#import "GAFontBatch.h"

BOOL GAIsFontFolder(NSURL *url) {
    NSNumber *directory = nil;
    [url getResourceValue:&directory forKey:NSURLIsDirectoryKey error:NULL];
    return directory.boolValue;
}

NSDictionary<NSString *, NSString *> *GAFontPathLabels(NSSet<NSString *> *paths) {
    // Extend only matching suffixes by one parent directory at a time.
    NSMutableDictionary *labels = [NSMutableDictionary dictionary];
    for (NSString *path in paths) labels[path] = path.lastPathComponent;
    while (YES) {
        NSCountedSet *counts = [[NSCountedSet alloc] initWithArray:labels.allValues];
        if (counts.count == paths.count) break;
        for (NSString *path in paths) {
            NSString *suffix = labels[path];
            if ([counts countForObject:suffix] == 1) continue;
            NSString *parent = [path substringToIndex:path.length - suffix.length];
            labels[path] = [parent.lastPathComponent stringByAppendingPathComponent:suffix];
        }
    }
    return labels;
}

static NSArray<NSString *> *GAFontFailureLabels(NSOrderedSet<NSString *> *paths) {
    NSDictionary *labels = GAFontPathLabels(paths.set);
    return [labels objectsForKeys:paths.array notFoundMarker:@""];
}

@implementation GAFontChoice

- (instancetype)initWithURL:(NSURL *)url reference:(NSURL *)fileReference
                   resource:(GAFontResource *)resource
                   instance:(GAFontInstance *)instance {
    if ((self = [super init])) {
        _url = url;
        _fileReference = fileReference;
        _resource = resource;
        _instance = instance;
        _title = instance ? [NSString stringWithFormat:@"%@ %@", resource.name, instance.name] : resource.name;
        NSString *name = CFBridgingRelease(CTFontDescriptorCopyAttribute(resource.defaultDescriptor, kCTFontNameAttribute));
        NSMutableDictionary *axes = [NSMutableDictionary dictionary];
        for (NSNumber *key in instance.coordinates) axes[key.stringValue] = instance.coordinates[key];
        _reference = @{@"file":url.path, @"face":name ?: resource.name, @"axes":axes.copy};
    }
    return self;
}

- (NSURL *)currentURL {
    if (!_fileReference || [_fileReference.filePathURL.path isEqual:_url.path]) return _url;
    NSError *error = nil;
    NSURL *moved = GAResolveFontFileReference(_fileReference, _url, &error).URLByStandardizingPath;
    return moved && ![moved.path isEqual:_url.URLByResolvingSymlinksInPath.path] ? moved : _url;
}

- (CTFontDescriptorRef)copyDescriptor {
    return _instance ? [_resource copyDescriptorWithCoordinates:_instance.coordinates]
                     : (CTFontDescriptorRef)CFRetain(_resource.defaultDescriptor);
}
@end

static NSArray<NSURL *> *GAExpandFontURLs(NSArray<NSURL *> *urls, NSMutableOrderedSet<NSString *> *failures,
                                          NSMutableIndexSet *emptyFolders, NSProgress *progress) {
    NSMutableArray *files = [NSMutableArray array];
    for (NSURL *url in urls) {
        if (progress.cancelled) return nil;
        if (!GAIsFontFolder(url)) {
            [files addObject:url.URLByStandardizingPath];
            continue;
        }
        __block BOOL scanFailed = NO;
        NSDirectoryEnumerator *enumerator = [NSFileManager.defaultManager
            enumeratorAtURL:url includingPropertiesForKeys:@[NSURLContentTypeKey, NSURLIsRegularFileKey]
            options:NSDirectoryEnumerationSkipsHiddenFiles | NSDirectoryEnumerationSkipsPackageDescendants
            errorHandler:^BOOL(NSURL *entry, __unused NSError *error) {
                scanFailed = YES;
                [failures addObject:entry.URLByStandardizingPath.path];
                return !progress.cancelled;
            }];
        if (!enumerator) {
            [failures addObject:url.URLByStandardizingPath.path];
            continue;
        }
        NSMutableArray<NSURL *> *found = [NSMutableArray array];
        for (NSURL *entry in enumerator) {
            if (progress.cancelled) return nil;
            NSNumber *regular;
            UTType *type;
            if (![entry getResourceValue:&regular forKey:NSURLIsRegularFileKey error:NULL] ||
                (regular.boolValue && ![entry getResourceValue:&type forKey:NSURLContentTypeKey error:NULL])) {
                scanFailed = YES;
                [failures addObject:entry.URLByStandardizingPath.path];
            } else if (regular.boolValue && GAIsFontContentType(type)) {
                [found addObject:entry.URLByStandardizingPath];
            }
        }
        if (progress.cancelled) return nil;
        [found sortUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
            return [a.path localizedStandardCompare:b.path];
        }];
        if (!found.count && !scanFailed) {
            NSString *path = url.URLByStandardizingPath.path;
            if (![failures containsObject:path]) [emptyFolders addIndex:failures.count];
            [failures addObject:path];
        }
        [files addObjectsFromArray:found];
    }
    return files;
}

@implementation GAFontBatch

+ (instancetype)readURLs:(NSArray<NSURL *> *)urls progress:(NSProgress *)progress {
    GAFontBatch *batch = [self new];
    NSMutableOrderedSet<NSString *> *failures = [NSMutableOrderedSet orderedSet];
    NSMutableIndexSet *emptyFolders = [NSMutableIndexSet indexSet];
    NSArray<NSURL *> *files = GAExpandFontURLs(urls, failures, emptyFolders, progress);
    if (!files) return nil;
    NSMutableArray *choices = [NSMutableArray array];
    batch->_compare = urls.count > 1 || files.count > 1;
    for (NSURL *file in files) {
        if (progress.cancelled) return nil;
        @autoreleasepool {
            NSURL *reference = file.URLByResolvingSymlinksInPath.fileReferenceURL;
            NSArray *descriptors = CFBridgingRelease(CTFontManagerCreateFontDescriptorsFromURL((__bridge CFURLRef)file));
            if (progress.cancelled) return nil;
            if (!descriptors.count) {
                [failures addObject:file.path];
                continue;
            }
            NSArray<GAFontResource *> *resources = [GAFontResource resourcesFromDescriptors:descriptors progress:progress];
            if (!resources) return nil;
            NSString *ext = file.pathExtension.lowercaseString;
            if (resources.count > 1 || [ext isEqual:@"ttc"] || [ext isEqual:@"otc"]) batch->_compare = YES;
            for (GAFontResource *resource in resources) {
                if (progress.cancelled) return nil;
                if (resource.namedInstanceCount > 1) batch->_compare = YES;
                if (!resource.instances.count) {
                    [choices addObject:[[GAFontChoice alloc] initWithURL:file reference:reference resource:resource instance:nil]];
                    continue;
                }
                for (GAFontInstance *instance in resource.instances) {
                    if (progress.cancelled) return nil;
                    [choices addObject:[[GAFontChoice alloc] initWithURL:file reference:reference resource:resource instance:instance]];
                }
            }
        }
    }
    if (progress.cancelled) return nil;
    batch->_choices = choices.copy;
    batch->_failures = GAFontFailureLabels(failures);
    batch->_emptyFolderIndexes = emptyFolders.copy;
    return batch;
}

// A font update can add or remove a name at the saved position. Restore
// unnamed positions only when every axis still exists and accepts its value.
static GAFontChoice *GAChoiceAtSavedAxes(GAFontChoice *base, NSDictionary *axes, NSDictionary **failure) {
    NSMutableDictionary *coords = [NSMutableDictionary dictionary];
    NSMutableSet *invalid = [NSMutableSet setWithArray:axes.allKeys];
    for (NSDictionary *axis in base.resource.axes) {
        NSNumber *tag = axis[(__bridge NSString *)kCTFontVariationAxisIdentifierKey];
        NSNumber *value = axes[tag.stringValue];
        if (![value isKindOfClass:NSNumber.class] || !isfinite(value.doubleValue) ||
            value.doubleValue < [axis[(__bridge NSString *)kCTFontVariationAxisMinimumValueKey] doubleValue] ||
            value.doubleValue > [axis[(__bridge NSString *)kCTFontVariationAxisMaximumValueKey] doubleValue]) {
            [invalid addObject:tag.stringValue];
            continue;
        }
        [invalid removeObject:tag.stringValue];
        coords[tag] = value;
    }
    if (invalid.count) {
        *failure = [axes dictionaryWithValuesForKeys:invalid.allObjects];
        return nil;
    }
    return [[GAFontChoice alloc] initWithURL:base.url reference:base.fileReference
        resource:base.resource instance:[base.resource instanceAtCoordinates:coords]];
}

+ (instancetype)restoreReferences:(NSArray<NSDictionary *> *)references progress:(NSProgress *)progress {
    NSMutableOrderedSet *files = [NSMutableOrderedSet orderedSet];
    for (NSDictionary *ref in references) {
        if (progress.cancelled) return nil;
        [files addObject:[NSURL fileURLWithPath:ref[@"file"]]];
    }
    // A saved file replaced by a folder must never trigger a recursive import.
    NSMutableArray *urls = [NSMutableArray array];
    for (NSURL *file in files) {
        if (progress.cancelled) return nil;
        if (!GAIsFontFolder(file)) [urls addObject:file];
    }
    GAFontBatch *batch = [self readURLs:urls progress:progress];
    if (!batch) return nil;
    NSMutableDictionary *byID = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableDictionary *> *facesByFile = [NSMutableDictionary dictionary];
    for (GAFontChoice *choice in batch.choices) {
        if (progress.cancelled) return nil;
        NSDictionary *ref = choice.reference;
        byID[ref] = choice;
        NSString *path = ref[@"file"];
        if (!facesByFile[path]) facesByFile[path] = [NSMutableDictionary dictionary];
        facesByFile[path][ref[@"face"]] = choice;
    }
    NSMutableSet *missingPaths = [NSMutableSet set];
    NSMutableOrderedSet<NSArray *> *missing = [NSMutableOrderedSet orderedSet];
    NSMutableArray *ordered = [NSMutableArray array];
    for (NSDictionary *ref in references) {
        if (progress.cancelled) return nil;
        GAFontChoice *choice = byID[ref];
        if (!choice) {
            NSString *path = ref[@"file"], *face = ref[@"face"];
            // Only blame a face or its coordinates when the file was readable.
            GAFontChoice *base = facesByFile[path][face];
            NSDictionary *invalid = nil;
            if (base) choice = GAChoiceAtSavedAxes(base, ref[@"axes"], &invalid);
            if (!choice) {
                [missingPaths addObject:path];
                BOOL showFace = facesByFile[path] && (!base || facesByFile[path].count > 1);
                // Deduplicate exact failures before rounding the displayed coordinates.
                [missing addObject:@[@[path, showFace ? face : @""], invalid ?: @{}]];
                continue;
            }
            byID[ref] = choice;
        }
        [ordered addObject:choice];
    }
    if (progress.cancelled) return nil;
    NSDictionary *labels = GAFontPathLabels(missingPaths);
    NSMutableArray *groups = [NSMutableArray array], *positions = [NSMutableArray array];
    for (NSArray *entry in missing) {
        if (progress.cancelled) return nil;
        [groups addObject:entry[0]];
        [positions addObject:entry[1]];
    }
    NSArray<NSString *> *axes = GAFontAxisLabels(positions, groups);
    NSMutableArray *failures = [NSMutableArray array];
    for (NSUInteger i = 0; i < groups.count; i++) {
        if (progress.cancelled) return nil;
        NSString *label = labels[groups[i][0]], *detail = groups[i][1];
        if (axes[i].length) detail = detail.length ? [detail stringByAppendingFormat:@", %@", axes[i]] : axes[i];
        [failures addObject:detail.length ? [label stringByAppendingFormat:@" (%@)", detail] : label];
    }
    batch->_choices = ordered.copy;
    batch->_failures = failures.copy;
    batch->_compare = YES;
    return batch;
}
@end
