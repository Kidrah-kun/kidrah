#include "WhisperBridge.h"
#include "whisper.h"
#include "ggml-backend.h"
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

struct KidrahWhisper {
    void *library;
    struct whisper_context *context;
    __typeof__(&whisper_free) release;
    __typeof__(&whisper_full_default_params) defaults;
    __typeof__(&whisper_full) transcribe;
    __typeof__(&whisper_full_n_segments) segments;
    __typeof__(&whisper_full_get_segment_text) segment_text;
    __typeof__(&whisper_full_lang_id) language;
    __typeof__(&whisper_lang_str) language_code;
};

KidrahWhisper *kidrah_whisper_open(const char *model) {
    KidrahWhisper *session = calloc(1, sizeof(*session));
    if (!session) return NULL;
    session->library = dlopen(KIDRAH_WHISPER_LIBRARY, RTLD_NOW | RTLD_LOCAL);
    if (!session->library) goto unavailable;
    __typeof__(&whisper_context_default_params) defaults = dlsym(session->library, "whisper_context_default_params");
    __typeof__(&whisper_init_from_file_with_params) initialize = dlsym(session->library, "whisper_init_from_file_with_params");
    __typeof__(&ggml_backend_load_all) load_backends = dlsym(session->library, "ggml_backend_load_all");
    __typeof__(&ggml_backend_dev_by_type) device = dlsym(session->library, "ggml_backend_dev_by_type");
    session->release = dlsym(session->library, "whisper_free");
    session->defaults = dlsym(session->library, "whisper_full_default_params");
    session->transcribe = dlsym(session->library, "whisper_full");
    session->segments = dlsym(session->library, "whisper_full_n_segments");
    session->segment_text = dlsym(session->library, "whisper_full_get_segment_text");
    session->language = dlsym(session->library, "whisper_full_lang_id");
    session->language_code = dlsym(session->library, "whisper_lang_str");
    if (!defaults || !initialize || !load_backends || !device || !session->release || !session->defaults ||
        !session->transcribe || !session->segments || !session->segment_text ||
        !session->language || !session->language_code) goto unavailable;

    load_backends();
    if (!device(GGML_BACKEND_DEVICE_TYPE_CPU)) goto unavailable;
    session->context = initialize(model, defaults());
    if (session->context) return session;
unavailable:
    kidrah_whisper_close(session);
    return NULL;
}

void kidrah_whisper_close(KidrahWhisper *session) {
    if (session->context) session->release(session->context);
    if (session->library) dlclose(session->library);
    free(session);
}

static bool deadline_passed(void *deadline) {
    return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) > *(uint64_t *)deadline;
}

int kidrah_whisper_decode(KidrahWhisper *session, const uint8_t *pcm, int count,
                         int full_context, char *text, size_t capacity, char *detected) {
    float *samples = malloc((size_t)count * sizeof(*samples));
    if (!samples) return -1;
    for (int i = 0; i < count; i++) {
        const uint16_t value = pcm[2 * i] | ((uint16_t)pcm[2 * i + 1] << 8);
        samples[i] = (int16_t)value / 32768.0f;
    }
    struct whisper_full_params params = session->defaults(WHISPER_SAMPLING_GREEDY);
    params.language = "auto";
    params.initial_prompt = "K, Hey K, Kidrah, हे के, किडराह।";
    params.no_context = true;
    params.no_timestamps = true;
    params.print_progress = false;
    params.print_realtime = false;
    params.print_timestamps = false;
    params.greedy.best_of = 1;
    params.temperature_inc = 0;
    // Give multilingual turns ample context while avoiding a full 30-second
    // encoder window for short microphone clips.
    if (!full_context && count < 8 * WHISPER_SAMPLE_RATE) params.audio_ctx = 768;
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) + 8000000000ULL;
    params.abort_callback = deadline_passed;
    params.abort_callback_user_data = &deadline;
    int result = session->transcribe(session->context, params, samples, count);
    free(samples);
    if (result) return result;

    const char *code = session->language_code(session->language(session->context));
    snprintf(detected, 8, "%s", code ? code : "");
    size_t length = 0;
    text[0] = '\0';
    int segments = session->segments(session->context);
    for (int i = 0; i < segments; i++) {
        const char *segment = session->segment_text(session->context, i);
        size_t size = strlen(segment);
        if (size >= capacity - length) return -1;
        memcpy(text + length, segment, size + 1);
        length += size;
    }
    return 0;
}
