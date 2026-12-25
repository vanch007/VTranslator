// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PiperNativeRuntime",
    platforms: [
        .iOS("26.0")
    ],
    products: [
        .library(
            name: "PiperNativeRuntime",
            targets: ["PiperNativeRuntime"]
        )
    ],
    targets: [
        .binaryTarget(
            name: "EspeakNgBinary",
            path: "XCFrameworks/espeak-ng.xcframework"
        ),
        .binaryTarget(
            name: "UcdBinary",
            path: "XCFrameworks/ucd.xcframework"
        ),
        .target(
            name: "PiperNativeC",
            dependencies: [
                "EspeakNgBinary",
                "UcdBinary"
            ],
            publicHeadersPath: "include",
            cxxSettings: [
                .unsafeFlags(["-std=c++17"])
            ],
            linkerSettings: [
                .linkedLibrary("c++")
            ]
        ),
        .target(
            name: "PiperNativeRuntime",
            dependencies: ["PiperNativeC"]
        )
    ],
    cxxLanguageStandard: .cxx17
)
