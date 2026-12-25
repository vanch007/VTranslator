// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "VTranslator",
    platforms: [
        .iOS("26.0"),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "VTranslatorCore",
            targets: ["VTranslatorCore"]
        )
    ],
    dependencies: [
        .package(path: "Packages/mlx-audio-swift"),
        .package(path: "Packages/mlx-swift-lm"),
        .package(path: "Packages/PiperNativeRuntime"),
        .package(path: "Packages/SherpaOnnxSwift"),
        .package(path: "Packages/CrispASRRuntime"),
        .package(url: "https://github.com/huggingface/swift-huggingface.git", from: "0.9.0"),
        .package(url: "https://github.com/huggingface/swift-transformers.git", from: "1.3.0")
    ],
    targets: [
        .target(
            name: "VTranslatorCore",
            dependencies: [
                .product(name: "MLXAudioCore", package: "mlx-audio-swift"),
                .product(name: "MLXAudioSTS", package: "mlx-audio-swift"),
                .product(name: "PiperNativeRuntime", package: "PiperNativeRuntime"),
                .product(name: "SherpaOnnxC", package: "SherpaOnnxSwift"),
                .product(name: "OnnxRuntimeBinary", package: "SherpaOnnxSwift"),
                .product(name: "CrispASRRuntime", package: "CrispASRRuntime"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXHuggingFace", package: "mlx-swift-lm"),
                .product(name: "HuggingFace", package: "swift-huggingface"),
                .product(name: "Tokenizers", package: "swift-transformers")
            ],
            path: "Sources",
            resources: [
                .process("Resources")
            ]
        )
    ]
)
