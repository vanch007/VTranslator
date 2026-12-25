#!/usr/bin/env python3
import argparse
import json
import os
import shlex
import subprocess
import sys
import time
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(
        description="Run a configurable reference translation command for a live audit package."
    )
    parser.add_argument("package", type=Path)
    parser.add_argument("--command", default=os.environ.get("LIVE_AUDIT_TRANSLATION_COMMAND"))
    parser.add_argument("--provider", default=os.environ.get("LIVE_AUDIT_TRANSLATION_PROVIDER", "configured-command"))
    parser.add_argument("--model", default=os.environ.get("LIVE_AUDIT_TRANSLATION_MODEL", "unknown"))
    args = parser.parse_args()

    package = args.package.resolve()
    asr_path = package / "desktop-asr.json"
    manifest_path = package / "session.json"
    output = package / "reference-translation.json"
    if not asr_path.is_file() or not manifest_path.is_file():
        return write_pending(output, args, "Desktop ASR or session manifest is missing.")

    asr = json.loads(asr_path.read_text(encoding="utf-8"))
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    if asr.get("status") != "pass":
        return write_pending(output, args, "Desktop ASR has not passed.")
    if not args.command:
        return write_pending(
            output,
            args,
            "LIVE_AUDIT_TRANSLATION_COMMAND is not configured.",
        )

    request = {
        "schemaVersion": 1,
        "sourceLanguage": manifest.get("sourceLanguage", "unknown"),
        "targetLanguage": manifest.get("targetLanguage", "unknown"),
        "segments": asr.get("segments", []),
        "instruction": (
            "Translate every segment using nearby segments as context. Return JSON with a "
            "segments array containing startSeconds, endSeconds, sourceText, and translatedText."
        ),
    }
    started = time.monotonic()
    completed = subprocess.run(
        shlex.split(args.command),
        input=json.dumps(request, ensure_ascii=False),
        text=True,
        capture_output=True,
    )
    if completed.returncode != 0:
        return write_pending(
            output,
            args,
            "\n".join((completed.stderr or completed.stdout).strip().splitlines()[-12:]),
            duration=time.monotonic() - started,
        )
    try:
        response = json.loads(completed.stdout)
    except json.JSONDecodeError as error:
        return write_pending(
            output,
            args,
            f"Translation command returned invalid JSON: {error}",
            duration=time.monotonic() - started,
        )

    segments = []
    for segment in response.get("segments", []):
        translated = str(segment.get("translatedText", "")).strip()
        if not translated:
            continue
        segments.append(
            {
                "startSeconds": float(segment.get("startSeconds", 0)),
                "endSeconds": float(segment.get("endSeconds", 0)),
                "sourceText": str(segment.get("sourceText", "")).strip(),
                "translatedText": translated,
            }
        )
    result = {
        "schemaVersion": 1,
        "status": "pass" if segments else "missing evidence",
        "provider": args.provider,
        "model": args.model,
        "processingDurationSeconds": time.monotonic() - started,
        "segments": segments,
    }
    if not segments:
        result["reason"] = "Translation command returned no translated segments."
    output.write_text(
        json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    return 0 if segments else 2


def write_pending(output, args, reason, duration=None):
    result = {
        "schemaVersion": 1,
        "status": "pending",
        "provider": args.provider,
        "model": args.model,
        "reason": reason or "unknown",
        "segments": [],
    }
    if duration is not None:
        result["processingDurationSeconds"] = duration
    output.write_text(
        json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    return 2


if __name__ == "__main__":
    sys.exit(main())
