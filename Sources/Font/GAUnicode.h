#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The name assigned to a scalar in the system Unicode database, if present.
FOUNDATION_EXPORT NSString * _Nullable GAUnicodeNameForScalar(uint32_t scalar);

/// The actual characters represented by the scalars.
FOUNDATION_EXPORT NSString *GAStringFromUnicodeScalars(NSArray<NSNumber *> *scalars);

/// Reads a complete scalar, including when the supplied index is its low surrogate.
FOUNDATION_EXPORT NSRange GAUnicodeScalarRangeAtIndex(NSString *text, NSUInteger index, uint32_t *scalar);

/// YES when Unicode's vertical-orientation property (UAX #50) says the scalar
/// is rotated a quarter turn in vertical text (values R and Tr).
FOUNDATION_EXPORT BOOL GAVerticalScalarRotates(uint32_t scalar);

/// Nonprinting characters that affect layout independently of a glyph mapping.
FOUNDATION_EXPORT BOOL GAIsTextLayoutControl(unichar character);

NS_ASSUME_NONNULL_END
