import Foundation

/// One stretch of speech cut from a meeting source, ready for Whisper and the speaker model.
struct MeetingSegment: Sendable {
    /// Position of the first sample in the source's stream since it (re)started.
    let startSample: Int
    let samples: [Float]
    let voicedSeconds: Double

    var seconds: Double { Double(samples.count) / Double(MeetingSegmenter.sampleRate) }
}

/// Cuts a continuous 16 kHz stream into utterances: a segment ends after ~0.7 s of silence or at
/// 15 s. Segments with too little voice are dropped; on silence or noise Whisper writes
/// "Altyazı M.K." and similar. Energy-based with an adaptive noise floor, so it runs on every
/// chunk for hours without a model.
struct MeetingSegmenter {
    static let sampleRate = 16_000
    static let frameSamples = 480 // 30 ms
    static let endSilenceSeconds = 0.7
    static let maximumSeconds = 15.0
    static let minimumVoicedSeconds = 0.4
    static let prerollSeconds = 0.3
    /// Never counts as voice below this (-46 dBFS).
    static let absoluteFloor: Float = 0.005

    private var pending: [Float] = []
    private var position = 0
    private var preroll: [Float] = []
    private var current: [Float] = []
    private var currentStart = 0
    private var voicedFrames = 0
    private var trailingSilentFrames = 0
    private var noiseFloor: Float = 0.003

    mutating func ingest(_ samples: [Float]) -> [MeetingSegment] {
        pending.append(contentsOf: samples)
        var emitted: [MeetingSegment] = []
        var offset = 0
        while pending.count - offset >= Self.frameSamples {
            let frame = Array(pending[offset..<(offset + Self.frameSamples)])
            offset += Self.frameSamples
            if let segment = process(frame) { emitted.append(segment) }
        }
        pending.removeFirst(offset)
        return emitted
    }

    /// Ends the segment in progress (stop or pause).
    mutating func flush() -> MeetingSegment? {
        defer {
            current = []
            voicedFrames = 0
            trailingSilentFrames = 0
        }
        guard !current.isEmpty else { return nil }
        return finished(trimTrailing: true)
    }

    private mutating func process(_ frame: [Float]) -> MeetingSegment? {
        let rms = sqrt(frame.reduce(Float.zero) { $0 + $1 * $1 } / Float(frame.count))
        let threshold = max(Self.absoluteFloor, noiseFloor * 3)
        let voiced = rms >= threshold
        // The floor drops to quiet frames quickly and rises slowly between words; during speech
        // it rises only over minutes, so a long monologue is never mistaken for noise but a fan
        // switched on mid-meeting still is.
        if rms > 0 {
            if rms < noiseFloor {
                noiseFloor = noiseFloor * 0.9 + rms * 0.1
            } else {
                let rise: Float = voiced ? 0.0002 : 0.01
                noiseFloor = noiseFloor * (1 - rise) + rms * rise
            }
            noiseFloor = min(max(noiseFloor, 0.0005), 0.05)
        }
        defer { position += frame.count }

        if current.isEmpty {
            if voiced {
                currentStart = position - preroll.count
                current = preroll + frame
                voicedFrames = 1
                trailingSilentFrames = 0
                preroll = []
            } else {
                preroll.append(contentsOf: frame)
                let keep = Int(Self.prerollSeconds * Double(Self.sampleRate))
                if preroll.count > keep { preroll.removeFirst(preroll.count - keep) }
            }
            return nil
        }

        current.append(contentsOf: frame)
        if voiced {
            voicedFrames += 1
            trailingSilentFrames = 0
        } else {
            trailingSilentFrames += 1
        }
        let silence = Double(trailingSilentFrames * Self.frameSamples) / Double(Self.sampleRate)
        if silence >= Self.endSilenceSeconds {
            return reset(finished(trimTrailing: true))
        }
        if Double(current.count) / Double(Self.sampleRate) >= Self.maximumSeconds {
            return reset(finished(trimTrailing: false))
        }
        return nil
    }

    private mutating func reset(_ segment: MeetingSegment?) -> MeetingSegment? {
        current = []
        voicedFrames = 0
        trailingSilentFrames = 0
        preroll = []
        return segment
    }

    private func finished(trimTrailing: Bool) -> MeetingSegment? {
        var samples = current
        if trimTrailing {
            // Keep 0.2 s of the closing silence.
            let keep = Int(0.2 * Double(Self.sampleRate) / Double(Self.frameSamples))
            let drop = max(0, trailingSilentFrames - keep) * Self.frameSamples
            if drop > 0, drop < samples.count { samples.removeLast(drop) }
        }
        let voicedSeconds = Double(voicedFrames * Self.frameSamples) / Double(Self.sampleRate)
        guard voicedSeconds >= Self.minimumVoicedSeconds else { return nil }
        return MeetingSegment(startSample: currentStart, samples: samples, voicedSeconds: voicedSeconds)
    }
}
