// The C ABI of Sennit's on-device Cohere Transcribe runtime.
//
// A thin wrapper over CrispASR's `cohere_v2` backend and its audio decoder.
// It exists so the app links one small library holding only what voice
// messages need, instead of CrispASR's full shared library with its 150
// backends, and so CrispASR's own ggml never meets the copies other plugins
// load: everything but the functions below stays private to this library.
#pragma once

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32)
#define WEFT_ASR_API __declspec(dllexport)
#else
#define WEFT_ASR_API __attribute__((visibility("default")))
#endif

typedef struct weft_asr_model weft_asr_model;

// The pinned CrispASR release this library was built from, such as "0.8.57".
WEFT_ASR_API const char* weft_asr_version(void);

// Loads a Cohere Transcribe 2 GGUF. NULL when the file cannot be read or is
// not a Cohere Transcribe 2 model. use_gpu selects Metal or Vulkan where the
// build has them; the CPU is used otherwise.
WEFT_ASR_API weft_asr_model* weft_asr_open(const char* model_path, int n_threads, int use_gpu);

WEFT_ASR_API void weft_asr_close(weft_asr_model* model);

// 1 when the model transcribes the ISO-639-1 language code, 0 otherwise.
WEFT_ASR_API int weft_asr_supports_language(weft_asr_model* model, const char* language);

// Decodes an audio file (Ogg/Opus, WAV, MP3, FLAC, AAC/M4A where the platform
// decodes it) and transcribes it. language is an ISO-639-1 code, or NULL or
// "auto" to detect it; clean drops fillers and false starts. Returns the
// UTF-8 transcript, to be released with weft_asr_free_string, or NULL with a
// reason written to error.
WEFT_ASR_API char* weft_asr_transcribe_file(weft_asr_model* model, const char* audio_path, const char* language,
                                            int clean, char* error, int error_capacity);

WEFT_ASR_API void weft_asr_free_string(char* text);

#ifdef __cplusplus
}
#endif
