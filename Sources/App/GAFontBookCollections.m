#import "GAFontBookCollections.h"
#import "Font/GAFontBatch.h"
#import <AppKit/NSFontCollection.h>

@implementation GAFontBookCollections

+ (NSArray<NSString *> *)collectionNames {
    NSMutableArray *names = NSFontCollection.allFontCollectionNames.mutableCopy;
    [names removeObjectsInArray:@[NSFontCollectionAllFonts, NSFontCollectionUser,
                                  NSFontCollectionFavorites, NSFontCollectionRecentlyUsed]];
    return [names sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
}

// Named lookup can keep returning the first version after another process saves.
// Let AppKit decode the current archive. Never substitute a cached copy for an
// unreadable archive. Other collection stores use the normal named lookup.
+ (NSFontCollection *)collectionNamed:(NSString *)name {
    // Leave older Font Book archives to the system that created them.
    if (!@available(macOS 15.0, *)) return [NSFontCollection fontCollectionWithName:name];
    if (![name containsString:@"/"]) {
        NSURL *library = [NSFileManager.defaultManager URLsForDirectory:NSLibraryDirectory inDomains:NSUserDomainMask].firstObject;
        NSURL *folder = [library URLByAppendingPathComponent:@"FontCollections" isDirectory:YES];
        NSURL *file = [folder URLByAppendingPathComponent:[name stringByAppendingString:@".collection"] isDirectory:NO];
        NSError *error;
        mode_t type = GAFontFileItemType(file, NULL, &error);
        if (error || (type && type != S_IFREG)) return nil;
        if (type) {
            NSData *data = [NSData dataWithContentsOfURL:file];
            if (!data) return nil;
            NSKeyedUnarchiver *decoder = [[NSKeyedUnarchiver alloc] initForReadingFromData:data error:NULL];
            if (!decoder) return nil;
            NSFontCollection *collection = [[NSFontCollection alloc] initWithCoder:decoder];
            [decoder finishDecoding];
            return decoder.error ? nil : collection;
        }
    }
    return [NSFontCollection fontCollectionWithName:name];
}

+ (GAFontBatch *)readCollectionNamed:(NSString *)name progress:(NSProgress *)progress {
    // A collection can disappear between opening the submenu and choosing a name.
    if (progress.cancelled || ![self.collectionNames containsObject:name]) return nil;
    NSFontCollection *collection = [self collectionNamed:name];
    return collection ? [GAFontBatch readCollection:collection progress:progress] : nil;
}
@end
