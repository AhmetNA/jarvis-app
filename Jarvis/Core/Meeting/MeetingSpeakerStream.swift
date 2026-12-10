import FluidAudio
import Foundation

/// Streaming Nemotron 3 diarization over one meeting source, fed for the whole meeting. A fresh
/// run per segment numbers voices anew each time (3 people came out as 9 names, 10 Dec 2026);
/// the stream's speaker cache keeps a voice in the same slot from start to end, so a slot is one
/// person. Nemotron 3 (fast32 preset) replaced streaming Sortformer here on 11 Dec 2026: on the
/// same 3-person recording it found 3 slots where Sortformer found 4, up to 8 speakers instead
/// of 4, 10 ms frames. Audio comes in on the capture side; frames are read by stream time
/// (seconds of audio fed so far, pauses excluded).
final class MeetingSpeakerStream: @unchecked Sendable {
    static let config = Nemotron3Config.fast32
    static let frameSeconds = Double(config.outputFrameSeconds)
    static let activityThreshold: Float = 0.5
    /// Both meeting streams share one loaded model; one run at a time.
    private static let queue = DispatchQueue(label: "com.jarvis.meeting-speakers", qos: .userInitiated)

    private let diarizer: Nemotron3Diarizer
    private let numSpeakers = config.numSpeakers
    private let lock = NSLock()
    /// Frame-major probabilities, `numSpeakers` per frame. Final once written.
    private var probabilities: [Float] = []
    private var failed = false
    private var finished = false

    private init(models: Nemotron3Models) {
        diarizer = Nemotron3Diarizer(config: Self.config, models: models)
        diarizer.reset()
    }

    /// One stream per meeting source. Nil when the model isn't on disk yet: it is downloaded
    /// in the background (~190 MB) for the next meeting, and this one assigns segments whole.
    static func make(count: Int) async -> [MeetingSpeakerStream]? {
        guard let models = await ModelStore.shared.models() else { return nil }
        return (0..<count).map { _ in MeetingSpeakerStream(models: models) }
    }

    /// 16 kHz mono, in order.
    func feed(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        Self.queue.async { [self] in
            guard !lock.withLock({ failed || finished }) else { return }
            do {
                diarizer.appendAudio(samples)
                store(try diarizer.processBufferedAudio())
            } catch {
                owLog("[Meeting] Speaker stream failed: \(error)")
                lock.withLock { failed = true }
            }
        }
    }

    /// No more audio (meeting ending): the tail is run with what's there.
    func finish() {
        Self.queue.async { [self] in
            guard !lock.withLock({ failed || finished }) else { return }
            do {
                store(try diarizer.finishStream())
            } catch {
                owLog("[Meeting] Speaker stream finalize failed: \(error)")
            }
            lock.withLock { finished = true }
        }
    }

    /// Frames for `start..<end` seconds of stream time, timed from `start`. Waits up to `wait`
    /// for the frames to reach `end` (the model trails the audio by ~2.9 s), then takes what is
    /// there. Nil once the model has failed.
    func frames(from start: Double, to end: Double, wait: Double = 4) async -> [TargetSpeakerActivityFrame]? {
        let deadline = Date().addingTimeInterval(wait)
        while true {
            let (reached, done) = lock.withLock {
                (Double(probabilities.count / numSpeakers) * Self.frameSeconds >= end, failed || finished)
            }
            if reached || done || Date() >= deadline { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let all: [Float]? = lock.withLock { failed ? nil : probabilities }
        guard let all else { return nil }
        let available = all.count / numSpeakers
        let first = max(0, Int(start / Self.frameSeconds))
        let last = min(available, Int((end / Self.frameSeconds).rounded(.up)))
        guard last > first else { return [] }
        return (first..<last).map { index in
            let frame = Array(all[(index * numSpeakers)..<((index + 1) * numSpeakers)])
            return TargetSpeakerActivityFrame(
                frameIndex: index - first,
                startTime: Double(index) * Self.frameSeconds - start,
                endTime: Double(index + 1) * Self.frameSeconds - start,
                probabilities: frame,
                activeSpeakerSlots: frame.indices.filter { frame[$0] >= Self.activityThreshold }
            )
        }
    }

    private func store(_ chunks: [Nemotron3ChunkResult]) {
        guard !chunks.isEmpty else { return }
        lock.withLock {
            for chunk in chunks { probabilities += chunk.probabilities.prefix(chunk.frameCount * numSpeakers) }
        }
    }

    /// Loads the model once. A meeting never waits on the download, only on loading from disk.
    private actor ModelStore {
        static let shared = ModelStore()
        private var loaded: Nemotron3Models?
        private var downloading = false

        func models() async -> Nemotron3Models? {
            if let loaded { return loaded }
            guard Self.isOnDisk else {
                startDownload()
                return nil
            }
            do {
                let models = try await Nemotron3Models.loadFromHuggingFace(config: MeetingSpeakerStream.config)
                loaded = models
                return models
            } catch {
                owLog("[Meeting] Speaker model failed to load: \(error)")
                return nil
            }
        }

        private func startDownload() {
            guard !downloading else { return }
            downloading = true
            owLog("[Meeting] Speaker model not downloaded yet; downloading for the next meeting")
            Task.detached(priority: .utility) {
                do {
                    _ = try await Nemotron3Models.loadFromHuggingFace(config: MeetingSpeakerStream.config)
                    owLog("[Meeting] Speaker model downloaded")
                } catch {
                    owLog("[Meeting] Speaker model download failed: \(error)")
                }
                await ModelStore.shared.downloadEnded()
            }
        }

        private func downloadEnded() { downloading = false }

        /// Same layout `Nemotron3Models.loadFromHuggingFace` writes.
        private static var isOnDisk: Bool {
            let config = MeetingSpeakerStream.config
            let bundle = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("FluidAudio/Models")
                .appendingPathComponent(Repo.nemotron3Diarization.folderName)
                .appendingPathComponent("\(config.hubSubdirectory)/\(config.modelFileName)/coremldata.bin")
            return FileManager.default.fileExists(atPath: bundle.path)
        }
    }
}
