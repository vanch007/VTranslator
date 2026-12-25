#ifndef VT_PIPER_NATIVE_C_H_
#define VT_PIPER_NATIVE_C_H_

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct VTPiperNativeSynthesizer VTPiperNativeSynthesizer;

typedef struct VTPiperNativeAudioChunk {
  const float *samples;
  size_t sample_count;
  int32_t sample_rate;
  bool is_last;
  char *error_message;
} VTPiperNativeAudioChunk;

VTPiperNativeSynthesizer *VTPiperNativeCreate(const char *model_path,
                                              const char *config_path,
                                              const char *espeak_data_path);

void VTPiperNativeFree(VTPiperNativeSynthesizer *synth);

int32_t VTPiperNativeStart(VTPiperNativeSynthesizer *synth, const char *text,
                           float length_scale);

VTPiperNativeAudioChunk VTPiperNativeNext(VTPiperNativeSynthesizer *synth);

void VTPiperNativeFreeChunk(VTPiperNativeAudioChunk chunk);

const char *VTPiperNativeLastError(void);

#ifdef __cplusplus
}
#endif

#endif
