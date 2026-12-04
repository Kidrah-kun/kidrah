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
    uint64_t decode_budget_ns;
    struct whisper_context *context;
    __typeof__(&whisper_free) release;
    __typeof__(&whisper_full_default_params) defaults;
    __typeof__(&whisper_full) transcribe;
    __typeof__(&whisper_full_n_segments) segments;
    __typeof__(&whisper_full_get_segment_text) segment_text;
};

KidrahWhisper *kidrah_whisper_open(const char *model, int use_gpu) {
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
    if (!defaults || !initialize || !load_backends || !device || !session->release || !session->defaults ||
        !session->transcribe || !session->segments || !session->segment_text) goto unavailable;

    load_backends();
    if (!device(GGML_BACKEND_DEVICE_TYPE_CPU)) goto unavailable;
    struct whisper_context_params params = defaults();
    params.use_gpu = use_gpu != 0;
    session->decode_budget_ns = (use_gpu ? 4ULL : 8ULL) * 1000000000ULL;
    session->context = initialize(model, params);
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

static float *normalize_pcm(const uint8_t *pcm, int count) {
    if (count <= 0) return NULL;
    float *samples = malloc((size_t)count * sizeof(*samples));
    if (!samples) return NULL;
    for (int i = 0; i < count; i++) {
        const uint16_t value = pcm[2 * i] | ((uint16_t)pcm[2 * i + 1] << 8);
        samples[i] = (int16_t)value / 32768.0f;
    }
    return samples;
}

int kidrah_whisper_decode(KidrahWhisper *session, const uint8_t *pcm, int count,
                         char *text, size_t capacity) {
    float *samples = normalize_pcm(pcm, count);
    if (!samples) return -1;
    struct whisper_full_params params = session->defaults(WHISPER_SAMPLING_GREEDY);
    params.language = "en";
    params.initial_prompt = "Kidrah, Kay, Chrome, Finder, Notes, TextEdit, Spotify, YouTube, Apple Music. Play the song by the artist.";
    params.no_context = true;
    params.no_timestamps = true;
    params.print_progress = false;
    params.print_realtime = false;
    params.print_timestamps = false;
    params.greedy.best_of = 1;
    params.temperature_inc = 0;
    // Whisper's encoder steps are 20 ms. Leave roughly half a second of
    // right context and keep at least 5.12 seconds to avoid short-clip repetition.
    const int frames = (count + 319) / 320;
    const int context = ((frames + 24 + 31) / 32) * 32;
    const int minimum = count >= 40000 ? 384 : 256;
    params.audio_ctx = context < minimum ? minimum : (context > 1500 ? 1500 : context);
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) + session->decode_budget_ns;
    params.abort_callback = deadline_passed;
    params.abort_callback_user_data = &deadline;
    int result = session->transcribe(session->context, params, samples, count);
    free(samples);
    if (result) return result;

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


struct KidrahVoiceGate {
    void *library;
    struct whisper_vad_context *context;
    __typeof__(&whisper_vad_free) release;
    __typeof__(&whisper_vad_detect_speech) detect;
    __typeof__(&whisper_vad_n_probs) count;
    __typeof__(&whisper_vad_probs) probabilities;
};

KidrahVoiceGate *kidrah_voice_gate_open(const char *model) {
    KidrahVoiceGate *gate = calloc(1, sizeof(*gate));
    if (!gate) return NULL;
    gate->library = dlopen(KIDRAH_WHISPER_LIBRARY, RTLD_NOW | RTLD_LOCAL);
    if (!gate->library) goto unavailable;
    __typeof__(&whisper_vad_default_context_params) defaults = dlsym(gate->library, "whisper_vad_default_context_params");
    __typeof__(&whisper_vad_init_from_file_with_params) initialize = dlsym(gate->library, "whisper_vad_init_from_file_with_params");
    __typeof__(&ggml_backend_load_all) load_backends = dlsym(gate->library, "ggml_backend_load_all");
    gate->release = dlsym(gate->library, "whisper_vad_free");
    gate->detect = dlsym(gate->library, "whisper_vad_detect_speech");
    gate->count = dlsym(gate->library, "whisper_vad_n_probs");
    gate->probabilities = dlsym(gate->library, "whisper_vad_probs");
    if (!defaults || !initialize || !load_backends || !gate->release || !gate->detect ||
        !gate->count || !gate->probabilities) goto unavailable;

    load_backends();
    struct whisper_vad_context_params params = defaults();
    params.use_gpu = false;
    params.n_threads = 1;
    gate->context = initialize(model, params);
    if (gate->context) return gate;

unavailable:
    kidrah_voice_gate_close(gate);
    return NULL;
}

void kidrah_voice_gate_close(KidrahVoiceGate *gate) {
    if (gate->context) gate->release(gate->context);
    if (gate->library) dlclose(gate->library);
    free(gate);
}

int kidrah_voice_gate_accepts(KidrahVoiceGate *gate, const uint8_t *pcm, int count) {
    float *samples = normalize_pcm(pcm, count);
    if (!samples) return -1;
    bool detected = gate->detect(gate->context, samples, count);
    free(samples);
    if (!detected) return -1;
    const float *probabilities = gate->probabilities(gate->context);
    int frames = gate->count(gate->context);
    if (!probabilities || frames <= 0) return -1;
    // Two 32 ms frames allow brief wake names but reject isolated peaks.
    int consecutive = 0;
    for (int i = 0; i < frames; ++i) {
        consecutive = probabilities[i] >= 0.35f ? consecutive + 1 : 0;
        if (consecutive >= 2) return 1;
    }
    return 0;
}
