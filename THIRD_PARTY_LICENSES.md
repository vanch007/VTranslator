# Third-Party Licenses & Model Notices

VTranslator itself is licensed under **GNU GPL-3.0** (`LICENSE`) because it statically links `OHF-Voice/piper1-gpl` and `espeak-ng` (GPL-3.0).

This document lists the upstream project inspiration, linked libraries, bundled assets, and on-device model weights downloaded at runtime.

## Project Lineage

| Project | License | Notes |
| --- | --- | --- |
| [`niedev/RTranslator`](https://github.com/niedev/RTranslator) | Apache-2.0 | Inspiration and original iOS snapshot lineage from which VTranslator was split. |

## Linked Source & Binary Dependencies

| Component | Location | License | Notes |
| --- | --- | --- | --- |
| `OHF-Voice/piper1-gpl` (`libpiper` C++ runtime) | `Packages/PiperNativeRuntime/Sources/PiperNativeC` | GPL-3.0 | Native Piper TTS synthesis engine. |
| `espeak-ng` / `ucd-tools` | `Packages/PiperNativeRuntime/XCFrameworks/{espeak-ng,ucd}.xcframework` | GPL-3.0+ | Phonemization runtime rebuilt for iOS 26.0 via `Scripts/build_piper_native_runtime.sh`. |
| `nlohmann/json` (`json.hpp`) | `Packages/PiperNativeRuntime/Sources/PiperNativeC/json.hpp` | MIT | Header-only JSON parser used by Piper C++ shim. |
| `uni-algo` (`uni_algo.h`) | `Packages/PiperNativeRuntime/Sources/PiperNativeC/uni_algo.h` | MIT / Unlicense | Header-only Unicode helper used by Piper C++ shim. |
| `CrispStrobe/CrispASR` + `ggml` | `Packages/CrispASRRuntime` (binary fetched via `Scripts/fetch_binary_deps.sh`) | MIT | Metal-accelerated GGUF speech runtime; Silero timestamp helper notice included in `Packages/CrispASRRuntime/LICENSE`. |
| `k2-fsa/sherpa-onnx` | `Packages/SherpaOnnxSwift` (binary fetched via `Scripts/fetch_binary_deps.sh`) | Apache-2.0 | Offline VITS TTS wrapper used for Meta MMS-TTS ONNX voices. |
| `microsoft/onnxruntime` | `Packages/SherpaOnnxSwift` (binary fetched via `Scripts/fetch_binary_deps.sh`) | MIT | ONNX inference runtime backing Piper and Sherpa-ONNX. |
| `ml-explore/mlx-swift` | `Packages/mlx-swift` | MIT | Vendored with iOS 26.0 deployment floor aligned in `Package.swift` and `common.xcconfig`. |
| `ml-explore/mlx-swift-lm` | `Packages/mlx-swift-lm` | MIT | Vendored with local `HunyuanV1Dense` (`hunyuan_v1_dense`) architecture port for Hy-MT3. |
| `Blaizzy/mlx-audio-swift` | `Packages/mlx-audio-swift` | MIT | Vendored with `AudioPlayer` session-ownership and lazy engine start/restart patches. |
| `huggingface/swift-huggingface` | SwiftPM remote (`>= 0.9.0`) | Apache-2.0 | Hugging Face API/client utilities. |
| `huggingface/swift-transformers` | SwiftPM remote (`>= 1.3.0`) | Apache-2.0 | Tokenizer loading for local MLX models. |

## Bundled In-App Model Assets

| Asset | Path | Size | License |
| --- | --- | --- | --- |
| `DeepFilterNet3` (MLX weights + config) | `Sources/Resources/DeepFilterNet-mlx/v3/` | ~8.3 MiB | Dual-licensed **MIT** or **Apache-2.0** ([Rikorose/DeepFilterNet](https://github.com/Rikorose/DeepFilterNet)) |
| Sample test WAV prompts (`en`, `zh`, `vi`) | `Sources/Resources/vtranslator-*.wav` | ~405 KiB | Project diagnostic fixtures |

## On-Demand Downloaded Model Weights (Not Stored in This Repository)

All ASR, translation, and TTS weights are downloaded directly from Hugging Face onto the user's device and remain governed by their own upstream licenses. Check each model card before commercial redistribution.

| Model | Repository | Approximate Size | Upstream License | Commercial Use Note |
| --- | --- | --- | --- | --- |
| **Qwen3-ASR 0.6B (GGUF)** | [`cstr/qwen3-asr-0.6b-GGUF`](https://huggingface.co/cstr/qwen3-asr-0.6b-GGUF) (base: [`Qwen/Qwen3-ASR-0.6B`](https://huggingface.co/Qwen/Qwen3-ASR-0.6B)) | ~638 MB | Apache-2.0 | Permissive with attribution. |
| **Hy-MT3 1.8B 4-bit** | [`illitan/Hy-MT3-1.8B-4bit`](https://huggingface.co/illitan/Hy-MT3-1.8B-4bit) (base: [`tencent/Hy-MT3-1.8B`](https://huggingface.co/tencent/Hy-MT3-1.8B)) | ~1.02 GB | Apache-2.0 | Pinned revision + SHA-256 verified at download time. |
| **Piper TTS voices** | [`rhasspy/piper-voices`](https://huggingface.co/rhasspy/piper-voices) & [`vanch007/VTranslator-Piper-TTS-Int8`](https://huggingface.co/vanch007/VTranslator-Piper-TTS-Int8) | ~600 MB pack (or per-voice) | **Varies per voice** (check each voice's `MODEL_CARD`) | Engine is GPL-3.0; individual voices (e.g., Lessac, Vais1000, Chaowen, Xiao Ya) carry separate dataset terms. Consult [`OHF-Voice/piper1-gpl` `COMMERCIAL_USE.md`](https://github.com/OHF-Voice/piper1-gpl/blob/main/COMMERCIAL_USE.md) before shipping commercially. |
| **Meta MMS-TTS (ONNX)** | [`willwade/mms-tts-multilingual-models-onnx`](https://huggingface.co/willwade/mms-tts-multilingual-models-onnx) (base: [`facebook/mms-tts`](https://huggingface.co/facebook/mms-tts)) | ~570 MB pack | **CC-BY-NC 4.0** | **Non-commercial use only.** Used for optional/fallback Southeast Asian voices (`eng`, `ind`, `zlm`, `tha`, `vie`). |

## Apple Frameworks

VTranslator also integrates Apple system frameworks (`Speech`, `Translation`, `TranslationUIProvider`, `ExtensionKit`, `AVFoundation`, `CoreBluetooth`, `Vision`, `ReplayKit`, `ActivityKit`, `WidgetKit`, `BackgroundTasks`), which remain governed by Apple's SDK license terms and are not redistributed in this repository.
