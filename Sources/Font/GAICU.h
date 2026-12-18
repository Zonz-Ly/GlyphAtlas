// Use the system ICU data without requiring external headers.
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif
int32_t u_charName(int32_t code, int32_t nameChoice, char *buffer,
                   int32_t bufferLength, int32_t *errorCode);
int32_t u_getPropertyEnum(const char *alias);
int32_t u_getPropertyValueEnum(int32_t property, const char *alias);
int32_t u_getIntPropertyValue(int32_t code, int32_t property);
uint8_t u_getCombiningClass(int32_t code);
int32_t uscript_getScript(int32_t code, int32_t *errorCode);
const char *uscript_getShortName(int32_t script);
void *ubidi_openSized(int32_t maxLength, int32_t maxRunCount, int32_t *errorCode);
void ubidi_setPara(void *bidi, const uint16_t *text, int32_t length, uint8_t paraLevel,
                   const uint8_t *embeddingLevels, int32_t *errorCode);
uint8_t ubidi_getLevelAt(const void *bidi, int32_t charIndex);
void ubidi_close(void *bidi);
#ifdef __cplusplus
}
#endif
