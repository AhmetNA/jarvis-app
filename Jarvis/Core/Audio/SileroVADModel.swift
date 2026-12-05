import CoreML
import FluidAudio
import Foundation

extension VadManager {
    /// Silero VAD v6.0.0, the model the app was tuned on. FluidAudio 0.18 ships v6.2.1, which
    /// counted keyboard clicks as speech and ran the wake model on 41–66% of a typing clip
    /// (v6.0.0: 0%; 27 Nov 2026). FluidAudio 0.12 downloaded v6.0.0 into this folder; without
    /// it, FluidAudio's own model is used.
    static func pinned(config: VadConfig) async throws -> VadManager {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FluidAudio/Models/silero-vad-coreml/silero-vad-unified-256ms-v6.0.0.mlmodelc")
        guard FileManager.default.fileExists(atPath: url.path) else {
            owLog("[VAD] Silero v6.0.0 not found; using FluidAudio's default model")
            return try await VadManager(config: config)
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = config.computeUnits
        return VadManager(config: config, vadModel: try MLModel(contentsOf: url, configuration: configuration))
    }
}
