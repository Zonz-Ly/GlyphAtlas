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
        NSMutableDictionary *ref = [@{@"file":url.path, @"face":name ?: resource.name, @"axes":axes} mutableCopy];
        if (instance && ![resource.instances containsObject:instance]) ref[@"custom"] = @YES;
        _reference = ref.copy;
    }
    return self;
}

- (CTFontDescriptorRef)copyDescriptor {
    return _instance ? [_resource copyDescriptorWithCoordinates:_instance.coordinates]
                     : (CTFontDescriptorRef)CFRetain(_resource.defaultDescriptor);
}
@end

static NSArray<NSURL *> *GAExpandFontURLs(NSArray<NSURL *> *urls, NSMutableOrderedSet<NSString *> *failures) {
    NSMutableArray *files = [NSMutableArray array];
    for (NSURL *url in urls) {
        if (!GAIsFontFolder(url)) {
            [files addObject:url.URLByStandardizingPath];
            continue;
        }
        NSDirectoryEnumerator *enumerator = [NSFileManager.defaultManager
            enumeratorAtURL:url includingPropertiesForKeys:@[NSURLContentTypeKey, NSURLIsRegularFileKey]
            options:NSDirectoryEnumerationSkipsHiddenFiles | NSDirectoryEnumerationSkipsPackageDescendants
            errorHandler:^BOOL(NSURL *entry, __unused NSError *error) {
                [failures addObject:entry.URLByStandardizingPath.path];
                return YES;
            }];
        NSMutableArray<NSURL *> *found = [NSMutableArray array];
        for (NSURL *entry in enumerator) {
            NSNumber *regular = nil;
            [entry getResourceValue:&regular forKey:NSURLIsRegularFileKey error:NULL];
            if (regular.boolValue && GAFontURLIsFont(entry)) [found addObject:entry.URLByStandardizingPath];
        }
        [found sortUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
            return [a.path localizedStandardCompare:b.path];
        }];
        if (!found.count) [failures addObject:url.URLByStandardizingPath.path];
        [files addObjectsFromArray:found];
    }
    return files;
}

@implementation GAFontBatch

+ (instancetype)readURLs:(NSArray<NSURL *> *)urls {
    GAFontBatch *batch = [self new];
    NSMutableOrderedSet<NSString *> *failures = [NSMutableOrderedSet orderedSet];
    NSArray<NSURL *> *files = GAExpandFontURLs(urls, failures);
    NSMutableArray *choices = [NSMutableArray array];
    batch->_compare = urls.count > 1 || files.count > 1;
    for (NSURL *file in files) {
        @autoreleasepool {
            NSURL *reference = file.URLByResolvingSymlinksInPath.fileReferenceURL;
            NSArray *descriptors = CFBridgingRelease(CTFontManagerCreateFontDescriptorsFromURL((__bridge CFURLRef)file));
            if (!descriptors.count) {
                [failures addObject:file.path];
                continue;
            }
            NSArray<GAFontResource *> *resources = [GAFontResource resourcesFromDescriptors:descriptors];
            NSString *ext = file.pathExtension.lowercaseString;
            if (resources.count > 1 || [ext isEqual:@"ttc"] || [ext isEqual:@"otc"]) batch->_compare = YES;
            for (GAFontResource *resource in resources) {
                if (resource.namedInstanceCount > 1) batch->_compare = YES;
                if (!resource.instances.count) {
                    [choices addObject:[[GAFontChoice alloc] initWithURL:file reference:reference resource:resource instance:nil]];
                    continue;
                }
                for (GAFontInstance *instance in resource.instances) {
                    [choices addObject:[[GAFontChoice alloc] initWithURL:file reference:reference resource:resource instance:instance]];
                }
            }
        }
    }
    batch->_choices = choices.copy;
    batch->_failures = GAFontFailureLabels(failures);
    return batch;
}

+ (instancetype)restoreReferences:(NSArray<NSDictionary *> *)references {
    NSMutableOrderedSet *files = [NSMutableOrderedSet orderedSet];
    for (NSDictionary *ref in references) {
        NSURL *file = [NSURL fileURLWithPath:ref[@"file"]];
        if (!GAIsFontFolder(file)) [files addObject:file];
    }
    GAFontBatch *batch = [self readURLs:files.array];
    NSMutableDictionary *byID = [NSMutableDictionary dictionary];
    for (GAFontChoice *choice in batch.choices) byID[choice.reference] = choice;
    // A missing file and an unavailable face both leave an unmatched reference.
    NSMutableOrderedSet<NSString *> *missing = [NSMutableOrderedSet orderedSet];
    NSMutableArray *ordered = [NSMutableArray array];
    for (NSDictionary *ref in references) {
        GAFontChoice *choice = byID[ref];
        // The current font can be a custom VF position with no named instance.
        if (!choice && [ref[@"custom"] boolValue]) {
            for (GAFontChoice *base in batch.choices) {
                if (![base.reference[@"file"] isEqual:ref[@"file"]] || ![base.reference[@"face"] isEqual:ref[@"face"]]) continue;
                NSMutableDictionary *coords = [NSMutableDictionary dictionary];
                for (NSString *tag in ref[@"axes"]) coords[@(tag.longLongValue)] = ref[@"axes"][tag];
                if (coords.count != base.resource.axes.count) break;
                BOOL valid = YES;
                for (NSDictionary *axis in base.resource.axes) {
                    NSNumber *value = coords[axis[(__bridge NSString *)kCTFontVariationAxisIdentifierKey]];
                    if (!value || value.doubleValue < [axis[(__bridge NSString *)kCTFontVariationAxisMinimumValueKey] doubleValue] ||
                        value.doubleValue > [axis[(__bridge NSString *)kCTFontVariationAxisMaximumValueKey] doubleValue]) valid = NO;
                }
                if (valid) choice = [[GAFontChoice alloc] initWithURL:base.url reference:base.fileReference
                    resource:base.resource instance:[base.resource instanceAtCoordinates:coords]];
                break;
            }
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
