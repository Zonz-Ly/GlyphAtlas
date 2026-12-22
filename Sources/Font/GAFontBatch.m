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

- (CTFontDescriptorRef)copyDescriptor {
    return _instance ? [_resource copyDescriptorWithCoordinates:_instance.coordinates]
                     : (CTFontDescriptorRef)CFRetain(_resource.defaultDescriptor);
}
@end

static NSArray<NSURL *> *GAExpandFontURLs(NSArray<NSURL *> *urls, NSMutableOrderedSet<NSString *> *failures,
                                          NSProgress *progress) {
    NSMutableArray *files = [NSMutableArray array];
    for (NSURL *url in urls) {
        if (progress.cancelled) return nil;
        if (!GAIsFontFolder(url)) {
            [files addObject:url.URLByStandardizingPath];
            continue;
        }
        NSDirectoryEnumerator *enumerator = [NSFileManager.defaultManager
            enumeratorAtURL:url includingPropertiesForKeys:@[NSURLContentTypeKey, NSURLIsRegularFileKey]
            options:NSDirectoryEnumerationSkipsHiddenFiles | NSDirectoryEnumerationSkipsPackageDescendants
            errorHandler:^BOOL(NSURL *entry, __unused NSError *error) {
                [failures addObject:entry.URLByStandardizingPath.path];
                return !progress.cancelled;
            }];
        NSMutableArray<NSURL *> *found = [NSMutableArray array];
        for (NSURL *entry in enumerator) {
            if (progress.cancelled) return nil;
            NSNumber *regular = nil;
            [entry getResourceValue:&regular forKey:NSURLIsRegularFileKey error:NULL];
            if (regular.boolValue && GAFontURLIsFont(entry)) [found addObject:entry.URLByStandardizingPath];
        }
        if (progress.cancelled) return nil;
        [found sortUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
            return [a.path localizedStandardCompare:b.path];
        }];
        if (!found.count) [failures addObject:url.URLByStandardizingPath.path];
        [files addObjectsFromArray:found];
    }
    return files;
}

@implementation GAFontBatch

+ (instancetype)readURLs:(NSArray<NSURL *> *)urls progress:(NSProgress *)progress {
    GAFontBatch *batch = [self new];
    NSMutableOrderedSet<NSString *> *failures = [NSMutableOrderedSet orderedSet];
    NSArray<NSURL *> *files = GAExpandFontURLs(urls, failures, progress);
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
            NSArray<GAFontResource *> *resources = [GAFontResource resourcesFromDescriptors:descriptors];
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
    batch->_choices = choices.copy;
    batch->_failures = GAFontFailureLabels(failures);
    return batch;
}

// A font update can add or remove a name at the saved position. Restore
// unnamed positions only when every axis still exists and accepts its value.
static GAFontChoice *GAChoiceAtSavedAxes(GAFontChoice *base, NSDictionary *axes) {
    if (!axes.count || axes.count != base.resource.axes.count) return nil;
    NSMutableDictionary *coords = [NSMutableDictionary dictionary];
    for (NSDictionary *axis in base.resource.axes) {
        NSNumber *tag = axis[(__bridge NSString *)kCTFontVariationAxisIdentifierKey];
        NSNumber *value = axes[tag.stringValue];
        if (![value isKindOfClass:NSNumber.class] || !isfinite(value.doubleValue) ||
            value.doubleValue < [axis[(__bridge NSString *)kCTFontVariationAxisMinimumValueKey] doubleValue] ||
            value.doubleValue > [axis[(__bridge NSString *)kCTFontVariationAxisMaximumValueKey] doubleValue]) return nil;
        coords[tag] = value;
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
    NSMutableDictionary *byFace = [NSMutableDictionary dictionary];
    for (GAFontChoice *choice in batch.choices) {
        if (progress.cancelled) return nil;
        NSDictionary *ref = choice.reference;
        byID[ref] = choice;
        if (choice.resource.axes.count) byFace[@[ref[@"file"], ref[@"face"]]] = choice;
    }
    NSMutableOrderedSet<NSString *> *missing = [NSMutableOrderedSet orderedSet];
    NSMutableArray *ordered = [NSMutableArray array];
    for (NSDictionary *ref in references) {
        if (progress.cancelled) return nil;
        GAFontChoice *choice = byID[ref];
        if (!choice) {
            choice = GAChoiceAtSavedAxes(byFace[@[ref[@"file"], ref[@"face"]]], ref[@"axes"]);
            if (choice) byID[ref] = choice;
        }
        if (choice) [ordered addObject:choice];
        else [missing addObject:ref[@"file"]];
    }
    batch->_choices = ordered.copy;
    batch->_failures = GAFontFailureLabels(missing);
    batch->_compare = YES;
    return batch;
}
@end
