#pragma once
#import <Foundation/Foundation.h>
#include "GAGlyphBuffer.h"

@class GAGlyphSelectionRun;

namespace ga::layout {
class Cmap;
void restoreLigatureStructures(Buffer &buffer, NSArray<NSNumber *> *components,
    NSArray<NSNumber *> *owners, NSArray<NSArray<NSNumber *> *> *structures, uint64_t &identity,
    const Cancellation *cancellation = nullptr);
struct TextRun {
    Buffer glyphs;
    Span source;
    Tag script = 0;
    uint8_t level = 0;
};
// Extra source data for browsing. Only spans changed by normalization need
// separate original roots. Shaping and positioning keep using the prepared runs.
struct TextSources {
    std::vector<Cluster> originals;
    std::vector<std::pair<Span, Glyph>> compositions;
    std::vector<Span> unpairedSelectors;
};
std::vector<TextRun> prepareText(NSString *text, const Cmap &cmap,
                                 NSArray<GAGlyphSelectionRun *> *selections = nil,
                                 int baseDirection = -1,
                                 TextSources *sources = nullptr);
} // namespace ga::layout
