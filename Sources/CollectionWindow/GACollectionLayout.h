#import <Cocoa/Cocoa.h>
#import "Font/GAFontBatch.h"
#import "SharedUI/GAInput.h"

NS_ASSUME_NONNULL_BEGIN
@class GAGlyphLayoutRun, GAFontCollectionMember;

/// One row occurrence. Its font and measurements survive reordering and undo.
@interface GACollectionSample : NSObject
- (instancetype)initWithMember:(GAFontCollectionMember *)member;
// Detaching and rejoining swap the live occurrence without replacing the displayed row.
@property (nonatomic) GAFontCollectionMember *member;
- (instancetype)initWithChoice:(GAFontChoice *)choice;
+ (NSArray<GACollectionSample *> *)samplesForChoices:(NSArray<GAFontChoice *> *)choices;
+ (void)updateSourceLabels:(NSArray<GACollectionSample *> *)samples;
@property (nonatomic, readonly) GAFontChoice *choice;
@property (nonatomic, copy, readonly, nullable) NSString *preciseTitle;
@property (nonatomic, copy, readonly, nullable) NSString *compactAxes;
@property (nonatomic, copy, readonly, nullable) NSString *sourceLabel;
@property (nonatomic, copy, readonly, nullable) NSString *compactSourceLabel;
@property (nonatomic, copy, readonly, nullable) NSString *versionLabel;
@end

/// Only visible previews track source indices. A single measurement view
/// performs all fit passes in a window.
@interface GACollectionTextView : GATextKit2View
- (instancetype)initForPreview;
- (void)setVertical:(BOOL)vertical length:(CGFloat)length;
- (CGFloat)layoutSample:(GACollectionSample *)sample text:(NSString *)text vertical:(BOOL)vertical
                   area:(NSSize)area pointSize:(CGFloat)size;
@property (nonatomic, readonly) CGFloat metricStart;
@property (nonatomic, readonly) CGFloat firstLineBaseline;
@property (nonatomic, copy) NSDictionary<NSAttributedStringKey, id> *sampleStyle;
@property (nonatomic) NSColor *glyphColor;
- (void)refreshGlyphColor:(NSColor *)color;
- (NSUInteger)sourceIndexAtPoint:(NSPoint)point text:(NSString *)text;
- (nullable GAGlyphLayoutRun *)glyphAtSourceIndex:(NSUInteger)index text:(NSString *)text;
- (BOOL)getAnchor:(NSPoint *)anchor atSourceIndex:(NSUInteger)index;
@end

/// Shared limits for all fonts at one preview depth.
@interface GACollectionFit : NSObject
- (instancetype)initWithArea:(NSSize)area vertical:(BOOL)vertical;
- (BOOL)matchesArea:(NSSize)area vertical:(BOOL)vertical;
- (void)includeSample:(GACollectionSample *)sample text:(NSString *)text usingView:(GACollectionTextView *)view;
@property (nonatomic, readonly) CGFloat pointSize;
@property (nonatomic, readonly) NSArray<GACollectionSample *> *limitingSamples;
@end

NS_ASSUME_NONNULL_END
