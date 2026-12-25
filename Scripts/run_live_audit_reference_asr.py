#!/usr/bin/env python3
import argparse
import json
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(
        description="Run timestamped desktop Whisper ASR for a Live Translate audit package."
    )
    parser.add_argument("package", type=Path)
    parser.add_argument("--language")
    parser.add_argument("--model", default="large-v3")
    parser.add_argument("--whisper-command", default="whisper")
    parser.add_argument("--device", default="cpu")
    parser.add_argument("--audio-file", type=Path)
    args = parser.parse_args()

    package = args.package.resolve()
    audio = args.audio_file.resolve() if args.audio_file else package / "raw-microphone.wav"
    output = package / "desktop-asr.json"
    if not audio.is_file():
        write_result(
            output,
            status="missing evidence",
            provider="openai-whisper-cli",
            model=args.model,
            reason=f"Audio file is missing: {audio}",
        )
        return 2

    whisper = shutil.which(args.whisper_command)
    if whisper is None:
        write_result(
            output,
            status="pending",
            provider="openai-whisper-cli",
            model=args.model,
            reason=f"Whisper command is unavailable: {args.whisper_command}",
        )
        return 2

    started = time.monotonic()
    with tempfile.TemporaryDirectory(prefix="vtranslator-live-audit-asr-") as tmp:
        command = [
            whisper,
            str(audio),
            "--model",
            args.model,
            "--device",
            args.device,
            "--task",
            "transcribe",
            "--output_dir",
            tmp,
            "--output_format",
            "json",
            "--verbose",
            "False",
            "--word_timestamps",
            "True",
            "--fp16",
            "False" if args.device == "cpu" else "True",
        ]
        if args.language:
            command.extend(["--language", args.language])
        completed = subprocess.run(command, text=True, capture_output=True)
        json_path = Path(tmp) / f"{audio.stem}.json"
        if completed.returncode != 0 or not json_path.is_file():
            write_result(
                output,
                status="pending",
                provider="openai-whisper-cli",
                model=args.model,
                reason=tail(completed.stderr or completed.stdout),
                command=command,
                duration=time.monotonic() - started,
            )
            return completed.returncode or 2

        raw = json.loads(json_path.read_text(encoding="utf-8"))
        segments = []
        for segment in raw.get("segments", []):
            text = str(segment.get("text", "")).strip()
            if not text:
                continue
            segments.append(
                {
                    "startSeconds": float(segment.get("start", 0)),
                    "endSeconds": float(segment.get("end", 0)),
                    "text": text,
                    "averageLogProbability": segment.get("avg_logprob"),
                    "noSpeechProbability": segment.get("no_speech_prob"),
                }
            )
        result = {
            "schemaVersion": 1,
            "status": "pass" if segments else "missing evidence",
            "provider": "openai-whisper-cli",
            "model": args.model,
            "language": raw.get("language") or args.language or "unknown",
            "device": args.device,
            "processingDurationSeconds": time.monotonic() - started,
            "command": command,
            "segments": segments,
        }
        if not segments:
            result["reason"] = "Whisper returned no non-empty segments."
        output.write_text(
            json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )
    return 0


def write_result(output, status, provider, model, reason, command=None, duration=None):
    result = {
        "schemaVersion": 1,
        "status": status,
        "provider": provider,
        "model": model,
        "reason": reason or "unknown",
        "segments": [],
    }
    if command:
        result["command"] = command
    if duration is not None:
        result["processingDurationSeconds"] = duration
    output.write_text(
        json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )


def tail(value, lines=12):
    parts = (value or "Whisper failed without diagnostic output.").strip().splitlines()
    return "\n".join(parts[-lines:])


if __name__ == "__main__":
    sys.exit(main())
