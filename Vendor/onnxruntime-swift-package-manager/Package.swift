// swift-tools-version: 5.6
// Vendored copy of microsoft/onnxruntime-swift-package-manager 1.19.2 (commit bbc428e, MIT).
// Microsoft removed that repository and download.onnxruntime.ai in November 2026, so a fresh
// resolve of the original package fails. See README.md for where the binary came from.

import PackageDescription

let package = Package(
    name: "onnxruntime",
    platforms: [.macOS(.v11)],
    products: [
        .library(name: "onnxruntime", type: .static, targets: ["OnnxRuntimeBindings"]),
    ],
    targets: [
        .target(name: "OnnxRuntimeBindings",
                dependencies: ["onnxruntime"],
                path: "objectivec",
                exclude: ["ReadMe.md"],
                cxxSettings: [.define("SPM_BUILD")]),
        .binaryTarget(name: "onnxruntime", path: "onnxruntime.xcframework"),
    ],
    cxxLanguageStandard: .cxx17
)
