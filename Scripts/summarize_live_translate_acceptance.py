#!/usr/bin/env python3
import argparse
import json
from datetime import datetime, timezone
from pathlib import Path

try:
    from PIL import Image, ImageStat
except ImportError:  # pragma: no cover - exercised only when Pillow is unavailable.
    Image = None
    ImageStat = None


def newest_json(report_dir, pattern):
    matches = sorted(Path(report_dir).glob(pattern), key=lambda p: p.stat().st_mtime, reverse=True)
    return matches[0] if matches else None


def read_json(path):
    if not path:
        return None
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None


def status_from(condition):
    return "pass" if condition else "pending"


def full_acceptance_workflow_command():
    return 'Scripts/run_live_translate_acceptance.sh "<path-to-audio-file>"'


def simulator_only_workflow_command():
    return '''LIVE_TRANSLATE_ACCEPTANCE_SKIP_APPLE_SMOKE=1 \\
LIVE_TRANSLATE_ACCEPTANCE_SKIP_DEVICE=1 \\
Scripts/run_live_translate_acceptance.sh "<path-to-audio-file>"'''


def apple_smoke_only_workflow_command():
    return '''LIVE_TRANSLATE_ACCEPTANCE_SKIP_SIMULATOR=1 \\
LIVE_TRANSLATE_ACCEPTANCE_SKIP_DEVICE=1 \\
Scripts/run_live_translate_acceptance.sh "<path-to-audio-file>"'''


def device_only_workflow_command():
    return '''LIVE_TRANSLATE_ACCEPTANCE_SKIP_SIMULATOR=1 \\
LIVE_TRANSLATE_ACCEPTANCE_SKIP_APPLE_SMOKE=1 \\
Scripts/run_live_translate_acceptance.sh "<path-to-audio-file>"'''


def apple_translation_is_known_unsupported(apple):
    if not apple:
        return False
    diagnostic = apple.get("diagnostic") or {}
    values = [
        apple.get("overallStatus"),
        apple.get("evidenceLevel"),
        diagnostic.get("error"),
        diagnostic.get("availability"),
        diagnostic.get("languageAvailability"),
    ]
    combined = " ".join(str(value).lower() for value in values if value)
    return "unsupported" in combined or "not supported" in combined


def build_decision_notes(apple):
    notes = []
    if apple_translation_is_known_unsupported(apple):
        notes.append(
            {
                "id": "simulator_apple_translation_unsupported",
                "status": "pending",
                "message": "Simulator Apple Translation has already reported this language pair as unsupported; use physical MLX replay for real-backend evidence.",
            }
        )
    return notes


def metric_value(report, top_level_key, metrics_key=None):
    if not report:
        return None
    if top_level_key in report:
        return report.get(top_level_key)
    metrics = report.get("metrics") or {}
    return metrics.get(metrics_key or top_level_key)


def build_simulator_realtime_metrics(simulator):
    if not simulator:
        return {
            "status": "pending",
            "reason": "missing simulator replay report",
        }

    metrics = {
        "status": "pass" if simulator.get("replayUiStatus") == "pass" else "pending",
        "audioCoverageRatio": metric_value(simulator, "audioCoverageRatio", "audio_coverage_ratio"),
        "acceptedTranslationsPerMinute": metric_value(
            simulator,
            "acceptedTranslationsPerMinute",
            "accepted_translations_per_minute",
        ),
        "asrP50Seconds": metric_value(simulator, "asrP50Seconds", "asr_p50_seconds"),
        "translationP50Seconds": metric_value(simulator, "translationP50Seconds", "translation_p50_seconds"),
        "translationP95Seconds": metric_value(simulator, "translationP95Seconds", "translation_p95_seconds"),
        "staleDropRate": metric_value(simulator, "staleDropRate", "stale_drop_rate"),
        "maxQueueDepth": metric_value(simulator, "maxQueueDepth"),
        "maxPendingSegments": metric_value(simulator, "maxPendingSegments", "max_pending_segments"),
        "maxPendingTranslations": metric_value(
            simulator,
            "maxPendingTranslations",
            "max_pending_translations",
        ),
        "acceptedTranslations": simulator.get("acceptedTranslations"),
        "asrSegments": simulator.get("asrSegments"),
        "estimatedAudioSecondsSeen": metric_value(
            simulator,
            "estimatedAudioSecondsSeen",
            "estimated_audio_seconds_seen",
        ),
    }
    missing = [
        key
        for key in (
            "audioCoverageRatio",
            "acceptedTranslationsPerMinute",
            "asrP50Seconds",
            "translationP50Seconds",
            "translationP95Seconds",
        )
        if metrics.get(key) is None
    ]
    if missing:
        metrics["status"] = "pending"
        metrics["reason"] = "missing metrics: " + ", ".join(missing)
    else:
        metrics["reason"] = "simulator replay includes realtime coverage, throughput, latency, and queue metrics"
    return metrics


def pending_gate_names(report):
    gates = (report or {}).get("gates") or {}
    return [key for key, value in gates.items() if not value]


def device_realtime_reason(device):
    if not device:
        return "Physical-device real backend evidence is missing."
    if (
        device.get("realBackendStatus") == "real-backend-pass"
        and device.get("evidenceLevel") == "real-backend-pass"
        and device.get("passed") is True
    ):
        return "Physical MLX provider handled the replay without assistance and all realtime gates are passing."
    if device.get("launchFailureKind") == "deviceLocked":
        return "Physical device launch was denied while the iPhone was locked."
    pending_gates = pending_gate_names(device)
    if device.get("realBackendStatus") == "real-backend-pass" and pending_gates:
        return "Physical MLX provider was observed, but realtime gates are still pending: " + ", ".join(pending_gates)
    return device.get("realBackendReason") or "Physical-device real backend evidence is pending."


def build_device_realtime_metrics(device):
    if not device:
        return {
            "status": "pending",
            "reason": "missing physical device replay report",
        }
    metrics = device.get("metrics") or {}
    pending_gates = pending_gate_names(device)
    return {
        "status": "pass" if device.get("passed") is True else "pending",
        "realBackendStatus": device.get("realBackendStatus"),
        "evidenceLevel": device.get("evidenceLevel"),
        "providerCounts": device.get("providerCounts") or device.get("translationProviders") or {},
        "audioCoverageRatio": metrics.get("audio_coverage_ratio"),
        "acceptedTranslationsPerMinute": metrics.get("accepted_translations_per_minute"),
        "asrP50Seconds": metrics.get("asr_p50_seconds"),
        "translationP50Seconds": metrics.get("translation_p50_seconds"),
        "translationP95Seconds": metrics.get("translation_p95_seconds"),
        "staleDropRate": metrics.get("stale_drop_rate"),
        "maxQueueDepth": device.get("maxQueueDepth"),
        "maxPendingSegments": metrics.get("max_pending_segments"),
        "maxPendingTranslations": metrics.get("max_pending_translations"),
        "acceptedTranslations": device.get("acceptedTranslations"),
        "asrSegments": device.get("asrSegments"),
        "pendingGates": pending_gates,
        "reason": device_realtime_reason(device),
    }


def build_next_actions(simulator, apple, device, statuses):
    actions = []
    if not statuses["simulator_ui_pass"]:
        actions.append(
            {
                "id": "run_simulator_local_audio_replay",
                "priority": 1,
                "title": "Run simulator local-audio replay",
                "status": "pending",
                "reason": "Simulator replay UI evidence is missing or pending.",
                "command": full_acceptance_workflow_command(),
            }
        )
        return actions

    if not statuses["simulator_clean_screenshot"]:
        actions.append(
            {
                "id": "rerun_simulator_replay_for_clean_screenshot",
                "priority": 1,
                "title": "Rerun simulator replay and capture a clean screenshot",
                "status": "pending",
                "reason": "The replay ran, but visual evidence is missing or did not match the live session UI.",
                "command": simulator_only_workflow_command(),
            }
        )

    apple_error = ""
    if apple and apple.get("diagnostic"):
        apple_error = apple.get("diagnostic", {}).get("error", "")
    if (
        not statuses["apple_translation_pass"]
        and not statuses["simulator_real_backend_pass"]
        and not statuses["device_real_backend_pass"]
        and not apple_translation_is_known_unsupported(apple)
    ):
        actions.append(
            {
                "id": "confirm_simulator_apple_translation_or_use_device",
                "priority": 2,
                "title": "Treat simulator Apple Translation as unavailable for this pair",
                "status": "pending",
                "reason": apple_error
                or "Simulator Apple Translation real-backend evidence is missing or pending.",
                "command": apple_smoke_only_workflow_command(),
            }
        )

    if not statuses["device_real_backend_pass"]:
        launch_failure = device.get("launchFailureKind") if device else None
        if launch_failure == "deviceLocked":
            title = "Unlock paired iPhone and rerun physical MLX replay"
            reason = "Physical device launch was denied while the iPhone was locked."
        elif device and device.get("realBackendStatus") == "real-backend-pass":
            title = "Rerun physical MLX replay after realtime tuning"
            reason = device_realtime_reason(device)
        elif device:
            title = "Rerun or inspect physical MLX replay"
            reason = device_realtime_reason(device)
        else:
            title = "Run physical MLX replay"
            reason = "Physical-device real backend evidence is missing."
        actions.append(
            {
                "id": "run_physical_mlx_real_backend_replay",
                "priority": 3,
                "title": title,
                "status": "pending",
                "reason": reason,
                "command": device_only_workflow_command(),
            }
        )

    return actions


def inspect_screenshot(path):
    if not path:
        return {
            "status": "pending",
            "reason": "missing screenshot",
        }
    screenshot_path = Path(path)
    if not screenshot_path.exists():
        return {
            "status": "pending",
            "reason": "screenshot file missing",
        }
    if Image is None or ImageStat is None:
        return {
            "status": "pending",
            "reason": "Pillow is unavailable for screenshot inspection",
        }
    try:
        image = Image.open(screenshot_path).convert("RGB")
    except OSError as error:
        return {
            "status": "pending",
            "reason": f"screenshot unreadable: {error}",
        }
    width, height = image.size
    stat = ImageStat.Stat(image)
    channel_span = max(high - low for low, high in stat.extrema)
    thumbnail = image.resize((120, 260))
    if hasattr(thumbnail, "get_flattened_data"):
        pixels = list(thumbnail.get_flattened_data())
    else:
        pixels = list(thumbnail.getdata())
    cyan_pixels = sum(1 for red, green, blue in pixels if green > 120 and blue > 120 and red < 90)
    live_red_pixels = sum(1 for red, green, blue in pixels if red > 180 and green < 95 and blue < 95)
    dark_pixels = sum(1 for red, green, blue in pixels if red < 28 and green < 38 and blue < 38)
    total = len(pixels)

    if width < 300 or height < 500:
        status = "pending"
        reason = f"screenshot too small: {width}x{height}"
    elif channel_span < 40:
        status = "pending"
        reason = "screenshot appears blank or low-contrast"
    elif dark_pixels / total < 0.20:
        status = "pending"
        reason = "screenshot does not look like the dark live translation session"
    elif cyan_pixels < 20:
        status = "pending"
        reason = "screenshot is missing the live translation accent/text signal"
    elif live_red_pixels < 2:
        status = "pending"
        reason = "screenshot is missing the live session indicator"
    else:
        status = "pass"
        reason = "screenshot has iPhone dimensions, nonblank content, dark session surface, live accent text, and live indicator"

    return {
        "status": status,
        "reason": reason,
        "width": width,
        "height": height,
        "cyanSamplePixels": cyan_pixels,
        "liveRedSamplePixels": live_red_pixels,
        "darkSamplePixels": dark_pixels,
        "samplePixels": total,
    }


def build_summary(report_dir):
    simulator_path = newest_json(report_dir, "live-translate-replay-*.json")
    apple_path = newest_json(report_dir, "apple-translation-smoke-*.json")
    device_path = newest_json(report_dir, "live-translate-device-replay-*.json")
    manifest_path = newest_json(report_dir, "live-translate-acceptance-run*.json")

    simulator = read_json(simulator_path)
    apple = read_json(apple_path)
    device = read_json(device_path)
    manifest = read_json(manifest_path)

    simulator_ui_pass = simulator and simulator.get("replayUiStatus") == "pass"
    screenshot_inspection = inspect_screenshot(simulator.get("screenshotPath") if simulator else None)
    simulator_clean_screenshot = screenshot_inspection["status"] == "pass"
    simulator_real_backend_pass = simulator and simulator.get("realBackendStatus") == "real-backend-pass"
    apple_translation_pass = apple and apple.get("evidenceLevel") == "apple-translation-pass"
    device_real_backend_pass = (
        device
        and device.get("realBackendStatus") == "real-backend-pass"
        and device.get("evidenceLevel") == "real-backend-pass"
        and device.get("passed") is True
    )
    apple_beta_parity = bool(simulator_ui_pass and device_real_backend_pass)
    simulator_realtime_metrics = build_simulator_realtime_metrics(simulator)
    device_realtime_metrics = build_device_realtime_metrics(device)
    status_flags = {
        "simulator_ui_pass": simulator_ui_pass,
        "simulator_clean_screenshot": simulator_clean_screenshot,
        "simulator_real_backend_pass": simulator_real_backend_pass,
        "apple_translation_pass": apple_translation_pass,
        "device_real_backend_pass": device_real_backend_pass,
    }

    requirements = [
        {
            "id": "simulator_local_audio_replay",
            "label": "Simulator local-audio Live Translate replay runs",
            "status": status_from(simulator_ui_pass),
            "evidence": str(simulator_path) if simulator_path else "missing evidence",
            "detail": simulator.get("realBackendReason") if simulator else "missing evidence",
        },
        {
            "id": "simulator_visual_clean",
            "label": "Simulator visual screenshot shows a nonblank live translation session",
            "status": status_from(simulator_clean_screenshot),
            "evidence": simulator.get("screenshotPath") if simulator else "missing evidence",
            "detail": screenshot_inspection["reason"],
        },
        {
            "id": "simulator_apple_translation_real_backend",
            "label": "Simulator Apple Translation backend supports the requested pair",
            "status": status_from(apple_translation_pass or simulator_real_backend_pass),
            "evidence": str(apple_path) if apple_path else "missing evidence",
            "detail": (
                apple.get("diagnostic", {}).get("error")
                if apple and apple.get("diagnostic")
                else "missing evidence"
            ),
        },
        {
            "id": "device_mlx_real_backend",
            "label": "Physical iPhone MLX backend translates replay without assistance and passes realtime gates",
            "status": status_from(device_real_backend_pass),
            "evidence": str(device_path) if device_path else "missing evidence",
            "detail": device_realtime_reason(device) if device else "missing evidence",
        },
        {
            "id": "apple_beta_style_acceptance",
            "label": "Apple beta-style realtime translation acceptance",
            "status": status_from(apple_beta_parity),
            "evidence": str(device_path) if device_path else "missing evidence",
            "detail": (
                "Requires simulator UI pass plus physical-device real backend pass."
                if not apple_beta_parity
                else "Simulator UI and physical real backend realtime gates are both passing."
            ),
        },
    ]

    return {
        "generatedAt": datetime.now(timezone.utc).isoformat(),
        "reportDir": str(Path(report_dir).resolve()),
        "overallStatus": status_from(apple_beta_parity),
        "simulatorReport": str(simulator_path) if simulator_path else None,
        "appleTranslationSmokeReport": str(apple_path) if apple_path else None,
        "deviceReport": str(device_path) if device_path else None,
        "workflowManifest": str(manifest_path) if manifest_path else None,
        "summary": {
            "simulatorReplayUi": "pass" if simulator_ui_pass else "pending",
            "simulatorRealBackend": simulator.get("realBackendStatus") if simulator else "missing evidence",
            "appleTranslationSmoke": apple.get("overallStatus") if apple else "missing evidence",
            "deviceRealBackend": device.get("realBackendStatus") if device else "missing evidence",
            "deviceLaunchFailure": device.get("launchFailureKind") if device else None,
            "screenshotInspection": screenshot_inspection,
            "simulatorRealtimeMetrics": simulator_realtime_metrics,
            "deviceRealtimeMetrics": device_realtime_metrics,
            "workflowManifest": {
                "status": "pass" if manifest else "pending",
                "audio": manifest.get("audio") if manifest else None,
                "sourceLanguage": manifest.get("sourceLanguage") if manifest else None,
                "targetLanguage": manifest.get("targetLanguage") if manifest else None,
                "strict": manifest.get("strict") if manifest else None,
                "skipSimulator": manifest.get("skipSimulator") if manifest else None,
                "skipAppleSmoke": manifest.get("skipAppleSmoke") if manifest else None,
                "skipDevice": manifest.get("skipDevice") if manifest else None,
            },
        },
        "requirements": requirements,
        "decisionNotes": build_decision_notes(apple),
        "nextActions": build_next_actions(simulator, apple, device, status_flags),
    }


def format_metric(value, precision=3, suffix=""):
    if value is None:
        return "missing evidence"
    if isinstance(value, bool):
        return str(value).lower()
    if isinstance(value, (int, float)):
        return f"{value:.{precision}f}{suffix}"
    return str(value)


def write_markdown(summary, path):
    lines = [
        "# Live Translate Acceptance Summary",
        "",
        f"Generated: `{summary['generatedAt']}`",
        f"Overall: `{summary['overallStatus']}`",
        "",
        "## Latest Evidence",
        "",
        f"- Simulator replay: `{summary['simulatorReport'] or 'missing evidence'}`",
        f"- Apple Translation smoke: `{summary['appleTranslationSmokeReport'] or 'missing evidence'}`",
        f"- Device replay: `{summary['deviceReport'] or 'missing evidence'}`",
        f"- Workflow manifest: `{summary['workflowManifest'] or 'missing evidence'}`",
        "",
        "## Status",
        "",
        "| Requirement | Status | Evidence | Detail |",
        "| --- | --- | --- | --- |",
    ]
    for item in summary["requirements"]:
        lines.append(
            f"| {item['label']} | `{item['status']}` | `{item['evidence']}` | {item['detail'] or 'none'} |"
        )
    manifest = summary.get("summary", {}).get("workflowManifest", {})
    if manifest.get("status") == "pass":
        lines.extend(
            [
                "",
                "## Workflow Run",
                "",
                "| Field | Value |",
                "| --- | --- |",
                f"| Audio | `{manifest.get('audio') or 'missing evidence'}` |",
                f"| Languages | `{manifest.get('sourceLanguage') or 'unknown'} -> {manifest.get('targetLanguage') or 'unknown'}` |",
                f"| Strict | `{manifest.get('strict')}` |",
                f"| Skipped stages | `simulator={manifest.get('skipSimulator')}, appleSmoke={manifest.get('skipAppleSmoke')}, device={manifest.get('skipDevice')}` |",
            ]
        )
    realtime = summary.get("summary", {}).get("simulatorRealtimeMetrics", {})
    if realtime:
        lines.extend(
            [
                "",
                "## Simulator Realtime Metrics",
                "",
                f"Status: `{realtime.get('status', 'pending')}`",
                "",
                "| Metric | Value |",
                "| --- | --- |",
                f"| Audio coverage | `{format_metric(realtime.get('audioCoverageRatio'), 3)}` |",
                f"| Accepted translations/min | `{format_metric(realtime.get('acceptedTranslationsPerMinute'), 1)}` |",
                f"| ASR p50 | `{format_metric(realtime.get('asrP50Seconds'), 3, 's')}` |",
                f"| Translation p50 | `{format_metric(realtime.get('translationP50Seconds'), 3, 's')}` |",
                f"| Translation p95 | `{format_metric(realtime.get('translationP95Seconds'), 3, 's')}` |",
                f"| Stale drop rate | `{format_metric(realtime.get('staleDropRate'), 3)}` |",
                f"| Max queue depth | `{format_metric(realtime.get('maxQueueDepth'), 0)}` |",
                f"| Max pending segments | `{format_metric(realtime.get('maxPendingSegments'), 0)}` |",
                f"| Max pending translations | `{format_metric(realtime.get('maxPendingTranslations'), 0)}` |",
                f"| Accepted translations / ASR segments | `{format_metric(realtime.get('acceptedTranslations'), 0)} / {format_metric(realtime.get('asrSegments'), 0)}` |",
                f"| Estimated audio seen | `{format_metric(realtime.get('estimatedAudioSecondsSeen'), 3, 's')}` |",
                f"| Reason | {realtime.get('reason') or 'none'} |",
            ]
        )
    device_realtime = summary.get("summary", {}).get("deviceRealtimeMetrics", {})
    if device_realtime:
        lines.extend(
            [
                "",
                "## Physical Device Realtime Metrics",
                "",
                f"Status: `{device_realtime.get('status', 'pending')}`",
                "",
                "| Metric | Value |",
                "| --- | --- |",
                f"| Real backend | `{device_realtime.get('realBackendStatus') or 'missing evidence'}` |",
                f"| Evidence | `{device_realtime.get('evidenceLevel') or 'missing evidence'}` |",
                f"| Providers | `{json.dumps(device_realtime.get('providerCounts') or {}, ensure_ascii=False)}` |",
                f"| Audio coverage | `{format_metric(device_realtime.get('audioCoverageRatio'), 3)}` |",
                f"| Accepted translations/min | `{format_metric(device_realtime.get('acceptedTranslationsPerMinute'), 1)}` |",
                f"| ASR p50 | `{format_metric(device_realtime.get('asrP50Seconds'), 3, 's')}` |",
                f"| Translation p50 | `{format_metric(device_realtime.get('translationP50Seconds'), 3, 's')}` |",
                f"| Translation p95 | `{format_metric(device_realtime.get('translationP95Seconds'), 3, 's')}` |",
                f"| Stale drop rate | `{format_metric(device_realtime.get('staleDropRate'), 3)}` |",
                f"| Max queue depth | `{format_metric(device_realtime.get('maxQueueDepth'), 0)}` |",
                f"| Accepted translations / ASR segments | `{format_metric(device_realtime.get('acceptedTranslations'), 0)} / {format_metric(device_realtime.get('asrSegments'), 0)}` |",
                f"| Pending gates | `{', '.join(device_realtime.get('pendingGates') or []) or 'none'}` |",
                f"| Reason | {device_realtime.get('reason') or 'none'} |",
            ]
        )
    if summary.get("decisionNotes"):
        lines.extend(["", "## Decision Notes", ""])
        for note in summary["decisionNotes"]:
            lines.append(f"- `{note['status']}` {note['message']}")
    lines.extend(["", "## Next Actions", ""])
    if summary["nextActions"]:
        for index, action in enumerate(summary["nextActions"], start=1):
            lines.extend(
                [
                    f"### {index}. {action['title']}",
                    "",
                    f"Status: `{action['status']}`",
                    "",
                    f"Reason: {action['reason']}",
                    "",
                    "```bash",
                    action["command"],
                    "```",
                    "",
                ]
            )
    else:
        lines.append("No next action. All required acceptance evidence is passing.")
    Path(path).write_text("\n".join(lines) + "\n", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description="Summarize VTranslator Live Translate acceptance evidence.")
    parser.add_argument(
        "--report-dir",
        default="Reports/live-translate-replay",
        help="Directory containing replay/smoke JSON reports.",
    )
    parser.add_argument("--json", default="Reports/live-translate-replay/live-translate-acceptance-latest.json")
    parser.add_argument("--markdown", default="Reports/live-translate-replay/live-translate-acceptance-latest.md")
    args = parser.parse_args()

    summary = build_summary(args.report_dir)
    Path(args.json).parent.mkdir(parents=True, exist_ok=True)
    Path(args.markdown).parent.mkdir(parents=True, exist_ok=True)
    Path(args.json).write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    write_markdown(summary, args.markdown)
    print(json.dumps({"overallStatus": summary["overallStatus"], "json": args.json, "markdown": args.markdown}, indent=2))


if __name__ == "__main__":
    main()
