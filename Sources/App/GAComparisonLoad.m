#import "GAComparisonLoad.h"
#import "GAFontCollection.h"
#import "Views/GAComparisonLayout.h"

@implementation GAComparisonInsertion {
    GAFontCollectionMember *_following;
    GAFontCollectionMember *_preceding;
    NSMutableOrderedSet<GAFontCollectionMember *> *_earlierRows;
    BOOL _pasteAfter;
}

- (instancetype)initAtRow:(NSUInteger)row inDisplay:(NSArray<GAComparisonSample *> *)rows
                    pinned:(GAComparisonSample *)pin pasteAfter:(BOOL)pasteAfter {
    if (row > rows.count) return nil;
    if ((self = [super init])) {
        if (row < rows.count) _following = rows[row].member;
        // Only Paste After targets the pin. A drop before the first row follows that row.
        if (row && (pasteAfter || row > 1 || !pin)) _preceding = rows[row - 1].member;
        _pasteAfter = pasteAfter;
    }
    return self;
}

- (BOOL)pasteAfter { return _pasteAfter; }

- (void)replacePin:(GAComparisonSample *)pin withSample:(GAComparisonSample *)row {
    if (_pasteAfter && _preceding == pin.member) _preceding = row.member;
}

- (void)noteEarlierRows:(NSArray<GAComparisonSample *> *)rows {
    if (!_earlierRows) _earlierRows = [NSMutableOrderedSet orderedSet];
    for (GAComparisonSample *row in rows) [_earlierRows addObject:row.member];
}

- (NSUInteger)indexInMembers:(NSArray<GAFontCollectionMember *> *)samples pinned:(GAFontCollectionMember *)pin {
    if (_pasteAfter && _preceding) {
        NSUInteger index;
        if (_preceding == pin) {
            // The pin heads the display regardless of its slot in the saved order.
            index = samples.firstObject == pin ? 1 : 0;
        } else {
            index = [samples indexOfObjectIdenticalTo:_preceding];
            if (index != NSNotFound) index++;
        }
        if (index != NSNotFound) {
            // Skip only earlier results that are still adjacent to the clicked row.
            while (index < samples.count && [_earlierRows containsObject:samples[index]]) index++;
            return index;
        }
    }
    NSUInteger next = _following ? [samples indexOfObjectIdenticalTo:_following] : NSNotFound;
    if (next != NSNotFound) return next;
    // The following row and the tail of an earlier batch may both have been removed.
    for (GAFontCollectionMember *row in _earlierRows.reverseObjectEnumerator) {
        NSUInteger prior = [samples indexOfObjectIdenticalTo:row];
        if (prior != NSNotFound) return prior + 1;
    }
    NSUInteger prior = _preceding ? [samples indexOfObjectIdenticalTo:_preceding] : NSNotFound;
    return prior != NSNotFound ? prior + 1 : samples.count;
}
@end

@implementation GAComparisonLoad {
    GAFontBatch *(^_read)(NSProgress *);
    void (^_completion)(GAFontBatch *);
    NSProgress *_progress;
    GAFontBatch *_batch;
}

- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices savedCollection:(GAFontCollection *)collection
                             at:(GAComparisonInsertion *)gap {
    if ((self = [super init])) {
        _change = collection ? GAComparisonSwitchCollection : GAComparisonCopyFont;
        _savedCollection = collection;
        _insertion = gap;
        _samples = [GAComparisonSample samplesForChoices:choices];
        _failed = !choices.count && !collection.empty;
    }
    return self;
}

- (instancetype)initWithRead:(GAFontBatch *(^)(NSProgress *))read
             savedCollection:(GAFontCollection *)collection at:(GAComparisonInsertion *)gap
                  completion:(void (^)(GAFontBatch *))completion {
    if ((self = [super init])) {
        // Paste After keeps every imported row, even when the pin has no saved slot.
        _change = collection ? GAComparisonSwitchCollection : gap.pasteAfter ? GAComparisonCopyFont : GAComparisonAddFonts;
        _savedCollection = collection;
        _insertion = gap;
        // An empty collection needs no disk access.
        if (collection.empty) _samples = @[];
        else _read = read;
        _completion = completion;
    }
    return self;
}

// An append and Paste After can share a slot. Anchor to collection occurrences so a
// different viewer can refresh or undo without invalidating the original gap.
- (NSArray *)insertingInto:(NSArray<GAComparisonSample *> *)samples pending:(NSArray<GAComparisonLoad *> *)pending
         currentCollection:(GAFontCollection *)current pinned:(GAFontCollectionMember *)pin {
    GAFontCollection *target = _destination ?: current;
    GAFontCollectionMember *targetPin = _destination ? _destinationPin : pin;
    NSArray *members = _insertion ? [samples valueForKey:@"member"] : nil;
    NSUInteger index = _insertion ? [_insertion indexInMembers:members pinned:targetPin] : samples.count;
    for (GAComparisonLoad *load in pending) {
        // A pending switch ends the current view's insertion points.
        if (load.savedCollection && !load.destination) break;
        // After A → B → A, both visits target A but their pins can differ.
        if (!load.insertion || (load.destination ?: current) != target) continue;
        if (!members) members = [samples valueForKey:@"member"];
        GAFontCollectionMember *nextPin = load.destination ? load.destinationPin : pin;
        if ([load.insertion indexInMembers:members pinned:nextPin] == index)
            [load.insertion noteEarlierRows:_samples];
    }
    NSMutableArray *rows = samples.mutableCopy;
    [rows insertObjects:_samples atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(index, _samples.count)]];
    return rows;
}

- (void)startWithCompletion:(dispatch_block_t)ready {
    if (_samples || _progress) return;
    NSProgress *attempt = [NSProgress discreteProgressWithTotalUnitCount:-1];
    _progress = attempt;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if (attempt.cancelled) return;
        GAFontBatch *batch = self->_read(attempt);
        if (attempt.cancelled) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_progress != attempt) return;
            self->_progress = nil;
            self->_batch = batch;
            self->_samples = [GAComparisonSample samplesForChoices:batch.choices];
            self->_failed = !batch.choices.count && !self.savedCollection.empty;
            self->_read = nil;
            ready();
        });
    });
}

- (void)cancel {
    [_progress cancel];
    _progress = nil;
}

- (void)finishReportingErrors:(BOOL)report {
    // Successful file additions still participate in Open Recent, even
    // when a later collection is visible. Never show that collection an unrelated alert.
    if (_completion && _batch && (report || _batch.failure == GAFontBatchNoFailure)) _completion(_batch);
    _completion = nil;
    _batch = nil;
}
@end
