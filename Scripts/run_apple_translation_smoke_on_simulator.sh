#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
bundle_id="${APPLE_TRANSLATION_SMOKE_BUNDLE_ID:-com.vanch.V-Translator}"
scheme="${APPLE_TRANSLATION_SMOKE_SCHEME:-VTranslator}"
derived_data="${APPLE_TRANSLATION_SMOKE_DERIVED_DATA:-/tmp/VTranslatorLiveReplayDerived}"
destination_udid="${APPLE_TRANSLATION_SMOKE_SIMULATOR_UDID:-${LIVE_REPLAY_SIMULATOR_UDID:-}}"
device_name="${APPLE_TRANSLATION_SMOKE_DEVICE_NAME:-iPhone 17 Pro}"
source_language="${APPLE_TRANSLATION_SMOKE_SOURCE:-en}"
target_language="${APPLE_TRANSLATION_SMOKE_TARGET:-zh}"
default_smoke_text="Whether it is video or image, we need a fixed monthly content calendar."
smoke_text="${APPLE_TRANSLATION_SMOKE_TEXT:-$default_smoke_text}"
report_dir="${APPLE_TRANSLATION_SMOKE_REPORT_DIR:-$repo_root/Reports/live-translate-replay}"
timestamp="$(date +%Y-%m-%d-%H%M%S)"
log_path="${APPLE_TRANSLATION_SMOKE_LOG_PATH:-$report_dir/apple-translation-smoke-$timestamp.log}"
json_report_path="${APPLE_TRANSLATION_SMOKE_JSON_REPORT_PATH:-$report_dir/apple-translation-smoke-$timestamp.json}"
markdown_report_path="${APPLE_TRANSLATION_SMOKE_MARKDOWN_REPORT_PATH:-$report_dir/apple-translation-smoke-$timestamp.md}"
skip_build="${APPLE_TRANSLATION_SMOKE_SKIP_BUILD:-0}"

if ! xcrun simctl help >/dev/null 2>&1; then
  echo "simctl is unavailable. Select a full Xcode with: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" >&2
  exit 1
fi

if [[ -z "$destination_udid" ]]; then
  booted_udid="$(xcrun simctl list devices booted | sed -n 's/.*(\([0-9A-F-]\{36\}\)) (Booted).*/\1/p' | head -n 1)"
  if [[ -n "$booted_udid" ]]; then
    destination_udid="$booted_udid"
  else
    echo "No booted simulator. Boot '$device_name' or set APPLE_TRANSLATION_SMOKE_SIMULATOR_UDID." >&2
    exit 1
  fi
fi

mkdir -p "$report_dir"

if [[ "$skip_build" != "1" ]]; then
  echo "Building $scheme for simulator $destination_udid..."
  xcodebuild \
    -project "$repo_root/VTranslator.xcodeproj" \
    -scheme "$scheme" \
    -configuration Debug \
    -destination "platform=iOS Simulator,id=$destination_udid" \
    -derivedDataPath "$derived_data" \
    build \
    -quiet
fi

app_path="$derived_data/Build/Products/Debug-iphonesimulator/VTranslator.app"
if [[ ! -d "$app_path" ]]; then
  echo "Built app not found at $app_path" >&2
  exit 1
fi

echo "Installing app..."
xcrun simctl install "$destination_udid" "$app_path"

echo "Running Apple Translation smoke: $source_language -> $target_language"
xcrun simctl spawn "$destination_udid" launchctl setenv APPLE_TRANSLATION_SMOKE_SOURCE "$source_language"
xcrun simctl spawn "$destination_udid" launchctl setenv APPLE_TRANSLATION_SMOKE_TARGET "$target_language"
xcrun simctl spawn "$destination_udid" launchctl setenv APPLE_TRANSLATION_SMOKE_TEXT "$smoke_text"
set +e
xcrun simctl launch \
  --terminate-running-process \
  --console-pty \
  "$destination_udid" \
  "$bundle_id" \
  --run-apple-translation-smoke \
  2>&1 | tee "$log_path"
launch_status=${PIPESTATUS[0]}
set -e
xcrun simctl spawn "$destination_udid" launchctl unsetenv APPLE_TRANSLATION_SMOKE_SOURCE >/dev/null 2>&1 || true
xcrun simctl spawn "$destination_udid" launchctl unsetenv APPLE_TRANSLATION_SMOKE_TARGET >/dev/null 2>&1 || true
xcrun simctl spawn "$destination_udid" launchctl unsetenv APPLE_TRANSLATION_SMOKE_TEXT >/dev/null 2>&1 || true

python3 - "$log_path" "$json_report_path" "$markdown_report_path" "$source_language" "$target_language" "$smoke_text" "$launch_status" <<'PY'
import json
import sys
from datetime import datetime, timezone
from pathlib import Path

log_path, json_path, md_path, source, target, text, launch_status = sys.argv[1:]
diagnostic = None
for line in Path(log_path).read_text(encoding="utf-8", errors="replace").splitlines():
    if "APPLE_TRANSLATION_SMOKE_JSON " in line:
        payload = line.split("APPLE_TRANSLATION_SMOKE_JSON ", 1)[1]
        diagnostic = json.loads(payload)

passed = bool(diagnostic and diagnostic.get("translationSucceeded") is True)
report = {
    "generatedAt": datetime.now(timezone.utc).isoformat(),
    "logPath": str(Path(log_path).resolve()),
    "sourceLanguage": source,
    "targetLanguage": target,
    "text": text,
    "launchStatus": int(launch_status),
    "passed": passed,
    "overallStatus": "pass" if passed else "pending",
    "evidenceLevel": "apple-translation-pass" if passed else "pending",
    "diagnostic": diagnostic,
}
Path(json_path).write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

diag = diagnostic or {}
lines = [
    "# Apple Translation Smoke Report",
    "",
    f"Generated: `{report['generatedAt']}`",
    f"Log: `{report['logPath']}`",
    f"Pair: `{source}` -> `{target}`",
    "",
    "## Summary",
    "",
    f"Overall: `{report['overallStatus']}`",
    f"Evidence: `{report['evidenceLevel']}`",
    "",
    "## Diagnostic",
    "",
    "| Field | Value |",
    "| --- | --- |",
    f"| Source identifier | `{diag.get('sourceIdentifier', 'missing evidence')}` |",
    f"| Target identifier | `{diag.get('targetIdentifier', 'missing evidence')}` |",
    f"| Availability status | `{diag.get('availabilityStatus', 'missing evidence')}` |",
    f"| Prepare succeeded | `{diag.get('prepareSucceeded', 'missing evidence')}` |",
    f"| Translation succeeded | `{diag.get('translationSucceeded', 'missing evidence')}` |",
    f"| Error | `{diag.get('error') or 'none'}` |",
]
if diag.get("translatedText"):
    lines.extend(["", "## Translation", "", diag["translatedText"]])
Path(md_path).write_text("\n".join(lines) + "\n", encoding="utf-8")
print(json.dumps({"passed": passed, "markdown": md_path, "json": json_path}, indent=2))
PY

echo "Apple Translation smoke report: $markdown_report_path"
exit 0
