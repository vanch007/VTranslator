# VTranslator 端侧模型升级与验收

本次采用按需下载。已有用户不自动切换默认模型。首次设置使用 SenseVoice、Hy‑MT3 和 Piper，实时识别的独立初始选择仍为 Qwen3-ASR。智能模式会再依据语言偏好和可用资源选择引擎。

## 在应用中使用

| 入口 | 选择 | 边界与回退 |
|---|---|---|
| 设置 → 高级 → 语音识别 | Moonshine Tiny Streaming 中文、Tiếng Việt 或 English | 分包约 32.29、32.31、45.40 MB。双向会话手动选中一个包后，会优先找已安装的对应语种包。实时翻译仍需在实时页单独选择。每个收到的音频段内流式返回中间文本。 |
| 语音识别及媒体导入 | Cohere Transcribe 2 Nano · Core ML | 约 519 MB 压缩下载，首次安装需额外的解压与编译空间。支持显式选择中、越、英的单人媒体及单句识别。自动检测、其他语种及历史任务沿用 MOSS。多人媒体选 MOSS。 |
| 设置 → 高级 → 翻译 | Hy‑MT3 1.8B 4bit 或 LMT‑60 0.6B 8bit | 只允许中越、中英双向。权重约 1,008 MB 与 633 MB，完整下载还包括分词器等文件。需要其他方向或发现质量回退时选回 Hy‑MT2。 |
| 设置 → 高级 → 语音合成 | Phonon 31M · English | 约 96 MB，24 kHz 单声道流式合成。手动选此包只处理英语。双语场景可按语言应用测试结果，或切回智能模式。 |
| Piper 语言音色 → 更多 | Chaowen (Hi-Fi 92)、Vais1000 (Hi-Fi 92) | 每个 ONNX 约 63.22 MB，越语另需共享 eSpeak 数据。点击下载或应用后，智能模式按语言记录音色，当前音色带勾。点选旧音色可以切回。 |

媒体任务在创建时保存识别模型，旧任务缺字段时按 MOSS 处理。MOSS 继续使用 30 秒窗口和 5 秒重叠。Nano 沿用相同断点索引，非末窗只读取 25 秒，末窗保留剩余音频，避免整句结果重复。切换全局设置不会改变已创建任务的识别模型。

## 退役范围

- 清除 App 端 Fun-ASR MLT Nano 的语言表、独立加载分支、下载清单和旧平铺目录修复。上游通用 MLX 库保留其原有源码。
- R2T2 8bit 从目录、下载、识别与实时选择中退出。全局、实时和语言偏好均迁移到 R2T2 4bit，原权重不会自动转换。
- 以前移除的 Moonshine 非流式后端和旧 TTS 仅保留配置兼容。过期缓存从可用列表移除，启动时不会清理用户文件。按需下载须通过当前目录校验。
- 继续保留 MOSS 说话人区分、Nemotron 流式、Qwen3 多语种、SenseVoice、Hy‑MT2、Piper、MMS 和 Supertonic 的现有能力。

## 验证记录

- iOS 26.2+，Xcode 27 beta。无签名 Debug build-for-testing 和 Release build 均返回 0。隔离运行库前的无签名 Release 产物约 111 MiB，隔离后的开发签名 Release 约 143 MiB，已核对语音包清单和许可文件。首次 Release 日志有一条 SwiftCompile 退出码为 0 但缺少输出的诊断，以及 Moonshine 头文件和既有 API 弃用警告。增量复建返回 0，仅有 UIRequiresFullScreen 弃用警告。已在独立目录从提交的 project.yml 重建 Xcode 工程，project.pbxproj 逐字节一致。
- 29 项 Python 测试通过。实时回放要求 TTS 首块时，阈值为 1.2 秒。1.200 通过，1.201 与历史 2.127 秒失败。覆盖 Phonon、Piper、Apple 的首块事件。首块出现与扬声器实际出声有时间差。
- macOS 独立核心测试 68 项通过。另一次扩展运行包含这些测试及偏好和安装检查，合计 72 项通过。在临时测试工程中将网络传输替换为已下载的真实文件，验证七个包安装、校验、刷新扫描、截断文件拒绝及重新安装。该次未覆盖手机网络。
- OnDeviceSpeech 两项测试使用真实权重通过。以项目自带的三段 16 kHz 录音测试，Moonshine 英、越、中分别产生 4、7、6 次中间结果。越语中的产品名识别有误。Cohere 均返回非空文本和时间信息。Phonon 生成 65,280 个采样点，约 2.72 秒。
- Mac 上用项目 Piper C++、同版本 eSpeak 源码、主机 eSpeak 数据验证两个新音色，在原有 ONNX Runtime 与 Moonshine 所带运行库均生成有限非空采样。中文输入使用音调数字拼音，手机端汉字转拼音、多音字和越语字典仍需真机验证。
- 同句越语分别用新版 Vais1000 和 VieNeu v3 Nano 预设 Minh Quân 合成，统一到 24 kHz、近似相同 RMS。Cohere 回转识别对前者将 giọng 写成 dọn，后者保留 giọng。单次机器转写不能代表听感，VieNeu 仅做试听，未加入 App。中文 Kokoro 保持候选。
- 翻译冒烟测试采用 macOS Python MLX、贪心解码、各自的提示和模板。Hy‑MT3 的 TokenizersBackend 通过通用快速分词器读取。见 [7 句原文和 21 条译文](model-translation-smoke.csv)。越南盾金额一例中，Hy‑MT2 把 1,500 万和 150 万均缩小十倍，两款新模型保留了金额。越语订房请求在三款模型中均有意图偏差。Hy‑MT3 将越语的「半」拼成了 rưỡn，正确拼写为 rưỡi。样本量不足以判定整体优劣。后续已在 iPhone 上验证 Swift 端推理，详见 [真机实测结果](iphone-model-validation.md)。

## 维护与复验

新语音文件来源与 SHA‑256 位于 [SpeechPacks.json](../Packages/OnDeviceSpeech/Sources/OnDeviceSpeech/SpeechPacks.json)。语音包先在独立临时目录校验，再解包、编译和发布。两款翻译及两个 Piper 重训音色的下载版本与摘要在 [ModelManager.swift](../Sources/Models/ModelManager.swift)。旧包与新包分目录。发布前仍需进行依赖与音色许可复核，尤其是现有 Piper 引擎和小雅音色。

[Moonshine Swift 0.1.6](https://github.com/moonshine-ai/moonshine-swift/tree/v0.1.6) 和 [Phonon 0.9.0](https://github.com/gradium-ai/xn-ptts/tree/v0.9.0) 的扁平 module.modulemap 在 Xcode 下冲突。项目保留后者的 Phonon.swift 与独立 C 头文件，将官方静态库的 iOS、模拟器和 macOS arm64 切片重新压缩。运行 bash Scripts/prepare_phonon.sh 可按固定校验值重建。原生库压缩包约 44 MB，App 内不含下载的模型权重。保留项目原有 Swift Collections 1.6.0 和 SwiftNIO 2.101.0 锁定，避免当前工具链解析到不兼容版本。

```sh
python3 -B -m unittest discover -s Scripts -p 'test_*.py'
python3 Reports/optimization-2026-12-16/verify.py
xcodebuild -project VTranslator.xcodeproj -scheme VTranslator -destination 'generic/platform=iOS' -onlyUsePackageVersionsFromResolvedFile -configuration Debug CODE_SIGNING_ALLOWED=NO build-for-testing
xcodebuild -project VTranslator.xcodeproj -scheme VTranslator -destination 'generic/platform=iOS' -onlyUsePackageVersionsFromResolvedFile -configuration Release CODE_SIGNING_ALLOWED=NO build
```

语音实测需要在 VT_SPEECH_FIXTURES 目录放置清单中两个原始 ZIP，并把三个 Moonshine 包的文件分别放进 moon/zh、moon/vi、moon/en。在 Packages/OnDeviceSpeech 运行 swift test --build-system native。未提供该变量时实测项会跳过。

**真机分阶段实测已执行，长时间验收 pending**。iPhone 16 Pro 已跑 5 轮独立启动。仍需补充低内存设备、30 次连续热请求和 20 分钟连续对话。记录实际引擎、首个识别片段、首译、首块、出声、内存峰值和发热。再验证飞行模式、下载取消、来电、蓝牙切换和后台恢复，按语向复核数字、金额、否定和专有名词。
