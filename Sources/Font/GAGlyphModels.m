#import "GAGlyphModels.h"

NSUInteger GAGlyphSequenceHash(NSArray<NSNumber *> *glyphs) {
    NSUInteger hash = glyphs.count;
    for (NSNumber *glyph in glyphs)
        hash = (hash * 31) ^ glyph.hash;
    return hash;
}

BOOL GAGlyphIdentityFieldsEqual(id<GAGlyphIdentityFields> first, id<GAGlyphIdentityFields> second) {
    if (!first || !second) return NO;
    return [first.glyphIDs isEqualToArray:second.glyphIDs] &&
           [first.markComponents isEqualToArray:second.markComponents] &&
           [first.markLigatures isEqualToArray:second.markLigatures] &&
           [first.ligatureStructures isEqualToArray:second.ligatureStructures];
}

const CGFloat GAFontShapingSize = 200.0;

#pragma mark - GAAllGlyphEntry

@implementation GAAllGlyphEntry
@end

@implementation GAGlyphIdentity
- (instancetype)initWithGlyphIDs:(NSArray<NSNumber *> *)glyphIDs markComponents:(NSArray<NSNumber *> *)components
                  markLigatures:(NSArray<NSNumber *> *)ligatures
             ligatureStructures:(NSArray<NSArray<NSNumber *> *> *)structures {
    if ((self = [super init])) {
        _glyphIDs = [glyphIDs copy];
        _markComponents = [components copy];
        _markLigatures = [ligatures copy];
        _ligatureStructures = [structures copy];
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone {
    return self;
}
- (NSUInteger)hash {
    NSUInteger hash = ((GAGlyphSequenceHash(self.glyphIDs) * 31) ^
                       GAGlyphSequenceHash(self.markComponents)) * 31 ^
                       GAGlyphSequenceHash(self.markLigatures);
    for (NSArray<NSNumber *> *structure in self.ligatureStructures)
        hash = (hash * 31) ^ GAGlyphSequenceHash(structure);
    return hash;
}
- (BOOL)isEqual:(id)object {
    return self == object || ([object isKindOfClass:GAGlyphIdentity.class] &&
        GAGlyphIdentityFieldsEqual(self, object));
}
@end

@implementation GAGlyphResolution
@end

#pragma mark - GAGlyphVariant

static NSString *GAFeatureSourceTag(NSString *source) {
    NSRange separator = [source rangeOfString:@" "];
    return separator.location == NSNotFound ? source : [source substringToIndex:separator.location];
}

@implementation GAGlyphVariant
- (GAGlyphIdentity *)glyphIdentity {
    return [[GAGlyphIdentity alloc] initWithGlyphIDs:self.glyphIDs
                                   markComponents:self.markComponents
                                    markLigatures:self.markLigatures
                               ligatureStructures:self.ligatureStructures];
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _glyphIDs = @[];
        _markComponents = @[];
        _markLigatures = @[];
        _ligatureStructures = @[];
        _positions = @[];
        _featureSources = @[];
        _unicodeScalars = @[];
        _glyphName = @"";
    }
    return self;
}

- (void)addFeatureSources:(NSArray<NSString *> *)sources {
    NSMutableArray<NSString *> *merged = nil;
    for (NSString *source in sources) {
        if (source.length == 0) continue;
        NSString *tag = GAFeatureSourceTag(source);
        BOOL duplicate = NO;
        for (NSString *existing in merged ?: _featureSources) {
            if ([GAFeatureSourceTag(existing) isEqualToString:tag]) {
                duplicate = YES;
                break;
            }
        }
        if (duplicate) continue;
        if (!merged) merged = [_featureSources mutableCopy];
        [merged addObject:source];
    }
    if (merged) _featureSources = [merged copy];
}

- (id)copyWithZone:(NSZone *)zone {
    GAGlyphVariant *copy = [[GAGlyphVariant allocWithZone:zone] init];
    copy.fontBox = self.fontBox;
    copy.glyphIDs = self.glyphIDs;
    copy.markComponents = self.markComponents;
    copy.markLigatures = self.markLigatures;
    copy.ligatureStructures = self.ligatureStructures;
    copy.positions = self.positions;
    copy.sequenceMetrics = self.sequenceMetrics;
    copy->_featureSources = _featureSources;
    copy.base = self.base;
    copy.unicodeScalars = self.unicodeScalars;
    copy.glyphName = self.glyphName;
    copy.ligature = self.ligature;
    copy.temporary = self.temporary;
    copy.fromGlyphSeed = self.fromGlyphSeed;
    copy.sourceTextRange = self.sourceTextRange;
    return copy;
}

@end

#pragma mark - GACharacterGroup

@implementation GACharacterGroup
@end
