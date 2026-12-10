import FluidAudio
import Foundation

/// Streaming Sortformer over one meeting source, fed for the whole meeting. A fresh run per
/// segment numbers voices anew each time (3 people came out as 9 names, 10 Dec 2026); the
/// stream's speaker cache keeps a voice in the same slot from start to end, so a slot is one
/// person. Audio comes in on the capture side; frames are read by stream time (seconds of
/// audio fed so far, pauses excluded).
final class MeetingSpeakerStream: @unchecked Sendable {
    static let frameSeconds = TargetSpeakerDiarizationConfiguration.frameDuration
    /// Every Sortformer run, meeting streams and dictation alike: the instances share one
    /// loaded model, and FluidAudio reuses its input arrays on each call, so two runs at once
    /// would overwrite each other's inputs.
    static let modelQueue = DispatchQueue(label: "com.jarvis.sortformer", qos: .userInitiated)

    private let diarizer: SortformerDiarizer
    private let numSpeakers: Int
    private let activityThreshold: Float
    private var queue: DispatchQueue { Self.modelQueue }
    private let lock = NSLock()
    /// Frame-major probabilities, `numSpeakers` per frame: confirmed ones, then the latest
    /// tentative tail that may still change.
    private var confirmed: [Float] = []
    private var tentative: [Float] = []
    private var failed = false
    private var finished = false

    init(diarizer: SortformerDiarizer, numSpeakers: Int, activityThreshold: Float) {
        self.diarizer = diarizer
        self.numSpeakers = numSpeakers
        self.activityThreshold = activityThreshold
    }

    /// 16 kHz mono, in order. Runs the model on its own queue.
    func feed(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        queue.async { [self] in
            guard !lock.withLock({ failed || finished }) else { return }
            do {
                if let update = try diarizer.process(samples: samples) { store(update.chunkResult) }
            } catch {
                owLog("[Meeting] Speaker stream failed: \(error)")
                lock.withLock { failed = true }
            }
        }
    }

    /// No more audio (meeting ending): the last frames are confirmed with what's there.
    func finish() {
        queue.async { [self] in
            guard !lock.withLock({ failed || finished }) else { return }
            do {
                if let update = try diarizer.finalizeSession() { store(update.chunkResult) }
            } catch {
                owLog("[Meeting] Speaker stream finalize failed: \(error)")
            }
            lock.withLock { finished = true }
        }
    }

    /// Frames for `start..<end` seconds of stream time, timed from `start`. Waits up to `wait`
    /// for the confirmed frames to reach `end`, then takes the tentative ones. Nil once the
    /// model has failed.
    func frames(from start: Double, to end: Double, wait: Double = 2.5) async -> [TargetSpeakerActivityFrame]? {
        let deadline = Date().addingTimeInterval(wait)
        while true {
            let (reached, done) = lock.withLock {
                (Double(confirmed.count / numSpeakers) * Self.frameSeconds >= end, failed || finished)
            }
            if reached || done || Date() >= deadline { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let all: [Float]? = lock.withLock { failed ? nil : confirmed + tentative }
        guard let all else { return nil }
        let available = all.count / numSpeakers
        let first = max(0, Int(start / Self.frameSeconds))
        let last = min(available, Int((end / Self.frameSeconds).rounded(.up)))
        guard last > first else { return [] }
        return (first..<last).map { index in
            let probabilities = Array(all[(index * numSpeakers)..<((index + 1) * numSpeakers)])
            return TargetSpeakerActivityFrame(
                frameIndex: index - first,
                startTime: Double(index) * Self.frameSeconds - start,
                endTime: Double(index + 1) * Self.frameSeconds - start,
                probabilities: probabilities,
                activeSpeakerSlots: probabilities.indices.filter { probabilities[$0] >= activityThreshold }
            )
        }
    }

    private func store(_ chunk: DiarizerChunkResult) {
        lock.withLock {
            // Keep frame numbering exact even if a chunk ever starts elsewhere than expected.
            let expected = chunk.startFrame * numSpeakers
            if confirmed.count > expected {
                confirmed.removeLast(confirmed.count - expected)
            } else if confirmed.count < expected {
                confirmed.append(contentsOf: [Float](repeating: 0, count: expected - confirmed.count))
            }
            confirmed.append(contentsOf: chunk.finalizedPredictions.prefix(chunk.finalizedFrameCount * numSpeakers))
            tentative = Array(chunk.tentativePredictions.prefix(chunk.tentativeFrameCount * numSpeakers))
        }
    }
}
