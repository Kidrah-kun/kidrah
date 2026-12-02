#include <stddef.h>
#include <stdint.h>

typedef struct KidrahWhisper KidrahWhisper;
KidrahWhisper *kidrah_whisper_open(const char *model);
void kidrah_whisper_close(KidrahWhisper *session);
int kidrah_whisper_decode(KidrahWhisper *session, const uint8_t *pcm, int count,
                         int full_context, char *text, size_t capacity, char *detected);
