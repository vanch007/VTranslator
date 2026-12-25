#!/usr/bin/env python3
import argparse
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path


DEFAULT_PYTHON = Path(os.environ.get("VTRANSLATOR_DEMUCS_PYTHON", sys.executable))


def main():
    parser = argparse.ArgumentParser(
        description="Extract a Demucs vocals stem for a Live Translate audit package."
    )
    parser.add_argument("package", type=Path)
    parser.add_argument("--python", type=Path, default=DEFAULT_PYTHON)
    parser.add_argument("--model", default="htdemucs")
    parser.add_argument("--device", default="mps")
    parser.add_argument("--separator-command")
    args = parser.parse_args()

    package = args.package.resolve()
    source = package / "raw-microphone.wav"
    output_audio = package / "reference-vocals.wav"
    manifest_path = package / "vocal-separation.json"
    if not source.is_file():
        write_manifest(
            manifest_path,
            status="missing evidence",
            reason=f"Audio file is missing: {source}",
            model=args.model,
            device=args.device,
        )
        return 2

    separation_root = package / "demucs-separation"
    started = time.monotonic()
    if args.separator_command:
        command = [
            part.format(
                input=str(source),
                output=str(separation_root),
                package=str(package),
            )
            for part in args.separator_command.split()
        ]
    else:
        if not args.python.is_file():
            write_manifest(
                manifest_path,
                status="pending",
                reason=f"Demucs Python is unavailable: {args.python}",
                model=args.model,
                device=args.device,
            )
            return 2
        command = [
            str(args.python),
            "-m",
            "demucs.separate",
            "-n",
            args.model,
            "--two-stems",
            "vocals",
            "--float32",
            "--segment",
            "7",
            "--overlap",
            "0.1",
            "--shifts",
            "1",
            "-j",
            "1",
            "-d",
            args.device,
            "-o",
            str(separation_root),
            str(source),
        ]

    completed = subprocess.run(command, text=True, capture_output=True)
    vocals = newest_vocals(separation_root)
    if completed.returncode != 0 or vocals is None:
        write_manifest(
            manifest_path,
            status="fail",
            reason=tail(completed.stderr or completed.stdout),
            model=args.model,
            device=args.device,
            command=command,
            duration=time.monotonic() - started,
        )
        return completed.returncode or 2

    ffmpeg = shutil.which("ffmpeg")
    if ffmpeg is None:
        write_manifest(
            manifest_path,
            status="pending",
            reason="ffmpeg is unavailable.",
            model=args.model,
            device=args.device,
            command=command,
            duration=time.monotonic() - started,
        )
        return 2

    convert_command = [
        ffmpeg,
        "-hide_banner",
        "-loglevel",
        "error",
        "-y",
        "-i",
        str(vocals),
        "-af",
        "highpass=f=80,lowpass=f=7600,dynaudnorm=f=150:g=8:p=0.95:m=8",
        "-ar",
        "16000",
        "-ac",
        "1",
        "-c:a",
        "pcm_f32le",
        str(output_audio),
    ]
    converted = subprocess.run(convert_command, text=True, capture_output=True)
    if converted.returncode != 0 or not output_audio.is_file():
        write_manifest(
            manifest_path,
            status="fail",
            reason=tail(converted.stderr or converted.stdout),
            model=args.model,
            device=args.device,
            command=command + ["&&"] + convert_command,
            duration=time.monotonic() - started,
        )
        return converted.returncode or 2

    write_manifest(
        manifest_path,
        status="pass",
        reason="Demucs vocals stem extracted and converted to 16 kHz mono Float32 WAV.",
        model=args.model,
        device=args.device,
        command=command,
        duration=time.monotonic() - started,
        source=vocals,
        output=output_audio,
    )
    return 0


def newest_vocals(root):
    candidates = list(root.rglob("vocals.wav"))
    return max(candidates, key=lambda path: path.stat().st_mtime) if candidates else None


def write_manifest(
    path,
    status,
    reason,
    model,
    device,
    command=None,
    duration=None,
    source=None,
    output=None,
):
    result = {
        "schemaVersion": 1,
        "status": status,
        "provider": "demucs",
        "model": model,
        "device": device,
        "reason": reason,
    }
    if command:
        result["command"] = command
    if duration is not None:
        result["processingDurationSeconds"] = duration
    if source:
        result["sourceStem"] = str(source)
    if output:
        result["outputAudio"] = str(output)
    path.write_text(
        json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )


def tail(value, lines=12):
    parts = (value or "Demucs failed without diagnostic output.").strip().splitlines()
    return "\n".join(parts[-lines:])


if __name__ == "__main__":
    sys.exit(main())
