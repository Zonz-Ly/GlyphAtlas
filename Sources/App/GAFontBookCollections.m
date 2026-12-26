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

// Named lookup can cache an older version. Prefer the current archive and
// fall back only if AppKit cannot decode it, never on a file access error.
+ (NSFontCollection *)collectionNamed:(NSString *)name {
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
            if (decoder) {
                NSFontCollection *collection = [[NSFontCollection alloc] initWithCoder:decoder];
                [decoder finishDecoding];
                if (collection && !decoder.error) return collection;
            }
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
