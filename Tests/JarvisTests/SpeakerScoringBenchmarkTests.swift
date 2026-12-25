import AVFoundation
import XCTest
@testable import Jarvis

/// Optional offline comparison. BENCH_SPEAKER_DIR contains mono 16 kHz WAV files.
/// M1…M5_tr_2/3 form profiles, _4/5 are held out. fleurs_*_clean are unrelated probes.
/// Never reads or updates the user's profile.
final class SpeakerScoringBenchmarkTests: XCTestCase {
    func testProfileScores() async throws {
        guard let path = ProcessInfo.processInfo.environment["BENCH_SPEAKER_DIR"] else {
            throw XCTSkip("BENCH_SPEAKER_DIR not set")
        }
        let dir = URL(fileURLWithPath: path)
        let model = FluidAudioTargetSpeakerModel()
        try await model.prepare(progressHandler: nil)
        let filter = TargetSpeakerFilter(model: model)
        func audio(_ name: String) throws -> [Float] {
            let file = try AVAudioFile(forReading: dir.appendingPathComponent(name))
            let format = file.processingFormat
            XCTAssertEqual(format.sampleRate, 16000)
            XCTAssertEqual(format.channelCount, 1)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: buffer)
            return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        }
        func windows(_ name: String) async throws -> [[Float]] {
            let audio = try audio(name)
            if name.hasPrefix("fleurs_") {
                return try await filter.validateEnrollmentSample(audio).embeddings
            }
            let size = TargetSpeakerFilterConfiguration.speakerWindowSamples
            var result: [[Float]] = []
            for start in stride(from: 0, through: audio.count - size, by: size / 2) {
                result.append(try await model.embedding(for: Array(audio[start..<(start + size)])))
            }
            XCTAssertFalse(result.isEmpty)
            return result
        }

        var profiles: [Int: [[Float]]] = [:]
        var probes: [(Int, [Float])] = []
        for id in 1...5 {
            let a = try await windows("M\(id)_tr_2.wav")
            let b = try await windows("M\(id)_tr_3.wav")
            profiles[id] = a + b
            for n in 4...5 {
                for e in try await windows("M\(id)_tr_\(n).wav") { probes.append((id, e)) }
            }
        }
        let threshold = TargetSpeakerFilterConfiguration.cosineThreshold
        var counts: [String: (total: Int, old: Int, new: Int)] = [:]
        func compare(_ probe: [Float], against profile: TargetSpeakerProfile, group: String) {
            let scores = profile.embeddings.map { TargetSpeakerFilter.cosineSimilarity(probe, $0) }.sorted(by: >)
            let score = TargetSpeakerFilter.profileSimilarity(probe, profile: profile)
            XCTAssertEqual(score, scores[min(1, scores.count - 1)])
            counts[group, default: (0, 0, 0)].total += 1
            if scores[0] >= threshold { counts[group]?.old += 1 }
            if score >= threshold { counts[group]?.new += 1 }
        }
        for name in try FileManager.default.contentsOfDirectory(atPath: path).sorted()
            where name.hasPrefix("fleurs_") && name.hasSuffix("_clean.wav") {
            let speech = try await windows(name)
            for e in speech { probes.append((0, e)) }
            // Weak positive control only. Use disjoint audio from the same utterance.
            // Skip the overlapping window at the split (50% hop).
            let split = speech.count / 2
            guard split >= 2 else { continue }
            let profile = try TargetSpeakerProfile(modelIdentifier: model.modelIdentifier, embeddings: Array(speech.prefix(split)))
            for e in speech.dropFirst(split + 1) {
                compare(e, against: profile, group: "same-utterance")
            }
        }
        var keptOwners = 0, leakedOthers = 0, liveMatches = 0
        var heldOutOwners = 0, heldOutLeaks = 0
        for (id, vectors) in profiles.sorted(by: { $0.key < $1.key }) {
            let profile = try TargetSpeakerProfile(modelIdentifier: model.modelIdentifier, embeddings: vectors)
            // Two held-out voices with the same text, separated by a one-second pause.
            // Inspect the mask itself, independently of recognition and routing.
            let owner = try audio("M\(id)_tr_4.wav")
            let other = try audio("M\(id % 5 + 1)_tr_4.wav")
            let mixed = owner + Array(repeating: Float.zero, count: 16_000) + other
            let result = await filter.filter(samples: mixed, profile: profile, enabled: true, mic: .mac, verifyCommand: true)
            XCTAssertFalse(result.wasFailClosed)
            XCTAssertEqual(result.samples.count, mixed.count)
            if result.samples.prefix(owner.count).contains(where: { $0 != 0 }) { keptOwners += 1 }
            if result.samples.suffix(other.count).contains(where: { $0 != 0 }) { leakedOthers += 1 }
            let live = try await filter.speakerCheck(samples: Array(owner.prefix(24_000)), profile: profile,
                                                     mic: .mac, playback: false, base: 0.30)
            if live?.matches == true { liveMatches += 1 }
            // A different phrase, every ordered pair of distinct voices.
            let reference = try audio("M\(id)_tr_5.wav")
            for next in 1...5 where next != id {
                let foreign = try audio("M\(next)_tr_5.wav")
                let sequence = reference + Array(repeating: Float.zero, count: 16_000) + foreign
                let masked = await filter.filter(samples: sequence, profile: profile, enabled: true,
                                                 mic: .mac, verifyCommand: true, tuning: .defaultValue)
                XCTAssertFalse(masked.wasFailClosed)
                if masked.samples.prefix(reference.count).contains(where: { $0 != 0 }) { heldOutOwners += 1 }
                if masked.samples.suffix(foreign.count).contains(where: { $0 != 0 }) { heldOutLeaks += 1 }
            }
            for (source, probe) in probes {
                compare(probe, against: profile, group: source == 0 ? "human" : source == id ? "same" : "other")
            }
        }
        print("Command benchmark owner=\(keptOwners)/5 other=\(leakedOthers)/5 live=\(liveMatches)/5")
        print("Held-out command benchmark owner=\(heldOutOwners)/20 other=\(heldOutLeaks)/20")
        XCTAssertEqual(keptOwners, 5)
        XCTAssertEqual(leakedOthers, 0)
        XCTAssertGreaterThan(heldOutOwners, heldOutLeaks)
        XCTAssertNotNil(counts["same-utterance"], "Provide clean FLEURS speech samples")
        for group in counts.keys.sorted() {
            print("Speaker benchmark", group, counts[group]!, "threshold", threshold)
        }
    }
}
