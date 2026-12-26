#import <Cocoa/Cocoa.h>
#import "Font/GAFontBatch.h"
#import "GAInput.h"

NS_ASSUME_NONNULL_BEGIN
@class GAGlyphLayoutRun;

/// Stable identity for one occurrence, including an unavailable saved font.
/// Windows share members, never their presentation labels or layout caches.
@interface GAFontCollectionMember : NSObject
- (instancetype)initWithChoice:(GAFontChoice *)choice;
- (instancetype)initWithMissingReference:(NSDictionary *)reference;
- (void)resolveWithChoice:(GAFontChoice *)choice;
@property (nonatomic, readonly, nullable) GAFontChoice *choice;
@property (nonatomic, readonly) NSDictionary *reference;
@end

/// One row occurrence. Its font and measurements survive reordering and undo.
@interface GAComparisonSample : NSObject
- (instancetype)initWithMember:(GAFontCollectionMember *)member;
@property (nonatomic, readonly) GAFontCollectionMember *member;
- (instancetype)initWithChoice:(GAFontChoice *)choice;
+ (NSArray<GAComparisonSample *> *)samplesForChoices:(NSArray<GAFontChoice *> *)choices;
+ (BOOL)refreshFileLocations:(NSArray<GAComparisonSample *> *)samples;
+ (void)updateSourceLabels:(NSArray<GAComparisonSample *> *)samples;
@property (nonatomic, readonly) GAFontChoice *choice;
@property (nonatomic, copy, readonly, nullable) NSString *preciseTitle;
@property (nonatomic, copy, readonly, nullable) NSString *compactAxes;
@property (nonatomic, copy, readonly, nullable) NSString *sourceLabel;
@property (nonatomic, copy, readonly, nullable) NSString *compactSourceLabel;
@property (nonatomic, copy, readonly, nullable) NSString *versionLabel;
@end

/// Only visible previews track source indices. A single measurement view
/// performs all fit passes in a window.
@interface GAComparisonTextView : GATextKit2View
- (instancetype)initForPreview;
- (void)setVertical:(BOOL)vertical length:(CGFloat)length;
- (CGFloat)layoutSample:(GAComparisonSample *)sample text:(NSString *)text vertical:(BOOL)vertical
                   area:(NSSize)area pointSize:(CGFloat)size;
@property (nonatomic, readonly) CGFloat metricStart;
@property (nonatomic, readonly) CGFloat firstLineBaseline;
@property (nonatomic, strong) NSColor *glyphColor;
- (void)refreshGlyphColor:(NSColor *)color;
- (NSUInteger)sourceIndexAtPoint:(NSPoint)point text:(NSString *)text;
- (nullable GAGlyphLayoutRun *)glyphAtSourceIndex:(NSUInteger)index text:(NSString *)text;
- (BOOL)getAnchor:(NSPoint *)anchor atSourceIndex:(NSUInteger)index;
@end

/// Shared limits for all fonts at one preview depth.
@interface GAComparisonFit : NSObject
- (instancetype)initWithArea:(NSSize)area vertical:(BOOL)vertical;
- (BOOL)matchesArea:(NSSize)area vertical:(BOOL)vertical;
- (void)includeSample:(GAComparisonSample *)sample text:(NSString *)text usingView:(GAComparisonTextView *)view;
- (void)measureDepthOfSample:(GAComparisonSample *)sample text:(NSString *)text
                  pointSize:(CGFloat)size usingView:(GAComparisonTextView *)view;
@property (nonatomic, readonly) CGFloat measuredPointSize;
@property (nonatomic, readonly) CGFloat usedDepth;
@property (nonatomic, readonly) CGFloat pointSize;
@property (nonatomic, readonly) NSArray<GAComparisonSample *> *limitingSamples;
@end

NS_ASSUME_NONNULL_END
