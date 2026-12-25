#!/usr/bin/env python3
import importlib.util
import tempfile
import unittest
from pathlib import Path


SCRIPT_PATH = Path(__file__).with_name("analyze_live_translate_replay_log.py")
SPEC = importlib.util.spec_from_file_location("analyzer", SCRIPT_PATH)
analyzer = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(analyzer)


class LiveTranslateReplayAnalyzerTests(unittest.TestCase):
    def analyze_lines(
        self,
        lines,
        require_real=False,
        require_native_asr_partial=False,
        require_tts_first_buffer=False,
        expected_provider=None,
        baseline_report=None,
        keywords=None,
    ):
        with tempfile.TemporaryDirectory() as tmp:
            log_path = Path(tmp) / "replay.log"
            log_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
            return analyzer.analyze(
                log_path,
                audio="fixture.wav",
                start_seconds=0,
                duration_seconds=10,
                require_real_translation=require_real,
                require_native_asr_partial=require_native_asr_partial,
                require_tts_first_buffer=require_tts_first_buffer,
                expected_provider=expected_provider,
                scenario="unit-fixture",
                dfn_variant="on",
                baseline_report=baseline_report,
                keywords=keywords or [],
            )

    def test_assisted_replay_pass_keeps_real_backend_pending(self):
        report = self.analyze_lines(
            [
                "LIVE_TRANSLATE_SESSION_STARTED",
                "LIVE_TRANSLATE_AUDIO_BUFFER count=157 samples=0",
                "LIVE_TRANSLATE_SEGMENT_QUEUED reason=maxDuration samples=32000 voiced=18000 pending=0",
                "LIVE_TRANSLATE_ASR_START",
                "LIVE_TRANSLATE_ASR_DONE chars=64 elapsed=0.200",
                "LIVE_TRANSLATE_TRANSLATION_ENQUEUE final=true pending=0",
                "LIVE_TRANSLATE_TRANSLATION_START final=true mode=normal chars=64 context=0",
                "LIVE_TRANSLATE_TRANSLATION_REPLAY_ASSISTED reason=unsupported",
                "LIVE_TRANSLATE_TRANSLATION_DONE final=true chars=30 elapsed=0.020 provider=debugReplay",
                "LIVE_TRANSLATE_TRANSLATION_ACCEPT final=true",
                "LIVE_TRANSLATE_SESSION_ENDED",
            ]
        )

        self.assertTrue(report["passed"])
        self.assertEqual(report["replayUiStatus"], "pass")
        self.assertEqual(report["evidenceLevel"], "assisted-replay-pass")
        self.assertEqual(report["realBackendStatus"], "pending")
        self.assertGreaterEqual(
            report["metrics"]["audio_coverage_ratio"],
            analyzer.TARGETS["min_audio_coverage_ratio"],
        )
        self.assertGreaterEqual(
            report["metrics"]["accepted_translations_per_minute"],
            analyzer.TARGETS["min_accepted_translations_per_minute"],
        )
        self.assertEqual(
            report["realBackendReason"],
            "Replay-assisted translations were used for UI validation.",
        )

    def test_real_mlx_backend_pass_requires_expected_provider(self):
        report = self.analyze_lines(
            [
                "LIVE_TRANSLATE_SESSION_STARTED",
                "LIVE_TRANSLATE_SESSION_CREATE mode=headphoneLive output=headphonesPreferred headphones=true asrTier=nativeStreaming asrReason=nativeStreamingPreferred ttsTier=nativeStreaming ttsReason=nativeStreamingPreferred",
                "LIVE_TRANSLATE_CAPABILITIES asrTier=nativeStreaming ttsTier=nativeStreaming asrPartial=true ttsFirstChunk=true",
                "LIVE_TRANSLATE_AUDIO_BUFFER count=157 samples=0",
                "LIVE_TRANSLATE_SEGMENT_QUEUED reason=maxDuration samples=32000 voiced=18000 pending=0",
                "LIVE_TRANSLATE_ASR_START tier=nativeStreaming",
                "LIVE_TRANSLATE_ASR_PARTIAL chars=18 elapsed=0.240 tier=nativeStreaming provider=mlxSpeech",
                "LIVE_TRANSLATE_ASR_DONE chars=64 elapsed=0.300",
                "LIVE_TRANSLATE_TRANSLATION_ENQUEUE final=true pending=0",
                "LIVE_TRANSLATE_TRANSLATION_START final=true mode=normal chars=64 context=0",
                "LIVE_TRANSLATE_MLX_LOAD_START model=illitan/Hy-MT2-1.8B-4bit",
                "LIVE_TRANSLATE_MLX_LOAD_DONE elapsed=1.000",
                "LIVE_TRANSLATE_MLX_GENERATE_START chars=64 final=true",
                "LIVE_TRANSLATE_MLX_GENERATE_DONE elapsed=0.900 chars=24",
                "LIVE_TRANSLATE_TRANSLATION_DONE final=true chars=24 elapsed=1.100 provider=mlxLLM",
                "LIVE_TRANSLATE_TRANSLATION_ACCEPT final=true",
                "LIVE_TRANSLATE_TTS_START tier=nativeStreaming firstChunk=true",
                "LIVE_TTS_PIPER_START language=zh-CN destination=headphonesPreferred chars=24 tier=nativeStreaming firstChunk=true",
                "LIVE_TTS_PIPER_FIRST_CHUNK elapsed=0.420",
                "LIVE_TRANSLATE_SESSION_ENDED",
            ],
            require_real=True,
            require_native_asr_partial=True,
            require_tts_first_buffer=True,
            expected_provider="mlxLLM",
        )

        self.assertTrue(report["passed"])
        self.assertEqual(report["replayUiStatus"], "pass")
        self.assertEqual(report["realBackendStatus"], "real-backend-pass")
        self.assertIsNone(report["realBackendReason"])
        self.assertEqual(report["evidenceLevel"], "real-backend-pass")
        self.assertEqual(report["liveCapabilities"]["asrDecisionReasons"], {"nativeStreamingPreferred": 1})
        self.assertEqual(report["liveCapabilities"]["ttsDecisionReasons"], {"nativeStreamingPreferred": 1})
        self.assertGreaterEqual(report["liveCapabilities"]["asrTiers"]["nativeStreaming"], 2)
        self.assertGreaterEqual(report["liveCapabilities"]["ttsTiers"]["nativeStreaming"], 3)
        self.assertEqual(report["liveCapabilities"]["asrPartialCapableCount"], 1)
        self.assertGreaterEqual(report["liveCapabilities"]["ttsFirstChunkCapableCount"], 2)
        self.assertEqual(report["metrics"]["first_asr_partial_seconds"], 0.240)
        self.assertEqual(report["metrics"]["first_asr_result_seconds"], 0.300)
        self.assertEqual(report["metrics"]["first_translation_seconds"], 1.100)
        self.assertEqual(report["metrics"]["first_tts_audio_buffer_seconds"], 0.420)
        self.assertEqual(report["firstASRPartialSeconds"], 0.240)
        self.assertEqual(report["firstTTSAudioBufferSeconds"], 0.420)
        self.assertEqual(report["counters"]["asr_native_partials"], 1)
        self.assertTrue(report["gates"]["native_asr_partial_observed"])
        self.assertTrue(report["gates"]["tts_first_buffer_observed"])

    def test_first_tts_buffer_enforces_limit_including_cold_start(self):
        for elapsed, expected in [("1.200", True), ("1.201", False), ("2.127", False)]:
            with self.subTest(elapsed=elapsed):
                report = self.analyze_lines([
                    f"LIVE_TTS_PIPER_FIRST_CHUNK elapsed={elapsed}",
                    "LIVE_TTS_PIPER_FIRST_CHUNK elapsed=0.487",
                ], require_tts_first_buffer=True)
                self.assertTrue(report["gates"]["tts_first_buffer_observed"])
                self.assertEqual(report["gates"]["tts_first_buffer_target"], expected)

    def test_phonon_first_chunk_is_timed(self):
        report = self.analyze_lines([
            "LIVE_TTS_PHONON_START language=en tier=nativeStreaming firstChunk=true",
            "LIVE_TTS_PHONON_FIRST_CHUNK elapsed=1.201",
        ], require_tts_first_buffer=True)
        self.assertEqual(report["metrics"]["first_tts_audio_buffer_seconds"], 1.201)
        self.assertFalse(report["gates"]["tts_first_buffer_target"])

    def test_tts_first_buffer_gate_rejects_missing_streaming_audio(self):
        report = self.analyze_lines(
            [
                "LIVE_TRANSLATE_SESSION_STARTED",
                "LIVE_TRANSLATE_AUDIO_BUFFER count=157 samples=0",
                "LIVE_TRANSLATE_SEGMENT_QUEUED reason=maxDuration samples=32000 voiced=18000 pending=0",
                "LIVE_TRANSLATE_ASR_START tier=nativeStreaming",
                "LIVE_TRANSLATE_ASR_PARTIAL chars=18 elapsed=0.240 tier=nativeStreaming provider=mlxSpeech",
                "LIVE_TRANSLATE_ASR_DONE chars=64 elapsed=0.300",
                "LIVE_TRANSLATE_TRANSLATION_ENQUEUE final=true pending=0",
                "LIVE_TRANSLATE_TRANSLATION_START final=true mode=normal chars=64 context=0",
                "LIVE_TRANSLATE_TRANSLATION_DONE final=true chars=24 elapsed=0.200 provider=mlxLLM",
                "LIVE_TRANSLATE_TRANSLATION_ACCEPT final=true",
                "LIVE_TRANSLATE_TTS_START tier=nativeStreaming firstChunk=true",
                "LIVE_TRANSLATE_SESSION_ENDED",
            ],
            require_real=True,
            require_native_asr_partial=True,
            require_tts_first_buffer=True,
            expected_provider="mlxLLM",
        )

        self.assertFalse(report["passed"])
        self.assertFalse(report["gates"]["tts_first_buffer_observed"])

    def test_native_asr_partial_gate_rejects_apple_or_fake_partial(self):
        report = self.analyze_lines(
            [
                "LIVE_TRANSLATE_SESSION_STARTED",
                "LIVE_TRANSLATE_AUDIO_BUFFER count=157 samples=0",
                "LIVE_TRANSLATE_SEGMENT_QUEUED reason=maxDuration samples=32000 voiced=18000 pending=0",
                "LIVE_TRANSLATE_ASR_START tier=nativeStreaming",
                "LIVE_TRANSLATE_ASR_PARTIAL chars=18 elapsed=0.240 tier=nativeStreaming provider=appleSpeech",
                "LIVE_TRANSLATE_ASR_DONE chars=64 elapsed=0.300",
                "LIVE_TRANSLATE_TRANSLATION_ENQUEUE final=true pending=0",
                "LIVE_TRANSLATE_TRANSLATION_START final=true mode=normal chars=64 context=0",
                "LIVE_TRANSLATE_TRANSLATION_DONE final=true chars=24 elapsed=0.200 provider=mlxLLM",
                "LIVE_TRANSLATE_TRANSLATION_ACCEPT final=true",
                "LIVE_TRANSLATE_SESSION_ENDED",
            ],
            require_real=True,
            require_native_asr_partial=True,
            expected_provider="mlxLLM",
        )

        self.assertFalse(report["passed"])
        self.assertEqual(report["counters"]["asr_apple_partials"], 1)
        self.assertEqual(report["counters"]["asr_native_partials"], 0)
        self.assertFalse(report["gates"]["native_asr_partial_observed"])

    def test_apple_buffer_tts_first_chunk_is_measured(self):
        report = self.analyze_lines(
            [
                "LIVE_TRANSLATE_SESSION_STARTED",
                "LIVE_TRANSLATE_AUDIO_BUFFER count=157 samples=0",
                "LIVE_TRANSLATE_SEGMENT_QUEUED reason=flush samples=32000 voiced=18000 pending=0",
                "LIVE_TRANSLATE_ASR_START",
                "LIVE_TRANSLATE_ASR_DONE chars=64 elapsed=0.100",
                "LIVE_TRANSLATE_TRANSLATION_ENQUEUE final=true pending=0",
                "LIVE_TRANSLATE_TRANSLATION_START final=true mode=normal chars=64 context=0",
                "LIVE_TRANSLATE_TRANSLATION_DONE final=true chars=24 elapsed=0.300 provider=mlxLLM",
                "LIVE_TRANSLATE_TRANSLATION_ACCEPT final=true",
                "LIVE_TRANSLATE_TTS_START tier=nativeStreaming firstChunk=true",
                "LIVE_TTS_APPLE_BUFFER_START language=en-US destination=headphonesPreferred chars=24 tier=nativeStreaming firstChunk=true",
                "LIVE_TTS_APPLE_BUFFER_FIRST_CHUNK elapsed=0.180 frames=2048",
                "LIVE_TRANSLATE_SESSION_ENDED",
            ],
            require_real=True,
            expected_provider="mlxLLM",
        )

        self.assertTrue(report["passed"])
        self.assertEqual(report["counters"]["tts_apple_buffer_first_chunks"], 1)
        self.assertEqual(report["metrics"]["first_tts_audio_buffer_seconds"], 0.180)

    def test_replay_ui_pending_when_audio_coverage_is_too_low(self):
        report = self.analyze_lines(
            [
                "LIVE_TRANSLATE_SESSION_STARTED",
                "LIVE_TRANSLATE_AUDIO_BUFFER count=20 samples=0",
                "LIVE_TRANSLATE_SEGMENT_QUEUED reason=maxDuration samples=32000 voiced=18000 pending=0",
                "LIVE_TRANSLATE_ASR_START",
                "LIVE_TRANSLATE_ASR_DONE chars=64 elapsed=0.200",
                "LIVE_TRANSLATE_TRANSLATION_ENQUEUE final=true pending=0",
                "LIVE_TRANSLATE_TRANSLATION_START final=true mode=normal chars=64 context=0",
                "LIVE_TRANSLATE_TRANSLATION_REPLAY_ASSISTED reason=unsupported",
                "LIVE_TRANSLATE_TRANSLATION_DONE final=true chars=30 elapsed=0.020 provider=debugReplay",
                "LIVE_TRANSLATE_TRANSLATION_ACCEPT final=true",
                "LIVE_TRANSLATE_SESSION_ENDED",
            ]
        )

        self.assertFalse(report["passed"])
        self.assertEqual(report["replayUiStatus"], "pending")
        self.assertFalse(report["gates"]["audio_coverage_target"])
        self.assertLess(
            report["metrics"]["audio_coverage_ratio"],
            analyzer.TARGETS["min_audio_coverage_ratio"],
        )

    def test_launch_failure_reports_backend_pending_before_session(self):
        report = self.analyze_lines(
            [
                "ERROR: The application failed to launch. (com.apple.dt.CoreDeviceError error 10002)",
                "NSLocalizedFailureReason = Unable to launch com.vanch.VTranslator because the device was not, or could not be, unlocked.",
                "BSErrorCodeDescription = RequestDenied",
            ],
            require_real=True,
            expected_provider="mlxLLM",
        )

        self.assertFalse(report["passed"])
        self.assertEqual(report["replayUiStatus"], "pending")
        self.assertEqual(report["realBackendStatus"], "pending")
        self.assertEqual(report["launchFailureKind"], "deviceLocked")
        self.assertEqual(
            report["realBackendReason"],
            "Physical device was locked, so the app could not launch.",
        )
        self.assertIn("application failed to launch", report["launchError"])

    def test_console_capture_timeout_after_session_is_not_launch_failure(self):
        report = self.analyze_lines(
            [
                "LIVE_TRANSLATE_SESSION_STARTED",
                "LIVE_TRANSLATE_AUDIO_BUFFER count=157 samples=0",
                "LIVE_TRANSLATE_SEGMENT_QUEUED reason=flush samples=32000 voiced=18000 pending=0",
                "LIVE_TRANSLATE_ASR_START",
                "LIVE_TRANSLATE_ASR_DONE chars=64 elapsed=0.100",
                "LIVE_TRANSLATE_TRANSLATION_ENQUEUE final=true pending=0",
                "LIVE_TRANSLATE_TRANSLATION_START final=true mode=normal chars=64 context=0",
                "LIVE_TRANSLATE_MLX_LOAD_START model=illitan/Hy-MT2-1.8B-4bit",
                "LIVE_TRANSLATE_MLX_LOAD_DONE elapsed=0.100",
                "LIVE_TRANSLATE_MLX_GENERATE_START chars=64 final=true",
                "LIVE_TRANSLATE_MLX_GENERATE_DONE elapsed=0.900 chars=24",
                "LIVE_TRANSLATE_TRANSLATION_DONE final=true chars=24 elapsed=1.100 provider=mlxLLM",
                "LIVE_TRANSLATE_TRANSLATION_ACCEPT final=true",
                "LIVE_TRANSLATE_SESSION_ENDED",
                "ERROR: Command timeout of 90.0 seconds exceeded. Assuming command got stuck and aborting.",
            ],
            require_real=True,
            expected_provider="mlxLLM",
        )

        self.assertTrue(report["passed"])
        self.assertEqual(report["counters"]["capture_timeouts"], 1)
        self.assertEqual(report["counters"]["launch_errors"], 0)
        self.assertIsNone(report["launchError"])
        self.assertEqual(report["realBackendStatus"], "real-backend-pass")

    def test_late_mlx_timeout_after_session_end_is_ignored(self):
        report = self.analyze_lines(
            [
                "LIVE_TRANSLATE_SESSION_STARTED",
                "LIVE_TRANSLATE_AUDIO_BUFFER count=157 samples=0",
                "LIVE_TRANSLATE_SEGMENT_QUEUED reason=flush samples=32000 voiced=18000 pending=0",
                "LIVE_TRANSLATE_ASR_START",
                "LIVE_TRANSLATE_ASR_DONE chars=64 elapsed=0.100",
                "LIVE_TRANSLATE_TRANSLATION_ENQUEUE final=true pending=0",
                "LIVE_TRANSLATE_TRANSLATION_START final=true mode=normal chars=64 context=0",
                "LIVE_TRANSLATE_MLX_LOAD_START model=illitan/Hy-MT2-1.8B-4bit",
                "LIVE_TRANSLATE_MLX_LOAD_DONE elapsed=0.100",
                "LIVE_TRANSLATE_MLX_GENERATE_START chars=64 final=true",
                "LIVE_TRANSLATE_MLX_GENERATE_DONE elapsed=0.900 chars=24",
                "LIVE_TRANSLATE_TRANSLATION_DONE final=true chars=24 elapsed=1.100 provider=mlxLLM",
                "LIVE_TRANSLATE_TRANSLATION_ACCEPT final=true",
                "LIVE_TRANSLATE_SESSION_ENDED",
                "LIVE_TRANSLATE_MLX_LOAD_TIMEOUT seconds=8.0",
                "LIVE_TRANSLATE_MLX_GENERATE_TIMEOUT seconds=8.0",
            ],
            require_real=True,
            expected_provider="mlxLLM",
        )

        self.assertTrue(report["gates"]["no_mlx_timeout"])
        self.assertEqual(report["counters"]["mlx_timeouts"], 0)
        self.assertEqual(report["realBackendStatus"], "real-backend-pass")

    def test_dfn_metrics_and_quality_rates_are_reported(self):
        report = self.analyze_lines(
            [
                "LIVE_TRANSLATE_SESSION_STARTED",
                "LIVE_DFN_LOAD_START path=/tmp/DeepFilterNet",
                "LIVE_DFN_LOAD_DONE version=DeepFilterNet3 sampleRate=48000 elapsed=0.100",
                "LIVE_DFN_STATE state=balanced reason=created budgetPressure=0 oversuppression=0 emptyOutput=0",
                "LIVE_DFN_METRICS state=balanced reason=mixed rawRMS=0.01000 enhancedRMS=0.02500 rawPeak=0.03000 enhancedPeak=0.06000 elapsed=0.0020 budget=0.0640 budgetRatio=0.031 oversuppressed=false modelInput=3072 modelOutput=3072",
                "LIVE_DFN_STATE state=conservative reason=overSuppressed budgetPressure=0 oversuppression=2 emptyOutput=0",
                "LIVE_DFN_METRICS state=conservative reason=overSuppressed rawRMS=0.01200 enhancedRMS=0.00100 rawPeak=0.03000 enhancedPeak=0.00400 elapsed=0.0040 budget=0.0640 budgetRatio=0.063 oversuppressed=true modelInput=3072 modelOutput=3072",
                "LIVE_TRANSLATE_AUDIO_BUFFER count=157 samples=0",
                "LIVE_TRANSLATE_SEGMENT_QUEUED reason=maxDuration samples=32000 voiced=18000 pending=0",
                "LIVE_TRANSLATE_ASR_START",
                "LIVE_TRANSLATE_ASR_ERROR paragraph=A error=No speech was detected. Try speaking closer to the microphone.",
                "LIVE_TRANSLATE_ASR_START",
                "LIVE_TRANSLATE_ASR_DONE chars=64 elapsed=0.300 text=thong nhat keyword",
                "LIVE_TRANSLATE_TRANSLATION_ENQUEUE final=true pending=0",
                "LIVE_TRANSLATE_TRANSLATION_START final=true mode=normal chars=64 context=0",
                "LIVE_TRANSLATE_TRANSLATION_DONE final=true chars=0 empty=true fingerprint=empty elapsed=0.400 provider=mlxLLM",
                "LIVE_TRANSLATE_TRANSLATION_DONE final=true chars=12 empty=false fingerprint=abc123 elapsed=0.500 provider=mlxLLM",
                "LIVE_TRANSLATE_TRANSLATION_DONE final=true chars=12 empty=false fingerprint=abc123 elapsed=0.600 provider=mlxLLM",
                "LIVE_TRANSLATE_TRANSLATION_ACCEPT final=true",
                "LIVE_TRANSLATE_SESSION_ENDED",
            ],
            expected_provider="mlxLLM",
            keywords=["keyword", "missing"],
        )

        self.assertEqual(report["dfnStatus"], "enabled")
        self.assertEqual(report["dfn"]["stateCounts"]["balanced"], 2)
        self.assertEqual(report["dfn"]["stateCounts"]["conservative"], 2)
        self.assertEqual(report["counters"]["dfn_oversuppression"], 1)
        self.assertEqual(report["metrics"]["dfn_processing_p50_seconds"], 0.003)
        self.assertEqual(report["metrics"]["dfn_budget_ratio_p95"], 0.063)
        self.assertEqual(report["metrics"]["asr_no_speech_rate"], 0.5)
        self.assertEqual(report["metrics"]["empty_translation_rate"], 1 / 3)
        self.assertEqual(report["metrics"]["duplicate_translation_rate"], 1 / 3)
        self.assertEqual(report["metrics"]["keyword_retention_score"], 0.5)
        self.assertEqual(report["quality"]["keywordHits"], ["keyword"])

    def test_dfn_baseline_comparison_adds_regression_gates(self):
        baseline = {
            "logPath": "/tmp/baseline.log",
            "metrics": {
                "asr_no_speech_rate": 0.50,
                "empty_translation_rate": 0.20,
                "duplicate_translation_rate": 0.20,
                "keyword_retention_score": 0.80,
            },
        }
        report = self.analyze_lines(
            [
                "LIVE_TRANSLATE_SESSION_STARTED",
                "LIVE_TRANSLATE_AUDIO_BUFFER count=157 samples=0",
                "LIVE_TRANSLATE_SEGMENT_QUEUED reason=maxDuration samples=32000 voiced=18000 pending=0",
                "LIVE_TRANSLATE_ASR_START",
                "LIVE_TRANSLATE_ASR_DONE chars=64 elapsed=0.300 text=keyword",
                "LIVE_TRANSLATE_TRANSLATION_ENQUEUE final=true pending=0",
                "LIVE_TRANSLATE_TRANSLATION_START final=true mode=normal chars=64 context=0",
                "LIVE_TRANSLATE_TRANSLATION_DONE final=true chars=12 empty=false fingerprint=abc123 elapsed=0.500 provider=mlxLLM",
                "LIVE_TRANSLATE_TRANSLATION_ACCEPT final=true",
                "LIVE_TRANSLATE_SESSION_ENDED",
            ],
            expected_provider="mlxLLM",
            baseline_report=baseline,
            keywords=["keyword"],
        )

        self.assertTrue(report["gates"]["asr_no_speech_not_regressed"])
        self.assertTrue(report["gates"]["empty_translation_not_regressed"])
        self.assertTrue(report["gates"]["duplicate_translation_not_regressed"])
        self.assertTrue(report["gates"]["keyword_retention_not_regressed"])
        self.assertEqual(report["dfnComparison"]["baselinePath"], "/tmp/baseline.log")

    def test_dfn_baseline_comparison_flags_quality_regression(self):
        baseline = {
            "metrics": {
                "asr_no_speech_rate": 0.0,
                "empty_translation_rate": 0.0,
                "duplicate_translation_rate": 0.0,
                "keyword_retention_score": 1.0,
            },
        }
        report = self.analyze_lines(
            [
                "LIVE_TRANSLATE_SESSION_STARTED",
                "LIVE_TRANSLATE_AUDIO_BUFFER count=157 samples=0",
                "LIVE_TRANSLATE_SEGMENT_QUEUED reason=maxDuration samples=32000 voiced=18000 pending=0",
                "LIVE_TRANSLATE_ASR_START",
                "LIVE_TRANSLATE_ASR_ERROR paragraph=A error=No speech was detected. Try speaking closer to the microphone.",
                "LIVE_TRANSLATE_TRANSLATION_DONE final=true chars=0 empty=true fingerprint=empty elapsed=0.500 provider=mlxLLM",
                "LIVE_TRANSLATE_SESSION_ENDED",
            ],
            baseline_report=baseline,
            keywords=["keyword"],
        )

        self.assertFalse(report["gates"]["asr_no_speech_not_regressed"])
        self.assertFalse(report["gates"]["empty_translation_not_regressed"])
        self.assertFalse(report["passed"])


if __name__ == "__main__":
    unittest.main()
