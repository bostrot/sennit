// See weft_crispasr.h.
#include "weft_crispasr.h"

#include "cohere_v2.h"
#include "ggml.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>

extern "C" int crispasr_audio_load_at_rate(const char* path, int target_rate, float** out_pcm, int* out_samples,
                                           int* out_sample_rate);
extern "C" void crispasr_audio_free(float* pcm);

#ifndef WEFT_CRISPASR_VERSION
#define WEFT_CRISPASR_VERSION "unknown"
#endif

struct weft_asr_model {
    cohere_v2_context* ctx;
};

static void set_error(char* error, int capacity, const char* message) {
    if (error && capacity > 0) {
        std::snprintf(error, static_cast<size_t>(capacity), "%s", message);
    }
}

extern "C" {

const char* weft_asr_version(void) {
    return WEFT_CRISPASR_VERSION;
}

// ggml and the loader report to stderr by default; in an app that is noise
// in the system log on every voice message. Failures still reach the caller.
static void quiet_log(enum ggml_log_level, const char*, void*) {}

weft_asr_model* weft_asr_open(const char* model_path, int n_threads, int use_gpu) {
    if (!model_path) return nullptr;
    ggml_log_set(quiet_log, nullptr);
    cohere_v2_context_params params = cohere_v2_context_default_params();
    if (n_threads > 0) params.n_threads = n_threads;
    params.use_gpu = use_gpu != 0;
    params.verbosity = 0;
    params.word_timestamps = false;
    cohere_v2_context* ctx = cohere_v2_init_from_file(model_path, params);
    if (!ctx) return nullptr;
    auto* model = static_cast<weft_asr_model*>(std::malloc(sizeof(weft_asr_model)));
    if (!model) {
        cohere_v2_free(ctx);
        return nullptr;
    }
    model->ctx = ctx;
    return model;
}

void weft_asr_close(weft_asr_model* model) {
    if (!model) return;
    cohere_v2_free(model->ctx);
    std::free(model);
}

int weft_asr_supports_language(weft_asr_model* model, const char* language) {
    if (!model || !language) return 0;
    return cohere_v2_is_supported_language(model->ctx, language) ? 1 : 0;
}

char* weft_asr_transcribe_file(weft_asr_model* model, const char* audio_path, const char* language, int clean,
                               char* error, int error_capacity) {
    if (!model || !audio_path) {
        set_error(error, error_capacity, "no model or no audio");
        return nullptr;
    }
    float* pcm = nullptr;
    int n_samples = 0;
    int sample_rate = 0;
    if (crispasr_audio_load_at_rate(audio_path, 16000, &pcm, &n_samples, &sample_rate) != 0 || !pcm ||
        n_samples <= 0) {
        if (pcm) crispasr_audio_free(pcm);
        set_error(error, error_capacity, "the audio could not be decoded");
        return nullptr;
    }
    const char* lang = (language && *language && std::strcmp(language, "auto") != 0) ? language : nullptr;
    cohere_v2_result* result =
        cohere_v2_transcribe_with_timestamps(model->ctx, pcm, n_samples, lang, clean ? "clean" : "verbatim", false);
    crispasr_audio_free(pcm);
    if (!result || !result->text) {
        if (result) cohere_v2_result_free(result);
        set_error(error, error_capacity, "the model returned no transcript");
        return nullptr;
    }
    const size_t length = std::strlen(result->text);
    char* text = static_cast<char*>(std::malloc(length + 1));
    if (text) std::memcpy(text, result->text, length + 1);
    cohere_v2_result_free(result);
    if (!text) set_error(error, error_capacity, "out of memory");
    return text;
}

void weft_asr_free_string(char* text) {
    std::free(text);
}

}  // extern "C"
