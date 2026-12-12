import AVFoundation
import AudioToolbox

/// The meeting's microphone: one input device, opened once and kept for the whole meeting (no
/// switching or splicing between mics). Raw audio, no noise filter, since the own-voice profile
/// was enrolled that way. Delivers 16 kHz mono Float chunks on a serial queue.
final class MeetingMicCapture: @unchecked Sendable {
    static let sampleRate: Double = 16_000

    private let capture: HALInputCapture
    private let queue = DispatchQueue(label: "com.jarvis.meeting-mic", qos: .userInitiated)
    private let converter: AVAudioConverter
    private let monoFormat: AVAudioFormat
    private let targetFormat: AVAudioFormat
    private let onSamples: @Sendable ([Float]) -> Void

    init(deviceID: AudioDeviceID, onSamples: @escaping @Sendable ([Float]) -> Void) throws {
        capture = try HALInputCapture(deviceID: deviceID)
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: capture.format.sampleRate,
                                       channels: 1, interleaved: false),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.sampleRate,
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: mono, to: target) else {
            throw HALInputCaptureError.noUsableFormat
        }
        monoFormat = mono
        targetFormat = target
        self.converter = converter
        self.onSamples = onSamples
    }

    func start() throws {
        try capture.start { [weak self] buffer, _ in
            // I/O thread, reused buffer: only copy here, the rest happens on the queue.
            guard let self, let channels = buffer.floatChannelData else { return }
            let frames = Int(buffer.frameLength)
            let channelCount = Int(buffer.format.channelCount)
            guard frames > 0, channelCount > 0 else { return }
            var mono = [Float](repeating: 0, count: frames)
            for channel in 0..<channelCount {
                let source = channels[channel]
                for index in 0..<frames { mono[index] += source[index] }
            }
            if channelCount > 1 {
                let scale = 1 / Float(channelCount)
                for index in 0..<frames { mono[index] *= scale }
            }
            self.queue.async { self.convert(mono) }
        }
    }

    func stop() {
        capture.stop()
        queue.sync {}
    }

    private func convert(_ mono: [Float]) {
        guard let input = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(mono.count)) else { return }
        input.frameLength = AVAudioFrameCount(mono.count)
        mono.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: mono.count) }
        let capacity = AVAudioFrameCount(Double(mono.count) * Self.sampleRate / monoFormat.sampleRate) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return input
        }
        guard error == nil, output.frameLength > 0, let data = output.floatChannelData else { return }
        onSamples(Array(UnsafeBufferPointer(start: data[0], count: Int(output.frameLength))))
    }
}

enum MeetingStartError: LocalizedError {
    case micNotReady

    var errorDescription: String? {
        switch self {
        case .micNotReady: "Mikrofon hazır değil, birkaç saniye sonra yeniden dene."
        }
    }
}
