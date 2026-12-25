#include "VTPiperNativeC.h"
#include "piper.h"

#include <exception>
#include <mutex>
#include <string>
#include <stdlib.h>
#include <string.h>

struct VTPiperNativeSynthesizer {
  piper_synthesizer *inner;
};

static std::mutex g_piper_mutex;
static thread_local std::string g_last_error;

static void vt_set_error(const std::string &message) {
  g_last_error = message;
}

static VTPiperNativeAudioChunk vt_error_chunk(const std::string &message) {
  vt_set_error(message);
  VTPiperNativeAudioChunk chunk;
  chunk.samples = nullptr;
  chunk.sample_count = 0;
  chunk.sample_rate = 0;
  chunk.is_last = true;
  chunk.error_message = strdup(message.c_str());
  return chunk;
}

VTPiperNativeSynthesizer *VTPiperNativeCreate(const char *model_path,
                                              const char *config_path,
                                              const char *espeak_data_path) {
  if (!model_path || !config_path) {
    vt_set_error("Piper native runtime is missing model or config path.");
    return nullptr;
  }

  try {
    std::lock_guard<std::mutex> lock(g_piper_mutex);
    piper_synthesizer *inner =
        piper_create(model_path, config_path, espeak_data_path);
    if (!inner) {
      vt_set_error("Piper native runtime could not create synthesizer.");
      return nullptr;
    }

    auto *wrapper = static_cast<VTPiperNativeSynthesizer *>(
        malloc(sizeof(VTPiperNativeSynthesizer)));
    if (!wrapper) {
      piper_free(inner);
      vt_set_error("Piper native runtime could not allocate synthesizer.");
      return nullptr;
    }

    wrapper->inner = inner;
    g_last_error.clear();
    return wrapper;
  } catch (const std::exception &error) {
    vt_set_error(error.what());
    return nullptr;
  } catch (...) {
    vt_set_error("Piper native runtime failed with an unknown error.");
    return nullptr;
  }
}

void VTPiperNativeFree(VTPiperNativeSynthesizer *synth) {
  if (!synth) {
    return;
  }

  try {
    std::lock_guard<std::mutex> lock(g_piper_mutex);
    piper_free(synth->inner);
  } catch (...) {
    // Destructors must not throw across the C boundary.
  }
  free(synth);
}

int32_t VTPiperNativeStart(VTPiperNativeSynthesizer *synth, const char *text,
                           float length_scale) {
  if (!synth || !synth->inner || !text) {
    vt_set_error("Piper native runtime received an empty synthesizer or text.");
    return -1;
  }

  try {
    std::lock_guard<std::mutex> lock(g_piper_mutex);
    piper_synthesize_options options =
        piper_default_synthesize_options(synth->inner);
    if (length_scale > 0.1f && length_scale < 4.0f) {
      options.length_scale = length_scale;
    }
    int result = piper_synthesize_start(synth->inner, text, &options);
    if (result != PIPER_OK) {
      const char *native_error = piper_last_error(synth->inner);
      vt_set_error(native_error && native_error[0]
                       ? native_error
                       : "Piper native runtime could not start synthesis.");
    } else {
      g_last_error.clear();
    }
    return result;
  } catch (const std::exception &error) {
    vt_set_error(error.what());
    return -1;
  } catch (...) {
    vt_set_error("Piper native runtime failed to start synthesis.");
    return -1;
  }
}

VTPiperNativeAudioChunk VTPiperNativeNext(VTPiperNativeSynthesizer *synth) {
  if (!synth || !synth->inner) {
    return vt_error_chunk("Piper native runtime received an empty synthesizer.");
  }

  try {
    piper_audio_chunk source;
    int result;
    {
      std::lock_guard<std::mutex> lock(g_piper_mutex);
      result = piper_synthesize_next(synth->inner, &source);
    }

    if (result == PIPER_DONE) {
      VTPiperNativeAudioChunk done;
      done.samples = nullptr;
      done.sample_count = 0;
      done.sample_rate = source.sample_rate;
      done.is_last = true;
      done.error_message = nullptr;
      g_last_error.clear();
      return done;
    }

    if (result != PIPER_OK) {
      return vt_error_chunk("Piper native runtime could not synthesize audio.");
    }

    VTPiperNativeAudioChunk chunk;
    chunk.samples = nullptr;
    chunk.sample_count = source.num_samples;
    chunk.sample_rate = source.sample_rate;
    chunk.is_last = source.is_last;
    chunk.error_message = nullptr;

    if (source.num_samples > 0 && source.samples) {
      chunk.samples = source.samples;
    }

    g_last_error.clear();
    return chunk;
  } catch (const std::exception &error) {
    return vt_error_chunk(error.what());
  } catch (...) {
    return vt_error_chunk("Piper native runtime failed while synthesizing.");
  }
}

void VTPiperNativeFreeChunk(VTPiperNativeAudioChunk chunk) {
  if (chunk.error_message) {
    free(chunk.error_message);
  }
}

const char *VTPiperNativeLastError(void) {
  return g_last_error.empty() ? nullptr : g_last_error.c_str();
}
