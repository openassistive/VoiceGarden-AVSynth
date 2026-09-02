/* voicegarden_tts.h — C API surface for VoiceGarden-AVSynth speech synthesis.
 * Permissively licensed (MIT / Apache-2.0).
 */

#ifndef VOICEGARDEN_TTS_H
#define VOICEGARDEN_TTS_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Word boundary marker structure matching macOS AVSpeechSynthesisMarker requirements */
typedef struct {
    uint32_t char_offset;
    uint32_t char_length;
    double start_time_seconds;
    double duration_seconds;
} VoiceGardenWordMarker;

/* Synthesis parameters */
typedef struct {
    float rate;    /* Speed multiplier (default 1.0) */
    float pitch;   /* Pitch multiplier (default 1.0) */
    float volume;  /* Volume multiplier (default 1.0) */
} VoiceGardenSynthesisOptions;

typedef struct vg_tts_engine vg_tts_engine_t;

/* Open a neural ONNX TTS model (Piper/VITS) from disk model and config paths.
 * Returns NULL on failure. */
vg_tts_engine_t *vg_tts_engine_open_onnx(const char *model_path, const char *config_path);

/* Free a TTS engine handle. NULL-safe. */
void vg_tts_engine_free(vg_tts_engine_t *engine);

/* Query output audio sample rate in Hz (e.g. 22050 or 24000). Returns -1 on NULL handle. */
int vg_tts_engine_get_sample_rate(const vg_tts_engine_t *engine);

/* Callback for rendered PCM float audio samples (mono, normalized [-1.0, 1.0]). */
typedef void (*vg_tts_audio_callback)(const float *samples, size_t count, void *user_data);

/* Callback for word timing markers as synthesis progresses. */
typedef void (*vg_tts_marker_callback)(const VoiceGardenWordMarker *marker, void *user_data);

/* Synthesize plain text or SSML.
 * Streams PCM float samples through audio_cb and word timing markers through marker_cb.
 * Returns 0 on success, negative integer on failure/panic. */
int vg_tts_synthesize(
    vg_tts_engine_t *engine,
    const char *input,
    int is_ssml,
    const VoiceGardenSynthesisOptions *options,
    vg_tts_audio_callback audio_cb,
    vg_tts_marker_callback marker_cb,
    void *user_data
);

#ifdef __cplusplus
}
#endif

#endif /* VOICEGARDEN_TTS_H */
