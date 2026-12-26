#import "GAComparisonLoad.h"
#import "GAComparisonWindowController.h"
#import "Views/GAComparisonLayout.h"

@implementation GAComparisonInsertion {
    GAComparisonSample *_following;
    GAComparisonSample *_preceding;
    NSMutableOrderedSet<GAComparisonSample *> *_earlierRows;
    BOOL _pasteAfter;
}

- (instancetype)initAtRow:(NSUInteger)row inDisplay:(NSArray<GAComparisonSample *> *)rows
                    pinned:(GAComparisonSample *)pin pasteAfter:(BOOL)pasteAfter {
    if (row > rows.count) return nil;
    if ((self = [super init])) {
        if (row < rows.count) _following = rows[row];
        // Only Paste After targets the pin. A drop before the first row follows that row.
        if (row && (pasteAfter || row > 1 || !pin)) _preceding = rows[row - 1];
        _pasteAfter = pasteAfter;
    }
    return self;
}

- (BOOL)pasteAfter { return _pasteAfter; }

- (void)replacePin:(GAComparisonSample *)pin withSample:(GAComparisonSample *)row {
    if (_pasteAfter && _preceding == pin) _preceding = row;
}

- (void)noteEarlierRows:(NSArray<GAComparisonSample *> *)rows {
    if (!_earlierRows) _earlierRows = [NSMutableOrderedSet orderedSet];
    [_earlierRows addObjectsFromArray:rows];
}

- (NSUInteger)indexInSamples:(NSArray<GAComparisonSample *> *)samples pinned:(GAComparisonSample *)pin {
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
    for (GAComparisonSample *row in _earlierRows.reverseObjectEnumerator) {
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

- (instancetype)initWithChoices:(NSArray<GAFontChoice *> *)choices savedList:(GASavedComparison *)list
                             at:(GAComparisonInsertion *)gap {
    if ((self = [super init])) {
        _change = list ? GAComparisonSwitchList : GAComparisonCopyFont;
        _savedList = list;
        _insertion = gap;
        _samples = [GAComparisonSample samplesForChoices:choices];
    }
    return self;
}

- (instancetype)initWithRead:(GAFontBatch *(^)(NSProgress *))read
                   savedList:(GASavedComparison *)list at:(GAComparisonInsertion *)gap
                  completion:(void (^)(GAFontBatch *))completion {
    if ((self = [super init])) {
        // Paste After keeps every imported row, even when the pin has no saved slot.
        _change = list ? GAComparisonSwitchList : gap.pasteAfter ? GAComparisonCopyFont : GAComparisonAddFonts;
        _savedList = list;
        _insertion = gap;
        // An empty list can enter normal switch and undo handling immediately.
        if (list.empty) _samples = @[];
        else _read = read;
        _completion = completion;
    }
    return self;
}

// Zero restored rows are successful only for a deliberately empty saved list.
- (BOOL)failed { return _samples && !_samples.count && !_savedList.empty; }

- (void)startOnQueue:(dispatch_queue_t)queue ready:(dispatch_block_t)ready {
    if (_samples || _progress) return;
    NSProgress *attempt = [NSProgress discreteProgressWithTotalUnitCount:-1];
    _progress = attempt;
    dispatch_async(queue, ^{
        if (attempt.cancelled) return;
        // A completed batch may still be waiting for its main-thread callback
        // when interrupted. The serial reader can reuse it on the next attempt.
        if (!self->_batch) {
            GAFontBatch *batch = self->_read(attempt);
            if (attempt.cancelled) return;
            self->_batch = batch;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_progress != attempt) return;
            self->_progress = nil;
            self->_samples = [GAComparisonSample samplesForChoices:self->_batch.choices];
            self->_read = nil;
            ready();
        });
    });
}

- (void)interrupt {
    [_progress cancel];
    _progress = nil;
}

// Report failures and update Open Recent only on the first application.
- (void)finish {
    if (_completion && _batch) _completion(_batch);
    _completion = nil;
    _batch = nil;
}
@end
