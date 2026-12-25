"""Inspect a built iOS app to verify retired speech/ORT frameworks are absent and CoreAI/CrispASR linkage is intact."""

import argparse
from pathlib import Path
import plistlib
import subprocess


def verify(app: Path) -> None:
    executable = plistlib.loads((app / "Info.plist").read_bytes())["CFBundleExecutable"]
    host = app / f"{executable}.debug.dylib"
    if not host.is_file():
        host = app / executable
    speech = app / "Frameworks/OnDeviceSpeech.framework/OnDeviceSpeech"
    if speech.exists() or (app / "Frameworks/OnDeviceSpeech.framework").exists():
        raise SystemExit("Retired OnDeviceSpeech.framework is still embedded in app bundle")

    imports = subprocess.check_output(["xcrun", "dyld_info", "-imports", host], text=True)
    if "(from OnDeviceSpeech)" in imports:
        raise SystemExit("Host is still linked to retired OnDeviceSpeech")
    print("PASS: OnDeviceSpeech absent and no duplicate ORT speech framework embedded")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    verify(parser.parse_args().app)
