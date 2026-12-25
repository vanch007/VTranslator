#!/usr/bin/env python3
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

from PIL import Image


SCRIPT_PATH = Path(__file__).with_name("summarize_live_translate_acceptance.py")
SPEC = importlib.util.spec_from_file_location("summary", SCRIPT_PATH)
summary = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(summary)


class LiveTranslateAcceptanceSummaryTests(unittest.TestCase):
    def test_pending_until_device_real_backend_passes(self):
        with tempfile.TemporaryDirectory() as tmp:
            report_dir = Path(tmp)
            screenshot_path = report_dir / "replay.png"
            image = Image.new("RGB", (390, 844), (0, 8, 8))
            for x in range(40, 180):
                for y in range(180, 230):
                    image.putpixel((x, y), (0, 210, 220))
            for x in range(26, 38):
                for y in range(116, 128):
                    image.putpixel((x, y), (235, 36, 30))
            image.save(screenshot_path)
            (report_dir / "live-translate-replay-2026-07-07-000001.json").write_text(
                json.dumps(
                    {
                        "replayUiStatus": "pass",
                        "realBackendStatus": "pending",
                        "realBackendReason": "Replay-assisted translations were used for UI validation.",
                        "screenshotPath": str(screenshot_path),
                        "acceptedTranslations": 9,
                        "asrSegments": 9,
                        "translationP50Seconds": 0.019,
                        "translationP95Seconds": 0.020,
                        "staleDropRate": 0.0,
                        "maxQueueDepth": 0,
                        "metrics": {
                            "audio_coverage_ratio": 1.002,
                            "accepted_translations_per_minute": 27.0,
                            "asr_p50_seconds": 0.002,
                            "max_pending_segments": 0,
                            "max_pending_translations": 0,
                            "estimated_audio_seconds_seen": 20.032,
                        },
                    }
                ),
                encoding="utf-8",
            )
            (report_dir / "apple-translation-smoke-2026-07-07-000001.json").write_text(
                json.dumps(
                    {
                        "overallStatus": "pending",
                        "evidenceLevel": "pending",
                        "diagnostic": {
                            "error": "English to Chinese is unsupported by Apple Translation on this runtime."
                        },
                    }
                ),
                encoding="utf-8",
            )
            (report_dir / "live-translate-device-replay-2026-07-07-000001.json").write_text(
                json.dumps(
                    {
                        "realBackendStatus": "pending",
                        "realBackendReason": "Physical device was locked, so the app could not launch.",
                        "launchFailureKind": "deviceLocked",
                    }
                ),
                encoding="utf-8",
            )
            (report_dir / "live-translate-acceptance-run.json").write_text(
                json.dumps(
                    {
                        "audio": "fixture.wav",
                        "sourceLanguage": "en",
                        "targetLanguage": "zh",
                        "strict": False,
                        "skipSimulator": False,
                        "skipAppleSmoke": False,
                        "skipDevice": False,
                    }
                ),
                encoding="utf-8",
            )

            result = summary.build_summary(report_dir)

            self.assertEqual(result["overallStatus"], "pending")
            self.assertEqual(result["workflowManifest"], str(report_dir / "live-translate-acceptance-run.json"))
            self.assertEqual(result["summary"]["workflowManifest"]["status"], "pass")
            self.assertEqual(result["summary"]["workflowManifest"]["sourceLanguage"], "en")
            self.assertEqual(result["summary"]["simulatorReplayUi"], "pass")
            self.assertEqual(result["summary"]["deviceLaunchFailure"], "deviceLocked")
            self.assertEqual(result["summary"]["screenshotInspection"]["status"], "pass")
            realtime = result["summary"]["simulatorRealtimeMetrics"]
            self.assertEqual(realtime["status"], "pass")
            self.assertEqual(realtime["acceptedTranslations"], 9)
            self.assertEqual(realtime["asrSegments"], 9)
            self.assertEqual(realtime["acceptedTranslationsPerMinute"], 27.0)
            self.assertEqual(realtime["audioCoverageRatio"], 1.002)
            self.assertEqual(realtime["translationP95Seconds"], 0.020)
            self.assertEqual(realtime["maxPendingTranslations"], 0)
            statuses = {item["id"]: item["status"] for item in result["requirements"]}
            self.assertEqual(statuses["simulator_local_audio_replay"], "pass")
            self.assertEqual(statuses["simulator_visual_clean"], "pass")
            self.assertEqual(statuses["device_mlx_real_backend"], "pending")
            self.assertEqual(statuses["apple_beta_style_acceptance"], "pending")
            action_ids = [action["id"] for action in result["nextActions"]]
            self.assertNotIn("confirm_simulator_apple_translation_or_use_device", action_ids)
            self.assertIn("run_physical_mlx_real_backend_replay", action_ids)
            self.assertEqual(
                result["decisionNotes"][0]["id"],
                "simulator_apple_translation_unsupported",
            )
            device_action = next(
                action for action in result["nextActions"] if action["id"] == "run_physical_mlx_real_backend_replay"
            )
            self.assertIn("Unlock paired iPhone", device_action["title"])
            self.assertIn("Scripts/run_live_translate_acceptance.sh", device_action["command"])
            self.assertIn("LIVE_TRANSLATE_ACCEPTANCE_SKIP_SIMULATOR=1", device_action["command"])
            self.assertIn("LIVE_TRANSLATE_ACCEPTANCE_SKIP_APPLE_SMOKE=1", device_action["command"])
            markdown_path = report_dir / "summary.md"
            summary.write_markdown(result, markdown_path)
            markdown = markdown_path.read_text(encoding="utf-8")
            self.assertIn("## Workflow Run", markdown)
            self.assertIn("| Languages | `en -> zh` |", markdown)
            self.assertIn("## Simulator Realtime Metrics", markdown)
            self.assertIn("| Accepted translations/min | `27.0` |", markdown)
            self.assertIn("| Accepted translations / ASR segments | `9 / 9` |", markdown)
            self.assertIn("| Translation p95 | `0.020s` |", markdown)

    def test_simulator_realtime_metrics_pending_when_missing_latency(self):
        result = summary.build_simulator_realtime_metrics(
            {
                "replayUiStatus": "pass",
                "metrics": {
                    "audio_coverage_ratio": 1.0,
                    "accepted_translations_per_minute": 8.0,
                },
            }
        )

        self.assertEqual(result["status"], "pending")
        self.assertIn("asrP50Seconds", result["reason"])

    def test_missing_apple_smoke_keeps_apple_smoke_next_action(self):
        with tempfile.TemporaryDirectory() as tmp:
            report_dir = Path(tmp)
            screenshot_path = report_dir / "replay.png"
            image = Image.new("RGB", (390, 844), (0, 8, 8))
            for x in range(40, 180):
                for y in range(180, 230):
                    image.putpixel((x, y), (0, 210, 220))
            for x in range(26, 38):
                for y in range(116, 128):
                    image.putpixel((x, y), (235, 36, 30))
            image.save(screenshot_path)
            (report_dir / "live-translate-replay-2026-07-07-000001.json").write_text(
                json.dumps(
                    {
                        "replayUiStatus": "pass",
                        "realBackendStatus": "pending",
                        "screenshotPath": str(screenshot_path),
                    }
                ),
                encoding="utf-8",
            )

            result = summary.build_summary(report_dir)

            action_ids = [action["id"] for action in result["nextActions"]]
            self.assertIn("confirm_simulator_apple_translation_or_use_device", action_ids)

    def test_acceptance_passes_only_with_device_real_backend(self):
        with tempfile.TemporaryDirectory() as tmp:
            report_dir = Path(tmp)
            screenshot_path = report_dir / "replay.png"
            image = Image.new("RGB", (390, 844), (0, 8, 8))
            for x in range(40, 180):
                for y in range(180, 230):
                    image.putpixel((x, y), (0, 210, 220))
            for x in range(26, 38):
                for y in range(116, 128):
                    image.putpixel((x, y), (235, 36, 30))
            image.save(screenshot_path)
            (report_dir / "live-translate-replay-2026-07-07-000001.json").write_text(
                json.dumps(
                    {
                        "replayUiStatus": "pass",
                        "realBackendStatus": "pending",
                        "screenshotPath": str(screenshot_path),
                    }
                ),
                encoding="utf-8",
            )
            (report_dir / "live-translate-device-replay-2026-07-07-000001.json").write_text(
                json.dumps(
                    {
                        "realBackendStatus": "real-backend-pass",
                        "evidenceLevel": "real-backend-pass",
                        "passed": True,
                        "providerCounts": {"mlxLLM": 3},
                        "acceptedTranslations": 3,
                        "asrSegments": 3,
                        "maxQueueDepth": 0,
                        "metrics": {
                            "audio_coverage_ratio": 1.0,
                            "accepted_translations_per_minute": 9.0,
                            "asr_p50_seconds": 0.2,
                            "translation_p50_seconds": 0.8,
                            "translation_p95_seconds": 1.0,
                            "stale_drop_rate": 0.0,
                            "max_pending_segments": 0,
                            "max_pending_translations": 0,
                        },
                        "gates": {
                            "translation_p50_target": True,
                            "stale_drop_rate_target": True,
                        },
                    }
                ),
                encoding="utf-8",
            )

            result = summary.build_summary(report_dir)

            self.assertEqual(result["overallStatus"], "pass")
            statuses = {item["id"]: item["status"] for item in result["requirements"]}
            self.assertEqual(statuses["device_mlx_real_backend"], "pass")
            self.assertEqual(statuses["apple_beta_style_acceptance"], "pass")
            device_realtime = result["summary"]["deviceRealtimeMetrics"]
            self.assertEqual(device_realtime["status"], "pass")
            self.assertEqual(device_realtime["evidenceLevel"], "real-backend-pass")
            self.assertEqual(device_realtime["translationP50Seconds"], 0.8)
            self.assertEqual(device_realtime["pendingGates"], [])
            device_requirement = next(
                item for item in result["requirements"] if item["id"] == "device_mlx_real_backend"
            )
            self.assertIn("all realtime gates are passing", device_requirement["detail"])
            self.assertEqual(result["nextActions"], [])

    def test_acceptance_pending_when_device_provider_observed_but_realtime_gates_fail(self):
        with tempfile.TemporaryDirectory() as tmp:
            report_dir = Path(tmp)
            screenshot_path = report_dir / "replay.png"
            image = Image.new("RGB", (390, 844), (0, 8, 8))
            for x in range(40, 180):
                for y in range(180, 230):
                    image.putpixel((x, y), (0, 210, 220))
            for x in range(26, 38):
                for y in range(116, 128):
                    image.putpixel((x, y), (235, 36, 30))
            image.save(screenshot_path)
            (report_dir / "live-translate-replay-2026-07-07-000001.json").write_text(
                json.dumps(
                    {
                        "replayUiStatus": "pass",
                        "realBackendStatus": "pending",
                        "screenshotPath": str(screenshot_path),
                    }
                ),
                encoding="utf-8",
            )
            (report_dir / "live-translate-device-replay-2026-07-07-000001.json").write_text(
                json.dumps(
                    {
                        "realBackendStatus": "real-backend-pass",
                        "evidenceLevel": "pending",
                        "passed": False,
                        "providerCounts": {"mlxLLM": 2},
                        "gates": {
                            "translation_p50_target": False,
                            "stale_drop_rate_target": False,
                            "provider_is_mlxLLM": True,
                        },
                    }
                ),
                encoding="utf-8",
            )

            result = summary.build_summary(report_dir)

            self.assertEqual(result["overallStatus"], "pending")
            statuses = {item["id"]: item["status"] for item in result["requirements"]}
            self.assertEqual(statuses["device_mlx_real_backend"], "pending")
            self.assertEqual(statuses["apple_beta_style_acceptance"], "pending")
            device_requirement = next(
                item for item in result["requirements"] if item["id"] == "device_mlx_real_backend"
            )
            self.assertIn("realtime gates are still pending", device_requirement["detail"])
            self.assertIn("translation_p50_target", device_requirement["detail"])
            device_action = next(
                action for action in result["nextActions"] if action["id"] == "run_physical_mlx_real_backend_replay"
            )
            self.assertIn("realtime tuning", device_action["title"])

    def test_screenshot_pending_without_live_indicator(self):
        with tempfile.TemporaryDirectory() as tmp:
            report_dir = Path(tmp)
            screenshot_path = report_dir / "replay.png"
            image = Image.new("RGB", (390, 844), (0, 8, 8))
            for x in range(40, 180):
                for y in range(180, 230):
                    image.putpixel((x, y), (0, 210, 220))
            image.save(screenshot_path)

            inspection = summary.inspect_screenshot(screenshot_path)

            self.assertEqual(inspection["status"], "pending")
            self.assertEqual(inspection["reason"], "screenshot is missing the live session indicator")


if __name__ == "__main__":
    unittest.main()
