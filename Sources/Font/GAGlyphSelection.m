#import "GAGlyphSelection.h"
NSString *const GAGlyphSelectionAttributeName = @"com.zonz.GlyphAtlas.glyphSelection";
NSString *const GAGlyphDisplaySelectionAttributeName = @"com.zonz.GlyphAtlas.glyphDisplaySelection";

#pragma mark - GAGlyphSelection

@implementation GAGlyphSelection

- (instancetype)initWithSourceText:(NSString *)sourceText
                          glyphIDs:(NSArray<NSNumber *> *)glyphIDs
                          ligature:(BOOL)ligature {
    return [self initWithSourceText:sourceText glyphIDs:glyphIDs markComponents:@[]
        markLigatures:@[] ligatureStructures:@[] ligature:ligature];
}
- (instancetype)initWithSourceText:(NSString *)sourceText
                          glyphIDs:(NSArray<NSNumber *> *)glyphIDs
                    markComponents:(NSArray<NSNumber *> *)components
                     markLigatures:(NSArray<NSNumber *> *)ligatures
                ligatureStructures:(NSArray<NSArray<NSNumber *> *> *)structures
                          ligature:(BOOL)ligature {
    self = [super init];
    if (self) {
        _sourceText = [sourceText copy];
        _glyphIDs = [glyphIDs copy];
        _markComponents = [components copy];
        _markLigatures = [ligatures copy];
        _ligatureStructures = [structures copy];
        _ligature = ligature;
    }
    return self;
}

@end

@implementation GAGlyphSelectionRun
@end
@interface GAGlyphQueryIdentity ()
@property (nonatomic, copy) NSArray *components;
@property (nonatomic) NSUInteger contentHash;
@end
@implementation GAGlyphQueryIdentity
- (id)copyWithZone:(NSZone *)zone {
    return self;
}
- (NSUInteger)hash {
    return self.contentHash;
}
- (BOOL)isEqual:(id)object {
    return self == object ||
           ([object isKindOfClass:GAGlyphQueryIdentity.class] &&
            [self.components isEqual:((GAGlyphQueryIdentity *)object).components]);
}
@end
GAGlyphQueryIdentity *GAGlyphQueryKey(NSString *text, NSArray<GAGlyphSelectionRun *> *runs) {
    NSMutableArray *components = [NSMutableArray arrayWithObject:[text copy]];
    NSUInteger hash = text.hash;
    for (GAGlyphSelectionRun *run in runs) {
        [components addObject:@(run.range.location)];
        [components addObject:@(run.range.length)];
        [components addObject:run.selection.glyphIDs];
        hash = (hash * 31) ^ run.range.location;
        hash = (hash * 31) ^ run.range.length;
        hash = (hash * 31) ^ GAGlyphSequenceHash(run.selection.glyphIDs);
        if (run.selection.markComponents.count) {
            [components addObject:run.selection.markComponents];
            [components addObject:run.selection.markLigatures];
            hash = (hash * 31) ^ GAGlyphSequenceHash(run.selection.markComponents);
            hash = (hash * 31) ^ GAGlyphSequenceHash(run.selection.markLigatures);
        }
        if (run.selection.ligatureStructures.count) {
            [components addObject:run.selection.ligatureStructures];
            for (NSArray<NSNumber *> *structure in run.selection.ligatureStructures)
                hash = (hash * 31) ^ GAGlyphSequenceHash(structure);
        }
    }
    GAGlyphQueryIdentity *key = [[GAGlyphQueryIdentity alloc] init];
    key.components = components;
    key.contentHash = hash;
    return key;
}
