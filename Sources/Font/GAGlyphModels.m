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

#pragma mark - GAGlyphIdentity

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
    if (sources.count < 2) {
        NSString *source = sources.firstObject;
        if (!source.length) return;
        if (!_featureSources.count) {
            _featureSources = [sources copy];
            return;
        }
        // Glyph information adds just one feature at a time.
        NSString *tag = GAFeatureSourceTag(source);
        for (NSString *existing in _featureSources)
            if ([GAFeatureSourceTag(existing) isEqualToString:tag]) return;
        _featureSources = [_featureSources arrayByAddingObject:source];
        return;
    }
    NSMutableSet<NSString *> *tags = [NSMutableSet setWithCapacity:_featureSources.count + sources.count];
    for (NSString *source in _featureSources) [tags addObject:GAFeatureSourceTag(source)];
    NSMutableArray<NSString *> *merged;
    for (NSString *source in sources) {
        if (!source.length) continue;
        NSString *tag = GAFeatureSourceTag(source);
        if ([tags containsObject:tag]) continue;
        [tags addObject:tag];
        if (!merged) merged = [_featureSources mutableCopy];
        [merged addObject:source];
    }
    if (merged) _featureSources = [merged copy];
}

- (id)copyWithZone:(NSZone *)zone {
    GAGlyphVariant *copy = [[GAGlyphVariant allocWithZone:zone] init];
    // The array and string properties already hold immutable copies.
    copy->_fontBox = _fontBox;
    copy->_glyphIDs = _glyphIDs;
    copy->_markComponents = _markComponents;
    copy->_markLigatures = _markLigatures;
    copy->_ligatureStructures = _ligatureStructures;
    copy->_positions = _positions;
    copy->_sequenceMetrics = _sequenceMetrics;
    copy->_positioningText = _positioningText;
    copy->_featureSources = _featureSources;
    copy->_base = _base;
    copy->_unicodeScalars = _unicodeScalars;
    copy->_glyphName = _glyphName;
    copy->_ligature = _ligature;
    copy->_temporary = _temporary;
    copy->_fromGlyphSeed = _fromGlyphSeed;
    copy->_sourceTextRange = _sourceTextRange;
    return copy;
}

@end

#pragma mark - GACharacterGroup

@implementation GACharacterGroup
@end
