#import "GAFontBookCopy.h"
#import "Font/GAFontResource.h"

typedef NS_ENUM(NSInteger, GAFileDecision) {
    GAAsk, GAReplace, GAKeepBoth, GASkip, GAStop
};

@interface GAFontCopyEntry : NSObject
@property (nonatomic) NSURL *url;
@property (nonatomic) NSURL *reference;
@property (nonatomic) struct stat originalDestination;
@end
@implementation GAFontCopyEntry
@end

@interface GAFontBookCopy ()
@property (atomic) BOOL cancelled;
@end

@implementation GAFontBookCopy {
    NSURL *_directory;
    BOOL _allUsers;
    __weak NSWindow *_window;
    dispatch_block_t _completion;
    dispatch_queue_t _queue;
    NSMutableArray<GAFontCopyEntry *> *_entries;
    NSMutableSet<NSURL *> *_sources;
    NSMutableSet<NSString *> *_reserved;
    NSMutableSet<NSString *> *_present;
    NSMutableDictionary<NSString *, NSMutableSet<NSURL *> *> *_numbered;
    BOOL _caseSensitive;
    BOOL _batch;
    NSUInteger _index, _existing, _failed, _copied;
    NSError *_firstError;
    GAFileDecision _remaining;
}

- (instancetype)initWithDirectory:(NSURL *)directory allUsers:(BOOL)allUsers {
    if ((self = [super init])) {
        _directory = directory;
        _allUsers = allUsers;
        _entries = [NSMutableArray array];
        _sources = [NSMutableSet set];
        _reserved = [NSMutableSet set];
        _present = [NSMutableSet set];
        _numbered = [NSMutableDictionary dictionary];
        _queue = dispatch_queue_create("com.zonz.GlyphAtlas.fontCopy", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)addFile:(NSURL *)url reference:(NSURL *)reference {
    NSURL *identity = reference ?: url;
    if ([_sources containsObject:identity]) return;
    [_sources addObject:identity];
    GAFontCopyEntry *entry = [GAFontCopyEntry new];
    entry.url = url;
    entry.reference = reference;
    [_entries addObject:entry];
}

- (void)beginForWindow:(NSWindow *)window completion:(dispatch_block_t)completion {
    _window = window;
    _completion = completion;
    _batch = _entries.count > 1;
    dispatch_async(_queue, ^{ [self prepare]; });
}

- (void)cancel {
    self.cancelled = YES;
    _completion = nil;
}

- (void)recordFailure:(NSError *)error {
    if (!_firstError) _firstError = error;
    _failed++;
}

- (NSString *)keyForName:(NSString *)name {
    return _caseSensitive ? name : name.lowercaseString;
}

// Index only names Keep Both could generate. A missing "2" must not hide "3".
- (void)indexNumberedFile:(NSURL *)url {
    NSString *name = url.lastPathComponent;
    NSString *base = name.stringByDeletingPathExtension;
    NSRange suffix = [base rangeOfString:@" [1-9][0-9]*$" options:NSRegularExpressionSearch];
    if (suffix.location == NSNotFound || [[base substringFromIndex:suffix.location + 1] integerValue] < 2) return;
    NSString *original = [self keyForName:[name stringByReplacingCharactersInRange:suffix withString:@""]];
    if (![_reserved containsObject:original]) return;
    if (!_numbered[original]) _numbered[original] = [NSMutableSet set];
    [_numbered[original] addObject:url];
}

- (NSURL *)availableCopyOf:(NSURL *)destination error:(NSError **)error {
    NSString *name = destination.lastPathComponent;
    for (NSUInteger suffix = 2; ; suffix++) {
        if (self.cancelled) return nil;
        NSString *candidate = [NSString stringWithFormat:@"%@ %lu", name.stringByDeletingPathExtension,
                                (unsigned long)suffix];
        if (name.pathExtension.length) candidate = [candidate stringByAppendingPathExtension:name.pathExtension];
        if ([_reserved containsObject:[self keyForName:candidate]]) continue;
        NSURL *url = [_directory URLByAppendingPathComponent:candidate isDirectory:NO];
        if (!GAFontFileItemType(url, NULL, error)) return *error ? nil : url;
    }
}

// Compare regular files only. A symlink (even a broken one) remains a conflict.
- (BOOL)alreadyPresent:(NSURL *)source destination:(NSURL *)destination type:(mode_t)type error:(NSError **)error {
    NSFileManager *files = NSFileManager.defaultManager;
    NSURLRelationship relationship;
    if (![files getRelationship:&relationship ofDirectoryAtURL:_directory.URLByResolvingSymlinksInPath
                     toItemAtURL:source error:error]) return NO;
    NSURL *match;
    if (relationship == NSURLRelationshipContains) match = source;
    else if (type == S_IFREG && [files contentsEqualAtPath:source.path andPath:destination.path]) match = destination;
    else {
        for (NSURL *other in _numbered[[self keyForName:destination.lastPathComponent]]) {
            if (self.cancelled) return NO;
            if (GAFontFileItemType(other, NULL, error) == S_IFREG &&
                [files contentsEqualAtPath:source.path andPath:other.path]) {
                match = other;
                break;
            }
            if (*error) break;
        }
    }
    if (match) [_present addObject:[self keyForName:match.lastPathComponent]];
    return match != nil;
}

- (void)prepare {
    if (self.cancelled) return;
    NSError *error;
    // Do not create a Fonts folder until the user confirms the batch.
    BOOL directoryExists = GAFontFileItemType(_directory, NULL, &error) != 0;
    if (error) {
        [self recordFailure:error];
        [self finish];
        return;
    }
    NSNumber *caseSensitive;
    NSURL *volume = directoryExists ? _directory : _directory.URLByDeletingLastPathComponent;
    [volume getResourceValue:&caseSensitive forKey:NSURLVolumeSupportsCaseSensitiveNamesKey error:nil];
    _caseSensitive = caseSensitive.boolValue;
    // Freeze current names before indexing numbered copies or showing any sheet.
    // Re-resolve each source at write time without redirecting a confirmed replacement.
    NSMutableArray *resolved = [NSMutableArray arrayWithCapacity:_entries.count];
    for (GAFontCopyEntry *entry in _entries) @autoreleasepool {
        if (self.cancelled) return;
        NSError *failure;
        NSURL *source = GAResolveFontFileReference(entry.reference, entry.url, &failure);
        if (!source) {
            [self recordFailure:failure];
            continue;
        }
        entry.url = source;
        [_reserved addObject:[self keyForName:source.lastPathComponent]];
        [resolved addObject:entry];
    }
    _entries = resolved;
    if (!_entries.count) {
        [self finish];
        return;
    }
    if (directoryExists) {
        NSArray *files = [NSFileManager.defaultManager contentsOfDirectoryAtURL:_directory
                                                    includingPropertiesForKeys:nil options:0 error:nil];
        for (NSURL *file in files) {
            if (self.cancelled) return;
            [self indexNumberedFile:file];
        }
    }
    if (!_batch) {
        if (directoryExists) [self advance:GAAsk confirmed:(struct stat){0}];
        else [self startCopying];
        return;
    }
    if (directoryExists) [self excludeExistingFiles];
    if (self.cancelled) return;
    if (!_entries.count) [self finish];
    else dispatch_async(dispatch_get_main_queue(), ^{ [self confirmBatch]; });
}

- (void)excludeExistingFiles {
    NSMutableArray *pending = [NSMutableArray arrayWithCapacity:_entries.count];
    for (GAFontCopyEntry *entry in _entries) @autoreleasepool {
        if (self.cancelled) return;
        NSError *error;
        NSURL *target = [_directory URLByAppendingPathComponent:entry.url.lastPathComponent isDirectory:NO];
        struct stat status = {0};
        mode_t type = GAFontFileItemType(target, &status, &error);
        if (!error && [self alreadyPresent:entry.url destination:target type:type error:&error]) {
            _existing++;
        } else if (error) {
            [self recordFailure:error];
        } else {
            entry.originalDestination = status;
            [pending addObject:entry];
        }
    }
    _entries = pending;
}

- (void)startCopying {
    if (self.cancelled) return;
    NSError *error;
    if (![NSFileManager.defaultManager createDirectoryAtURL:_directory withIntermediateDirectories:YES
                                                 attributes:nil error:&error]) {
        [self recordFailure:error];
        [self finish];
        return;
    }
    [self advance:GAAsk confirmed:(struct stat){0}];
}

// Pause only on a conflict. Recheck after the sheet, including the file identity
// that was shown to the user. The work queue never waits for a modal response.
- (void)advance:(GAFileDecision)decision confirmed:(struct stat)confirmed {
    for (; _index < _entries.count; _index++) @autoreleasepool {
        if (self.cancelled) return;
        GAFontCopyEntry *entry = _entries[_index];
        GAFileDecision action = decision;
        decision = GAAsk;
        if (action == GASkip) continue;
        NSError *error;
        NSURL *source = GAResolveFontFileReference(entry.reference, entry.url, &error);
        NSString *name = entry.url.lastPathComponent;
        NSURL *target = [_directory URLByAppendingPathComponent:name isDirectory:NO];
        struct stat status = {0};
        mode_t type = source ? GAFontFileItemType(target, &status, &error) : 0;
        if (!error && [self alreadyPresent:source destination:target type:type error:&error]) {
            _existing++;
            continue;
        }
        if (error) {
            [self recordFailure:error];
            continue;
        }
        if (type) {
            struct stat original = entry.originalDestination;
            // Never apply a blanket Replace to a new destination, including one
            // created by an earlier item of this very batch.
            if (action == GAAsk) {
                action = _remaining;
                if (action == GAReplace && (!GAFontFileUnchanged(&original, &status) ||
                                            [_present containsObject:[self keyForName:name]])) action = GAAsk;
            } else if (action == GAReplace && !GAFontFileUnchanged(&confirmed, &status)) action = GAAsk;
            if (action == GAAsk || (action == GAReplace && type == S_IFDIR)) {
                dispatch_async(dispatch_get_main_queue(), ^{ [self askAbout:source name:name status:status]; });
                return;
            }
            if (action == GASkip) continue;
            if (action == GAKeepBoth) target = [self availableCopyOf:target error:&error];
        }
        if (self.cancelled) return;
        if (!error) error = GACopyFontFile(entry.reference, entry.url, target,
                                           type && action == GAReplace ? &status : NULL);
        if (error) [self recordFailure:error];
        else {
            _copied++;
            [self indexNumberedFile:target];
        }
    }
    [self finish];
}

#pragma mark - Sheets (main thread)

- (void)complete {
    dispatch_block_t completion = _completion;
    _completion = nil;
    if (completion) completion();
}

- (void)present:(NSAlert *)alert completion:(void (^)(NSModalResponse))reply {
    NSWindow *window = _window;
    if (self.cancelled || !window) {
        [self complete];
        return;
    }
    while (window.attachedSheet) window = window.attachedSheet;
    [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
        if (!self.cancelled) reply(response);
    }];
}

- (void)confirmBatch {
    // Plural rules follow the app language, which may differ from the user's regional settings.
    NSLocale *locale = NSLocale.currentLocale;
    NSLocale *language = [NSLocale localeWithLocaleIdentifier:NSBundle.mainBundle.preferredLocalizations.firstObject];
    if (![locale.languageCode isEqualToString:language.languageCode]) {
        NSMutableDictionary *parts = [[NSLocale componentsFromLocaleIdentifier:locale.localeIdentifier] mutableCopy];
        parts[NSLocaleLanguageCode] = language.languageCode;
        parts[NSLocaleScriptCode] = language.scriptCode;
        locale = [NSLocale localeWithLocaleIdentifier:[NSLocale localeIdentifierFromComponents:parts]];
    }
    NSAlert *alert = [NSAlert new];
    alert.messageText = [[NSString alloc] initWithFormat:
        NSLocalizedString(@"Copy fonts to Font Book (%lu)?", @"Number of files still to copy")
        locale:locale, (unsigned long)_entries.count];
    NSMutableArray *details = [NSMutableArray array];
    if (_existing) [details addObject:[[NSString alloc] initWithFormat:
        NSLocalizedString(@"Already in Font Book: %lu", @"Files excluded from this copy")
        locale:locale, (unsigned long)_existing]];
    if (_allUsers) [details addObject:_directory.path];
    alert.informativeText = [details componentsJoinedByString:@"\n"];
    [alert addButtonWithTitle:NSLocalizedString(@"Copy", @"Copy")];
    [alert addButtonWithTitle:NSLocalizedString(@"Cancel", @"Cancel")];
    [self present:alert completion:^(NSModalResponse response) {
        if (response == NSAlertFirstButtonReturn) dispatch_async(self->_queue, ^{ [self startCopying]; });
        else [self complete];
    }];
}

- (void)askAbout:(NSURL *)source name:(NSString *)name status:(struct stat)status {
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString localizedStringWithFormat:
        NSLocalizedString(@"An item named “%@” already exists in Font Book.", @"Font filename conflict"), name];
    NSMutableArray *details = [NSMutableArray array];
    if (_batch) [details addObject:source.path];
    if (_allUsers) [details addObject:_directory.path];
    alert.informativeText = [details componentsJoinedByString:@"\n"];
    BOOL canReplace = !S_ISDIR(status.st_mode);
    if (canReplace) [alert addButtonWithTitle:NSLocalizedString(@"Replace", @"Finder file conflict button")].keyEquivalent = @"";
    NSModalResponse keep = canReplace ? NSAlertSecondButtonReturn : NSAlertFirstButtonReturn;
    [alert addButtonWithTitle:NSLocalizedString(@"Keep Both", @"Finder file conflict button")].keyEquivalent = @"";
    if (_batch) [alert addButtonWithTitle:NSLocalizedString(@"Skip", @"Skip this file")].keyEquivalent = @"";
    NSButton *stop = [alert addButtonWithTitle:NSLocalizedString(@"Stop", @"Finder file conflict button")];
    NSButton *apply;
    if (_index + 1 < _entries.count) {
        alert.showsSuppressionButton = YES;
        apply = alert.suppressionButton;
        apply.title = NSLocalizedString(@"Apply to All", @"Repeat the conflict choice");
    }
    stop.keyEquivalent = @"\033";
    [alert layout];
    alert.window.defaultButtonCell = stop.cell;
    [self present:alert completion:^(NSModalResponse response) {
        GAFileDecision action = GAStop;
        if (canReplace && response == NSAlertFirstButtonReturn) action = GAReplace;
        else if (response == keep) action = GAKeepBoth;
        else if (self->_batch && response == keep + 1) action = GASkip;
        if (action == GAStop) {
            [self finish];
            return;
        }
        BOOL repeat = apply.state == NSControlStateValueOn;
        dispatch_async(self->_queue, ^{
            if (repeat) self->_remaining = action;
            [self advance:action confirmed:status];
        });
    }];
}

- (void)finish {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.cancelled) return;
        NSString *message;
        if (self->_failed) {
            if (!self->_batch) [NSApp presentError:self->_firstError];
            else message = self->_copied || self->_existing
                ? NSLocalizedString(@"Cannot Copy Some Fonts", @"Partial batch failure")
                : NSLocalizedString(@"Cannot Copy Any Fonts", @"Batch failure");
        } else if (self->_existing && self->_existing == self->_sources.count) {
            message = self->_batch ? NSLocalizedString(@"These files are already in Font Book.", @"All files already present")
                : [NSString localizedStringWithFormat:NSLocalizedString(@"“%@” is already in Font Book.", @"Font already present"),
                   self->_entries.firstObject.url.lastPathComponent];
        }
        if (!message) {
            [self complete];
            return;
        }
        NSAlert *alert = [NSAlert new];
        alert.messageText = message;
        if (self->_allUsers) alert.informativeText = self->_directory.path;
        [alert addButtonWithTitle:NSLocalizedString(@"OK", @"OK")];
        [self present:alert completion:^(__unused NSModalResponse response) { [self complete]; }];
    });
}

@end
