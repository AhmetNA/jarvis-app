import AVFoundation

/// Mixes the mic and the system audio into one 16 kHz stream. Both sources count samples from
/// the same start and system audio is gap-filled, so equal positions are the same moment; when
/// one falls more than 3 s behind (a stalled stream) it is padded with silence.
struct MeetingAudioMixer {
    static let maximumLag = 3 * 16_000

    let mixesSystem: Bool
    private var mic: [Float] = []
    private var system: [Float] = []

    init(mixesSystem: Bool) { self.mixesSystem = mixesSystem }

    mutating func add(_ samples: [Float], from source: MeetingSource) -> [Float] {
        switch source {
        case .mic: mic.append(contentsOf: samples)
        case .system: if mixesSystem { system.append(contentsOf: samples) } else { return [] }
        }
        guard mixesSystem else { return take(mic.count) }
        if mic.count - system.count > Self.maximumLag {
            system.append(contentsOf: [Float](repeating: 0, count: mic.count - system.count - Self.maximumLag))
        } else if system.count - mic.count > Self.maximumLag {
            mic.append(contentsOf: [Float](repeating: 0, count: system.count - mic.count - Self.maximumLag))
        }
        return take(min(mic.count, system.count))
    }

    /// Mac sound (re)starting: silence up to now, so its first sample lands at this moment.
    mutating func alignSystem() {
        guard mixesSystem, system.count < mic.count else { return }
        system.append(contentsOf: [Float](repeating: 0, count: mic.count - system.count))
    }

    /// Everything still held, the shorter side padded (stop or pause).
    mutating func flush() -> [Float] {
        let count = max(mic.count, mixesSystem ? system.count : 0)
        if mic.count < count { mic.append(contentsOf: [Float](repeating: 0, count: count - mic.count)) }
        if mixesSystem, system.count < count { system.append(contentsOf: [Float](repeating: 0, count: count - system.count)) }
        return take(count)
    }

    private mutating func take(_ count: Int) -> [Float] {
        guard count > 0 else { return [] }
        var out = Array(mic.prefix(count))
        if mixesSystem {
            for index in 0..<count { out[index] = max(-1, min(1, out[index] + system[index])) }
            system.removeFirst(count)
        }
        mic.removeFirst(count)
        return out
    }
}

/// Writes the meeting audio as AAC (.m4a) on its own queue.
final class MeetingAudioRecorder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.jarvis.meeting-audio", qos: .utility)
    private var mixer: MeetingAudioMixer
    private var file: AVAudioFile?
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    init(url: URL, mixesSystem: Bool) throws {
        mixer = MeetingAudioMixer(mixesSystem: mixesSystem)
        file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    func add(_ samples: [Float], from source: MeetingSource) {
        queue.async { [self] in write(mixer.add(samples, from: source)) }
    }

    func alignSystem() {
        queue.async { [self] in mixer.alignSystem() }
    }

    /// Pause: what's held is written so the two sources start level again on resume.
    func flush() {
        queue.async { [self] in write(mixer.flush()) }
    }

    func close() {
        queue.sync {
            write(mixer.flush())
            file = nil // AVAudioFile finishes the file when released.
        }
    }

    private func write(_ samples: [Float]) {
        guard let file, !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        do { try file.write(from: buffer) } catch { owLog("[Meeting] Audio write failed: \(error)") }
    }
}
