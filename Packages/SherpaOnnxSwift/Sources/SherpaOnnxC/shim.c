#include "VTSherpaOnnxC.h"

#include <stdlib.h>
#include <string.h>

static const char *vt_non_empty_or_null(const char *value) {
  return value && value[0] ? value : NULL;
}

static VTSherpaGeneratedAudio vt_error(const char *message) {
  VTSherpaGeneratedAudio result;
  result.samples = NULL;
  result.sample_count = 0;
  result.sample_rate = 0;
  result.error_message = message ? strdup(message) : strdup("Piper TTS failed.");
  return result;
}

struct VTSherpaOfflineTts {
  const SherpaOnnxOfflineTts *inner;
};

static void vt_configure_vits(
    SherpaOnnxOfflineTtsConfig *config,
    const char *model_path,
    const char *tokens_path,
    const char *data_dir_path,
    const char *lexicon_path,
    const char *rule_fsts,
    float length_scale,
    int32_t num_threads) {
  memset(config, 0, sizeof(*config));
  config->model.vits.model = model_path;
  config->model.vits.tokens = tokens_path;
  config->model.vits.data_dir = vt_non_empty_or_null(data_dir_path);
  config->model.vits.lexicon = vt_non_empty_or_null(lexicon_path);
  config->model.vits.noise_scale = 0.667f;
  config->model.vits.noise_scale_w = 0.8f;
  config->model.vits.length_scale = length_scale > 0 ? length_scale : 1.0f;
  config->model.num_threads = num_threads > 0 ? num_threads : 1;
  config->model.debug = 0;
  config->model.provider = "cpu";
  config->rule_fsts = vt_non_empty_or_null(rule_fsts);
  config->max_num_sentences = 1;
  config->silence_scale = 0.2f;
}

static VTSherpaGeneratedAudio vt_generate_with_tts(
    const SherpaOnnxOfflineTts *tts,
    const char *text) {
  if (!tts || !text || !text[0]) {
    return vt_error("Sherpa VITS TTS is missing a session or text.");
  }

  const SherpaOnnxGeneratedAudio *generated =
      SherpaOnnxOfflineTtsGenerate(tts, text, 0, 1.0f);
  if (!generated || !generated->samples || generated->n <= 0) {
    if (generated) {
      SherpaOnnxDestroyOfflineTtsGeneratedAudio(generated);
    }
    return vt_error("Sherpa VITS TTS generated no audio.");
  }

  size_t byte_count = (size_t)generated->n * sizeof(float);
  float *samples = (float *)malloc(byte_count);
  if (!samples) {
    SherpaOnnxDestroyOfflineTtsGeneratedAudio(generated);
    return vt_error("Sherpa VITS TTS could not allocate the generated audio buffer.");
  }
  memcpy(samples, generated->samples, byte_count);

  VTSherpaGeneratedAudio result;
  result.samples = samples;
  result.sample_count = generated->n;
  result.sample_rate = generated->sample_rate;
  result.error_message = NULL;

  SherpaOnnxDestroyOfflineTtsGeneratedAudio(generated);
  return result;
}

VTSherpaOfflineTts *VTSherpaCreateVits(
    const char *model_path,
    const char *tokens_path,
    float length_scale,
    int32_t num_threads) {
  if (!model_path || !model_path[0] || !tokens_path || !tokens_path[0]) {
    return NULL;
  }

  SherpaOnnxOfflineTtsConfig config;
  vt_configure_vits(&config, model_path, tokens_path, NULL, NULL, NULL,
                    length_scale, num_threads);

  const SherpaOnnxOfflineTts *inner = SherpaOnnxCreateOfflineTts(&config);
  if (!inner) {
    return NULL;
  }

  VTSherpaOfflineTts *wrapper =
      (VTSherpaOfflineTts *)malloc(sizeof(VTSherpaOfflineTts));
  if (!wrapper) {
    SherpaOnnxDestroyOfflineTts(inner);
    return NULL;
  }
  wrapper->inner = inner;
  return wrapper;
}

void VTSherpaFreeOfflineTts(VTSherpaOfflineTts *tts) {
  if (!tts) {
    return;
  }
  if (tts->inner) {
    SherpaOnnxDestroyOfflineTts(tts->inner);
  }
  free(tts);
}

VTSherpaGeneratedAudio VTSherpaGenerateWithSession(
    VTSherpaOfflineTts *tts,
    const char *text) {
  return vt_generate_with_tts(tts ? tts->inner : NULL, text);
}

static VTSherpaGeneratedAudio vt_generate_vits(
    const char *model_path,
    const char *tokens_path,
    const char *data_dir_path,
    const char *lexicon_path,
    const char *rule_fsts,
    const char *text,
    float length_scale,
    int32_t num_threads) {
  if (!model_path || !model_path[0] || !tokens_path || !tokens_path[0] ||
      !text || !text[0]) {
    return vt_error("Sherpa VITS TTS is missing a model, tokens, or text.");
  }

  SherpaOnnxOfflineTtsConfig config;
  vt_configure_vits(&config, model_path, tokens_path, data_dir_path,
                    lexicon_path, rule_fsts, length_scale, num_threads);

  const SherpaOnnxOfflineTts *tts = SherpaOnnxCreateOfflineTts(&config);
  if (!tts) {
    return vt_error("Sherpa VITS TTS could not create the OfflineTts instance.");
  }

  VTSherpaGeneratedAudio result = vt_generate_with_tts(tts, text);
  SherpaOnnxDestroyOfflineTts(tts);
  return result;
}

VTSherpaGeneratedAudio VTSherpaGeneratePiper(
    const char *model_path,
    const char *tokens_path,
    const char *data_dir_path,
    const char *lexicon_path,
    const char *rule_fsts,
    const char *text,
    float length_scale,
    int32_t num_threads) {
  return vt_generate_vits(model_path, tokens_path, data_dir_path, lexicon_path,
                          rule_fsts, text, length_scale, num_threads);
}

VTSherpaGeneratedAudio VTSherpaGenerateVits(
    const char *model_path,
    const char *tokens_path,
    const char *text,
    float length_scale,
    int32_t num_threads) {
  return vt_generate_vits(model_path, tokens_path, NULL, NULL, NULL, text,
                          length_scale, num_threads);
}

void VTSherpaFreeGeneratedAudio(VTSherpaGeneratedAudio audio) {
  if (audio.samples) {
    free(audio.samples);
  }
  if (audio.error_message) {
    free((void *)audio.error_message);
  }
}
