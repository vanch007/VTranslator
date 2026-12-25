#include "piper.h"
#include "piper_impl.hpp"

#include <array>
#include <cctype>
#include <cstring>
#include <fstream>
#include <limits>
#include <stdexcept>
#include <vector>

#include <espeak-ng/speak_lib.h>

using json = nlohmann::json;

static std::string espeak_parent_path(const char *espeak_data_path) {
    if (!espeak_data_path || !espeak_data_path[0]) {
        return "";
    }

    std::string path(espeak_data_path);
    while (path.size() > 1 && path.back() == '/') {
        path.pop_back();
    }

    const std::string suffix = "/espeak-ng-data";
    if (path.size() >= suffix.size() &&
        path.compare(path.size() - suffix.size(), suffix.size(), suffix) == 0) {
        auto parent = path.substr(0, path.size() - suffix.size());
        return parent.empty() ? "/" : parent;
    }

    return path;
}

static std::string normalized_espeak_region(std::string voice) {
    auto dash = voice.find('-');
    if (dash == std::string::npos || dash + 1 >= voice.size()) {
        return voice;
    }
    for (std::size_t i = dash + 1; i < voice.size(); i++) {
        voice[i] = static_cast<char>(std::toupper(static_cast<unsigned char>(voice[i])));
    }
    return voice;
}

static bool file_exists(const std::string &path) {
    std::ifstream stream(path);
    return stream.good();
}

static bool g_espeak_initialized = false;
static std::string g_espeak_data_parent;

static int ensure_espeak_initialized(piper_synthesizer *synth) {
    if (!synth || synth->phoneme_type == "pinyin") {
        return EE_OK;
    }
    if (g_espeak_initialized && g_espeak_data_parent == synth->espeak_data_parent) {
        return EE_OK;
    }
    if (g_espeak_initialized) {
        espeak_Terminate();
        g_espeak_initialized = false;
        g_espeak_data_parent.clear();
    }

    const char *path_arg = synth->espeak_data_parent.empty()
                               ? nullptr
                               : synth->espeak_data_parent.c_str();
    if (espeak_Initialize(
            AUDIO_OUTPUT_RETRIEVAL,
            0,
            path_arg,
            espeakINITIALIZE_DONT_EXIT) < 0) {
        synth->last_error = "eSpeak could not initialize from " +
                            (synth->espeak_data_parent.empty()
                                 ? std::string("<default>")
                                 : synth->espeak_data_parent);
        return EE_INTERNAL_ERROR;
    }

    g_espeak_initialized = true;
    g_espeak_data_parent = synth->espeak_data_parent;
    return EE_OK;
}

static int set_espeak_voice(piper_synthesizer *synth) {
    std::vector<std::string> candidates;
    candidates.push_back(synth->espeak_voice);
    auto normalized_region = normalized_espeak_region(synth->espeak_voice);
    if (normalized_region != synth->espeak_voice) {
        candidates.push_back(normalized_region);
    }

    auto dash = normalized_region.find('-');
    if (dash != std::string::npos) {
        candidates.push_back(normalized_region.substr(0, dash));
    }

    for (auto &candidate : candidates) {
        espeak_VOICE voice_spec;
        std::memset(&voice_spec, 0, sizeof(voice_spec));
        voice_spec.languages = candidate.c_str();
        if (espeak_SetVoiceByProperties(&voice_spec) == EE_OK) {
            return EE_OK;
        }
    }

    for (auto &candidate : candidates) {
        if (espeak_SetVoiceByName(candidate.c_str()) == EE_OK) {
            return EE_OK;
        }
    }

    std::vector<std::string> voice_files;
    const std::string data_dir = synth->espeak_data_parent.empty()
                                     ? "espeak-ng-data"
                                     : synth->espeak_data_parent + "/espeak-ng-data";
    if (normalized_region == "en-US" || synth->espeak_voice == "en") {
        voice_files.push_back(data_dir + "/lang/gmw/en-US");
        voice_files.push_back(data_dir + "/lang/gmw/en");
    }
    if (synth->espeak_voice == "vi" || normalized_region == "vi-VN") {
        voice_files.push_back(data_dir + "/lang/aav/vi");
        voice_files.push_back(data_dir + "/lang/aav/vi-VN-x-central");
    }

    for (auto &path : voice_files) {
        if (file_exists(path) && espeak_SetVoiceByFile(path.c_str()) == EE_OK) {
            return EE_OK;
        }
    }

    synth->last_error = "eSpeak language '" + synth->espeak_voice +
                        "' could not be selected from " + data_dir +
                        ". Ensure espeak-ng-data contains lang files, dictionaries, and voices.";
    return EE_INTERNAL_ERROR;
}

struct piper_synthesizer *piper_create(const char *model_path,
                                       const char *config_path,
                                       const char *espeak_data_path) {
    if (!model_path) {
        return nullptr;
    }

    std::string config_path_str;
    if (!config_path) {
        std::string model_path_str(model_path);
        config_path_str = model_path_str + ".json";
    } else {
        config_path_str = config_path;
    }

    std::ifstream config_stream(config_path_str);
    auto config = json::parse(config_stream);

    piper_synthesizer *synth = new piper_synthesizer();

    // Load config options
    synth->espeak_voice = "en-us"; // default
    if (config.contains("espeak")) {
        auto &espeak_obj = config["espeak"];
        if (espeak_obj.contains("voice")) {
            synth->espeak_voice = espeak_obj["voice"].get<std::string>();
        }
    }
    if (config.contains("phoneme_type")) {
        synth->phoneme_type = config["phoneme_type"].get<std::string>();
    }

    if (synth->phoneme_type != "pinyin") {
        synth->espeak_data_parent = espeak_parent_path(espeak_data_path);
    }

    if (config.contains("audio")) {
        auto &audio_obj = config["audio"];
        if (audio_obj.contains("sample_rate")) {
            // Sample rate of generated audio in hertz
            synth->sample_rate = audio_obj["sample_rate"].get<int>();
        }
    }

    // phoneme to [id] map
    // Maps phonemes to one or more phoneme ids (required).
    if (config.contains("phoneme_id_map")) {
        auto &phoneme_id_map_value = config["phoneme_id_map"];
        for (auto &from_phoneme_item : phoneme_id_map_value.items()) {
            std::string from_phoneme = from_phoneme_item.key();
            for (auto &to_id_value : from_phoneme_item.value()) {
                PhonemeId to_id = to_id_value.get<PhonemeId>();
                synth->string_phoneme_id_map[from_phoneme].push_back(to_id);
            }

            auto from_codepoint = get_codepoint(from_phoneme);
            if (!from_codepoint) {
                // No codepoint
                continue;
            }

            for (auto &to_id_value : from_phoneme_item.value()) {
                PhonemeId to_id = to_id_value.get<PhonemeId>();
                synth->phoneme_id_map[*from_codepoint].push_back(to_id);
            }
        }
    }

    synth->num_speakers = config["num_speakers"].get<int>();

    if (config.contains("inference")) {
        // Overrides default inference settings
        auto inference_value = config["inference"];
        if (inference_value.contains("noise_scale")) {
            synth->synth_noise_scale =
                inference_value["noise_scale"].get<float>();
        }

        if (inference_value.contains("length_scale")) {
            synth->synth_length_scale =
                inference_value["length_scale"].get<float>();
        }

        if (inference_value.contains("noise_w")) {
            synth->synth_noise_w_scale =
                inference_value["noise_w"].get<float>();
        }
    }

    // Load onnx model
    synth->session_options.DisableCpuMemArena();
    synth->session_options.DisableMemPattern();
    synth->session_options.DisableProfiling();
    synth->session_options.SetIntraOpNumThreads(2);
    synth->session_options.SetInterOpNumThreads(1);

    synth->session = std::make_unique<Ort::Session>(
        Ort::Session(piper_ort_env(), model_path, synth->session_options));

    return synth;
}

void piper_free(struct piper_synthesizer *synth) {
    if (!synth) {
        return;
    }

    delete synth;
}

piper_synthesize_options
piper_default_synthesize_options(piper_synthesizer *synth) {
    piper_synthesize_options options;
    options.speaker_id = 0;
    options.length_scale = DEFAULT_LENGTH_SCALE;
    options.noise_scale = DEFAULT_NOISE_SCALE;
    options.noise_w_scale = DEFAULT_NOISE_W_SCALE;

    if (synth) {
        options.length_scale = synth->synth_length_scale;
        options.noise_scale = synth->synth_noise_scale;
        options.noise_w_scale = synth->synth_noise_w_scale;
    }

    return options;
}

static const std::array<const char *, 23> PINYIN_INITIALS = {
    "zh", "ch", "sh", "b", "p", "m", "f", "d", "t", "n", "l", "g",
    "k",  "h",  "j",  "q", "x", "r", "z", "c", "s", "y", "w"};

static bool is_pinyin_group_end(const std::string &symbol) {
    return (symbol == "1") || (symbol == "2") || (symbol == "3") ||
           (symbol == "4") || (symbol == "5") || (symbol == ".") ||
           (symbol == "?") || (symbol == "!") || (symbol == ",") ||
           (symbol == ":") || (symbol == ";") || (symbol == " ");
}

static void append_pinyin_symbol(piper_synthesizer *synth,
                                 const std::string &symbol,
                                 std::vector<Phoneme> &codepoints,
                                 std::vector<PhonemeId> &ids) {
    if (symbol.empty()) {
        return;
    }

    auto found = synth->string_phoneme_id_map.find(symbol);
    if (found == synth->string_phoneme_id_map.end()) {
        return;
    }

    auto codepoint = get_codepoint(symbol);
    codepoints.push_back(codepoint ? *codepoint : PHONEME_SEPARATOR);
    for (auto id : found->second) {
        ids.push_back(id);
    }

    if (is_pinyin_group_end(symbol)) {
        auto pad_found = synth->string_phoneme_id_map.find("_");
        if (pad_found != synth->string_phoneme_id_map.end()) {
            for (auto id : pad_found->second) {
                ids.push_back(id);
            }
        }
        codepoints.push_back(PHONEME_SEPARATOR);
    }
}

static void append_pinyin_syllable(piper_synthesizer *synth,
                                   std::string syllable,
                                   std::vector<Phoneme> &codepoints,
                                   std::vector<PhonemeId> &ids) {
    if (syllable.empty()) {
        return;
    }

    std::string tone = "5";
    char last = syllable.back();
    if ((last >= '1') && (last <= '5')) {
        tone = std::string(1, last);
        syllable.pop_back();
    }

    for (char &ch : syllable) {
        ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
    }

    std::string initial;
    for (auto candidate : PINYIN_INITIALS) {
        std::string cand(candidate);
        if (syllable.rfind(cand, 0) == 0) {
            initial = cand;
            break;
        }
    }

    std::string final = initial.empty() ? syllable : syllable.substr(initial.size());
    if (final.empty()) {
        return;
    }
    if (initial.empty()) {
        initial = "Ø";
    }

    append_pinyin_symbol(synth, initial, codepoints, ids);
    append_pinyin_symbol(synth, final, codepoints, ids);
    append_pinyin_symbol(synth, tone, codepoints, ids);
}

static int piper_synthesize_start_pinyin(piper_synthesizer *synth,
                                         const char *text,
                                         const piper_synthesize_options *options) {
    if (!synth) {
        return PIPER_ERR_GENERIC;
    }
    synth->last_error.clear();

    while (!synth->phoneme_id_queue.empty()) {
        synth->phoneme_id_queue.pop();
    }
    synth->chunk_samples.clear();

    std::unique_ptr<piper_synthesize_options> default_options;
    if (!options) {
        default_options = std::make_unique<piper_synthesize_options>(
            piper_default_synthesize_options(synth));
        options = default_options.get();
    }

    synth->length_scale = options->length_scale;
    synth->noise_scale = options->noise_scale;
    synth->noise_w_scale = options->noise_w_scale;
    synth->speaker_id = options->speaker_id;

    std::vector<Phoneme> sentence_codepoints;
    std::vector<PhonemeId> sentence_ids;
    append_pinyin_symbol(synth, "^", sentence_codepoints, sentence_ids);

    std::string current;
    std::string input(text ? text : "");
    auto flush_current = [&]() {
        append_pinyin_syllable(synth, current, sentence_codepoints, sentence_ids);
        current.clear();
    };

    for (char ch : input) {
        if (std::isalpha(static_cast<unsigned char>(ch)) ||
            (ch >= '1' && ch <= '5')) {
            current.push_back(ch);
            continue;
        }

        flush_current();
        if (std::isspace(static_cast<unsigned char>(ch))) {
            // CFStringTransform inserts spaces between Mandarin syllables. They
            // are token boundaries for parsing, not audible pauses.
            continue;
        } else {
            append_pinyin_symbol(synth, std::string(1, ch), sentence_codepoints,
                                 sentence_ids);
        }
    }
    flush_current();
    append_pinyin_symbol(synth, "$", sentence_codepoints, sentence_ids);
    sentence_codepoints.push_back(PHONEME_SEPARATOR);

    if (sentence_ids.empty()) {
        synth->last_error = "Piper pinyin phonemizer produced no phoneme ids.";
        return PIPER_ERR_GENERIC;
    }

    synth->phoneme_id_queue.emplace(
        std::move(std::make_pair(sentence_codepoints, sentence_ids)));
    return PIPER_OK;
}

int piper_synthesize_start(struct piper_synthesizer *synth, const char *text,
                           const piper_synthesize_options *options) {
    if (!synth) {
        return PIPER_ERR_GENERIC;
    }
    synth->last_error.clear();

    if (synth->phoneme_type == "pinyin") {
        return piper_synthesize_start_pinyin(synth, text, options);
    }

    if (ensure_espeak_initialized(synth) != EE_OK) {
        return PIPER_ERR_GENERIC;
    }

    if (set_espeak_voice(synth) != EE_OK) {
        if (synth->last_error.empty()) {
            synth->last_error = "eSpeak language '" + synth->espeak_voice +
                                "' could not be selected. Re-download the Piper voice so espeak-ng-data is complete.";
        }
        return PIPER_ERR_GENERIC;
    }

    // Clear state
    while (!synth->phoneme_id_queue.empty()) {
        synth->phoneme_id_queue.pop();
    }
    synth->chunk_samples.clear();

    std::unique_ptr<piper_synthesize_options> default_options;
    if (!options) {
        default_options = std::make_unique<piper_synthesize_options>(
            piper_default_synthesize_options(synth));
        options = default_options.get();
    }

    synth->length_scale = options->length_scale;
    synth->noise_scale = options->noise_scale;
    synth->noise_w_scale = options->noise_w_scale;
    synth->speaker_id = options->speaker_id;

    // phonemize
    std::vector<std::string> sentence_phonemes{""};
    std::size_t current_idx = 0;
    const void *text_ptr = text;
    while (text_ptr != nullptr) {
        int terminator = 0;
        std::string terminator_str = "";

        const char *phonemes = espeak_TextToPhonemesWithTerminator(
            &text_ptr, espeakCHARS_AUTO, espeakPHONEMES_IPA, &terminator);

        if (phonemes) {
            sentence_phonemes[current_idx] += phonemes;
        }

        // Categorize terminator
        terminator &= 0x000FFFFF;

        if (terminator == CLAUSE_PERIOD) {
            terminator_str = ".";
        } else if (terminator == CLAUSE_QUESTION) {
            terminator_str = "?";
        } else if (terminator == CLAUSE_EXCLAMATION) {
            terminator_str = "!";
        } else if (terminator == CLAUSE_COMMA) {
            terminator_str = ", ";
        } else if (terminator == CLAUSE_COLON) {
            terminator_str = ": ";
        } else if (terminator == CLAUSE_SEMICOLON) {
            terminator_str = "; ";
        }

        sentence_phonemes[current_idx] += terminator_str;

        if ((terminator & CLAUSE_TYPE_SENTENCE) == CLAUSE_TYPE_SENTENCE) {
            sentence_phonemes.push_back("");
            current_idx = sentence_phonemes.size() - 1;
        }
    }

    // phonemes to ids
    std::vector<Phoneme> sentence_codepoints;
    std::vector<PhonemeId> sentence_ids;
    for (auto &phonemes_str : sentence_phonemes) {
        if (phonemes_str.empty()) {
            continue;
        }

        sentence_codepoints.push_back(PHONEME_BOS);
        sentence_ids.push_back(ID_BOS);

        sentence_codepoints.push_back(PHONEME_BOS);
        sentence_ids.push_back(ID_PAD);

        sentence_codepoints.push_back(PHONEME_SEPARATOR);

        auto phonemes_norm = una::norm::to_nfd_utf8(phonemes_str);
        auto phonemes_range = una::ranges::utf8_view{phonemes_norm};
        auto phonemes_iter = phonemes_range.begin();
        auto phonemes_end = phonemes_range.end();

        // Filter out (lang) switch (flags).
        // These surround words from languages other than the current voice.
        bool in_lang_flag = false;
        while (phonemes_iter != phonemes_end) {
            auto phoneme = *phonemes_iter;

            if (in_lang_flag) {
                if (phoneme == U')') {
                    // End of (lang) switch
                    in_lang_flag = false;
                }
            } else if (phoneme == U'(') {
                // Start of (lang) switch
                in_lang_flag = true;
            } else {
                // Look up ids
                auto ids_for_phoneme = synth->phoneme_id_map.find(phoneme);
                if (ids_for_phoneme != synth->phoneme_id_map.end()) {
                    for (auto id : ids_for_phoneme->second) {
                        sentence_codepoints.push_back(phoneme);
                        sentence_ids.push_back(id);

                        sentence_codepoints.push_back(phoneme);
                        sentence_ids.push_back(ID_PAD);

                        sentence_codepoints.push_back(PHONEME_SEPARATOR);
                    }
                }
            }

            phonemes_iter++;
        }

        sentence_codepoints.push_back(PHONEME_EOS);
        sentence_ids.push_back(ID_EOS);
        sentence_codepoints.push_back(PHONEME_SEPARATOR);

        synth->phoneme_id_queue.emplace(
            std::move(std::make_pair(sentence_codepoints, sentence_ids)));
        sentence_ids.clear();
    }

    return PIPER_OK;
}

const char *piper_last_error(piper_synthesizer *synth) {
    if (!synth || synth->last_error.empty()) {
        return nullptr;
    }
    return synth->last_error.c_str();
}

int piper_synthesize_next(struct piper_synthesizer *synth,
                          struct piper_audio_chunk *chunk) {
    if (!synth) {
        return PIPER_ERR_GENERIC;
    }

    if (!chunk) {
        return PIPER_ERR_GENERIC;
    }

    // Clear data from previous call
    synth->chunk_samples.clear();
    synth->chunk_phonemes.clear();
    synth->chunk_phoneme_ids.clear();
    synth->chunk_alignments.clear();

    chunk->sample_rate = synth->sample_rate;
    chunk->samples = nullptr;
    chunk->num_samples = 0;
    chunk->is_last = false;
    chunk->phoneme_ids = nullptr;
    chunk->num_phoneme_ids = 0;
    chunk->alignments = nullptr;
    chunk->num_alignments = 0;

    if (synth->phoneme_id_queue.empty()) {
        // Empty final chunk
        chunk->is_last = true;
        return PIPER_DONE;
    }

    // Process next list of phoneme ids
    auto [next_phonemes, next_ids] = std::move(synth->phoneme_id_queue.front());
    synth->phoneme_id_queue.pop();

    auto memoryInfo = Ort::MemoryInfo::CreateCpu(
        OrtAllocatorType::OrtArenaAllocator, OrtMemType::OrtMemTypeDefault);

    // Allocate
    std::vector<int64_t> phoneme_id_lengths{(int64_t)next_ids.size()};
    std::vector<float> scales{synth->noise_scale, synth->length_scale,
                              synth->noise_w_scale};

    std::vector<Ort::Value> input_tensors;
    std::vector<int64_t> phoneme_ids_shape{1, (int64_t)next_ids.size()};
    input_tensors.push_back(Ort::Value::CreateTensor<int64_t>(
        memoryInfo, next_ids.data(), next_ids.size(), phoneme_ids_shape.data(),
        phoneme_ids_shape.size()));

    std::vector<int64_t> phoneme_id_lengths_shape{
        (int64_t)phoneme_id_lengths.size()};
    input_tensors.push_back(Ort::Value::CreateTensor<int64_t>(
        memoryInfo, phoneme_id_lengths.data(), phoneme_id_lengths.size(),
        phoneme_id_lengths_shape.data(), phoneme_id_lengths_shape.size()));

    std::vector<int64_t> scales_shape{(int64_t)scales.size()};
    input_tensors.push_back(Ort::Value::CreateTensor<float>(
        memoryInfo, scales.data(), scales.size(), scales_shape.data(),
        scales_shape.size()));

    // Add speaker id.
    // NOTE: These must be kept outside the "if" below to avoid being
    // deallocated.
    std::vector<int64_t> speaker_id{(int64_t)synth->speaker_id};
    std::vector<int64_t> speaker_id_shape{(int64_t)speaker_id.size()};

    if (synth->num_speakers > 1) {
        input_tensors.push_back(Ort::Value::CreateTensor<int64_t>(
            memoryInfo, speaker_id.data(), speaker_id.size(),
            speaker_id_shape.data(), speaker_id_shape.size()));
    }

    // From export_onnx.py
    std::array<const char *, 4> input_names = {"input", "input_lengths",
                                               "scales", "sid"};

    // Get all output names
    std::vector<std::string> output_names_strs;
    size_t output_count = synth->session->GetOutputCount();
    for (size_t i = 0; i < output_count; i++) {
        auto output_name =
            synth->session->GetOutputNameAllocated(i, synth->session_allocator);
        output_names_strs.push_back(output_name.get());
    }
    std::vector<const char *> output_names;
    for (const auto &name : output_names_strs) {
        output_names.push_back(name.c_str());
    }

    // Infer
    auto output_tensors = synth->session->Run(
        Ort::RunOptions{nullptr}, input_names.data(), input_tensors.data(),
        input_tensors.size(), output_names.data(), output_names.size());

    if ((output_tensors.size() < 1) || (!output_tensors.front().IsTensor())) {
        return PIPER_ERR_GENERIC;
    }

    auto audio_shape =
        output_tensors.front().GetTensorTypeAndShapeInfo().GetShape();
    chunk->num_samples = audio_shape[audio_shape.size() - 1];

    const float *audio_tensor_data =
        output_tensors.front().GetTensorData<float>();
    synth->chunk_samples.resize(chunk->num_samples);
    std::copy(audio_tensor_data, audio_tensor_data + chunk->num_samples,
              synth->chunk_samples.begin());
    chunk->samples = synth->chunk_samples.data();

    chunk->is_last = synth->phoneme_id_queue.empty();

    // Copy phonemes
    synth->chunk_phonemes = std::move(next_phonemes);
    chunk->phonemes = synth->chunk_phonemes.data();
    chunk->num_phonemes = synth->chunk_phonemes.size();

    // Copy phoneme ids
    for (auto phoneme_id : next_ids) {
        if (phoneme_id < std::numeric_limits<int>::min() ||
            phoneme_id > std::numeric_limits<int>::max()) {
            continue;
        }
        synth->chunk_phoneme_ids.push_back(static_cast<int>(phoneme_id));
    }

    chunk->phoneme_ids = synth->chunk_phoneme_ids.data();
    chunk->num_phoneme_ids = synth->chunk_phoneme_ids.size();

    // Check for alignments
    if (output_tensors.size() > 1) {
        auto alignments_shape =
            output_tensors[1].GetTensorTypeAndShapeInfo().GetShape();

        chunk->num_alignments = alignments_shape[alignments_shape.size() - 1];
        const float *alignments_tensor_data =
            output_tensors[1].GetTensorData<float>();

        synth->chunk_alignments.resize(chunk->num_alignments);
        for (std::size_t i = 0; i < chunk->num_alignments; i++) {
            synth->chunk_alignments[i] =
                (int)(alignments_tensor_data[i] * synth->hop_length);
        }

        chunk->alignments = synth->chunk_alignments.data();
    }

    // Clean up
    for (std::size_t i = 0; i < output_tensors.size(); i++) {
        Ort::detail::OrtRelease(output_tensors[i].release());
    }

    for (std::size_t i = 0; i < input_tensors.size(); i++) {
        Ort::detail::OrtRelease(input_tensors[i].release());
    }

    return PIPER_OK;
}
