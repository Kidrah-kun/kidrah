#include <stddef.h>
#include <stdint.h>

typedef struct KidrahWhisper KidrahWhisper;
KidrahWhisper *kidrah_whisper_open(const char *model, int use_gpu);
void kidrah_whisper_close(KidrahWhisper *session);
int kidrah_whisper_decode(KidrahWhisper *session, const uint8_t *pcm, int count,
                         char *text, size_t capacity);

typedef struct KidrahVoiceGate KidrahVoiceGate;
KidrahVoiceGate *kidrah_voice_gate_open(const char *model);
void kidrah_voice_gate_close(KidrahVoiceGate *gate);
// Returns 1 for speech, 0 for non-speech, or -1 on analysis failure.
int kidrah_voice_gate_accepts(KidrahVoiceGate *gate, const uint8_t *pcm, int count);
