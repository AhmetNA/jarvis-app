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

    /// Mic and system samples lined up, plus their mix.
    struct Channels {
        var mic: [Float] = []
        var system: [Float] = []

        var mixed: [Float] {
            guard !system.isEmpty else { return mic }
            return zip(mic, system).map { max(-1, min(1, $0 + $1)) }
        }
    }

    mutating func add(_ samples: [Float], from source: MeetingSource) -> [Float] {
        addChannels(samples, from: source).mixed
    }

    mutating func addChannels(_ samples: [Float], from source: MeetingSource) -> Channels {
        switch source {
        case .mic: mic.append(contentsOf: samples)
        case .system: if mixesSystem { system.append(contentsOf: samples) } else { return Channels() }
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
    mutating func flush() -> [Float] { flushChannels().mixed }

    mutating func flushChannels() -> Channels {
        let count = max(mic.count, mixesSystem ? system.count : 0)
        if mic.count < count { mic.append(contentsOf: [Float](repeating: 0, count: count - mic.count)) }
        if mixesSystem, system.count < count { system.append(contentsOf: [Float](repeating: 0, count: count - system.count)) }
        return take(count)
    }

    private mutating func take(_ count: Int) -> Channels {
        guard count > 0 else { return Channels() }
        var out = Channels(mic: Array(mic.prefix(count)))
        if mixesSystem {
            out.system = Array(system.prefix(count))
            system.removeFirst(count)
        }
        mic.removeFirst(count)
        return out
    }
}

/// Writes the meeting audio as AAC on its own queue: `Ses.m4a`, the mix to listen to, and
/// `channelsURL`, the mic (left) and the Mac sound (right) apart, for transcribing again after
/// the meeting. 48 and 96 kbps are the highest AAC takes at 16 kHz (measured 20 Dec 2026).
final class MeetingAudioRecorder: @unchecked Sendable {
    static let channelsFileName = "Kanallar.m4a"

    private let queue = DispatchQueue(label: "com.jarvis.meeting-audio", qos: .utility)
    private var mixer: MeetingAudioMixer
    private var file: AVAudioFile?
    private var channelsFile: AVAudioFile?
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private let stereo = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 2, interleaved: false)!

    init(url: URL, channelsURL: URL?, mixesSystem: Bool) throws {
        mixer = MeetingAudioMixer(mixesSystem: mixesSystem)
        file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 48_000,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        if let channelsURL, mixesSystem {
            channelsFile = try AVAudioFile(forWriting: channelsURL, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 96_000,
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
        }
    }

    func add(_ samples: [Float], from source: MeetingSource) {
        queue.async { [self] in write(mixer.addChannels(samples, from: source)) }
    }

    func alignSystem() {
        queue.async { [self] in mixer.alignSystem() }
    }

    /// Pause: what's held is written so the two sources start level again on resume.
    func flush() {
        queue.async { [self] in write(mixer.flushChannels()) }
    }

    func close() {
        queue.sync {
            write(mixer.flushChannels())
            file = nil // AVAudioFile finishes the file when released.
            channelsFile = nil
        }
    }

    private func write(_ channels: MeetingAudioMixer.Channels) {
        write(channels.mixed)
        guard let channelsFile, !channels.mic.isEmpty, channels.system.count == channels.mic.count,
              let buffer = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: AVAudioFrameCount(channels.mic.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(channels.mic.count)
        channels.mic.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: channels.mic.count) }
        channels.system.withUnsafeBufferPointer { buffer.floatChannelData![1].update(from: $0.baseAddress!, count: channels.system.count) }
        do { try channelsFile.write(from: buffer) } catch { owLog("[Meeting] Channels write failed: \(error)") }
    }

    private func write(_ samples: [Float]) {
        guard let file, !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        do { try file.write(from: buffer) } catch { owLog("[Meeting] Audio write failed: \(error)") }
    }
}
