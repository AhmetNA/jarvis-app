// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "OpenWhisper",
    platforms: [
        .macOS("14.2")
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", exact: "1.1.1"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.4"),
        .package(path: "Vendor/onnxruntime-swift-package-manager"),
    ],
    targets: [
        .systemLibrary(
            name: "CDeepFilter",
            path: "Vendor/DeepFilter"
        ),
        .systemLibrary(
            name: "CWebRTCAEC",
            path: "Vendor/WebRTCAEC"
        ),
        .executableTarget(
            name: "OpenWhisper",
            dependencies: [
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "onnxruntime", package: "onnxruntime-swift-package-manager"),
                "CDeepFilter",
                "CWebRTCAEC",
            ],
            path: "OpenWhisper",
            exclude: ["Info.plist", "OpenWhisper.entitlements"],
            resources: [
                .process("Resources"),
                .copy("Models/smart_turn.mlmodelc"),
                .copy("Models/IconClassifier.mlmodelc"),
                .copy("Models/SmartTurn-LICENSE.txt")
            ],
            linkerSettings: [
                // libDF (DeepFilterNet 3's Rust core, `capi` feature) is vendored as a prebuilt
                // dylib — see Vendor/DeepFilter/README.md for how it was built. It carries
                // install name @rpath/libdf.dylib; build.sh copies it next to the executable,
                // which is already on the linker-provided @loader_path rpath.
                .unsafeFlags([
                    "-L", "Vendor/DeepFilter/lib", "-ldf",
                    "-L", "Vendor/WebRTCAEC/lib", "-lwebrtc_aec"
                ]),
                .linkedLibrary("c++"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Foundation")
            ]
        ),
        .testTarget(
            name: "OpenWhisperTests",
            dependencies: ["OpenWhisper"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
