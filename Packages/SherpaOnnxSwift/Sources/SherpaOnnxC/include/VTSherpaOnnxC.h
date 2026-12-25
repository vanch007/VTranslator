#ifndef VT_SHERPA_ONNX_C_SHIM_H
#define VT_SHERPA_ONNX_C_SHIM_H

#include "sherpa-onnx/c-api/c-api.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct VTSherpaGeneratedAudio {
  float *samples;
  int32_t sample_count;
  int32_t sample_rate;
  const char *error_message;
} VTSherpaGeneratedAudio;

typedef struct VTSherpaOfflineTts VTSherpaOfflineTts;

VTSherpaOfflineTts *VTSherpaCreateVits(
    const char *model_path,
    const char *tokens_path,
    float length_scale,
    int32_t num_threads);

void VTSherpaFreeOfflineTts(VTSherpaOfflineTts *tts);

VTSherpaGeneratedAudio VTSherpaGenerateWithSession(
    VTSherpaOfflineTts *tts,
    const char *text);

VTSherpaGeneratedAudio VTSherpaGeneratePiper(
    const char *model_path,
    const char *tokens_path,
    const char *data_dir_path,
    const char *lexicon_path,
    const char *rule_fsts,
    const char *text,
    float length_scale,
    int32_t num_threads);

VTSherpaGeneratedAudio VTSherpaGenerateVits(
    const char *model_path,
    const char *tokens_path,
    const char *text,
    float length_scale,
    int32_t num_threads);

void VTSherpaFreeGeneratedAudio(VTSherpaGeneratedAudio audio);

#ifdef __cplusplus
}
#endif

#endif
