#!/usr/bin/env python3
import argparse
import difflib
import json
import re
import sys
import unicodedata
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(
        description="Align phone Live Translate evidence with desktop reference evidence."
    )
    parser.add_argument("package", type=Path)
    parser.add_argument("--json", type=Path)
    parser.add_argument("--markdown", type=Path)
    parser.add_argument("--minimum-alignment-confidence", type=float, default=0.35)
    args = parser.parse_args()

    package = args.package.resolve()
    json_output = args.json or package / "audit-report.json"
    markdown_output = args.markdown or package / "audit-report.md"
    manifest = load_json(package / "session.json")
    events = load_jsonl(package / "phone-events.jsonl")
    desktop_asr = load_json(package / "desktop-asr.json", default=pending("Desktop ASR is missing."))
    reference_translation = load_json(
        package / "reference-translation.json",
        default=pending("Reference translation is missing."),
    )

    phone_asr = latest_phone_events(events, "asr_final", key_fields=("paragraphID", "segmentID"))
    phone_translations = latest_phone_events(
        events,
        "translation_accepted",
        key_fields=("paragraphID",),
    )
    alignments = align_phone_asr(
        phone_asr,
        desktop_asr.get("segments", []),
        args.minimum_alignment_confidence,
    )
    translation_rows = align_phone_translations(
        phone_translations,
        alignments,
        reference_translation.get("segments", []),
    )

    audio = manifest.get("audio", {})
    duration = number(audio.get("durationSeconds"))
    monotonic_duration = number(manifest.get("monotonicDurationSeconds"))
    observed_capture_duration = number(audio.get("captureSpanSeconds"))
    frames_written = number(audio.get("framesWritten"))
    sample_rate = number(audio.get("sampleRate"))
    frame_duration = (
        frames_written / sample_rate
        if frames_written is not None and sample_rate not in (None, 0)
        else None
    )
    frame_duration_delta = (
        abs(duration - frame_duration)
        if duration is not None and frame_duration is not None
        else None
    )
    duration_delta = (
        abs(duration - observed_capture_duration)
        if duration is not None and observed_capture_duration is not None
        else None
    )
    statuses = {
        "recordingIntegrity": recording_status(
            manifest,
            frame_duration_delta=frame_duration_delta,
            capture_duration_delta=duration_delta,
        ),
        "phoneEvents": "pass" if events else "missing evidence",
        "desktopASR": desktop_asr.get("status", "pending"),
        "referenceTranslation": reference_translation.get("status", "pending"),
        "sourceAlignment": alignment_status(alignments),
        "translationReview": translation_status(translation_rows, reference_translation),
    }
    source_scores = [
        row["textSimilarity"]
        for row in alignments
        if row["status"] == "pass" and row["textSimilarity"] is not None
    ]
    translation_scores = [
        row["textSimilarity"]
        for row in translation_rows
        if row["status"] == "pass" and row["textSimilarity"] is not None
    ]
    findings = build_findings(alignments, translation_rows, manifest)
    report = {
        "schemaVersion": 1,
        "package": str(package),
        "sessionID": manifest.get("sessionID", "unknown"),
        "sourceLanguage": manifest.get("sourceLanguage", "unknown"),
        "targetLanguage": manifest.get("targetLanguage", "unknown"),
        "statuses": statuses,
        "metrics": {
            "audioDurationSeconds": duration,
            "sessionDurationSeconds": monotonic_duration,
            "observedCaptureDurationSeconds": observed_capture_duration,
            "durationDeltaSeconds": duration_delta,
            "frameDurationSeconds": frame_duration,
            "frameDurationDeltaSeconds": frame_duration_delta,
            "phoneASRFinalCount": len(phone_asr),
            "desktopASRSegmentCount": len(desktop_asr.get("segments", [])),
            "phoneTranslationCount": len(phone_translations),
            "alignedSourceCount": sum(row["status"] == "pass" for row in alignments),
            "lowConfidenceAlignmentCount": sum(row["status"] != "pass" for row in alignments),
            "meanSourceTextSimilarity": mean(source_scores),
            "meanTranslationTextSimilarity": mean(translation_scores),
        },
        "desktopASR": {
            key: desktop_asr.get(key)
            for key in ("status", "provider", "model", "language", "reason")
            if desktop_asr.get(key) is not None
        },
        "referenceTranslation": {
            key: reference_translation.get(key)
            for key in ("status", "provider", "model", "reason")
            if reference_translation.get(key) is not None
        },
        "sourceAlignments": alignments,
        "translationAlignments": translation_rows,
        "findings": findings,
    }
    json_output.parent.mkdir(parents=True, exist_ok=True)
    json_output.write_text(
        json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    markdown_output.write_text(render_markdown(report), encoding="utf-8")
    print(markdown_output)
    return 0


def load_json(path, default=None):
    if not path.is_file():
        if default is not None:
            return default
        raise FileNotFoundError(path)
    return json.loads(path.read_text(encoding="utf-8"))


def load_jsonl(path):
    if not path.is_file():
        return []
    result = []
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        if not line.strip():
            continue
        try:
            result.append(json.loads(line))
        except json.JSONDecodeError:
            continue
    return result


def pending(reason):
    return {"status": "pending", "reason": reason, "segments": []}


def latest_phone_events(events, event_type, key_fields):
    selected = {}
    for event in events:
        if event.get("type") != event_type:
            continue
        key = tuple(event.get(field) for field in key_fields)
        selected[key] = event
    return sorted(selected.values(), key=lambda event: event.get("eventSeconds", 0))


def align_phone_asr(phone_events, references, threshold):
    rows = []
    for event in phone_events:
        start = number(event.get("audioStartSeconds"))
        end = number(event.get("audioEndSeconds"))
        payload = event.get("payload", {})
        phone_text = str(payload.get("text", "")).strip()
        candidates = []
        for index, reference in enumerate(references):
            ref_start = number(reference.get("startSeconds"))
            ref_end = number(reference.get("endSeconds"))
            overlap = interval_overlap(start, end, ref_start, ref_end)
            proximity = boundary_proximity(start, end, ref_start, ref_end)
            similarity = text_similarity(phone_text, reference.get("text", ""))
            confidence = 0.65 * overlap + 0.20 * proximity + 0.15 * similarity
            candidates.append((confidence, index, overlap, proximity, similarity))
        best = max(candidates, default=None)
        if best is None:
            rows.append(source_row(event, phone_text, None, 0, None, "missing evidence"))
            continue
        confidence, index, overlap, proximity, similarity = best
        status = "pass" if confidence >= threshold and overlap > 0 else "missing evidence"
        rows.append(
            source_row(
                event,
                phone_text,
                references[index],
                confidence,
                similarity,
                status,
                reference_index=index,
                overlap=overlap,
                proximity=proximity,
            )
        )
    return rows


def source_row(
    event,
    phone_text,
    reference,
    confidence,
    similarity,
    status,
    reference_index=None,
    overlap=None,
    proximity=None,
):
    return {
        "status": status,
        "paragraphID": event.get("paragraphID"),
        "segmentID": event.get("segmentID"),
        "audioStartSeconds": event.get("audioStartSeconds"),
        "audioEndSeconds": event.get("audioEndSeconds"),
        "phoneText": phone_text,
        "referenceIndex": reference_index,
        "referenceText": reference.get("text", "") if reference else "",
        "referenceStartSeconds": reference.get("startSeconds") if reference else None,
        "referenceEndSeconds": reference.get("endSeconds") if reference else None,
        "alignmentConfidence": round(confidence, 4),
        "intervalOverlap": round(overlap, 4) if overlap is not None else None,
        "boundaryProximity": round(proximity, 4) if proximity is not None else None,
        "textSimilarity": round(similarity, 4) if similarity is not None else None,
    }


def align_phone_translations(phone_events, source_alignments, references):
    source_by_paragraph = {
        row.get("paragraphID"): row
        for row in source_alignments
        if row.get("paragraphID")
    }
    rows = []
    for event in phone_events:
        paragraph = event.get("paragraphID")
        payload = event.get("payload", {})
        phone_text = str(payload.get("translatedText", "")).strip()
        source = source_by_paragraph.get(paragraph)
        matched = []
        if source:
            start = number(source.get("audioStartSeconds"))
            end = number(source.get("audioEndSeconds"))
            matched = [
                reference
                for reference in references
                if interval_overlap(
                    start,
                    end,
                    number(reference.get("startSeconds")),
                    number(reference.get("endSeconds")),
                )
                > 0
            ]
        reference_text = " ".join(
            str(reference.get("translatedText", "")).strip()
            for reference in matched
        ).strip()
        if not references:
            status = "pending"
        elif not source or source.get("status") != "pass" or not reference_text:
            status = "missing evidence"
        else:
            status = "pass"
        rows.append(
            {
                "status": status,
                "paragraphID": paragraph,
                "version": event.get("version"),
                "audioStartSeconds": source.get("audioStartSeconds") if source else None,
                "audioEndSeconds": source.get("audioEndSeconds") if source else None,
                "sourceText": payload.get("sourceText", ""),
                "phoneTranslation": phone_text,
                "referenceTranslation": reference_text,
                "textSimilarity": (
                    round(text_similarity(phone_text, reference_text), 4)
                    if reference_text
                    else None
                ),
            }
        )
    return rows


def interval_overlap(start, end, ref_start, ref_end):
    if None in (start, end, ref_start, ref_end):
        return 0
    overlap = max(0, min(end, ref_end) - max(start, ref_start))
    union = max(end, ref_end) - min(start, ref_start)
    return overlap / union if union > 0 else 0


def boundary_proximity(start, end, ref_start, ref_end):
    if None in (start, end, ref_start, ref_end):
        return 0
    distance = abs(start - ref_start) + abs(end - ref_end)
    return 1 / (1 + distance)


def text_similarity(left, right):
    left = normalize_text(left)
    right = normalize_text(right)
    if not left and not right:
        return 1
    if not left or not right:
        return 0
    return difflib.SequenceMatcher(None, left, right).ratio()


def normalize_text(value):
    value = unicodedata.normalize("NFKC", str(value or "")).lower()
    return re.sub(r"[^\w]+", "", value, flags=re.UNICODE)


def recording_status(manifest, frame_duration_delta, capture_duration_delta):
    audio = manifest.get("audio", {})
    if not manifest:
        return "missing evidence"
    if manifest.get("completionState") != "complete":
        return "fail"
    if number(audio.get("framesDropped")) not in (0, 0.0):
        return "fail"
    if frame_duration_delta is not None:
        return "pass" if frame_duration_delta <= 0.05 else "fail"
    if capture_duration_delta is None:
        return "missing evidence"
    return "pass" if capture_duration_delta <= 1.0 else "fail"


def alignment_status(rows):
    if not rows:
        return "missing evidence"
    return "pass" if all(row["status"] == "pass" for row in rows) else "missing evidence"


def translation_status(rows, reference):
    if reference.get("status") != "pass":
        return "pending"
    if not rows:
        return "missing evidence"
    return "pass" if all(row["status"] == "pass" for row in rows) else "missing evidence"


def build_findings(source_rows, translation_rows, manifest):
    findings = []
    audio = manifest.get("audio", {})
    if number(audio.get("framesDropped")) not in (0, 0.0):
        findings.append(
            {
                "stage": "audio",
                "severity": "fail",
                "summary": "Audit audio frames were dropped; realtime conclusions need another run.",
            }
        )
    for row in source_rows:
        if row["status"] != "pass":
            findings.append(
                {
                    "stage": "alignment",
                    "severity": "missing evidence",
                    "paragraphID": row.get("paragraphID"),
                    "audioStartSeconds": row.get("audioStartSeconds"),
                    "summary": "Phone ASR could not be aligned to desktop ASR with sufficient confidence.",
                }
            )
        elif row["textSimilarity"] is not None and row["textSimilarity"] < 0.65:
            findings.append(
                {
                    "stage": "asr",
                    "severity": "fail",
                    "paragraphID": row.get("paragraphID"),
                    "audioStartSeconds": row.get("audioStartSeconds"),
                    "summary": "Phone ASR differs materially from the desktop reference.",
                    "phoneText": row.get("phoneText"),
                    "referenceText": row.get("referenceText"),
                }
            )
    for row in translation_rows:
        if row["status"] == "pass" and row["textSimilarity"] is not None and row["textSimilarity"] < 0.55:
            findings.append(
                {
                    "stage": "translation",
                    "severity": "fail",
                    "paragraphID": row.get("paragraphID"),
                    "audioStartSeconds": row.get("audioStartSeconds"),
                    "summary": "Phone translation differs materially from the reference translation.",
                    "phoneTranslation": row.get("phoneTranslation"),
                    "referenceTranslation": row.get("referenceTranslation"),
                }
            )
    return findings


def render_markdown(report):
    statuses = report["statuses"]
    metrics = report["metrics"]
    lines = [
        "# Live Translate Phone Audit Report",
        "",
        f"- Session: `{report['sessionID']}`",
        f"- Package: `{report['package']}`",
        f"- Language: `{report['sourceLanguage']} -> {report['targetLanguage']}`",
        "",
        "## Evidence Status",
        "",
        "| Gate | Status |",
        "| --- | --- |",
    ]
    for key, value in statuses.items():
        lines.append(f"| {key} | `{value}` |")
    lines.extend(
        [
            "",
            "## Metrics",
            "",
            "| Metric | Value |",
            "| --- | ---: |",
        ]
    )
    for key, value in metrics.items():
        lines.append(f"| {key} | {format_value(value)} |")
    lines.extend(
        [
            "",
            "## Source Alignment",
            "",
            "| Time | Status | Confidence | Similarity | Phone ASR | Desktop ASR |",
            "| --- | --- | ---: | ---: | --- | --- |",
        ]
    )
    for row in report["sourceAlignments"]:
        lines.append(
            "| {time} | `{status}` | {confidence} | {similarity} | {phone} | {reference} |".format(
                time=time_range(row),
                status=row["status"],
                confidence=format_value(row["alignmentConfidence"]),
                similarity=format_value(row["textSimilarity"]),
                phone=escape_table(row["phoneText"]),
                reference=escape_table(row["referenceText"]),
            )
        )
    lines.extend(
        [
            "",
            "## Translation Review",
            "",
            "| Time | Status | Similarity | Phone Translation | Reference Translation |",
            "| --- | --- | ---: | --- | --- |",
        ]
    )
    for row in report["translationAlignments"]:
        lines.append(
            "| {time} | `{status}` | {similarity} | {phone} | {reference} |".format(
                time=time_range(row),
                status=row["status"],
                similarity=format_value(row["textSimilarity"]),
                phone=escape_table(row["phoneTranslation"]),
                reference=escape_table(row["referenceTranslation"]),
            )
        )
    lines.extend(["", "## Findings", ""])
    if not report["findings"]:
        lines.append("- No evidence-backed defects were identified.")
    else:
        for finding in report["findings"]:
            lines.append(
                f"- `{finding['severity']}` `{finding['stage']}`: {finding['summary']}"
            )
    lines.extend(
        [
            "",
            "## Reference Provenance",
            "",
            f"- Desktop ASR: `{report['desktopASR'].get('status', 'pending')}` "
            f"`{report['desktopASR'].get('provider', 'unknown')}` / "
            f"`{report['desktopASR'].get('model', 'unknown')}`",
            f"- Reference translation: `{report['referenceTranslation'].get('status', 'pending')}` "
            f"`{report['referenceTranslation'].get('provider', 'unknown')}` / "
            f"`{report['referenceTranslation'].get('model', 'unknown')}`",
            "",
        ]
    )
    return "\n".join(lines)


def time_range(row):
    return f"{format_value(row.get('audioStartSeconds'))}-{format_value(row.get('audioEndSeconds'))}s"


def escape_table(value):
    return str(value or "").replace("|", "\\|").replace("\n", " ")


def format_value(value):
    if value is None:
        return "pending"
    if isinstance(value, float):
        return f"{value:.3f}"
    return str(value)


def number(value):
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def mean(values):
    return sum(values) / len(values) if values else None


if __name__ == "__main__":
    sys.exit(main())
