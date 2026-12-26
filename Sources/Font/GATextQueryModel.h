#import <Foundation/Foundation.h>

@class GACharacterGroup, GAFontDocument, GAGlyphSelectionRun;

NS_ASSUME_NONNULL_BEGIN

#pragma mark - Query state

/// One complete query and its display projection. No per-character jobs,
/// substring queue, or second cache of text results.
@interface GATextQueryModel : NSObject
@property(nonatomic, copy, readonly) NSArray<GACharacterGroup *> *groups;
- (instancetype)initWithFontDocument:(GAFontDocument *)document NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
- (BOOL)analyzeText:(NSString *)text
         selections:(NSArray<GAGlyphSelectionRun *> *)selections
          cancelled:(BOOL (^_Nullable)(void))cancelled;
/// Rebinds metrics without querying substitution rules again.
- (BOOL)updateFontDocument:(GAFontDocument *)document
                cancelled:(BOOL (^_Nullable)(void))cancelled;
@end

#pragma mark - Display groups

/// Build sidebar rows from current scan data and literal selections. This data
/// path is independent of windows and never excludes a result for crossing a seed.
/// Each scanned combination carries positions for its source span in text.
FOUNDATION_EXPORT NSArray<GACharacterGroup *> * _Nullable
GABuildDisplayGroups(NSArray<GACharacterGroup *> *groups, NSString *text,
                     NSArray<GAGlyphSelectionRun *> *selections, GAFontDocument *document,
                     BOOL (^_Nullable cancelled)(void));

#pragma mark - Preview projection

typedef NS_ENUM(NSUInteger, GAMultiGlyphOrigin) {
    GAMultiGlyphNative,   // TextKit shapes the original text.
    GAMultiGlyphLiteral,  // A chosen replacement, also used by the query.
    GAMultiGlyphExplicit  // A display-only choice of the original glyph.
};

/// Only the fields that affect native layout or identify a display choice.
@interface GAMultiGlyphSource : NSObject
@property(nonatomic, readonly) NSRange range;
@property(nonatomic, copy, readonly) NSString *text;
@property(nonatomic, copy, readonly, nullable) NSArray<NSNumber *> *glyphIDs;
@property(nonatomic, readonly) GAMultiGlyphOrigin origin;
- (instancetype)init NS_UNAVAILABLE;
@end

/// A complete sidebar and native preview of one query.
@interface GAScanDisplaySnapshot : NSObject
@property(nonatomic, strong, readonly) NSArray<GACharacterGroup *> *display;
@property(nonatomic, copy, readonly) NSString *text;
@property(nonatomic, copy, readonly) NSArray<GAGlyphSelectionRun *> *selections;
@property(nonatomic, copy, readonly) NSArray<GAMultiGlyphSource *> *multiSources;

- (nullable instancetype)initWithText:(NSString *)text display:(NSArray<GACharacterGroup *> *)display
                          selections:(NSArray<GAGlyphSelectionRun *> *)selections
                   displaySelections:(NSArray<GAGlyphSelectionRun *> *)displaySelections
                           cancelled:(BOOL (^_Nullable)(void))cancelled NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

NS_ASSUME_NONNULL_END
