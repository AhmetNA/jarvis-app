import Foundation

/// A local decision for one window, not an identity assertion for the whole session.
struct SpeakerEvidence: Sendable {
    let score: Float
    let threshold: Float
    var matches: Bool { score >= threshold }

    /// Median power of inactive VAD frames. A gated headset may output digital zeros
    /// in pauses, which provide no information about the room.
    static func backgroundPower(samples: [Float], frames: [TargetSpeakerVADFrame]) -> Float? {
        let size = TargetSpeakerFilterConfiguration.vadFrameSamples
        var powers: [Float] = []
        for (i, frame) in frames.enumerated() where !frame.isVoiceActive {
            let start = i * size
            guard start + size <= samples.count else { continue }
            let power = samples[start..<(start + size)].reduce(Float.zero) { $0 + $1 * $1 } / Float(size)
            if power > 1e-10 { powers.append(power) }
        }
        guard !powers.isEmpty else { return nil }
        powers.sort()
        return powers[powers.count / 2]
    }

    /// Conservative starting margins, not learned probabilities. Clean, consistent
    /// speech keeps the configured threshold. Poor evidence can only raise it.
    static func evaluate(
        samples: ArraySlice<Float>, voicedSamples: Int, backgroundPower: Float?,
        mic: TargetSpeakerMic, playback: Bool, similarity: (score: Float, gap: Float), base: Float
    ) -> Self {
        var energy: Float = 0
        var clipped = 0
        for sample in samples {
            energy += sample * sample
            if abs(sample) >= 0.999 { clipped += 1 }
        }
        let power = energy / Float(max(1, samples.count))
        guard voicedSamples > 0, power.isFinite, power > 1e-10 else {
            return Self(score: -1, threshold: base)
        }
        let seconds = Float(voicedSamples) / Float(TargetSpeakerFilterConfiguration.sampleRate)
        var extra: Float = seconds < 0.6 ? 0.03 : seconds < 1 ? 0.015 : 0
        if let backgroundPower, power < 10 * backgroundPower { extra += 0.02 } // <10 dB contrast
        if clipped * 100 > samples.count { extra += 0.025 }
        if similarity.gap > 0.10 { extra += 0.015 }
        // Laptop speakers can bleed into the room mic. Bluetooth uses a separate
        // close-talk path with gated pauses. Its quiet speech needs extra evidence.
        if playback && mic != .buds { extra += 0.015 }
        if mic == .buds && power < 0.0000316 { extra += 0.015 } // -45 dBFS
        return Self(score: similarity.score, threshold: min(1, base + min(0.06, extra)))
    }
}
