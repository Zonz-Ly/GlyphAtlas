#import <Foundation/Foundation.h>
#import "GACollectionHistory.h"

NS_ASSUME_NONNULL_BEGIN

@class GACollectionWindowController, GACollectionSample, GAFontChoice;

typedef NS_ENUM(NSInteger, GACollectionChange) {
    GACollectionChangeAddFonts,
    GACollectionChangeRemoveFont,
    GACollectionChangeUnpin,
    GACollectionChangeMoveFont,
    GACollectionChangePlacePin,
    GACollectionChangeCopyFont,
    GACollectionChangeSwitch,
};

FOUNDATION_EXPORT NSString *GACollectionChangeName(GACollectionChange change);

/// Stable identity for one occurrence, including an unavailable saved font.
/// Windows share members, never their presentation labels or layout caches.
@interface GAFontCollectionMember : NSObject
- (instancetype)initWithChoice:(GAFontChoice *)choice;
@property (nonatomic, readonly, nullable) GAFontChoice *choice;
@end

typedef NSArray<NSDictionary *> * _Nullable (^GACollectionReferenceReader)(NSProgress * _Nullable progress);

/// Find the same occurrence after a replacement, including repeated fonts.
FOUNDATION_EXPORT NSUInteger GACollectionReplacementIndex(NSArray *before, NSUInteger index, NSArray *after,
                                                          BOOL (^same)(id, id));

/// Immutable member edits can be replayed independently after a collection is deleted.
@interface GACollectionEdit : NSObject
@property (nonatomic, readonly) NSUInteger order;
@property (nonatomic, readonly) NSString *action;
@end

/// One live identity per saved collection, shared by windows, in-flight reads and history.
/// Undo can restore a deleted identity. Reusing its name always creates a different one.
@interface GAFontCollection : NSObject

- (instancetype)initWithSamples:(NSArray<GACollectionSample *> *)samples;
- (instancetype)initWithName:(NSString *)name snapshot:(NSDictionary *)snapshot;

@property (nonatomic, copy, readonly, nullable) NSString *name;
@property (nonatomic, copy, readonly) NSDictionary *snapshot;
@property (nonatomic, readonly, getter=isEmpty) BOOL empty;
@property (nonatomic, readonly, getter=isDeleted) BOOL deleted;
/// A read started before deletion must stay cancelled even after Undo.
@property (nonatomic, readonly) NSUInteger deletionCount;
@property (nonatomic, copy, nullable) void (^persist)(GAFontCollection *collection);
/// A new edit in any window supersedes the originating window's deletion redo.
@property (nonatomic, copy, nullable) dispatch_block_t cancelDeletionRedo;

- (void)nameTemporaryCollection:(NSString *)name snapshot:(NSDictionary *)snapshot;
- (void)renameTo:(NSString *)name numbered:(BOOL)numbered;
- (void)detach;
- (void)restoreWithName:(NSString *)name snapshot:(NSDictionary *)snapshot;

/// A deleted collection leaves a separate list in each window.
- (void)detachFrom:(GAFontCollection *)source inheritingEdits:(BOOL)inherit;
- (void)rebindRows:(NSArray<GACollectionSample *> *)rows;
- (void)awaitRestorationOf:(GAFontCollection *)source;
@property (nonatomic, readonly, nullable) GAFontCollection *restoredSource;

@property (nonatomic, readonly) NSHashTable<GACollectionWindowController *> *windows;
/// End this visit without discarding the collection's membership history.
- (void)removeWindow:(GACollectionWindowController *)window;

/// Refresh the shared file locations of visible or newly loaded occurrences.
+ (BOOL)refreshFileLocations:(NSArray<GACollectionSample *> *)samples;
@property (nonatomic, readonly) NSArray<NSDictionary *> *memberReferences;
/// Capture the saved order now and resolve live file locations on the reading queue.
- (GACollectionReferenceReader)referenceReader;

@property (nonatomic, readonly, nullable) NSArray<GAFontCollectionMember *> *members;
@property (nonatomic, readonly, nullable) GAFontCollectionMember *savedPin;
- (void)loadIfNeeded:(NSArray<GACollectionSample *> *)samples;
- (NSArray<GACollectionSample *> *)rowsReusing:(nullable NSArray<GACollectionSample *> *)rows;

@property (nonatomic, readonly) BOOL hasMemberHistory;
@property (nonatomic, readonly, nullable) GACollectionEdit *undoStep, *redoStep;
- (void)replayUndo:(BOOL)undo;
- (void)recordChange:(GACollectionChange)change inSession:(nullable NSObject *)session;
- (void)commitRows:(NSArray<GACollectionSample *> *)samples from:(nullable GACollectionWindowController *)owner adopting:(BOOL)adopt;
- (void)savePreview:(NSDictionary *)preview pin:(nullable GAFontCollectionMember *)pin
               from:(GACollectionWindowController *)owner;

@property (nonatomic, readonly, nullable) NSString *importSource;
- (void)updateImport:(NSDictionary *)snapshot choices:(NSArray<GAFontChoice *> *)choices;
- (void)forgetImport;

@end

NS_ASSUME_NONNULL_END
