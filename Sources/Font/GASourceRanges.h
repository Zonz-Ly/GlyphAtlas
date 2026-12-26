#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Binary search in a source-ordered sequence of nonoverlapping UTF-16 ranges.
NS_INLINE NSUInteger GAFirstSourceEndingAfter(NSUInteger count, NSUInteger offset,
                                              NSRange (NS_NOESCAPE ^rangeAt)(NSUInteger)) {
    NSUInteger lo = 0, hi = count;
    while (lo < hi) {
        NSUInteger mid = (lo + hi) / 2;
        if (NSMaxRange(rangeAt(mid)) <= offset) lo = mid + 1;
        else hi = mid;
    }
    return lo;
}

NS_INLINE NSRange GAIntersectingSourceIndexes(NSUInteger count, NSRange source,
                                              NSRange (NS_NOESCAPE ^rangeAt)(NSUInteger)) {
    NSUInteger first = GAFirstSourceEndingAfter(count, source.location, rangeAt);
    if (!source.length || first == count) return NSMakeRange(first, 0);
    NSRange range = rangeAt(first);
    if (range.location >= NSMaxRange(source)) return NSMakeRange(first, 0);
    if (NSMaxRange(range) >= NSMaxRange(source)) return NSMakeRange(first, 1);
    NSUInteger lo = first + 1, hi = count;
    while (lo < hi) {
        NSUInteger mid = (lo + hi) / 2;
        if (rangeAt(mid).location < NSMaxRange(source)) lo = mid + 1;
        else hi = mid;
    }
    return NSMakeRange(first, lo - first);
}

NS_ASSUME_NONNULL_END
