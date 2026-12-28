#ifndef VOICEGARDEN_NATIVE_H
#define VOICEGARDEN_NATIVE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct tts_ctx tts_ctx;
typedef void (*VoiceGardenInstallProgress)(double fraction, const char *stage, void *context);
typedef bool (*VoiceGardenInstallCancelled)(void *context);

// Public rust-tts-wrapper ABI, pinned in Native/Cargo.toml.
tts_ctx *tts_create(const char *engine_id, const char *credentials_json);
void tts_destroy(tts_ctx *ctx);
int32_t tts_check_credentials(tts_ctx *ctx);
char *tts_get_last_error_detail_json(tts_ctx *ctx);
void tts_free_string(char *text);
char *tts_get_engine_setups_json(void);
char *tts_models_json(const char *engine_id);
char *tts_installed_voice_catalog_json(void);
bool tts_model_install(const char *engine_id, const char *model_id,
                       VoiceGardenInstallProgress progress, VoiceGardenInstallCancelled cancelled,
                       void *context);
bool tts_model_uninstall(const char *engine_id, const char *model_id);

// AVSynth adapter for the Rust-only APIs.
typedef struct vg_engine vg_engine;
typedef void (*VoiceGardenAudio)(const uint8_t *data, size_t count, uint32_t pcm_sample_rate, void *context);
typedef void (*VoiceGardenBoundary)(const char *word, float start, float end, void *context);

void vg_free_json(char *json);
char *vg_provider_speech_plan(const char *text);
char *vg_engine_create(const char *engine, const char *credentials, vg_engine **out);
void vg_engine_free(vg_engine *engine);
void vg_engine_stop(const vg_engine *engine);
/* True when the engine delivers audio in chunks while it synthesizes a request at
   this rate and pitch. */
bool vg_engine_streams(const vg_engine *engine, float rate, float pitch);
char *vg_engine_voices(const vg_engine *engine);
/* Synthesizes `text`. `audio` receives PCM16 at the engine's rate, or one WAV with a
   zero rate. `boundary` receives word timings when the engine reports them. An engine
   that streams hands audio over while it works; `vg_engine_streams` says which do. */
char *vg_engine_synthesize(const vg_engine *engine, const char *text, const char *voice,
                           float rate, float pitch, float volume, VoiceGardenAudio audio,
                           VoiceGardenBoundary boundary, void *context);
void vg_estimate_boundaries(const char *text, float duration, VoiceGardenBoundary boundary, void *context);
char *vg_model_details(void);
char *vg_qwen_model(void);
char *vg_qwen_install(VoiceGardenInstallProgress progress, VoiceGardenInstallCancelled cancel, void *context);
char *vg_qwen_uninstall(void);
char *vg_cloning_engines(void);
char *vg_clone_languages(const char *engine);
char *vg_clone(const char *request);

#ifdef __cplusplus
}
#endif

#endif
