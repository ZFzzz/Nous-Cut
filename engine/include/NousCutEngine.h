#ifndef NOUS_CUT_ENGINE_H
#define NOUS_CUT_ENGINE_H
#include <stdint.h>

// UTF-8 input strings are borrowed for the duration of the call. Returned
// strings belong to Rust and must be released with nous_engine_string_free.
// All calls may block and must run off the iOS main thread.
uint64_t nous_engine_open(const char *storage_directory);
char *nous_engine_call(uint64_t handle, const char *request_json);
char *nous_engine_events(uint64_t handle);
char *nous_engine_schema(void);
typedef int32_t (*nous_voice_cancelled)(const void *context);
typedef int32_t (*nous_system_voice)(const char *text, const char *wav_path, float speed,
                                     nous_voice_cancelled cancelled, const void *context);
void nous_engine_set_system_voice(nous_system_voice callback);
void nous_engine_close(uint64_t handle);
void nous_engine_string_free(char *string);

// MI-GAN uses white = repair in this ABI. RGBA buffers contain width*height*4
// bytes and mask width*height bytes. Output preserves unselected pixels.
uint64_t nous_inpaint_open(const char *model_path);
char *nous_inpaint_rgba(uint64_t handle, const uint8_t *rgba,
                       const uint8_t *mask, uint32_t width, uint32_t height,
                       uint8_t *output);
void nous_inpaint_close(uint64_t handle);
#endif
