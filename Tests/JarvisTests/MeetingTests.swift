import XCTest
@testable import Jarvis

final class MeetingTests: XCTestCase {
    private func tone(_ seconds: Double, amplitude: Float = 0.1) -> [Float] {
        (0..<Int(seconds * 16_000)).map { amplitude * sin(Float($0) * 0.2) }
    }

    private func silence(_ seconds: Double) -> [Float] {
        [Float](repeating: 0.0005, count: Int(seconds * 16_000))
    }

    // MARK: Segmenter

    func testSegmenterCutsOnPause() {
        var segmenter = MeetingSegmenter()
        var segments: [MeetingSegment] = []
        for chunk in [silence(1), tone(2), silence(1), tone(1.5), silence(1)] {
            segments += segmenter.ingest(chunk)
        }
        XCTAssertEqual(segments.count, 2)
        // First starts ~0.3 s before the tone (pre-roll), at ~1 s.
        XCTAssertEqual(Double(segments[0].startSample) / 16_000, 0.7, accuracy: 0.05)
        XCTAssertEqual(segments[0].voicedSeconds, 2, accuracy: 0.1)
        XCTAssertEqual(Double(segments[1].startSample) / 16_000, 3.7, accuracy: 0.05)
    }

    func testSegmenterSplitsLongSpeechAndFlushes() {
        var segmenter = MeetingSegmenter()
        var segments = segmenter.ingest(tone(20))
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments.first?.seconds ?? 0, MeetingSegmenter.maximumSeconds, accuracy: 0.05)
        if let last = segmenter.flush() { segments.append(last) }
        guard segments.count == 2 else { return XCTFail("expected 2 segments, got \(segments.count)") }
        XCTAssertEqual(segments[1].seconds, 5, accuracy: 0.1)
    }

    func testSegmenterDropsClicks() {
        var segmenter = MeetingSegmenter()
        var segments: [MeetingSegment] = []
        for _ in 0..<5 { segments += segmenter.ingest(silence(1) + tone(0.1)) }
        segments += segmenter.ingest(silence(1))
        XCTAssertTrue(segments.isEmpty)
    }

    // MARK: Speakers

    private func voice(_ axis: Int, noise: Float = 0.02, seed: Int = 0) -> [Float] {
        var vector = [Float](repeating: 0, count: 256)
        vector[axis] = 1
        for index in 0..<256 { vector[index] += noise * sin(Float(index * (seed + 3))) }
        return vector
    }

    func testRegistryClustersAndRecognizesMe() {
        var registry = MeetingSpeakerRegistry(ownProfile: [voice(0), voice(0, seed: 1)], library: [])
        let me = registry.assign(embedding: voice(0, seed: 2), seconds: 3, source: .mic)
        let a = registry.assign(embedding: voice(1), seconds: 3, source: .mic)
        let a2 = registry.assign(embedding: voice(1, seed: 4), seconds: 3, source: .mic)
        let b = registry.assign(embedding: voice(2), seconds: 3, source: .mic)
        let short = registry.assign(embedding: nil, seconds: 0.8, source: .mic)
        XCTAssertTrue(registry.speaker(me)!.isMe)
        XCTAssertEqual(registry.speaker(me)!.displayName, "Ben")
        XCTAssertEqual(a, a2)
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(short, b, "a short segment stays with the source's last speaker")
    }

    func testSystemAudioIsNeverMe() {
        var registry = MeetingSpeakerRegistry(ownProfile: [voice(0)], library: [])
        let remote = registry.assign(embedding: voice(0), seconds: 3, source: .system)
        XCTAssertFalse(registry.speaker(remote)!.isMe)
    }

    func testRenameMergeAndLibrary() {
        let ayse = MeetingVoice(id: UUID(), name: "Ayşe", centroid: voice(5), seconds: 30, updatedAt: Date())
        var registry = MeetingSpeakerRegistry(ownProfile: [], library: [ayse])
        let first = registry.assign(embedding: voice(5), seconds: 2, source: .system)
        XCTAssertNil(registry.speaker(first)!.name, "not enough audio yet")
        _ = registry.assign(embedding: voice(5, seed: 2), seconds: 3, source: .system)
        XCTAssertEqual(registry.speaker(first)!.name, "Ayşe")

        let other = registry.assign(embedding: voice(9), seconds: 3, source: .system)
        registry.rename(other, to: "  Mehmet ")
        XCTAssertEqual(registry.speaker(other)!.displayName, "Mehmet")
        registry.merge(other, into: first)
        XCTAssertNil(registry.speaker(other))
        XCTAssertEqual(registry.speaker(first)!.seconds, 8, accuracy: 0.01)
    }

    // MARK: Mixer, markdown, echo

    func testMixerAlignsAndPadsLaggingSource() {
        var mixer = MeetingAudioMixer(mixesSystem: true)
        XCTAssertTrue(mixer.add([0.1, 0.1], from: .mic).isEmpty)
        let mixed = mixer.add([0.2, 0.2, 0.2], from: .system)
        XCTAssertEqual(mixed.count, 2)
        XCTAssertEqual(mixed[0], 0.3, accuracy: 1e-6)
        let flushed = mixer.flush()
        XCTAssertEqual(flushed.count, 1)
        XCTAssertEqual(flushed[0], 0.2, accuracy: 1e-6)

        var stalled = MeetingAudioMixer(mixesSystem: true)
        let out = stalled.add([Float](repeating: 0.1, count: MeetingAudioMixer.maximumLag + 100), from: .mic)
        XCTAssertEqual(out.count, 100)
    }

    func testMarkdownGroupsSpeakersAndUsesNames() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let speakers = [
            MeetingSpeaker(id: 1, name: "Ben", isMe: true, source: .mic),
            MeetingSpeaker(id: 2, name: nil, isMe: false, source: .system),
        ]
        let lines = [
            MeetingLine(id: UUID(), start: start, end: start, source: .mic, speakerID: 1, text: "Merhaba."),
            MeetingLine(id: UUID(), start: start + 2, end: start + 3, source: .mic, speakerID: 1, text: "Başlayalım."),
            MeetingLine(id: UUID(), start: start + 5, end: start + 6, source: .system, speakerID: 2, text: "Tamam."),
        ]
        let markdown = MeetingMarkdown.render(title: "Toplantı", startedAt: start, endedAt: start + 600,
                                              lines: lines, speakers: speakers, summary: "**Özet**\n- Bir")
        XCTAssertTrue(markdown.contains("- Katılımcılar: Ben, Konuşmacı 2"))
        XCTAssertTrue(markdown.contains("Süre: 10 dk"))
        XCTAssertTrue(markdown.contains("## Özet"))
        XCTAssertTrue(markdown.contains("] Ben:** Merhaba. Başlayalım.\n"))
        XCTAssertTrue(markdown.contains("] Konuşmacı 2:** Tamam."))
    }

    func testEchoMatch() {
        XCTAssertTrue(MeetingEchoMatch.isEcho("Yarın saat üçte toplanalım mı?", "yarın saat üçte toplanalım"))
        XCTAssertFalse(MeetingEchoMatch.isEcho("Yarın saat üçte toplanalım mı?", "Bence cuma daha iyi olur"))
    }

    func testCleanedDropsWhisperInventions() {
        XCTAssertEqual(MeetingSession.cleaned("Altyazı M.K."), "")
        XCTAssertEqual(MeetingSession.cleaned(" ... "), "")
        XCTAssertEqual(MeetingSession.cleaned(" Bütçeyi konuşalım. "), "Bütçeyi konuşalım.")
    }

    func testSummaryChunksKeepLinesWhole() {
        let text = (1...100).map { "Konuşmacı 1: satır \($0) " + String(repeating: "x", count: 50) }.joined(separator: "\n")
        let chunks = MeetingSummarizer.split(text, size: 1_000)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= 1_000 })
        XCTAssertEqual(chunks.joined(separator: "\n"), text)
    }
}
