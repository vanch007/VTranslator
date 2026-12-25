// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SherpaOnnxSwift",
    platforms: [
        .iOS("26.0")
    ],
    products: [
        .library(
            name: "SherpaOnnxC",
            targets: ["SherpaOnnxC"]
        ),
        .library(
            name: "OnnxRuntimeBinary",
            targets: ["OnnxRuntimeBinary"]
        )
    ],
    targets: [
        .binaryTarget(
            name: "SherpaOnnxBinary",
            path: "XCFrameworks/sherpa-onnx.xcframework"
        ),
        .binaryTarget(
            name: "OnnxRuntimeBinary",
            path: "XCFrameworks/onnxruntime.xcframework"
        ),
        .target(
            name: "SherpaOnnxC",
            dependencies: [
                "SherpaOnnxBinary"
            ],
            publicHeadersPath: "include"
        )
    ]
)
