# ONNX Runtime 1.19.2 (vendored)

Copy of `microsoft/onnxruntime-swift-package-manager` at tag 1.19.2 (commit `bbc428e`), MIT
licensed (`LICENSE`). Microsoft took that repository, `microsoft/onnxruntime` and
`download.onnxruntime.ai` offline in November 2026, so the original package no longer resolves.

- `objectivec/`: the package's Objective-C bindings, unchanged; the training API files the
  original `Package.swift` excluded are left out.
- `onnxruntime.xcframework`: only the macOS slice (arm64 + x86_64 static library) of
  `pod-archive-onnxruntime-c-1.19.2.zip`, unchanged. SwiftPM downloaded that archive before the
  takedown and checked it against the package's checksum
  `28787ee2f966a2c47eb293322c733c5dc4b5e3327cec321c1fe31a7c698edf68`.
  The iOS slices are dropped from the folder and from `Info.plist`.
- SHA-256 of `macos-arm64_x86_64/onnxruntime.framework/Versions/A/onnxruntime`:
  `ab5968ff0304b2e11561400b9833c6841f22ec01b091f8f251acb64938ef96ad`

The extensions package (`onnxruntime_extensions`) is not used and not included.
