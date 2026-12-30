#import "GAFontResource.h"
#import "GAGlyphInventory.h"
#import "FontLayout/GAGlyphLabels.h"
#import "FontLayout/GASubstitutionEngine.h"
#import <AppKit/NSFont.h>
#include <errno.h>
#include <stdio.h>
#include <sys/stat.h>

#pragma mark - Font files

NSArray<UTType *> *GAFontContentTypes(void) {
    static NSArray<UTType *> *types;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray<UTType *> *list = [NSMutableArray arrayWithObject:UTTypeFont];
        for (NSString *identifier in @[@"org.w3c.woff", @"org.w3c.woff2"]) {
            UTType *type = [UTType typeWithIdentifier:identifier];
            if (type != nil) [list addObject:type];
        }
        types = [list copy];
    });
    return types;
}

BOOL GAIsFontContentType(UTType *type) {
    for (UTType *fontType in GAFontContentTypes())
        if ([type conformsToType:fontType]) return YES;
    return NO;
}

BOOL GAFontURLIsFont(NSURL *url) {
    UTType *type;
    return [url getResourceValue:&type forKey:NSURLContentTypeKey error:NULL] && GAIsFontContentType(type);
}

mode_t GAFontFileItemType(NSURL *url, struct stat *status, NSError **error) {
    struct stat item;
    if (lstat(url.fileSystemRepresentation, &item) == 0) {
        if (status) *status = item;
        return item.st_mode & S_IFMT;
    }
    int code = errno;
    if (code != ENOENT)
        *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:@{NSURLErrorKey: url}];
    return 0;
}

BOOL GAFontFileUnchanged(const struct stat *before, const struct stat *after) {
    return before->st_dev == after->st_dev && before->st_ino == after->st_ino &&
           before->st_ctimespec.tv_sec == after->st_ctimespec.tv_sec &&
           before->st_ctimespec.tv_nsec == after->st_ctimespec.tv_nsec;
}

static NSError *GAUnavailableFontError(NSURL *openedURL) {
    return [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadNoSuchFileError
                           userInfo:@{NSURLErrorKey: openedURL}];
}

NSURL *GAResolveFontFileReference(NSURL *reference, NSURL *openedURL, NSError **error) {
    NSURL *source = reference.filePathURL;
    if (source && GAFontFileItemType(source, NULL, error) == S_IFREG &&
        [source.fileReferenceURL isEqual:reference]) return source;
    if (!*error) *error = GAUnavailableFontError(openedURL);
    return nil;
}

NSError *GACopyFontFile(NSURL *reference, NSURL *openedURL, NSURL *destination, const struct stat *replacing) {
    NSError *error;
    NSURL *source = GAResolveFontFileReference(reference, openedURL, &error);
    if (!source) return error;
    NSFileManager *files = [NSFileManager defaultManager];
    NSURL *temporaryDirectory = [files URLForDirectory:NSItemReplacementDirectory
                                              inDomain:NSUserDomainMask
                                     appropriateForURL:destination.URLByDeletingLastPathComponent
                                                create:YES error:&error];
    if (temporaryDirectory) {
        NSURL *copy = [temporaryDirectory URLByAppendingPathComponent:destination.lastPathComponent];
        if ([files copyItemAtURL:source toURL:copy error:&error]) {
            // A fresh path URL avoids reusing the identity cached before the copy.
            NSURL *currentReference = [NSURL fileURLWithPath:source.path].fileReferenceURL;
            struct stat current;
            if (GAFontFileItemType(copy, NULL, &error) != S_IFREG || ![currentReference isEqual:reference]) {
                if (!error)
                    error = GAUnavailableFontError(openedURL);
            } else if (replacing && (!GAFontFileItemType(destination, &current, &error) ||
                                     !GAFontFileUnchanged(replacing, &current))) {
                if (!error) error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteFileExistsError
                                                    userInfo:@{NSURLErrorKey: destination}];
            } else {
                int result = replacing
                    ? rename(copy.fileSystemRepresentation, destination.fileSystemRepresentation)
                    : renamex_np(copy.fileSystemRepresentation, destination.fileSystemRepresentation, RENAME_EXCL);
                if (result != 0) {
                    int code = errno;
                    error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code
                                            userInfo:@{NSURLErrorKey: destination}];
                }
            }
        }
        [files removeItemAtURL:temporaryDirectory error:NULL];
    }
    return error;
}

#pragma mark - Font resources and instances

@interface GAFontInstance ()
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSArray<NSNumber *> *nameAxes;
@property (nonatomic, copy) NSDictionary<NSNumber *, NSNumber *> *coordinates;
@property (nonatomic) NSMapTable<NSNumber *, NSFont *> *previewFonts;
@end
@implementation GAFontInstance
@end

/// Explicit optical coordinates must survive a change in display point size.
static NSDictionary *GAVariationAttributes(NSDictionary *coordinates) {
    return @{
        (__bridge NSString *)kCTFontVariationAttribute: coordinates,
        (__bridge NSString *)kCTFontOpticalSizeAttribute: @"none",
    };
}

/// CoreText can distinguish an implicit default from an explicit default in
/// CFEqual. Passing every descriptor through the same non-default coordinates
/// first makes the final default instances comparable without a CGFont round trip.
static CTFontRef GANormalizedFont(CTFontDescriptorRef descriptor,
                                 NSDictionary *probe, NSDictionary *defaults) {
    CTFontDescriptorRef configured = CTFontDescriptorCreateCopyWithAttributes(
        descriptor, (__bridge CFDictionaryRef)GAVariationAttributes(probe));
    CTFontRef intermediate = CTFontCreateWithFontDescriptor(configured, 16, NULL);
    CFRelease(configured);
    CTFontDescriptorRef final = CTFontDescriptorCreateWithAttributes(
        (__bridge CFDictionaryRef)GAVariationAttributes(defaults));
    CTFontRef font = CTFontCreateCopyWithAttributes(intermediate, 16, NULL, final);
    CFRelease(final);
    CFRelease(intermediate);
    return font;
}

NSNumberFormatter *GANewAxisValueFormatter(void) {
    NSNumberFormatter *formatter = [NSNumberFormatter new];
    formatter.numberStyle = NSNumberFormatterDecimalStyle;
    formatter.usesGroupingSeparator = NO;
    formatter.maximumFractionDigits = 4;
    return formatter;
}

static NSString *GAAxisTag(NSNumber *identifier) {
    uint32_t tag = CFSwapInt32HostToBig(identifier.unsignedIntValue);
    return [[NSString alloc] initWithBytes:&tag length:sizeof(tag) encoding:NSASCIIStringEncoding];
}

static NSArray<NSString *> *GAAxisComponents(GAFontInstance *instance, NSArray<NSNumber *> *different,
                                             NSNumberFormatter *standard, NSNumberFormatter *precise) {
    NSArray *keys = instance.nameAxes.count ? instance.nameAxes : different;
    NSMutableArray *values = [NSMutableArray arrayWithCapacity:keys.count];
    for (NSNumber *key in keys) {
        NSNumberFormatter *formatter = [different containsObject:key] ? precise : standard;
        NSNumber *value = instance.coordinates[key];
        NSString *tag = GAAxisTag(key) ?: key.stringValue;
        NSString *number = value ? [formatter stringFromNumber:value] ?: value.stringValue : nil;
        [values addObject:number ? [NSString stringWithFormat:@"%@ %@", tag, number] : tag];
    }
    return values;
}

// NSArray hashes by count. Labels usually have the same axes, so hash their
// ordered components while retaining normal array equality for both lookups.
static CFHashCode GAAxisLabelHash(const void *key) {
    NSUInteger hash = 0;
    for (NSString *part in (__bridge NSArray *)key) hash = 31 * hash + part.hash;
    return hash;
}

NSArray<NSArray<NSString *> *> *GAFontAxisLabels(NSArray<GAFontInstance *> *instances, NSArray<NSNumber *> *keys) {
    NSNumberFormatter *standard = GANewAxisValueFormatter();
    NSNumberFormatter *formatter = standard.copy;
    NSMutableArray *labels = [NSMutableArray arrayWithCapacity:instances.count];
    CFDictionaryKeyCallBacks keysByLabel = kCFTypeDictionaryKeyCallBacks;
    CFSetCallBacks labelsInSet = kCFTypeSetCallBacks;
    keysByLabel.hash = labelsInSet.hash = GAAxisLabelHash;
    NSSet *pending;
    while (YES) {
        NSMutableDictionary *first = CFBridgingRelease(CFDictionaryCreateMutable(
            NULL, 0, &keysByLabel, &kCFTypeDictionaryValueCallBacks));
        NSMutableSet *collisions = CFBridgingRelease(CFSetCreateMutable(NULL, 0, &labelsInSet));
        for (NSUInteger i = 0; i < instances.count; i++) {
            if (pending && ![pending containsObject:labels[i]]) continue;
            GAFontInstance *instance = instances[i];
            NSArray *label = GAAxisComponents(instance, keys, standard, formatter);
            labels[i] = label;
            if (!formatter) continue;
            NSDictionary *coordinates = first[label];
            if (!coordinates) first[label] = instance.coordinates;
            else if (![coordinates isEqual:instance.coordinates]) [collisions addObject:label];
        }
        if (!collisions.count) return labels;
        // Refine only ambiguous labels. Fall back to the exact number for very close doubles.
        pending = collisions;
        if (formatter.maximumFractionDigits < 17) formatter.maximumFractionDigits++;
        else formatter = nil;
    }
}

static NSString *GAFontVersionNumber(CTFontRef font) {
    NSString *name = CFBridgingRelease(CTFontCopyName(font, kCTFontVersionNameKey));
    if (!name.length) return nil;
    // Keep "1.002" from "Version 1.002; …" without picking up build dates or tool versions.
    static NSRegularExpression *pattern;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pattern = [NSRegularExpression regularExpressionWithPattern:
            @"^\\s*(?:v(?:ersion)?\\s*)?([0-9]+(?:\\.[0-9]+)*)(?=$|[\\s;])"
            options:NSRegularExpressionCaseInsensitive error:NULL];
    });
    NSTextCheckingResult *match = [pattern firstMatchInString:name options:0 range:NSMakeRange(0, name.length)];
    return match ? [name substringWithRange:[match rangeAtIndex:1]] : nil;
}

@implementation GAFontFaceData {
    GAGlyphInventory *_glyphInventory;
}

- (instancetype)initWithFont:(CTFontRef)font {
    if ((self = [super init])) {
        _glyphLabels = [GAGlyphLabels labelsForFont:font];
        _program = [[GAFontProgram alloc] initWithFont:font];
        _typesettingLanguageTags = [_program.languageTags copy];
        NSArray<NSString *> *languages = CFBridgingRelease(CTFontCopySupportedLanguages(font));
        for (NSString *language in languages) {
            if ([NSLocale characterDirectionForLanguage:language] == NSLocaleLanguageDirectionRightToLeft) {
                _hasRightToLeftLanguages = YES;
                break;
            }
        }
    }
    return self;
}

- (GAGlyphInventory *)glyphInventoryForFont:(CTFontRef)font {
    @synchronized (self) {
        if (!_glyphInventory) _glyphInventory = [[GAGlyphInventory alloc] initWithFont:font];
        return _glyphInventory;
    }
}
@end

@implementation GAFontResource {
    NSMapTable<NSNumber *, NSFont *> *_defaultPreviewFonts;
    __weak GAFontFaceData *_faceData;
}

+ (NSArray<GAFontResource *> *)resourcesFromDescriptors:(NSArray *)descriptors progress:(NSProgress *)progress {
    NSMutableArray *remaining = [descriptors mutableCopy];
    NSMutableArray<GAFontResource *> *resources = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSMutableArray<GAFontResource *> *> *families = [NSMutableDictionary dictionary];
    while (remaining.count > 0) {
        if (progress.cancelled) return nil;
        id first = remaining.firstObject;
        CTFontRef original = CTFontCreateWithFontDescriptor(
            (__bridge CTFontDescriptorRef)first, 16, NULL);
        NSMutableArray<NSDictionary *> *axes = [CFBridgingRelease(CTFontCopyVariationAxes(original)) mutableCopy]
            ?: [NSMutableArray array];
        NSMutableDictionary *defaults = [NSMutableDictionary dictionary];
        NSMutableDictionary *probe = [NSMutableDictionary dictionary];
        for (NSUInteger i = 0; i < axes.count; i++) {
            NSDictionary *axis = axes[i];
            NSNumber *identifier = axis[(__bridge NSString *)kCTFontVariationAxisIdentifierKey];
            if (![axis[(__bridge NSString *)kCTFontVariationAxisNameKey] length]) {
                NSMutableDictionary *named = [axis mutableCopy];
                named[(__bridge NSString *)kCTFontVariationAxisNameKey] = GAAxisTag(identifier);
                axes[i] = named;
            }
            NSNumber *value = axis[(__bridge NSString *)kCTFontVariationAxisDefaultValueKey];
            NSNumber *minimum = axis[(__bridge NSString *)kCTFontVariationAxisMinimumValueKey];
            NSNumber *maximum = axis[(__bridge NSString *)kCTFontVariationAxisMaximumValueKey];
            defaults[identifier] = value;
            probe[identifier] = [minimum isEqualToNumber:value] ? maximum : minimum;
        }
        CTFontRef base = axes.count > 0
            ? GANormalizedFont((__bridge CTFontDescriptorRef)first, probe, defaults)
            : (CTFontRef)CFRetain(original);
        GAFontResource *resource = [[self alloc] init];
        resource->_axes = [axes copy];
        resource->_defaultCoordinates = [defaults copy];
        resource->_defaultDescriptor = CTFontCopyFontDescriptor(base);
        resource->_name = CFBridgingRelease(CTFontCopyDisplayName(base));
        if (!resource->_name.length)
            resource->_name = NSLocalizedString(@"Untitled Font", @"Font name fallback");
        resource->_familyName = CFBridgingRelease(CTFontCopyLocalizedName(base, kCTFontFamilyNameKey, NULL));
        resource->_versionNumber = GAFontVersionNumber(base);
        NSString *familyName = resource.familyName;
        NSRange prefix = familyName.length ? [resource.name rangeOfString:familyName options:NSAnchoredSearch]
                                           : NSMakeRange(0, 0);
        resource->_displayFamily = prefix.length ? [resource.name substringToIndex:prefix.length] : resource.name;
        if (familyName.length > 0) {
            if (families[familyName] == nil) families[familyName] = [NSMutableArray array];
            [families[familyName] addObject:resource];
        }
        NSMutableArray<GAFontInstance *> *instances = [NSMutableArray array];
        [remaining removeObjectAtIndex:0];
        if (axes.count > 0) {
            // Core Text can include an implicit default alongside the named instances.
            NSData *fvar = CFBridgingRelease(CTFontCopyTable(original, kCTFontTableFvar, kCTFontTableOptionNoOptions));
            if (fvar.length >= 16) resource->_namedInstanceCount = CFSwapInt16BigToHost(((const UInt16 *)fvar.bytes)[6]);
            NSMutableArray *members = [NSMutableArray arrayWithObject:first];
            NSMutableIndexSet *matches = [NSMutableIndexSet indexSet];
            for (NSUInteger i = 0; i < remaining.count; i++) {
                if (progress.cancelled) break;
                CTFontRef candidate = GANormalizedFont(
                    (__bridge CTFontDescriptorRef)remaining[i], probe, defaults);
                if (CFEqual(base, candidate)) {
                    [members addObject:remaining[i]];
                    [matches addIndex:i];
                }
                CFRelease(candidate);
            }
            [remaining removeObjectsAtIndexes:matches];
            BOOL containsDefault = NO;
            for (id member in members) {
                if (progress.cancelled) break;
                CTFontDescriptorRef descriptor = CTFontDescriptorCreateCopyWithAttributes(
                    (__bridge CTFontDescriptorRef)member,
                    (__bridge CFDictionaryRef)@{(__bridge NSString *)kCTFontOpticalSizeAttribute: @"none"});
                CTFontRef font = CTFontCreateWithFontDescriptor(descriptor, 16, NULL);
                CFRelease(descriptor);
                NSMutableDictionary *coordinates = [defaults mutableCopy];
                NSDictionary *variation = CFBridgingRelease(CTFontCopyVariation(font));
                if (variation != nil) [coordinates addEntriesFromDictionary:variation];
                GAFontInstance *instance = [[GAFontInstance alloc] init];
                instance.name = CFBridgingRelease(CTFontCopyName(font, kCTFontStyleNameKey));
                if (!instance.name.length)
                    instance.name = NSLocalizedString(@"Default", @"Default variable font instance");
                instance.coordinates = coordinates;
                containsDefault |= [coordinates isEqualToDictionary:defaults];
                [instances addObject:instance];
                CFRelease(font);
            }
            if (!containsDefault) {
                GAFontInstance *instance = [[GAFontInstance alloc] init];
                instance.name = NSLocalizedString(@"Default", @"Default variable font instance");
                instance.coordinates = defaults;
                [instances insertObject:instance atIndex:0];
            }
        }
        resource->_instances = [instances copy];
        [resources addObject:resource];
        CFRelease(base);
        CFRelease(original);
    }
    if (progress.cancelled) return nil;
    for (NSString *familyName in families) {
        NSArray<GAFontResource *> *members = families[familyName];
        if (members.count != 1) continue;
        GAFontResource *resource = members.firstObject;
        if (resource.axes.count == 0) continue;
        resource->_name = resource->_displayFamily = familyName;
        resource->_usesFamilyName = YES;
    }
    return resources;
}

- (GAFontInstance *)instanceAtCoordinates:(NSDictionary<NSNumber *, NSNumber *> *)coordinates {
    if (!self.axes.count) return nil;
    for (GAFontInstance *instance in self.instances)
        if ([instance.coordinates isEqual:coordinates]) return instance;
    // Keep the axis order and precision of the VF controls. Only the name
    // is formatted; the descriptor and saved reference retain the exact values.
    NSMutableArray *keys = [NSMutableArray array];
    for (NSDictionary *axis in self.axes) {
        NSNumber *key = axis[(__bridge NSString *)kCTFontVariationAxisIdentifierKey];
        NSNumber *value = coordinates[key];
        if (value && ![value isEqualToNumber:self.defaultCoordinates[key]]) [keys addObject:key];
    }
    GAFontInstance *custom = [GAFontInstance new];
    custom.coordinates = coordinates;
    custom.nameAxes = keys;
    custom.name = keys.count
        ? [GAAxisComponents(custom, nil, GANewAxisValueFormatter(), nil) componentsJoinedByString:@", "]
        : NSLocalizedString(@"Custom", @"Custom variation coordinates");
    return custom;
}

- (CTFontDescriptorRef)copyDescriptorWithCoordinates:(NSDictionary<NSNumber *, NSNumber *> *)coordinates {
    if (!coordinates) return (CTFontDescriptorRef)CFRetain(_defaultDescriptor);
    return CTFontDescriptorCreateCopyWithAttributes(_defaultDescriptor,
        (__bridge CFDictionaryRef)GAVariationAttributes(coordinates));
}

// Main-thread collection layout only. Keep each original size distinct:
// deriving it from a different size can change Core Text's rounding.
- (NSFont *)previewFontForInstance:(GAFontInstance *)instance size:(CGFloat)size {
    NSMapTable<NSNumber *, NSFont *> *fonts = instance ? instance.previewFonts : _defaultPreviewFonts;
    if (!fonts) {
        fonts = [NSMapTable strongToWeakObjectsMapTable];
        if (instance) instance.previewFonts = fonts;
        else _defaultPreviewFonts = fonts;
    }
    NSNumber *key = @(size);
    NSFont *font = [fonts objectForKey:key];
    if (font) return font;
    CTFontDescriptorRef descriptor = [self copyDescriptorWithCoordinates:instance.coordinates];
    font = CFBridgingRelease(CTFontCreateWithFontDescriptor(descriptor, size, NULL));
    CFRelease(descriptor);
    [fonts setObject:font forKey:key];
    return font;
}

- (GAFontFaceData *)faceDataForFont:(CTFontRef)font {
    @synchronized (self) {
        GAFontFaceData *data = _faceData;
        if (!data) {
            data = [[GAFontFaceData alloc] initWithFont:font];
            _faceData = data;
        }
        return data;
    }
}

- (void)dealloc { CFRelease(_defaultDescriptor); }
@end
