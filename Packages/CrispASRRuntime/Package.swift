// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CrispASRRuntime",
    platforms: [
        .iOS("26.0"),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "CrispASRRuntime",
            targets: ["CrispASRRuntime"]
        )
    ],
    targets: [
        .binaryTarget(
            name: "CrispASRBinary",
            path: "XCFrameworks/crispasr.xcframework"
        ),
        .target(
            name: "CrispASRC",
            dependencies: ["CrispASRBinary"],
            publicHeadersPath: "include"
        ),
        .target(
            name: "CrispASRRuntime",
            dependencies: ["CrispASRC"],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedFramework("Accelerate"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("Foundation"),
                .linkedFramework("Metal")
            ]
        )
    ]
)
