import XCTest
@testable import Jarvis

final class SpeakerEvidenceTests: XCTestCase {
    private func evidence(
        mic: TargetSpeakerMic = .mac, playback: Bool = false, level: Float = 0.2,
        voiced: Int = 24_000, background: Float? = nil, gap: Float = 0, base: Float = 0.47
    ) -> SpeakerEvidence {
        SpeakerEvidence.evaluate(samples: Array(repeating: level, count: 24_000)[...],
                                 voicedSamples: voiced, backgroundPower: background,
                                 mic: mic, playback: playback, similarity: (0.48, gap), base: base)
    }

    func testCleanSpeechPreservesThresholdAndNoisySpeechNeedsMoreEvidence() {
        let clean = evidence(background: 0.0001)
        XCTAssertEqual(clean.threshold, 0.47, accuracy: 0.0001)
        XCTAssertTrue(clean.matches)
        XCTAssertFalse(evidence(background: 0.01).matches)
        XCTAssertFalse(evidence(voiced: 8_000).matches)
        XCTAssertFalse(evidence(level: 1).matches)
        XCTAssertFalse(evidence(gap: 0.18).matches)
        XCTAssertTrue(evidence(base: 0.39).matches)
    }

    func testPlaybackAndCloseTalkAreMicSpecific() {
        XCTAssertFalse(evidence(playback: true).matches)
        XCTAssertFalse(evidence(mic: .external, playback: true).matches)
        XCTAssertTrue(evidence(mic: .buds, playback: true).matches)
        XCTAssertFalse(evidence(mic: .buds, level: 0.003).matches)
        XCTAssertTrue(evidence(mic: .external, level: 0.003).matches)
    }

    func testMarginsAreBoundedAndNoSpeechNeverMatches() {
        XCTAssertEqual(evidence(playback: true, level: 1, voiced: 4000, gap: 0.3).threshold, 0.53, accuracy: 0.0001)
        XCTAssertEqual(evidence(level: 1, base: 0.99).threshold, 1)
        XCTAssertFalse(evidence(voiced: 0).matches)
        XCTAssertFalse(evidence(level: 0).matches)
        XCTAssertFalse(evidence(level: .nan).matches)
    }

    func testBackgroundExcludesSpeechAndGatedSilence() throws {
        let levels: [Float] = [0, 0.1, 0.8]
        let samples: [Float] = levels.flatMap { Array(repeating: $0, count: 4096) }
        let frames = [false, false, true].map { TargetSpeakerVADFrame(isVoiceActive: $0, probability: $0 ? 1 : 0) }
        let power = try XCTUnwrap(SpeakerEvidence.backgroundPower(samples: samples, frames: frames))
        XCTAssertEqual(power, 0.01, accuracy: 0.0001)
        XCTAssertNil(SpeakerEvidence.backgroundPower(samples: samples, frames: [frames[0]]))
    }

    func testLiveGateUsesWindowThresholdWithoutChangingTheNextWindow() {
        var gate = OwnVoiceStopGate()
        for i in 0...10 { gate.noteLevel(loud: true, at: Double(i) * 0.1) }
        XCTAssertEqual(gate.record(score: 0.31, at: 1, threshold: 0.32), .keep)
        XCTAssertFalse(gate.userHeard)
        XCTAssertEqual(gate.record(score: 0.31, at: 1.1), .keep)
        XCTAssertTrue(gate.userHeard)
    }
}
