#!/usr/bin/env python3
import argparse
import json
import re
from datetime import datetime, timezone
from pathlib import Path
from statistics import median


TARGETS = {
    "first_asr_partial_seconds": 1.0,
    "first_tts_audio_buffer_seconds": 1.2,
    "first_translation_seconds": 1.6,
    "translation_p50_seconds": 1.5,
    "translation_p95_seconds": 3.0,
    "asr_p50_seconds": 1.2,
    "max_stale_drop_rate": 0.25,
    "max_pending_segments": 3,
    "max_pending_translations": 2,
    "min_audio_coverage_ratio": 0.80,
    "min_accepted_translations_per_minute": 6.0,
}


def percentile(values, fraction):
    if not values:
        return None
    ordered = sorted(values)
    index = min(len(ordered) - 1, max(0, round((len(ordered) - 1) * fraction)))
    return ordered[index]


def float_value(line, name):
    match = re.search(rf"{name}=([0-9]+(?:\.[0-9]+)?)", line)
    return float(match.group(1)) if match else None


def int_value(line, name):
    match = re.search(rf"{name}=([0-9]+)", line)
    return int(match.group(1)) if match else None


def bool_value(line, name):
    match = re.search(rf"{name}=(true|false)", line)
    return match.group(1) == "true" if match else None


def token_value(line, name):
    match = re.search(rf"{name}=([A-Za-z0-9_.-]+)", line)
    return match.group(1) if match else None


def increment(counter, key):
    if key:
        counter[key] = counter.get(key, 0) + 1


def rate(numerator, denominator):
    return numerator / denominator if denominator else None


def compare_not_increased(current, baseline):
    if current is None or baseline is None:
        return None
    return current <= baseline


def compare_not_decreased(current, baseline):
    if current is None or baseline is None:
        return None
    return current >= baseline


def launch_failure_kind(error_lines):
    combined = "\n".join(error_lines).lower()
    if "locked" in combined or "could not be, unlocked" in combined:
        return "deviceLocked"
    if "requestdenied" in combined or "request denied" in combined:
        return "requestDenied"
    if "failed to launch" in combined or "unable to launch" in combined:
        return "launchFailed"
    return None


def real_backend_status(counters, translation_providers, require_real_translation, expected_provider, failure_kind=None):
    if counters["launch_errors"] > 0:
        if failure_kind == "deviceLocked":
            return "pending", "Physical device was locked, so the app could not launch."
        return "pending", "App launch failed before the live session started."
    if counters["session_started"] == 0:
        return "pending", "Live session did not start."
    replay_assisted = counters["translations_replay_assisted"]
    step_errors = counters["translation_step_errors"]
    real_translation_count = sum(
        count for provider, count in translation_providers.items()
        if provider != "debugReplay"
    )
    if require_real_translation:
        if replay_assisted > 0:
            return "pending", "Replay-assisted translations were used."
        if step_errors > 0:
            return "pending", "Real translation backend emitted step errors."
        if expected_provider and translation_providers.get(expected_provider, 0) != counters["translations_done"]:
            return "pending", f"Expected provider {expected_provider} did not handle every translation."
        if real_translation_count > 0:
            return "real-backend-pass", None
        return "pending", "No real backend translation was observed."

    if replay_assisted > 0:
        return "pending", "Replay-assisted translations were used for UI validation."
    if step_errors > 0:
        return "pending", "Translation backend emitted step errors."
    if real_translation_count > 0:
        return "real-backend-observed", None
    return "pending", "No translation backend evidence was observed."


def analyze(
    log_path,
    audio,
    start_seconds,
    duration_seconds,
    require_real_translation=False,
    require_native_asr_partial=False,
    require_tts_first_buffer=False,
    expected_provider=None,
    screenshot=None,
    scenario=None,
    dfn_variant=None,
    baseline_report=None,
    keywords=None,
):
    counters = {
        "audio_buffers": 0,
        "segments": 0,
        "asr_started": 0,
        "asr_done": 0,
        "asr_errors": 0,
        "translations_enqueued": 0,
        "translations_started": 0,
        "translations_done": 0,
        "translations_accepted": 0,
        "translations_replay_assisted": 0,
        "translations_stale_skipped": 0,
        "translations_stale_dropped": 0,
        "tts_enqueued": 0,
        "tts_started": 0,
        "tts_finished": 0,
        "tts_timeouts": 0,
        "preflight_blocks": 0,
        "launch_errors": 0,
        "capture_timeouts": 0,
        "mlx_simulator_blocks": 0,
        "mlx_load_started": 0,
        "mlx_load_done": 0,
        "mlx_generate_started": 0,
        "mlx_generate_done": 0,
        "mlx_timeouts": 0,
        "translation_step_errors": 0,
        "session_started": 0,
        "session_ended": 0,
        "asr_native_partials": 0,
        "asr_apple_partials": 0,
        "tts_apple_buffer_first_chunks": 0,
        "dfn_disabled": 0,
        "dfn_unavailable": 0,
        "dfn_load_started": 0,
        "dfn_load_done": 0,
        "dfn_process_errors": 0,
        "dfn_bypasses": 0,
        "dfn_oversuppression": 0,
        "empty_translations": 0,
        "duplicate_translations": 0,
        "asr_no_speech_errors": 0,
    }
    segment_reasons = {}
    translation_modes = {}
    translation_providers = {}
    asr_capability_tiers = {}
    tts_capability_tiers = {}
    asr_decision_reasons = {}
    tts_decision_reasons = {}
    asr_partial_capable_count = 0
    tts_first_chunk_capable_count = 0
    translation_durations = []
    asr_durations = []
    tts_durations = []
    asr_partial_durations = []
    tts_first_chunk_durations = []
    dfn_processing_durations = []
    dfn_budget_ratios = []
    dfn_raw_rms_values = []
    dfn_enhanced_rms_values = []
    dfn_states = {}
    dfn_bypass_reasons = {}
    dfn_status = "off"
    dfn_last_bypass_reason = None
    translation_fingerprints = {}
    keyword_hits = set()
    expected_keywords = [keyword.strip() for keyword in (keywords or []) if keyword.strip()]
    final_translation_count = 0
    last_audio_buffer_count = 0
    max_pending_segments = 0
    max_pending_translations = 0
    blocking_lines = []
    error_lines = []
    session_has_ended = False

    for raw_line in Path(log_path).read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw_line.strip()
        if "LIVE_TRANSLATE_AUDIO_BUFFER" in line:
            counters["audio_buffers"] += 1
            count = int_value(line, "count")
            if count is not None:
                last_audio_buffer_count = max(last_audio_buffer_count, count)
        if "LIVE_TRANSLATE_SESSION_CREATE" in line:
            increment(asr_capability_tiers, token_value(line, "asrTier"))
            increment(tts_capability_tiers, token_value(line, "ttsTier"))
            increment(asr_decision_reasons, token_value(line, "asrReason"))
            increment(tts_decision_reasons, token_value(line, "ttsReason"))
        if "LIVE_TRANSLATE_CAPABILITIES" in line:
            increment(asr_capability_tiers, token_value(line, "asrTier"))
            increment(tts_capability_tiers, token_value(line, "ttsTier"))
            if bool_value(line, "asrPartial") is True:
                asr_partial_capable_count += 1
            if bool_value(line, "ttsFirstChunk") is True:
                tts_first_chunk_capable_count += 1
        if "LIVE_TRANSLATE_SEGMENT_QUEUED" in line:
            counters["segments"] += 1
            pending = int_value(line, "pending")
            if pending is not None:
                max_pending_segments = max(max_pending_segments, pending)
            reason_match = re.search(r"reason=([A-Za-z0-9_]+)", line)
            if reason_match:
                reason = reason_match.group(1)
                segment_reasons[reason] = segment_reasons.get(reason, 0) + 1
        if "LIVE_TRANSLATE_ASR_START" in line:
            counters["asr_started"] += 1
            increment(asr_capability_tiers, token_value(line, "tier"))
        if "LIVE_TRANSLATE_ASR_PARTIAL" in line:
            duration = float_value(line, "elapsed")
            if duration is not None:
                asr_partial_durations.append(duration)
            increment(asr_capability_tiers, token_value(line, "tier"))
            provider = token_value(line, "provider")
            tier = token_value(line, "tier")
            if provider == "mlxSpeech" and tier == "nativeStreaming":
                counters["asr_native_partials"] += 1
            if provider == "appleSpeech":
                counters["asr_apple_partials"] += 1
        if "LIVE_TRANSLATE_ASR_DONE" in line:
            counters["asr_done"] += 1
            duration = float_value(line, "elapsed")
            if duration is not None:
                asr_durations.append(duration)
            increment(asr_capability_tiers, token_value(line, "tier"))
        if "LIVE_TRANSLATE_ASR_ERROR" in line:
            counters["asr_errors"] += 1
            if "No speech was detected" in line or "no final result" in line.lower():
                counters["asr_no_speech_errors"] += 1
            error_lines.append(line)
        if "LIVE_TRANSLATE_ASR_DONE" in line and expected_keywords:
            lower_line = line.lower()
            for keyword in expected_keywords:
                if keyword.lower() in lower_line:
                    keyword_hits.add(keyword)
        if "LIVE_TRANSLATE_TRANSLATION_ENQUEUE" in line:
            counters["translations_enqueued"] += 1
            pending = int_value(line, "pending")
            if pending is not None:
                max_pending_translations = max(max_pending_translations, pending)
        if "LIVE_TRANSLATE_TRANSLATION_START" in line:
            counters["translations_started"] += 1
            mode_match = re.search(r"mode=([A-Za-z0-9_]+)", line)
            if mode_match:
                mode = mode_match.group(1)
                translation_modes[mode] = translation_modes.get(mode, 0) + 1
        if "LIVE_TRANSLATE_TRANSLATION_DONE" in line:
            counters["translations_done"] += 1
            duration = float_value(line, "elapsed")
            if duration is not None:
                translation_durations.append(duration)
            if bool_value(line, "final") is True:
                final_translation_count += 1
            if bool_value(line, "empty") is True:
                counters["empty_translations"] += 1
            fingerprint = token_value(line, "fingerprint")
            if fingerprint and fingerprint != "empty":
                translation_fingerprints[fingerprint] = translation_fingerprints.get(fingerprint, 0) + 1
                if translation_fingerprints[fingerprint] > 1:
                    counters["duplicate_translations"] += 1
            provider_match = re.search(r"provider=([A-Za-z0-9_]+)", line)
            if provider_match:
                provider = provider_match.group(1)
                translation_providers[provider] = translation_providers.get(provider, 0) + 1
        if "LIVE_TRANSLATE_TRANSLATION_ERROR" in line:
            error_lines.append(line)
        if "LIVE_TRANSLATE_TRANSLATION_STEP_ERROR" in line:
            counters["translation_step_errors"] += 1
            error_lines.append(line)
        if "Command timeout" in line and "Assuming command got stuck" in line:
            counters["capture_timeouts"] += 1
        elif (
            line.startswith("ERROR:")
            or "RequestDenied" in line
            or "Unable to launch" in line
            or "failed to launch" in line
        ):
            counters["launch_errors"] += 1
            error_lines.append(line)
        if "LIVE_TRANSLATE_MLX_SIMULATOR_BLOCK" in line:
            counters["mlx_simulator_blocks"] += 1
            blocking_lines.append(line)
        if "LIVE_TRANSLATE_MLX_LOAD_START" in line:
            counters["mlx_load_started"] += 1
        if "LIVE_TRANSLATE_MLX_LOAD_DONE" in line:
            counters["mlx_load_done"] += 1
        if "LIVE_TRANSLATE_MLX_GENERATE_START" in line:
            counters["mlx_generate_started"] += 1
        if "LIVE_TRANSLATE_MLX_GENERATE_DONE" in line:
            counters["mlx_generate_done"] += 1
        if "LIVE_TRANSLATE_MLX_" in line and "_TIMEOUT" in line and not session_has_ended:
            counters["mlx_timeouts"] += 1
            error_lines.append(line)
        if "LIVE_TRANSLATE_TRANSLATION_REPLAY_ASSISTED" in line:
            counters["translations_replay_assisted"] += 1
        if "LIVE_TRANSLATE_TRANSLATION_ACCEPT" in line:
            counters["translations_accepted"] += 1
        if "LIVE_TRANSLATE_TRANSLATION_SKIP_STALE" in line:
            counters["translations_stale_skipped"] += 1
        if "LIVE_TRANSLATE_TRANSLATION_DROP_STALE" in line:
            counters["translations_stale_dropped"] += 1
        if "LIVE_TRANSLATE_TTS_ENQUEUE" in line:
            counters["tts_enqueued"] += 1
        if "LIVE_TRANSLATE_TTS_START" in line:
            counters["tts_started"] += 1
            increment(tts_capability_tiers, token_value(line, "tier"))
            if bool_value(line, "firstChunk") is True:
                tts_first_chunk_capable_count += 1
        if "LIVE_TRANSLATE_TTS_FINISH" in line:
            counters["tts_finished"] += 1
            duration = float_value(line, "elapsed")
            if duration is not None:
                tts_durations.append(duration)
        if "LIVE_TRANSLATE_TTS_WAIT_TIMEOUT" in line:
            counters["tts_timeouts"] += 1
        if "LIVE_TRANSLATE_PREFLIGHT_BLOCK" in line:
            counters["preflight_blocks"] += 1
            blocking_lines.append(line)
        if "LIVE_TRANSLATE_SESSION_STARTED" in line:
            counters["session_started"] += 1
        if "LIVE_TRANSLATE_SESSION_ENDED" in line:
            counters["session_ended"] += 1
            session_has_ended = True
        if "LIVE_TRANSLATE_ASR_STEP_START" in line or "LIVE_TRANSLATE_ASR_MLX_LOAD_START" in line:
            increment(asr_capability_tiers, token_value(line, "tier"))
        if "LIVE_TTS_PHONON_START" in line or "LIVE_TTS_PIPER_START" in line or "LIVE_TTS_MMS_START" in line or "LIVE_TTS_MLX_START" in line:
            increment(tts_capability_tiers, token_value(line, "tier"))
            if bool_value(line, "firstChunk") is True:
                tts_first_chunk_capable_count += 1
        if "LIVE_TTS_PIPER_FIRST_CHUNK" in line or "LIVE_TTS_PHONON_FIRST_CHUNK" in line:
            duration = float_value(line, "elapsed")
            if duration is not None:
                tts_first_chunk_durations.append(duration)
        if "LIVE_TTS_APPLE_BUFFER_START" in line:
            increment(tts_capability_tiers, token_value(line, "tier"))
            if bool_value(line, "firstChunk") is True:
                tts_first_chunk_capable_count += 1
        if "LIVE_TTS_APPLE_BUFFER_FIRST_CHUNK" in line:
            counters["tts_apple_buffer_first_chunks"] += 1
            duration = float_value(line, "elapsed")
            if duration is not None:
                tts_first_chunk_durations.append(duration)
        if "LIVE_DFN_DISABLED" in line:
            counters["dfn_disabled"] += 1
            dfn_status = "disabled"
        if "LIVE_DFN_UNAVAILABLE" in line:
            counters["dfn_unavailable"] += 1
            dfn_status = "unavailable"
            dfn_last_bypass_reason = token_value(line, "reason") or dfn_last_bypass_reason
        if "LIVE_DFN_LOAD_START" in line:
            counters["dfn_load_started"] += 1
            dfn_status = "loading"
        if "LIVE_DFN_LOAD_DONE" in line:
            counters["dfn_load_done"] += 1
            dfn_status = "enabled"
        if "LIVE_DFN_PROCESS_ERROR" in line:
            counters["dfn_process_errors"] += 1
            dfn_status = "failed"
            error_lines.append(line)
        if "LIVE_DFN_BYPASS" in line:
            counters["dfn_bypasses"] += 1
            reason = token_value(line, "reason")
            dfn_last_bypass_reason = reason or dfn_last_bypass_reason
            increment(dfn_bypass_reasons, reason)
        if "LIVE_DFN_STATE" in line:
            state = token_value(line, "state")
            increment(dfn_states, state)
            if state == "bypass":
                dfn_status = "bypassed"
                dfn_last_bypass_reason = token_value(line, "reason") or dfn_last_bypass_reason
        if "LIVE_DFN_METRICS" in line:
            state = token_value(line, "state")
            increment(dfn_states, state)
            elapsed = float_value(line, "elapsed")
            if elapsed is not None:
                dfn_processing_durations.append(elapsed)
            ratio = float_value(line, "budgetRatio")
            if ratio is not None:
                dfn_budget_ratios.append(ratio)
            raw_rms = float_value(line, "rawRMS")
            if raw_rms is not None:
                dfn_raw_rms_values.append(raw_rms)
            enhanced_rms = float_value(line, "enhancedRMS")
            if enhanced_rms is not None:
                dfn_enhanced_rms_values.append(enhanced_rms)
            if bool_value(line, "oversuppressed") is True:
                counters["dfn_oversuppression"] += 1

    stale_total = counters["translations_stale_skipped"] + counters["translations_stale_dropped"]
    stale_drop_rate = stale_total / counters["translations_started"] if counters["translations_started"] else None
    accepted_rate = counters["translations_accepted"] / counters["translations_done"] if counters["translations_done"] else None
    estimated_audio_seconds_seen = round(last_audio_buffer_count * 1024 / 16000, 3) if last_audio_buffer_count else None
    audio_coverage_ratio = (
        estimated_audio_seconds_seen / duration_seconds
        if estimated_audio_seconds_seen is not None and duration_seconds > 0
        else None
    )
    accepted_translations_per_minute = (
        counters["translations_accepted"] / (duration_seconds / 60)
        if duration_seconds > 0
        else None
    )
    keyword_retention_score = (
        len(keyword_hits) / len(expected_keywords)
        if expected_keywords
        else None
    )

    metrics = {
        "asr_p50_seconds": median(asr_durations) if asr_durations else None,
        "asr_p95_seconds": percentile(asr_durations, 0.95),
        "first_asr_partial_seconds": asr_partial_durations[0] if asr_partial_durations else None,
        "first_asr_result_seconds": asr_durations[0] if asr_durations else None,
        "first_translation_seconds": translation_durations[0] if translation_durations else None,
        "first_tts_audio_buffer_seconds": tts_first_chunk_durations[0] if tts_first_chunk_durations else None,
        "translation_p50_seconds": median(translation_durations) if translation_durations else None,
        "translation_p95_seconds": percentile(translation_durations, 0.95),
        "translation_max_seconds": max(translation_durations) if translation_durations else None,
        "tts_p50_seconds": median(tts_durations) if tts_durations else None,
        "tts_p95_seconds": percentile(tts_durations, 0.95),
        "stale_drop_rate": stale_drop_rate,
        "accepted_translation_rate": accepted_rate,
        "estimated_audio_seconds_seen": estimated_audio_seconds_seen,
        "audio_coverage_ratio": audio_coverage_ratio,
        "accepted_translations_per_minute": accepted_translations_per_minute,
        "max_pending_segments": max_pending_segments,
        "max_pending_translations": max_pending_translations,
        "asr_no_speech_rate": rate(counters["asr_no_speech_errors"], counters["asr_started"]),
        "empty_translation_rate": rate(counters["empty_translations"], counters["translations_done"]),
        "duplicate_translation_rate": rate(counters["duplicate_translations"], counters["translations_done"]),
        "keyword_retention_score": keyword_retention_score,
        "dfn_processing_p50_seconds": median(dfn_processing_durations) if dfn_processing_durations else None,
        "dfn_processing_p95_seconds": percentile(dfn_processing_durations, 0.95),
        "dfn_processing_max_seconds": max(dfn_processing_durations) if dfn_processing_durations else None,
        "dfn_budget_ratio_p95": percentile(dfn_budget_ratios, 0.95),
        "dfn_raw_rms_p50": median(dfn_raw_rms_values) if dfn_raw_rms_values else None,
        "dfn_enhanced_rms_p50": median(dfn_enhanced_rms_values) if dfn_enhanced_rms_values else None,
        "dfn_oversuppression_rate": rate(counters["dfn_oversuppression"], len(dfn_processing_durations)),
    }
    gates = {
        "session_started": counters["session_started"] > 0,
        "no_launch_error": counters["launch_errors"] == 0,
        "no_preflight_block": counters["preflight_blocks"] == 0,
        "segments_detected": counters["segments"] > 0,
        "translations_accepted": counters["translations_accepted"] > 0,
        "translation_p50_target": metrics["translation_p50_seconds"] is not None
        and metrics["translation_p50_seconds"] <= TARGETS["translation_p50_seconds"],
        "translation_p95_target": metrics["translation_p95_seconds"] is not None
        and metrics["translation_p95_seconds"] <= TARGETS["translation_p95_seconds"],
        "first_translation_target": metrics["first_translation_seconds"] is not None
        and metrics["first_translation_seconds"] <= TARGETS["first_translation_seconds"],
        "asr_p50_target": metrics["asr_p50_seconds"] is not None
        and metrics["asr_p50_seconds"] <= TARGETS["asr_p50_seconds"],
        "stale_drop_rate_target": metrics["stale_drop_rate"] is None
        or metrics["stale_drop_rate"] <= TARGETS["max_stale_drop_rate"],
        "audio_coverage_target": metrics["audio_coverage_ratio"] is not None
        and metrics["audio_coverage_ratio"] >= TARGETS["min_audio_coverage_ratio"],
        "translation_throughput_target": metrics["accepted_translations_per_minute"] is not None
        and metrics["accepted_translations_per_minute"] >= TARGETS["min_accepted_translations_per_minute"],
        "segment_queue_depth_target": metrics["max_pending_segments"] <= TARGETS["max_pending_segments"],
        "translation_queue_depth_target": metrics["max_pending_translations"] <= TARGETS["max_pending_translations"],
        "no_tts_wait_timeouts": counters["tts_timeouts"] == 0,
    }
    if require_real_translation:
        gates["no_replay_assisted_translation"] = counters["translations_replay_assisted"] == 0
        gates["no_mlx_simulator_block"] = counters["mlx_simulator_blocks"] == 0
        gates["no_mlx_timeout"] = counters["mlx_timeouts"] == 0
        gates["no_translation_step_error"] = counters["translation_step_errors"] == 0
    if require_native_asr_partial:
        gates["native_asr_partial_observed"] = counters["asr_native_partials"] > 0
        gates["first_asr_partial_target"] = (
            metrics["first_asr_partial_seconds"] is not None
            and metrics["first_asr_partial_seconds"] <= TARGETS["first_asr_partial_seconds"]
        )
    if require_tts_first_buffer:
        first = metrics["first_tts_audio_buffer_seconds"]
        gates["tts_first_buffer_observed"] = first is not None
        gates["tts_first_buffer_target"] = (
            first is not None and 0 <= first <= TARGETS["first_tts_audio_buffer_seconds"]
        )
    if expected_provider:
        gates[f"provider_is_{expected_provider}"] = (
            counters["translations_done"] > 0
            and translation_providers.get(expected_provider, 0) == counters["translations_done"]
        )
    comparison = None
    if baseline_report:
        baseline_metrics = baseline_report.get("metrics") or {}
        comparison = {
            "baselinePath": baseline_report.get("logPath"),
            "asrNoSpeechRateNotIncreased": compare_not_increased(
                metrics["asr_no_speech_rate"],
                baseline_metrics.get("asr_no_speech_rate"),
            ),
            "emptyTranslationRateNotIncreased": compare_not_increased(
                metrics["empty_translation_rate"],
                baseline_metrics.get("empty_translation_rate"),
            ),
            "duplicateTranslationRateNotIncreased": compare_not_increased(
                metrics["duplicate_translation_rate"],
                baseline_metrics.get("duplicate_translation_rate"),
            ),
            "keywordRetentionNotDecreased": compare_not_decreased(
                metrics["keyword_retention_score"],
                baseline_metrics.get("keyword_retention_score"),
            ),
        }
        for gate_name, value in {
            "asr_no_speech_not_regressed": comparison["asrNoSpeechRateNotIncreased"],
            "empty_translation_not_regressed": comparison["emptyTranslationRateNotIncreased"],
            "duplicate_translation_not_regressed": comparison["duplicateTranslationRateNotIncreased"],
            "keyword_retention_not_regressed": comparison["keywordRetentionNotDecreased"],
        }.items():
            if value is not None:
                gates[gate_name] = value
    evidence_level = "pending"
    if all(gates.values()):
        evidence_level = "real-backend-pass" if require_real_translation else "assisted-replay-pass"
    backend_status, backend_reason = real_backend_status(
        counters,
        translation_providers,
        require_real_translation,
        expected_provider,
        failure_kind=launch_failure_kind(error_lines),
    )

    report = {
        "generatedAt": datetime.now(timezone.utc).isoformat(),
        "logPath": str(Path(log_path).resolve()),
        "audio": audio,
        "audioStartSeconds": start_seconds,
        "audioDurationSeconds": duration_seconds,
        "screenshot": screenshot,
        "scenario": scenario,
        "dfnVariant": dfn_variant,
        "dfnStatus": dfn_status,
        "dfnBypassReason": dfn_last_bypass_reason,
        "targets": TARGETS,
        "requireRealTranslation": require_real_translation,
        "requireNativeASRPartial": require_native_asr_partial,
        "requireTTSFirstBuffer": require_tts_first_buffer,
        "expectedProvider": expected_provider,
        "counters": counters,
        "segmentReasons": segment_reasons,
        "translationModes": translation_modes,
        "translationProviders": translation_providers,
        "liveCapabilities": {
            "asrTiers": asr_capability_tiers,
            "ttsTiers": tts_capability_tiers,
            "asrDecisionReasons": asr_decision_reasons,
            "ttsDecisionReasons": tts_decision_reasons,
            "asrPartialCapableCount": asr_partial_capable_count,
            "ttsFirstChunkCapableCount": tts_first_chunk_capable_count,
        },
        "dfn": {
            "status": dfn_status,
            "variant": dfn_variant,
            "stateCounts": dfn_states,
            "bypassReasons": dfn_bypass_reasons,
            "bypassReason": dfn_last_bypass_reason,
            "processingSamples": len(dfn_processing_durations),
        },
        "quality": {
            "keywords": expected_keywords,
            "keywordHits": sorted(keyword_hits),
        },
        "dfnComparison": comparison,
        "finalTranslationCount": final_translation_count,
        "metrics": metrics,
        "gates": gates,
        "passed": all(gates.values()),
        "replayUiStatus": "pass" if all(gates.values()) else "pending",
        "realBackendStatus": backend_status,
        "realBackendReason": backend_reason,
        "launchFailureKind": launch_failure_kind(error_lines),
        "evidenceLevel": evidence_level,
        "blockingLines": blocking_lines[:20],
        "errorLines": error_lines[:20],
    }
    report.update(
        {
            "overallStatus": "pass" if report["passed"] else "pending",
            "providerCounts": report["translationProviders"],
            "capabilityTierCounts": report["liveCapabilities"],
            "acceptedTranslations": report["counters"]["translations_accepted"],
            "asrSegments": report["counters"]["asr_done"],
            "firstASRPartialSeconds": report["metrics"]["first_asr_partial_seconds"],
            "firstASRResultSeconds": report["metrics"]["first_asr_result_seconds"],
            "firstTranslationSeconds": report["metrics"]["first_translation_seconds"],
            "firstTTSAudioBufferSeconds": report["metrics"]["first_tts_audio_buffer_seconds"],
            "translationP50Seconds": report["metrics"]["translation_p50_seconds"],
            "translationP95Seconds": report["metrics"]["translation_p95_seconds"],
            "staleDropRate": report["metrics"]["stale_drop_rate"],
            "asrNoSpeechRate": report["metrics"]["asr_no_speech_rate"],
            "emptyTranslationRate": report["metrics"]["empty_translation_rate"],
            "duplicateTranslationRate": report["metrics"]["duplicate_translation_rate"],
            "keywordRetentionScore": report["metrics"]["keyword_retention_score"],
            "dfnStateCounts": report["dfn"]["stateCounts"],
            "maxQueueDepth": max(
                report["metrics"]["max_pending_segments"],
                report["metrics"]["max_pending_translations"],
            ),
            "launchError": (
                report["errorLines"][0]
                if report["counters"]["launch_errors"] > 0 and report["errorLines"]
                else None
            ),
            "screenshotPath": screenshot,
        }
    )
    return report


def format_value(value):
    if value is None:
        return "missing evidence"
    if isinstance(value, float):
        return f"{value:.3f}"
    return str(value)


def write_markdown(report, path):
    lines = [
        "# Live Translate Replay Report",
        "",
        f"Generated: `{report['generatedAt']}`",
        f"Audio: `{report['audio']}`",
        f"Scenario: `{report['scenario'] or 'unspecified'}`",
        f"DFN3 variant: `{report['dfnVariant'] or 'unspecified'}`",
        f"DFN3 status: `{report['dfnStatus']}`",
        f"Window: start `{report['audioStartSeconds']}s`, duration `{report['audioDurationSeconds']}s`",
        f"Log: `{report['logPath']}`",
        f"Screenshot: `{report['screenshot'] or 'missing evidence'}`",
        "",
        "## Summary",
        "",
        f"Overall: `{'pass' if report['passed'] else 'pending'}`",
        f"Replay UI: `{report['replayUiStatus']}`",
        f"Real backend: `{report['realBackendStatus']}`",
        f"Real backend reason: `{report['realBackendReason'] or 'none'}`",
        f"Launch failure: `{report['launchFailureKind'] or 'none'}`",
        f"Evidence: `{report['evidenceLevel']}`",
        "",
        "## Metrics",
        "",
        "| Metric | Value | Target |",
        "| --- | ---: | ---: |",
        f"| First ASR partial seconds | {format_value(report['metrics']['first_asr_partial_seconds'])} | <= {TARGETS['first_asr_partial_seconds']} when native partials exist |",
        f"| First ASR result seconds | {format_value(report['metrics']['first_asr_result_seconds'])} | observed |",
        f"| First translation seconds | {format_value(report['metrics']['first_translation_seconds'])} | <= {TARGETS['first_translation_seconds']} |",
        f"| First TTS audio buffer seconds | {format_value(report['metrics']['first_tts_audio_buffer_seconds'])} | <= {TARGETS['first_tts_audio_buffer_seconds']:.3f} when streaming TTS exists |",
        f"| ASR p50 seconds | {format_value(report['metrics']['asr_p50_seconds'])} | <= {TARGETS['asr_p50_seconds']} |",
        f"| Translation p50 seconds | {format_value(report['metrics']['translation_p50_seconds'])} | <= {TARGETS['translation_p50_seconds']} |",
        f"| Translation p95 seconds | {format_value(report['metrics']['translation_p95_seconds'])} | <= {TARGETS['translation_p95_seconds']} |",
        f"| Stale drop rate | {format_value(report['metrics']['stale_drop_rate'])} | <= {TARGETS['max_stale_drop_rate']} |",
        f"| Audio coverage ratio | {format_value(report['metrics']['audio_coverage_ratio'])} | >= {TARGETS['min_audio_coverage_ratio']} |",
        f"| Accepted translations/min | {format_value(report['metrics']['accepted_translations_per_minute'])} | >= {TARGETS['min_accepted_translations_per_minute']} |",
        f"| Max pending segments | {format_value(report['metrics']['max_pending_segments'])} | <= {TARGETS['max_pending_segments']} |",
        f"| Max pending translations | {format_value(report['metrics']['max_pending_translations'])} | <= {TARGETS['max_pending_translations']} |",
        f"| Accepted translation rate | {format_value(report['metrics']['accepted_translation_rate'])} | observed |",
        f"| ASR no-speech rate | {format_value(report['metrics']['asr_no_speech_rate'])} | compare vs DFN3-off baseline |",
        f"| Empty translation rate | {format_value(report['metrics']['empty_translation_rate'])} | compare vs DFN3-off baseline |",
        f"| Duplicate translation rate | {format_value(report['metrics']['duplicate_translation_rate'])} | compare vs DFN3-off baseline |",
        f"| Keyword retention score | {format_value(report['metrics']['keyword_retention_score'])} | compare vs DFN3-off baseline |",
        f"| DFN3 processing p50 seconds | {format_value(report['metrics']['dfn_processing_p50_seconds'])} | observed |",
        f"| DFN3 processing p95 seconds | {format_value(report['metrics']['dfn_processing_p95_seconds'])} | observed |",
        f"| DFN3 processing max seconds | {format_value(report['metrics']['dfn_processing_max_seconds'])} | observed |",
        f"| DFN3 budget ratio p95 | {format_value(report['metrics']['dfn_budget_ratio_p95'])} | observed |",
        f"| DFN3 raw RMS p50 | {format_value(report['metrics']['dfn_raw_rms_p50'])} | observed |",
        f"| DFN3 enhanced RMS p50 | {format_value(report['metrics']['dfn_enhanced_rms_p50'])} | observed |",
        f"| DFN3 oversuppression rate | {format_value(report['metrics']['dfn_oversuppression_rate'])} | observed |",
        f"| Replay-assisted translations | {format_value(report['counters']['translations_replay_assisted'])} | 0 for real-backend pass |",
        f"| Translation providers | {json.dumps(report['translationProviders'], ensure_ascii=False)} | {report['expectedProvider'] or 'observed'} |",
        f"| Live ASR tiers | {json.dumps(report['liveCapabilities']['asrTiers'], ensure_ascii=False)} | observed |",
        f"| Live TTS tiers | {json.dumps(report['liveCapabilities']['ttsTiers'], ensure_ascii=False)} | observed |",
        f"| Live ASR decisions | {json.dumps(report['liveCapabilities']['asrDecisionReasons'], ensure_ascii=False)} | observed |",
        f"| Live TTS decisions | {json.dumps(report['liveCapabilities']['ttsDecisionReasons'], ensure_ascii=False)} | observed |",
        f"| DFN3 states | {json.dumps(report['dfn']['stateCounts'], ensure_ascii=False)} | observed |",
        f"| DFN3 bypass reasons | {json.dumps(report['dfn']['bypassReasons'], ensure_ascii=False)} | observed |",
        f"| MLX load start/done | {report['counters']['mlx_load_started']}/{report['counters']['mlx_load_done']} | observed |",
        f"| MLX generate start/done | {report['counters']['mlx_generate_started']}/{report['counters']['mlx_generate_done']} | observed |",
        f"| MLX simulator blocks | {format_value(report['counters']['mlx_simulator_blocks'])} | 0 for real-backend pass |",
        f"| Launch errors | {format_value(report['counters']['launch_errors'])} | 0 |",
        f"| Capture timeouts | {format_value(report['counters']['capture_timeouts'])} | observed |",
        f"| Estimated audio seconds seen | {format_value(report['metrics']['estimated_audio_seconds_seen'])} | observed |",
        "",
        "## Counters",
        "",
        "| Counter | Count |",
        "| --- | ---: |",
    ]
    for key, value in report["counters"].items():
        lines.append(f"| {key} | {value} |")
    lines.extend(["", "## Gates", "", "| Gate | Status |", "| --- | --- |"])
    for key, value in report["gates"].items():
        lines.append(f"| {key} | `{'pass' if value else 'pending'}` |")
    if report.get("dfnComparison"):
        lines.extend(["", "## DFN3 Comparison", "", "| Check | Status |", "| --- | --- |"])
        for key, value in report["dfnComparison"].items():
            if key == "baselinePath":
                lines.append(f"| baselinePath | `{value or 'missing evidence'}` |")
                continue
            if value is None:
                status = "missing evidence"
            else:
                status = "pass" if value else "pending"
            lines.append(f"| {key} | `{status}` |")
    if report["blockingLines"] or report["errorLines"]:
        lines.extend(["", "## Diagnostics", ""])
        for line in report["blockingLines"]:
            lines.append(f"- Blocking: `{line}`")
        for line in report["errorLines"]:
            lines.append(f"- Error: `{line}`")
    if report["screenshot"]:
        lines.extend(["", "## Screenshot", "", f"![Live Translate replay screenshot]({report['screenshot']})"])
    Path(path).write_text("\n".join(lines) + "\n", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description="Analyze VTranslator Live Translate debug replay logs.")
    parser.add_argument("log")
    parser.add_argument("--audio", default="")
    parser.add_argument("--start-seconds", type=float, default=0)
    parser.add_argument("--duration-seconds", type=float, default=0)
    parser.add_argument("--json", required=True)
    parser.add_argument("--markdown", required=True)
    parser.add_argument("--require-real-translation", action="store_true")
    parser.add_argument("--require-native-asr-partial", action="store_true")
    parser.add_argument("--require-tts-first-buffer", action="store_true")
    parser.add_argument("--expected-provider")
    parser.add_argument("--screenshot")
    parser.add_argument("--scenario")
    parser.add_argument("--dfn-variant", choices=["off", "on"])
    parser.add_argument("--baseline-json")
    parser.add_argument("--keyword", action="append", default=[])
    args = parser.parse_args()

    baseline_report = None
    if args.baseline_json:
        baseline_report = json.loads(Path(args.baseline_json).read_text(encoding="utf-8"))

    report = analyze(
        args.log,
        args.audio,
        args.start_seconds,
        args.duration_seconds,
        require_real_translation=args.require_real_translation,
        require_native_asr_partial=args.require_native_asr_partial,
        require_tts_first_buffer=args.require_tts_first_buffer,
        expected_provider=args.expected_provider,
        screenshot=args.screenshot,
        scenario=args.scenario,
        dfn_variant=args.dfn_variant,
        baseline_report=baseline_report,
        keywords=args.keyword,
    )
    Path(args.json).parent.mkdir(parents=True, exist_ok=True)
    Path(args.markdown).parent.mkdir(parents=True, exist_ok=True)
    Path(args.json).write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    write_markdown(report, args.markdown)
    print(json.dumps({"passed": report["passed"], "markdown": args.markdown, "json": args.json}, indent=2))


if __name__ == "__main__":
    main()
