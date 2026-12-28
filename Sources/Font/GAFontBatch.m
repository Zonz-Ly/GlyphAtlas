#import "GAFontBatch.h"
#import <AppKit/NSFontCollection.h>
#import <AppKit/NSFontDescriptor.h>

static BOOL GAIsFontFolder(NSURL *url) {
    NSNumber *directory = nil;
    [url getResourceValue:&directory forKey:NSURLIsDirectoryKey error:NULL];
    return directory.boolValue;
}

static NSURL *GAResolveFinderAlias(NSURL *url) {
    return [NSURL URLByResolvingAliasFileAtURL:url
        options:NSURLBookmarkResolutionWithoutUI | NSURLBookmarkResolutionWithoutMounting error:NULL];
}

static NSURL *GAResolveFontInputURL(NSURL *url, BOOL *isFont) {
    // NSURLIsAliasFileKey also includes Unix symlinks, which keep their existing paths.
    UTType *type;
    BOOL known = [url getResourceValue:&type forKey:NSURLContentTypeKey error:NULL];
    if (known && [type isEqual:UTTypeAliasFile]) {
        url = GAResolveFinderAlias(url);
        if (isFont) *isFont = url && GAFontURLIsFont(url);
    } else if (isFont) {
        *isFont = known && GAIsFontContentType(type);
    }
    return url;
}

NSURL *GAFontSourceURL(NSURL *url) {
    BOOL isFont;
    NSURL *source = GAResolveFontInputURL(url, &isFont);
    return source && (isFont || GAIsFontFolder(source)) ? source : nil;
}

static NSDictionary *GAFontReference(NSURL *url, NSString *face, NSDictionary<NSNumber *, NSNumber *> *coordinates) {
    NSMutableDictionary *axes = [NSMutableDictionary dictionary];
    for (NSNumber *key in coordinates) axes[key.stringValue] = coordinates[key];
    return @{@"file":url.path, @"face":face, @"axes":axes.copy};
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
        _reference = GAFontReference(url, name ?: resource.name, instance.coordinates);
    }
    return self;
}

- (NSURL *)trackedURL {
    if (!_fileReference || [_fileReference.filePathURL.path isEqual:_url.path]) return _url;
    NSError *error = nil;
    NSURL *moved = GAResolveFontFileReference(_fileReference, _url, &error).URLByStandardizingPath;
    if (!moved) return nil;
    return [moved.path isEqual:_url.URLByResolvingSymlinksInPath.path] ? _url : moved;
}

- (NSURL *)currentURL {
    return self.trackedURL ?: _url;
}

- (NSURL *)currentURLUsingCache:(NSMutableDictionary *)locations {
    if (!_fileReference) return _url;
    NSMutableDictionary *paths = locations[_fileReference];
    if (!paths) locations[_fileReference] = paths = [NSMutableDictionary dictionary];
    NSURL *source = paths[_url];
    if (!source) paths[_url] = source = self.currentURL;
    return source;
}

- (CTFontDescriptorRef)copyDescriptor {
    return _instance ? [_resource copyDescriptorWithCoordinates:_instance.coordinates]
                     : (CTFontDescriptorRef)CFRetain(_resource.defaultDescriptor);
}
@end

@implementation GAFontBatch

- (NSArray<NSURL *> *)expandURLs:(NSArray<NSURL *> *)urls progress:(NSProgress *)progress {
    NSMutableArray *files = [NSMutableArray array];
    for (NSURL *input in urls) {
        if (progress.cancelled) return nil;
        NSURL *url = GAResolveFontInputURL(input, NULL).URLByStandardizingPath;
        if (!url) {
            _failure = urls.count == 1 ? GAFontBatchSingleFileFailure : GAFontBatchLoadFailure;
            continue;
        }
        if (urls.count == 1) _sourceURL = url;
        if (!GAIsFontFolder(url)) {
            [files addObject:url];
            continue;
        }
        __block BOOL scanFailed = NO;
        NSDirectoryEnumerator *enumerator = [NSFileManager.defaultManager
            enumeratorAtURL:url includingPropertiesForKeys:@[NSURLContentTypeKey, NSURLIsRegularFileKey]
            options:NSDirectoryEnumerationSkipsHiddenFiles | NSDirectoryEnumerationSkipsPackageDescendants
            errorHandler:^BOOL(__unused NSURL *entry, __unused NSError *error) {
                scanFailed = YES;
                return !progress.cancelled;
            }];
        if (!enumerator) {
            _failure = GAFontBatchLoadFailure;
            continue;
        }
        NSMutableArray<NSURL *> *found = [NSMutableArray array];
        NSMutableDictionary<NSURL *, NSURL *> *aliases = nil;
        for (NSURL *entry in enumerator) {
            if (progress.cancelled) return nil;
            NSNumber *regular;
            UTType *type;
            if (![entry getResourceValue:&regular forKey:NSURLIsRegularFileKey error:NULL] ||
                (regular.boolValue && ![entry getResourceValue:&type forKey:NSURLContentTypeKey error:NULL])) {
                scanFailed = YES;
                continue;
            }
            if (!regular.boolValue) continue;
            if ([type isEqual:UTTypeAliasFile]) {
                // Keep the alias's place in the folder order. Never descend into a linked folder.
                NSURL *font = GAResolveFinderAlias(entry);
                if (!font || !GAFontURLIsFont(font)) continue;
                if (!aliases) aliases = [NSMutableDictionary dictionary];
                aliases[entry] = font;
            } else if (!GAIsFontContentType(type)) continue;
            [found addObject:entry];
        }
        if (progress.cancelled) return nil;
        [found sortUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
            return [a.path localizedStandardCompare:b.path];
        }];
        if (scanFailed) _failure = GAFontBatchLoadFailure;
        for (NSURL *entry in found) {
            if (progress.cancelled) return nil;
            [files addObject:(aliases[entry] ?: entry).URLByStandardizingPath];
        }
    }
    // A successfully scanned folder contributes zero or more fonts to the batch.
    if (urls.count && !files.count && _failure == GAFontBatchNoFailure)
        _failure = GAFontBatchEmptyFolder;
    return files;
}

+ (instancetype)readURLs:(NSArray<NSURL *> *)urls progress:(NSProgress *)progress {
    GAFontBatch *batch = [self new];
    NSArray<NSURL *> *files = [batch expandURLs:urls progress:progress];
    if (!files) return nil;
    batch->_compare = urls.count > 1 || files.count > 1;
    return [batch readFiles:files progress:progress];
}

- (instancetype)readFiles:(NSArray<NSURL *> *)files progress:(NSProgress *)progress {
    NSMutableArray *choices = [NSMutableArray array];
    for (NSURL *file in files) {
        if (progress.cancelled) return nil;
        @autoreleasepool {
            NSURL *reference = file.URLByResolvingSymlinksInPath.fileReferenceURL;
            NSArray *descriptors = CFBridgingRelease(CTFontManagerCreateFontDescriptorsFromURL((__bridge CFURLRef)file));
            if (progress.cancelled) return nil;
            if (!descriptors.count) {
                _failure = [file isEqual:_sourceURL]
                    ? GAFontBatchSingleFileFailure : GAFontBatchLoadFailure;
                continue;
            }
            NSArray<GAFontResource *> *resources = [GAFontResource resourcesFromDescriptors:descriptors progress:progress];
            if (!resources) return nil;
            NSString *ext = file.pathExtension.lowercaseString;
            if (resources.count > 1 || [ext isEqual:@"ttc"] || [ext isEqual:@"otc"]) _compare = YES;
            for (GAFontResource *resource in resources) {
                if (progress.cancelled) return nil;
                if (resource.namedInstanceCount > 1) _compare = YES;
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
    _choices = choices.copy;
    return self;
}

+ (instancetype)readCollection:(NSFontCollection *)collection progress:(NSProgress *)progress {
    if (progress.cancelled) return nil;
    NSDictionary *options = @{NSFontCollectionDisallowAutoActivationOption:@YES};
    NSArray *descriptors = [collection matchingDescriptorsWithOptions:options];
    NSArray *queries = collection.queryDescriptors;
    if (queries.count && !descriptors.count) return nil;
    NSMutableSet *names = [NSMutableSet set];
    NSMutableArray *references = [NSMutableArray arrayWithCapacity:descriptors.count];
    for (NSFontDescriptor *descriptor in descriptors) @autoreleasepool {
        if (progress.cancelled) return nil;
        NSURL *url = [descriptor objectForKey:(__bridge NSString *)kCTFontURLAttribute];
        NSString *face = [descriptor objectForKey:NSFontNameAttribute];
        if (!url.isFileURL || !face.length) continue;
        [names addObject:face];
        NSURL *file = url.URLByStandardizingPath;
        if ([descriptor objectForKey:NSFontVariationAttribute]) {
            // Font Book can return an instance name and only the non-default axes.
            // Normalize the single member as for a file. Any implicit default precedes it.
            GAFontResource *resource = [GAFontResource resourcesFromDescriptors:@[descriptor] progress:progress].firstObject;
            if (!resource) return nil;
            GAFontChoice *choice = [[GAFontChoice alloc] initWithURL:file reference:nil resource:resource
                                                           instance:resource.instances.lastObject];
            [references addObject:choice.reference];
        } else {
            [references addObject:GAFontReference(file, face, nil)];
        }
    }
    // One query can expand to an entire family. Ask AppKit about unmatched
    // face or family requests rather than comparing query and result counts.
    BOOL incomplete = references.count != descriptors.count;
    for (NSFontDescriptor *query in queries) {
        if (progress.cancelled) return nil;
        NSString *name = [query objectForKey:NSFontNameAttribute];
        if (name.length ? [names containsObject:name] : ![query objectForKey:NSFontFamilyAttribute]) continue;
        NSFontCollection *single = [NSFontCollection fontCollectionWithDescriptors:@[query]];
        if (![single matchingDescriptorsWithOptions:options].count) {
            incomplete = YES;
            break;
        }
    }
    GAFontBatch *batch = [self restoreReferences:references progress:progress];
    if (!batch || (descriptors.count && !batch.choices.count)) return nil;
    if (incomplete) batch->_failure = GAFontBatchLoadFailure;
    return batch;
}

// A font update can add or remove a name at the saved position. Restore
// unnamed positions only when every axis still exists and accepts its value.
static GAFontChoice *GAChoiceAtSavedAxes(GAFontChoice *base, NSDictionary *axes) {
    if (!base || axes.count != base.resource.axes.count) return nil;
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

// NSDictionary's default hash groups all three-field references together.
// Keep full dictionary equality, but distribute instances by file, face and
// coordinates. Axis order is immaterial, including after a preferences round trip.
static CFHashCode GAFontReferenceHash(const void *key) {
    NSDictionary *ref = (__bridge NSDictionary *)key;
    NSUInteger hash = [ref[@"file"] hash] * 31 + [ref[@"face"] hash];
    NSDictionary *axes = ref[@"axes"];
    for (NSString *tag in axes) hash += tag.hash * [axes[tag] hash];
    return hash;
}

NSMutableDictionary<NSDictionary *, GAFontChoice *> *GAFontChoiceIndex(void) {
    CFDictionaryKeyCallBacks keys = kCFTypeDictionaryKeyCallBacks;
    keys.hash = GAFontReferenceHash;
    return CFBridgingRelease(CFDictionaryCreateMutable(NULL, 0, &keys, &kCFTypeDictionaryValueCallBacks));
}

+ (instancetype)restoreReferences:(NSArray<NSDictionary *> *)references progress:(NSProgress *)progress {
    NSMutableOrderedSet<NSString *> *paths = [NSMutableOrderedSet orderedSet];
    for (NSDictionary *ref in references) {
        if (progress.cancelled) return nil;
        [paths addObject:ref[@"file"]];
    }
    // A saved file replaced by a folder must never trigger a recursive import.
    NSMutableArray *urls = [NSMutableArray arrayWithCapacity:paths.count];
    for (NSString *path in paths) {
        if (progress.cancelled) return nil;
        NSURL *file = [NSURL fileURLWithPath:path isDirectory:NO];
        if (!GAIsFontFolder(file)) [urls addObject:file];
    }
    GAFontBatch *batch = [[self new] readFiles:urls progress:progress];
    if (!batch) return nil;
    NSMutableDictionary<NSDictionary *, GAFontChoice *> *byID = GAFontChoiceIndex();
    NSMutableDictionary<NSString *, NSMutableDictionary *> *facesByFile = [NSMutableDictionary dictionary];
    for (GAFontChoice *choice in batch.choices) {
        if (progress.cancelled) return nil;
        NSDictionary *ref = choice.reference;
        byID[ref] = choice;
        NSString *file = ref[@"file"];
        NSMutableDictionary *faces = facesByFile[file];
        if (!faces) facesByFile[file] = faces = [NSMutableDictionary dictionary];
        faces[ref[@"face"]] = choice;
    }
    NSMutableArray *ordered = [NSMutableArray arrayWithCapacity:references.count];
    for (NSDictionary *ref in references) {
        if (progress.cancelled) return nil;
        GAFontChoice *choice = byID[ref];
        if (!choice) {
            GAFontChoice *base = facesByFile[ref[@"file"]][ref[@"face"]];
            choice = GAChoiceAtSavedAxes(base, ref[@"axes"]);
            if (!choice) continue;
            byID[ref] = choice;
        }
        [ordered addObject:choice];
    }
    if (progress.cancelled) return nil;
    // Count occurrences, including duplicates and multiple instances of one file.
    batch->_choices = ordered.copy;
    batch->_referenceCount = references.count;
    batch->_failure = ordered.count == references.count ? GAFontBatchNoFailure : GAFontBatchLoadFailure;
    batch->_compare = YES;
    return batch;
}
@end
