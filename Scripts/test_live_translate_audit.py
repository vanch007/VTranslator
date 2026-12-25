import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).with_name("analyze_live_translate_audit.py")
TRANSLATION_SCRIPT = Path(__file__).with_name("run_live_audit_reference_translation.py")
SEPARATION_SCRIPT = Path(__file__).with_name("run_live_audit_vocal_separation.py")


class LiveTranslateAuditAnalyzerTests(unittest.TestCase):
    def test_aligns_phone_and_reference_by_audio_interval(self):
        with tempfile.TemporaryDirectory() as tmp:
            package = Path(tmp)
            write_package(package, include_translation=True)
            subprocess.run([str(SCRIPT), str(package)], check=True, capture_output=True)
            report = json.loads((package / "audit-report.json").read_text())

            self.assertEqual(report["statuses"]["recordingIntegrity"], "pass")
            self.assertEqual(report["statuses"]["sourceAlignment"], "pass")
            self.assertEqual(report["statuses"]["translationReview"], "pass")
            self.assertEqual(report["metrics"]["alignedSourceCount"], 1)

    def test_missing_reference_translation_is_pending(self):
        with tempfile.TemporaryDirectory() as tmp:
            package = Path(tmp)
            write_package(package, include_translation=False)
            subprocess.run([str(SCRIPT), str(package)], check=True, capture_output=True)
            report = json.loads((package / "audit-report.json").read_text())

            self.assertEqual(report["statuses"]["sourceAlignment"], "pass")
            self.assertEqual(report["statuses"]["referenceTranslation"], "pending")
            self.assertEqual(report["statuses"]["translationReview"], "pending")

    def test_low_overlap_is_missing_evidence(self):
        with tempfile.TemporaryDirectory() as tmp:
            package = Path(tmp)
            write_package(package, include_translation=True, phone_start=10, phone_end=12)
            subprocess.run([str(SCRIPT), str(package)], check=True, capture_output=True)
            report = json.loads((package / "audit-report.json").read_text())

            self.assertEqual(report["statuses"]["sourceAlignment"], "missing evidence")
            self.assertEqual(report["sourceAlignments"][0]["status"], "missing evidence")

    def test_recording_integrity_uses_written_frames_over_capture_lifecycle(self):
        with tempfile.TemporaryDirectory() as tmp:
            package = Path(tmp)
            write_package(package, include_translation=False)
            manifest_path = package / "session.json"
            manifest = json.loads(manifest_path.read_text())
            manifest["audio"].update(
                {
                    "durationSeconds": 2.0,
                    "captureSpanSeconds": 8.0,
                    "framesWritten": 32000,
                    "sampleRate": 16000,
                }
            )
            manifest_path.write_text(json.dumps(manifest))

            subprocess.run([str(SCRIPT), str(package)], check=True, capture_output=True)
            report = json.loads((package / "audit-report.json").read_text())

            self.assertEqual(report["statuses"]["recordingIntegrity"], "pass")
            self.assertEqual(report["metrics"]["frameDurationDeltaSeconds"], 0.0)

    def test_reference_translation_command_adapter(self):
        with tempfile.TemporaryDirectory() as tmp:
            package = Path(tmp)
            (package / "session.json").write_text(
                json.dumps({"sourceLanguage": "vi", "targetLanguage": "zh"})
            )
            (package / "desktop-asr.json").write_text(
                json.dumps(
                    {
                        "status": "pass",
                        "segments": [
                            {
                                "startSeconds": 0,
                                "endSeconds": 1,
                                "text": "xin chao",
                            }
                        ],
                    }
                )
            )
            helper = package / "translation_helper.py"
            helper.write_text(
                "import json,sys\n"
                "request=json.load(sys.stdin)\n"
                "segment=request['segments'][0]\n"
                "json.dump({'segments':[{'startSeconds':segment['startSeconds'],"
                "'endSeconds':segment['endSeconds'],'sourceText':segment['text'],"
                "'translatedText':'你好'}]},sys.stdout,ensure_ascii=False)\n"
            )
            subprocess.run(
                [
                    str(TRANSLATION_SCRIPT),
                    str(package),
                    "--command",
                    f"{sys.executable} {helper}",
                    "--provider",
                    "fixture-provider",
                    "--model",
                    "fixture-model",
                ],
                check=True,
                capture_output=True,
            )
            result = json.loads(
                (package / "reference-translation.json").read_text()
            )
            self.assertEqual(result["status"], "pass")
            self.assertEqual(result["provider"], "fixture-provider")
            self.assertEqual(result["model"], "fixture-model")
            self.assertEqual(result["segments"][0]["translatedText"], "你好")

    def test_vocal_separation_command_adapter(self):
        with tempfile.TemporaryDirectory() as tmp:
            package = Path(tmp)
            source = package / "raw-microphone.wav"
            source.write_bytes(b"fixture")
            helper = package / "separator.py"
            helper.write_text(
                "from pathlib import Path\n"
                "import shutil,sys\n"
                "source=Path(sys.argv[1]); root=Path(sys.argv[2])\n"
                "target=root/'fixture'/'track'/'vocals.wav'\n"
                "target.parent.mkdir(parents=True,exist_ok=True)\n"
                "shutil.copyfile(source,target)\n"
            )
            fake_ffmpeg = package / "ffmpeg"
            fake_ffmpeg.write_text(
                "#!/bin/sh\n"
                "last=''\n"
                "for arg in \"$@\"; do last=\"$arg\"; done\n"
                "cp \"$6\" \"$last\"\n"
            )
            fake_ffmpeg.chmod(0o755)
            env = dict(**__import__("os").environ)
            env["PATH"] = f"{package}:{env['PATH']}"
            command = (
                f"{sys.executable} {helper} {{input}} {{output}}"
            )
            completed = subprocess.run(
                [
                    str(SEPARATION_SCRIPT),
                    str(package),
                    "--separator-command",
                    command,
                ],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(completed.returncode, 0, completed.stderr)
            manifest = json.loads(
                (package / "vocal-separation.json").read_text()
            )
            self.assertEqual(manifest["status"], "pass")
            self.assertTrue((package / "reference-vocals.wav").is_file())


def write_package(package, include_translation, phone_start=0.1, phone_end=2.1):
    manifest = {
        "sessionID": "session-1",
        "completionState": "complete",
        "monotonicDurationSeconds": 2.2,
        "sourceLanguage": "vi",
        "targetLanguage": "zh",
        "audio": {
            "durationSeconds": 2.1,
            "captureSpanSeconds": 2.0,
            "framesDropped": 0,
        },
    }
    (package / "session.json").write_text(json.dumps(manifest))
    events = [
        {
            "type": "asr_final",
            "paragraphID": "p1",
            "segmentID": "s1",
            "eventSeconds": 2.2,
            "audioStartSeconds": phone_start,
            "audioEndSeconds": phone_end,
            "payload": {"text": "xin chao"},
        },
        {
            "type": "translation_accepted",
            "paragraphID": "p1",
            "version": 1,
            "eventSeconds": 2.3,
            "payload": {
                "sourceText": "xin chao",
                "translatedText": "你好",
            },
        },
    ]
    (package / "phone-events.jsonl").write_text(
        "".join(json.dumps(event, ensure_ascii=False) + "\n" for event in events)
    )
    desktop = {
        "status": "pass",
        "provider": "fixture",
        "model": "fixture",
        "segments": [
            {
                "startSeconds": 0,
                "endSeconds": 2,
                "text": "xin chao",
            }
        ],
    }
    (package / "desktop-asr.json").write_text(json.dumps(desktop))
    if include_translation:
        reference = {
            "status": "pass",
            "provider": "fixture",
            "model": "fixture",
            "segments": [
                {
                    "startSeconds": 0,
                    "endSeconds": 2,
                    "sourceText": "xin chao",
                    "translatedText": "你好",
                }
            ],
        }
        (package / "reference-translation.json").write_text(json.dumps(reference))


if __name__ == "__main__":
    unittest.main()
