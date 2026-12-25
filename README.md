# VTranslator

**Fully offline, open-source iOS speech & document translator** built around a consolidated 3-engine on-device stack (**Qwen3-ASR 0.6B Metal GGUF** + **Hy-MT3 1.8B 4-bit MLX** + **Piper / Meta MMS-TTS**).

Inspired by [`niedev/RTranslator`](https://github.com/niedev/RTranslator) (Apache-2.0) and written to fill the open-source offline iOS translator gap with zero cloud API keys, zero subscription walls, and direct Xcode Personal Team builds.

> [!IMPORTANT]
> **License note:** VTranslator source code is released under **GPL-3.0** (`LICENSE`) because it statically links `piper1-gpl` and `espeak-ng`. Downloaded model weights are **not** bundled in this repo and carry their own licenses — notably, **Meta MMS-TTS (`willwade/mms-tts-multilingual-models-onnx`) is CC-BY-NC 4.0 (Non-Commercial)**. See [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) before redistributing.

---

## Demos (iPhone 16 Pro · Dark Mode · Airplane Mode)

| Home (6 Offline Modes) | Face-to-Face (EN → ZH + Piper TTS) | Screenshot OCR Overlay | Copy Island (Dynamic Island) |
| --- | --- | --- | --- |
| ![VTranslator Home in Airplane Mode](docs/media/home_airplane.png) | ![Face-to-Face translation in Airplane Mode](docs/media/face_to_face_airplane.png) | ![Screenshot OCR overlay in Airplane Mode](docs/media/screenshot_ocr_airplane.png) | ![Copy Island result from Apple Notes in Airplane Mode](docs/media/copy_island_airplane.png) |

**Uncut Airplane Mode recordings** (hosted on [Release `v1.0.2-oss`](https://github.com/vanch007/VTranslator/releases/tag/v1.0.2-oss)):
- [`demo1_face_to_face_15s.mp4`](https://github.com/vanch007/VTranslator/releases/download/v1.0.2-oss/demo1_face_to_face_15s.mp4) (`11.9 s`, `720×1566`, `20 fps`, `193 KB`) — Live spoken English → Chinese Face-to-Face translation + local Piper TTS playback with Airplane Mode ON.
- [`demo2_text_and_models_15s.mp4`](https://github.com/vanch007/VTranslator/releases/download/v1.0.2-oss/demo2_text_and_models_15s.mp4) (`15.0 s`, `720×1566`, `20 fps`, `564 KB`) — Cached 3-engine stack (`2.97 GB` model cache), Settings (`Copy Island`, `Action Button Screenshot`), Home modes, and offline Text Translation.
- [`demo3_screenshot_translate_15s.mp4`](https://github.com/vanch007/VTranslator/releases/download/v1.0.2-oss/demo3_screenshot_translate_15s.mp4) (`14.8 s`, `720×1566`, `20 fps`, `485 KB`) — Pending Shortcut screenshot handoff → Vision OCR + `Hy-MT3 1.8B 4bit` opaque overlay → `Original` / `Overlay` / `Reader` mode toggles in Airplane Mode. *(Known real-world OCR quirk captured honestly: on this synthetic dark card, `Kyoto` read as `voto`, 1 of 5 blocks was skipped by the chat-bubble grouper, and `boarding` translated as `登机`.)*
- [`demo4_copy_island_15s.mp4`](https://github.com/vanch007/VTranslator/releases/download/v1.0.2-oss/demo4_copy_island_15s.mp4) (`11.5 s`, `720×1566`, `20 fps`, `743 KB`) — Copy a full English paragraph inside Apple Notes → tap the Dynamic Island `A/文` pill → approve iOS `Allow Paste` → instant offline **Copy Island** Chinese translation + Copy/Speak/Hold-to-reply.

![All 3 engines cached on iPhone 16 Pro in Airplane Mode](docs/media/models_cached_airplane.png)

*(Note: In the pre-release phone build shown above, the `Hy-MT3 1.8B 4bit` card still displays an older `Unbenchmarked` label; `ModelManager.swift` in this repo is updated with the 2026-12-25 measured footprint: `~0.8 GB` ASR, `~1.2 GB` translation.)*

---

## Consolidated 3-Engine Architecture

After evaluating **15+ on-device ASR, translation, and TTS models** across Core ML, MLX, CoreAI, ONNX, and Metal/ggml, VTranslator dropped fragmented multi-runtime complexity and standardized on **three production engines** (plus Apple system APIs as offline fallback):

| Stage | Production Engine | Runtime | Approx. Download | Language Gate (in code) | Why It Won |
| --- | --- | --- | --- | --- | --- |
| **ASR** | `cstr/qwen3-asr-0.6b-GGUF` (Apache-2.0) | `CrispASRRuntime` (`ggml` + Metal) | ~638 MB | **30 languages** (31 codes in `EngineCapabilityMatrix.qwen3ASRLanguageNames`) | Strong multilingual + Southeast Asian accuracy without Core ML first-launch compilation delays. |
| **Translation** | `illitan/Hy-MT3-1.8B-4bit` (Apache-2.0) | `mlx-swift-lm` (`hunyuan_v1_dense` + prefix KV cache) | ~1.02 GB | **59 language codes** in `EngineCapabilityMatrix.hyMT3LanguageCodes` | High-quality 4-bit LLM translation; pinned revision + SHA-256 verified at download; 4-entry longest-common-prefix KV cache cuts repeated prompt work. |
| **TTS (primary)** | **Piper TTS Pack** (`rhasspy/piper-voices` + `vanch007/VTranslator-Piper-TTS-Int8`) | `PiperNativeRuntime` (`piper1-gpl` + `espeak-ng`, GPL-3.0) | ~600 MB pack (9 default voices: `zh, en, vi, id, ar, pt, ru, tr, uk`) | **46 language codes** (63 voice defs) | Streaming 22.05 kHz mono PCM, small memory footprint (`<300 MB` estimate), native eSpeak + pinyin preprocessing. |
| **TTS (SEA gap-fill)** | **Meta MMS-TTS** (`willwade/mms-tts-multilingual-models-onnx`, **CC-BY-NC 4.0**) | `SherpaOnnxSwift` + ONNX Runtime | ~570 MB pack | **5 languages** (`en, id, ms, th, vi`) | Fills Malay (`ms`) and Thai (`th`) offline neural TTS where Piper lacks voices. |
| **Fallback** | Apple `Speech`, `Translation`, `AVSpeechSynthesizer` | System frameworks | OS-managed | Device-installed packs | Used for fallback and the memory-capped ExtensionKit selected-text overlay. |

### From 15+ Evaluated Engines Down to 3

| Category | Evaluated & Retired | Why Retired |
| --- | --- | --- |
| **ASR** | SenseVoiceSmall 4-bit, Fun-ASR MLT Nano, Qwen3-ASR 0.6B MLX, Moonshine Tiny Streaming, Cohere Transcribe 2 Nano (Core ML & Metal), Nemotron 3.5 Streaming (MLX & CoreAI), Confucius4-R2T2 (4-bit/8-bit), MOSS Transcribe Diarize 4-bit | Extra runtimes, Core ML cold compile spikes (e.g., Cohere Nano 25.5 s first load on iPhone 16 Pro), ORT symbol clashes (resolved previously via dynamic isolation, eliminated outright by removing Moonshine), or iOS 27-only CoreAI linkage. |
| **Translation** | Hy-MT2 1.8B, LMT-60 0.6B 8-bit | Hy-MT3 kept critical amounts/IDs intact in smoke tests where Hy-MT2 scaled them down; single LLM catalog simplifies memory eviction and download UX. |
| **TTS** | Supertonic 3 MLX, Phonon 31M (English-only), Kokoro 82M CoreAI, Audio8-TTS 0.6B CoreAI | English-only coverage or iOS 27-only CoreAI requirements; Piper + Meta MMS cover far more languages cleanly on iOS 26.0+. |

*(For historical iPhone 16 Pro benchmark notes from the prior multi-engine rollout, see [docs/iphone-model-validation.md](docs/iphone-model-validation.md) and [docs/on-device-model-upgrade.md](docs/on-device-model-upgrade.md).)*

### Measured Numbers (iPhone 16 Pro · A18 Pro · 8 GB)

Measured via `task_vm_info.phys_footprint` in-process on the consolidated 3-engine stack (2026-12-25, `thermal=nominal`, baseline `30.4 MB`):

| Metric | Measured Value | Notes |
| --- | --- | --- |
| `Qwen3-ASR 0.6B · Metal GGUF` footprint | **778.8 MB** (load) / **804.9 MB** (after infer) | Cold Metal shader compile: `9.34 s` (37 libs cached to `Apple_A18_Pro_GPU.archive`); total first load `10.37 s`. |
| `Qwen3-ASR 0.6B · Metal GGUF` inference | **542.7 ms** median (`zh` 1,575.9 ms first-run, `vi` 542.7 ms, `en` 361.5 ms) | Bundled 16 kHz WAV prompts. |
| `Hy-MT3 1.8B 4bit` isolated footprint | **1,249.7 MB** (`+1,219.2 MB` delta from baseline) | Measured after unloading ASR & Piper. |
| `Hy-MT3 1.8B 4bit` load time | **1,219.4 ms** | Measured on the 2026-12-25 consolidated run (`891 ms` warm median in prior validation). |
| `Hy-MT3 1.8B 4bit` inference median | **329.5 ms** (range `294.5–486.8 ms`, 5 prompts) | Prefix KV cache `en→zh` dropped from `486.8 ms` → `329.5 ms` → `294.5 ms`. |
| `Piper TTS Pack` first audio chunk | `zh` **677.0 ms** · `en` **674.9 ms** · `vi` **763.6 ms** | Total: `zh` `678.1 ms`, `vi` `897.6 ms`, `en` `1,404.7 ms`. |
| **All 3 engines resident peak** | **2,194.8 MB** (~2.14 GB) | Drops cleanly to **205.9 MB** after `unloadModel()` / cache clear. |
| `Meta MMS ms-MY` generation | **1,248 ms** | 2026-12-23 validation run (iPhone 16 Pro). |

*(Bundled noise-suppression option: `DeepFilterNet3` in `Sources/Resources/DeepFilterNet-mlx/v3/`, ~8.3 MiB, MIT / Apache-2.0, off by default.)*

---

## Core Modes & iOS Sandbox Realities

| Mode | What It Does |
| --- | --- |
| **Live Translate** | Rolling low-latency listening with continuous paragraphs, captions-only fallback without headphones, non-blocking headphone TTS, and optional `DeepFilterNet3` enhancement. |
| **Face-to-Face (Walkie-Talkie)** | Dual hold-to-talk layout with built-in speaker peak limiter (bypassed on headphones) and Dynamic Type scrollable transcripts. |
| **Text Translation** | Auto-growing composer with optional bridge language for simultaneous dual-target translation and persisted drafts. |
| **Image & Screenshot Translation** | Vision OCR with chat-bubble preservation, opaque masks, inline text editing, Reader Mode, and Action Button / Shortcuts App Intent. |
| **Media Transcription** | Import Files/Photos or Share Extension audio/video; 30 s windows (25 s stride) with durable checkpoints, bilingual TXT/Markdown/SRT, and burned `.mov` export capped at `1920 px` / `30 fps`. |
| **Nearby Conversation** | Two-device offline translated chat over **Core Bluetooth Central/Peripheral encrypted GATT (protocol v3)** with MTU-aware framing — advertises only each phone's own language and learns the pair after connection. |
| **Copy Island & System Translate** | ActivityKit/WidgetKit Live Activity action panel + `TranslationUIProviderExtension` for iOS selected-text Translate popovers. |

### Honest iOS Sandbox Constraints

- **Why Dynamic Island ("Copy Island") isn't a floating system translator:** Public iOS APIs do not allow third-party apps to overlay arbitrary windows over other apps or read the pasteboard silently in the background. Copy Island acts as a privacy-safe Live Activity launcher (Face-to-Face / Text / Image / Live shortcuts) that opens VTranslator to read the clipboard on demand.
- **Why the Selected-Text Extension uses Apple's offline `TranslationSession`:** iOS ExtensionKit extensions enforce strict memory limits that cannot safely host a ~1 GB 4-bit MLX LLM. `VTranslatorTranslationProvider` reads your `primaryLanguageCode` / `partnerLanguageCode` from the App Group (with safe fallback to `Locale.preferredLanguages` and `en`/`zh-Hans`) and runs Apple's on-device `TranslationSession`.
- **Why Nearby Conversation uses Core Bluetooth GATT v3:** Free Apple Personal Teams cannot sign restricted networking entitlements, so Nearby Conversation uses standard Core Bluetooth Central/Peripheral encrypted GATT characteristics that work on free Personal Teams.
- **Background GPU fallback:** Free Personal Teams cannot sign Background GPU Access for `BGContinuedProcessingTask`; media transcription automatically saves checkpoints and resumes in the foreground.

---

## Build in 5 Minutes (Free Personal Team)

### Prerequisites
- macOS with **Xcode** (iOS 26.0 SDK or newer)
- [`xcodegen`](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
- External prebuilt XCFrameworks (`crispasr`, `sherpa-onnx`, `onnxruntime`), kept outside git to keep this repo lightweight and under GitHub's 100 MB file limit.

### Steps

```bash
# 1. Clone the repository
git clone https://github.com/vanch007/VTranslator.git
cd VTranslator

# 2. Fetch and SHA-256 verify the 3 large binary XCFrameworks
#    (defaults to https://github.com/vanch007/VTranslator/releases/download/v1.0.2-oss)
Scripts/fetch_binary_deps.sh
# Optional overrides:
# Scripts/fetch_binary_deps.sh --base-url https://github.com/<owner>/<repo>/releases/download/<tag>
# Scripts/fetch_binary_deps.sh --local-dir /path/to/VTranslator-release-assets

# 3. Configure your local signing identity (ignored by git)
cp Config/LocalSigning.xcconfig.example Config/LocalSigning.xcconfig
# Edit Config/LocalSigning.xcconfig:
#   DEVELOPMENT_TEAM = YOUR_10_CHAR_TEAM_ID
#   APP_BUNDLE_ID_PREFIX = com.yourhandle.VTranslator
#   APP_GROUP_ID = group.$(APP_BUNDLE_ID_PREFIX)

# 4. Generate the Xcode project
xcodegen generate

# 5. Open and run on your iPhone (iOS 26.0+)
open VTranslator.xcodeproj
```

> [!TIP]
> **Free Personal Team tip:** If Xcode refuses to provision **App Groups** (`com.apple.security.application-groups`) for a free Personal Team, remove the App Groups capability from the targets in *Signing & Capabilities*. Core offline modes (Live Translate, Face-to-Face, Text, Image, Nearby Conversation) work without App Groups; only cross-extension sharing (Media Share Inbox, Screen Broadcast frames, Widget/ExtensionKit language sync) relies on it.

### Rebuilding `espeak-ng` / `ucd` from Source

Small GPL XCFrameworks (`espeak-ng.xcframework`, `ucd.xcframework`) are committed for convenience and target `iOS 26.0`. To rebuild them cleanly from pinned upstream source:

```bash
IOS_DEPLOYMENT_TARGET=26.0 Scripts/build_piper_native_runtime.sh
```

### Model Download Endpoints & Privacy

- **Default endpoint:** `https://huggingface.co` (with automatic fallback to `https://hf-mirror.com` if unreachable).
- **Opt-in mirror-first:** Set environment variable `VTRANSLATOR_PREFER_HF_MIRROR=1` or UserDefaults key `VTranslator.PreferHFMirror.v1 = true` in regions where direct Hugging Face access is throttled.
- **No bundled LLM/ASR/TTS weights:** All speech, translation, and TTS models are downloaded strictly on demand into the app sandbox and verified against pinned revisions / SHA-256 digests where configured (`Hy-MT3 1.8B 4-bit` and retrained Piper voices).

---

## Hardware Guidance: 6 GB vs 8 GB iPhones

| Device RAM Tier | Recommended Usage | Notes |
| --- | --- | --- |
| **8 GB iPhones** (e.g., iPhone 15 Pro / 16 / 16 Pro / 17 series) | Recommended for full 3-engine stack (`Qwen3-ASR 0.6B` + `Hy-MT3 1.8B 4-bit` + `Piper` / `MMS`). | Measured combined 3-engine peak is **2,194.8 MB** (~2.14 GB) on iPhone 16 Pro (`thermal=nominal`), leaving comfortable headroom. |
| **6 GB iPhones** (e.g., iPhone 13 Pro / 14 / 14 Pro) | Tight memory budget — avoid keeping ASR + LLM + heavy background apps resident simultaneously. | `ModelMemoryCoordinator` serializes MLX work via an exclusive gate, caps Piper/MMS caches at 2 sessions, sets MLX cache limit to 32 MB on iOS, and unloads models on memory warnings and after 10 min idle. Expect slower reloads if iOS jetsams cached models. |

---

## Verification Commands

```bash
# Offline deployment-target & retired-package checks + Python suite
python3 -B -m unittest discover -s Scripts -p 'test_*.py'

# Unsigned device compile check (no signing identity needed)
xcodebuild -project VTranslator.xcodeproj -scheme VTranslator \
  -configuration Debug -destination 'generic/platform=iOS' \
  -onlyUsePackageVersionsFromResolvedFile \
  -derivedDataPath /tmp/VTranslatorDerived \
  CODE_SIGNING_ALLOWED=NO build-for-testing

# Unsigned Release build check
xcodebuild -project VTranslator.xcodeproj -scheme VTranslator \
  -configuration Release -destination 'generic/platform=iOS' \
  -onlyUsePackageVersionsFromResolvedFile \
  -derivedDataPath /tmp/VTranslatorDerived \
  CODE_SIGNING_ALLOWED=NO build

# Verify no retired speech/ORT frameworks leaked into the built .app
python3 Scripts/verify_speech_linkage.py /tmp/VTranslatorDerived/Build/Products/Release-iphoneos/VTranslator.app
```

---

## Contributing & License

- **License:** [GNU General Public License v3.0](LICENSE).
- **Notices & Model Licenses:** [NOTICE](NOTICE) · [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
- Pull requests keeping zero cloud dependencies, iOS 26.0 compatibility, and clean single-responsibility changes are welcome.
