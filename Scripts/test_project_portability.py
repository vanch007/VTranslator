"""Offline checks for the iOS deployment floor and consolidated package linkage."""

from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]
IOS_MINIMUM = "26.0"
LINKED_LOCAL_PACKAGES = [
    "mlx-audio-swift",
    "mlx-swift-lm",
    "mlx-swift",
    "PiperNativeRuntime",
    "SherpaOnnxSwift",
    "CrispASRRuntime",
]


class ProjectPortabilityTests(unittest.TestCase):
    def test_ios_deployment_targets(self):
        spec = (ROOT / "project.yml").read_text()
        project = (ROOT / "VTranslator.xcodeproj" / "project.pbxproj").read_text()
        targets = re.findall(r"(?m)^    platform: iOS$", spec)
        self.assertTrue(targets)
        self.assertEqual(
            re.findall(r'(?m)^    deploymentTarget: "([^"]+)"$', spec),
            [IOS_MINIMUM] * len(targets),
        )
        # Debug and Release should both survive XcodeGen regeneration.
        self.assertEqual(
            re.findall(r"IPHONEOS_DEPLOYMENT_TARGET = ([^;]+);", project),
            [IOS_MINIMUM] * (2 * len(targets)),
        )
        piper = (ROOT / "Scripts" / "build_piper_native_runtime.sh").read_text()
        self.assertIn(f'IOS_DEPLOYMENT_TARGET="${{IOS_DEPLOYMENT_TARGET:-{IOS_MINIMUM}}}"', piper)
        mlx_config = ROOT / "Packages/mlx-swift/xcode/xcconfig/common.xcconfig"
        self.assertIn(
            f"IPHONEOS_DEPLOYMENT_TARGET = {IOS_MINIMUM}",
            mlx_config.read_text().splitlines(),
        )

    def test_local_package_ios_floors(self):
        manifests = [ROOT / "Package.swift"] + [
            ROOT / "Packages" / name / "Package.swift"
            for name in LINKED_LOCAL_PACKAGES
        ]
        for manifest in manifests:
            with self.subTest(package=manifest.parent.name):
                self.assertIn(f'.iOS("{IOS_MINIMUM}")', manifest.read_text())

    def test_retired_packages_are_unlinked(self):
        package_swift = (ROOT / "Package.swift").read_text()
        project_yml = (ROOT / "project.yml").read_text()
        for retired in ["OnDeviceSpeech", "MossTranscribeDiarize", "CohereMetal", "CoreAIRuntimeBridge", "MLXAudioSTT", "MLXAudioTTS"]:
            self.assertNotIn(retired, package_swift)
            self.assertNotIn(retired, project_yml)
