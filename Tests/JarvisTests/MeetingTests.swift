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
        // Cut at the quietest frame of the last 1.5 s; nothing is lost between the two.
        let first = segments.first?.seconds ?? 0
        XCTAssertGreaterThanOrEqual(first, MeetingSegmenter.maximumSeconds - MeetingSegmenter.splitSearchSeconds)
        XCTAssertLessThanOrEqual(first, MeetingSegmenter.maximumSeconds)
        if let last = segmenter.flush() { segments.append(last) }
        guard segments.count == 2 else { return XCTFail("expected 2 segments, got \(segments.count)") }
        XCTAssertEqual(segments[1].startSample, segments[0].startSample + segments[0].samples.count)
        XCTAssertEqual(segments[0].seconds + segments[1].seconds, 20, accuracy: 0.05)
    }

    func testSegmenterCutsLongSpeechAtQuietMoment() {
        var segmenter = MeetingSegmenter()
        // A 60 ms dip at 14 s, too short to end the segment, is where the 15 s limit cuts.
        var segments = segmenter.ingest(tone(14) + silence(0.06) + tone(3))
        if let last = segmenter.flush() { segments.append(last) }
        guard segments.count == 2 else { return XCTFail("expected 2 segments, got \(segments.count)") }
        XCTAssertEqual(segments[0].seconds, 14, accuracy: 0.06)
        XCTAssertEqual(Double(segments[1].startSample) / 16_000, 14, accuracy: 0.06)
        XCTAssertEqual(segments[1].voicedSeconds, 3, accuracy: 0.1)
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

    func testOwnVoiceBelowProfileGateStaysMe() {
        // Profile on axis 0; this meeting the user's voice leans towards axis 3, so later segments
        // score under the profile gate but still match "Ben" from earlier in the meeting.
        var registry = MeetingSpeakerRegistry(ownProfile: [voice(0), voice(0, seed: 1)], library: [])
        let mine = (0..<256).map { $0 == 0 ? Float(0.8) : ($0 == 3 ? 0.6 : 0) }
        let me = registry.assign(embedding: mine, seconds: 3, source: .mic)
        XCTAssertTrue(registry.speaker(me)!.isMe)
        let weaker = (0..<256).map { $0 == 0 ? Float(0.4) : ($0 == 3 ? 0.9 : 0) }
        XCTAssertLessThan(MeetingSpeakerRegistry.cosine(weaker, voice(0)), MeetingSpeakerRegistry.ownThreshold)
        XCTAssertEqual(registry.assign(embedding: weaker, seconds: 3, source: .mic), me)
        XCTAssertEqual(registry.speakers.count, 1)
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

    // MARK: Turns and stream slots

    private func frames(_ slotsPerFrame: [[Int]]) -> [TargetSpeakerActivityFrame] {
        slotsPerFrame.enumerated().map { index, active in
            TargetSpeakerActivityFrame(
                frameIndex: index, startTime: Double(index) * 0.08, endTime: Double(index + 1) * 0.08,
                probabilities: (0..<4).map { active.contains($0) ? 0.9 : 0.05 }, activeSpeakerSlots: active
            )
        }
    }

    private func word(_ text: String, _ start: Float, _ end: Float) -> WhisperTimedWord {
        WhisperTimedWord(word: " " + text, start: start, end: end, probability: 0.9)
    }

    func testTurnsSplitWordsBySlotAndFoldFlickers() {
        // Slot 0 for 0–1.6 s, slot 1 for 1.6–3.2 s, with a one-frame flicker of slot 1 at 0.8 s.
        var active = [[Int]](repeating: [0], count: 20) + [[Int]](repeating: [1], count: 20)
        active[10] = [1]
        let words = [word("Bütçeyi", 0.0, 0.5), word("konuşalım.", 0.5, 0.78), word("Evet", 0.8, 0.88),
                     word("tamam", 0.9, 1.5), word("Bence", 1.7, 2.2), word("cuma", 2.2, 2.6), word("olur.", 2.6, 3.1)]
        let people = MeetingTurns.people(in: frames(active))
        XCTAssertEqual(Set(people), [0, 1])
        let turns = MeetingTurns.turns(words: words, frames: frames(active), people: people)
        XCTAssertEqual(turns.map(\.slot), [0, 1])
        XCTAssertEqual(TargetSpeakerDiarizationResult.render(words: turns[0].words), "Bütçeyi konuşalım. Evet tamam")
        XCTAssertEqual(TargetSpeakerDiarizationResult.render(words: turns[1].words), "Bence cuma olur.")
    }

    func testSoloVoiceSkipsOverlap() {
        let active = [[0], [0, 1], [1], [0]]
        let samples = [Float](repeating: 0.1, count: 4 * 1_280)
        XCTAssertEqual(MeetingTurns.soloVoice(of: 0, frames: frames(active), samples: samples).count, 2 * 1_280)
    }

    func testSlotUsesPlaceholderThenJoinsMe() {
        var registry = MeetingSpeakerRegistry(ownProfile: [voice(0), voice(0, seed: 1)], library: [])
        var slots = MeetingSlotSpeakers()
        let key = MeetingSlotSpeakers.Key(source: .mic, slot: 0)
        let first = slots.speaker(for: key, registry: &registry)
        XCTAssertFalse(registry.speaker(first)!.isMe, "too little audio yet: a placeholder")
        XCTAssertNil(slots.addVoice([Float](repeating: 0, count: 16_000), for: key))
        XCTAssertNotNil(slots.addVoice([Float](repeating: 0, count: 32_000), for: key))
        let decision = slots.decide(key, embedding: voice(0, seed: 2), seconds: 3, registry: &registry)
        XCTAssertTrue(registry.speaker(decision.speaker)!.isMe)
        XCTAssertEqual(decision.mergedPlaceholder, first)
        XCTAssertEqual(slots.speaker(for: key, registry: &registry), decision.speaker)
    }

    func testSlotPlaceholderTakesNewVoiceAndIsNotReusedByOtherSegments() {
        var registry = MeetingSpeakerRegistry(ownProfile: [], library: [])
        var slots = MeetingSlotSpeakers()
        let a = MeetingSlotSpeakers.Key(source: .mic, slot: 0)
        let placeholder = slots.speaker(for: a, registry: &registry)
        // A whole-segment assignment must not take over the slot's placeholder.
        let other = registry.assign(embedding: voice(7), seconds: 3, source: .mic)
        XCTAssertNotEqual(other, placeholder)
        let decision = slots.decide(a, embedding: voice(3), seconds: 3, registry: &registry)
        XCTAssertEqual(decision.speaker, placeholder)
        XCTAssertNil(decision.mergedPlaceholder)
    }

    func testMicSlotTakenForSomeoneElseBecomesMeOnRecheck() {
        var registry = MeetingSpeakerRegistry(ownProfile: [voice(0), voice(0, seed: 1)], library: [])
        var slots = MeetingSlotSpeakers()
        let key = MeetingSlotSpeakers.Key(source: .mic, slot: 0)
        _ = slots.speaker(for: key, registry: &registry)
        let threeSeconds = [Float](repeating: 0, count: 48_000)
        XCTAssertNotNil(slots.addVoice(threeSeconds, for: key))
        // First 3 s score just under the gate: taken for someone else.
        let weak = (0..<256).map { $0 == 0 ? Float(0.45) : ($0 == 5 ? 0.89 : 0) }
        XCTAssertLessThan(MeetingSpeakerRegistry.cosine(weak, voice(0)), MeetingSpeakerRegistry.ownThreshold)
        let first = slots.decide(key, embedding: weak, seconds: 3, registry: &registry).speaker
        XCTAssertFalse(registry.speaker(first)!.isMe)
        // At 6 s of voice the recheck runs, and the longer clip passes.
        let six = slots.addVoice(threeSeconds, for: key)
        XCTAssertEqual(six?.count, 96_000)
        let change = slots.recheckOwnVoice(key, embedding: voice(0, seed: 3), seconds: 6, registry: &registry)
        XCTAssertEqual(change?.from, first)
        XCTAssertTrue(registry.speaker(change!.me)!.isMe)
        XCTAssertEqual(slots.speaker(for: key, registry: &registry), change!.me)
        XCTAssertNil(slots.addVoice(threeSeconds, for: key), "no more rechecks once it is the user")
    }

    func testOtherSlotOfSameStreamIsNeverJoined() {
        var registry = MeetingSpeakerRegistry(ownProfile: [], library: [])
        var slots = MeetingSlotSpeakers()
        let a = MeetingSlotSpeakers.Key(source: .mic, slot: 0)
        let b = MeetingSlotSpeakers.Key(source: .mic, slot: 2)
        _ = slots.speaker(for: a, registry: &registry)
        _ = slots.speaker(for: b, registry: &registry)
        let first = slots.decide(a, embedding: voice(4), seconds: 3, registry: &registry).speaker
        // Slot 2's voice print is close enough to join slot 0's speaker, but the diarizer
        // already holds them apart.
        let second = slots.decide(b, embedding: voice(4, seed: 2), seconds: 3, registry: &registry).speaker
        XCTAssertNotEqual(first, second)
    }

    func testDiagnosticsWarnOnMeaningfulProblems() {
        var diagnostics = MeetingDiagnostics()
        diagnostics.sources[.mic] = .init(segments: 10, speechSeconds: 100, overlapSeconds: 40, wholeSegments: 0,
                                          lateSegments: 2, emptyDrops: 1)
        diagnostics.systemAudioFailures = 7
        diagnostics.lastSystemAudioError = "The user declined TCCs"
        let speakers = (0..<5).map {
            MeetingDiagnostics.SpeakerTotal(name: "S\($0)", source: .mic, isMe: false, lines: 2, seconds: 10)
        }
        let report = diagnostics.report(duration: 120, capturesSystem: true, hasSpeakerStream: true,
                                        hasOwnProfile: true, bestOwnScore: 0.41, undecidedSlots: 1, speakers: speakers)
        XCTAssertTrue(report[0].hasPrefix("[Meeting] Summary: "))
        let warnings = report.dropFirst().joined(separator: "\n")
        XCTAssertTrue(warnings.contains("40% overlap"))
        XCTAssertTrue(warnings.contains("frames late on 2/10"))
        XCTAssertTrue(warnings.contains("system audio stopped 7×: The user declined TCCs"))
        XCTAssertTrue(warnings.contains("no speech heard from system audio"))
        XCTAssertTrue(warnings.contains("mic: 5 voices"))
        XCTAssertTrue(warnings.contains("1 voices never had 3 s alone"))
        XCTAssertTrue(warnings.contains("best own score 0.41"))
    }

    func testDiagnosticsQuietOnCleanMeeting() {
        var diagnostics = MeetingDiagnostics()
        diagnostics.sources[.mic] = .init(segments: 6, speechSeconds: 60, overlapSeconds: 2)
        let me = MeetingDiagnostics.SpeakerTotal(name: "Ben", source: .mic, isMe: true, lines: 6, seconds: 60)
        let report = diagnostics.report(duration: 70, capturesSystem: false, hasSpeakerStream: true,
                                        hasOwnProfile: true, bestOwnScore: 0.6, undecidedSlots: 0, speakers: [me])
        XCTAssertEqual(report.count, 1, report.joined(separator: "\n"))
    }

    func testUserMergeDecidesSlot() {
        var registry = MeetingSpeakerRegistry(ownProfile: [], library: [])
        var slots = MeetingSlotSpeakers()
        let key = MeetingSlotSpeakers.Key(source: .mic, slot: 2)
        let placeholder = slots.speaker(for: key, registry: &registry)
        let ayse = registry.assign(embedding: voice(4), seconds: 3, source: .mic)
        registry.merge(placeholder, into: ayse)
        slots.replace(placeholder, with: ayse)
        XCTAssertEqual(slots.speaker(for: key, registry: &registry), ayse)
        XCTAssertNil(slots.addVoice([Float](repeating: 0, count: 64_000), for: key), "already decided")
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

    func testNotesListSpansAndHeardLines() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let speakers = [MeetingSpeaker(id: 1, name: "Ali", isMe: false, source: .mic)]
        let lines = [
            MeetingLine(id: UUID(), start: start, end: start + 3, source: .mic, speakerID: 1, text: "Bütçe konuşulsun."),
            MeetingLine(id: UUID(), start: start + 600, end: start + 603, source: .mic, speakerID: 1, text: "Başka konu."),
        ]
        let note = MeetingNote(id: UUID(), text: "Bütçe önemli", spans: [
            DateInterval(start: start + 10, end: start + 130), DateInterval(start: start + 1200, end: start + 1200),
        ])
        XCTAssertEqual(note.lines(in: lines).map(\.text), ["Bütçe konuşulsun."])
        let clock = MeetingMarkdown.formatter("HH:mm")
        XCTAssertTrue(note.when(fallback: start).contains("\(clock.string(from: start + 10))–\(clock.string(from: start + 130)), \(clock.string(from: start + 1200))"))
        let markdown = MeetingMarkdown.render(title: "T", startedAt: start, endedAt: nil, lines: lines,
                                              speakers: speakers, summary: nil, notes: [note])
        XCTAssertTrue(markdown.contains("## Notlar"))
        XCTAssertTrue(markdown.contains("Bütçe önemli\n\nBu sırada konuşulanlar:"))
        XCTAssertTrue(markdown.contains("Ali: Bütçe konuşulsun.\n"))
    }

    func testTodosFromSummary() {
        let summary = "**Özet**\n- Bir şey\n\n**Kararlar**\n- Yok\n\n**Yapılacaklar**\n- Ali raporu yazacak\n- Sunum hazırlanacak\n"
        XCTAssertEqual(MeetingSummarizer.todos(in: summary), ["Ali raporu yazacak", "Sunum hazırlanacak"])
        XCTAssertEqual(MeetingSummarizer.todos(in: "**Yapılacaklar**\n- Yok"), [])
    }

    func testShareTexts() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let summary = "**Özet**\n- Bütçe konuşuldu\n\n**Kararlar**\n- Lansman ertelendi\n\n**Yapılacaklar**\n- Ali: raporu **cuma** yazacak\n"
        let tasks = MeetingSummarizer.tasksText(title: "Haftalık", startedAt: start, summary: summary)
        XCTAssertEqual(MeetingSummarizer.decisions(in: summary), ["Lansman ertelendi"])
        XCTAssertTrue(tasks?.hasPrefix("Haftalık\n") == true)
        XCTAssertTrue(tasks?.contains("Kararlar\n- Lansman ertelendi\n\nKim ne yapacak\n- Ali: raporu cuma yazacak") == true)
        XCTAssertFalse(tasks?.contains("Bütçe") == true)
        XCTAssertNil(MeetingSummarizer.tasksText(title: "T", startedAt: start, summary: "**Özet**\n- x\n**Kararlar**\n- Yok\n**Yapılacaklar**\n- Yok"))
        let shared = MeetingSummarizer.shareText(title: "Haftalık", startedAt: start, summary: summary)
        XCTAssertTrue(shared.contains("Özet\n- Bütçe konuşuldu"))
        XCTAssertFalse(shared.contains("**"))
    }

    func testHistorySearchText() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let record = MeetingRecord(
            title: "T", startedAt: start, endedAt: nil, audioStartedAt: nil, pauses: [],
            lines: [MeetingLine(id: UUID(), start: start, end: start + 2, source: .mic, speakerID: 1, text: "Bütçe artsın")],
            speakers: [.init(id: 1, name: "Ali", nickname: "Kartal", isMe: false, source: .mic)],
            notes: [], summary: "**Özet**\n- Bütçe", addedTodos: []
        )
        let text = MeetingHistory.searchText(record)
        XCTAssertTrue(text.contains("Ali: Bütçe artsın"))
        XCTAssertTrue(text.contains("Özet\n- Bütçe"))
    }

    func testMixerAlignsLateSystemAudio() {
        var mixer = MeetingAudioMixer(mixesSystem: true)
        XCTAssertEqual(mixer.add([0.1, 0.1, 0.1, 0.1], from: .mic), [])
        mixer.alignSystem()
        // Mac sound turned on now: its first sample meets the mic's next one.
        XCTAssertEqual(mixer.add([0.5], from: .system).count, 4)
        XCTAssertEqual(mixer.add([0.2], from: .mic), [Float(0.2) + 0.5])
    }

    @MainActor
    func testWordCorrectionChangesOnlyMisheardWords() {
        XCTAssertTrue(MeetingCorrector.isConservative(
            original: "Sanırsan üç ödak oluyor.", corrected: "Sanırsan üç odak oluyor.", misheard: ["ödak"], terms: []))
        // Dropping a filler or another word keeps the old line.
        XCTAssertFalse(MeetingCorrector.isConservative(
            original: "Yani üç ödak oluyor.", corrected: "Üç odak oluyor.", misheard: ["ödak"], terms: []))
        XCTAssertFalse(MeetingCorrector.isConservative(
            original: "Ekran benim Miro ekranı", corrected: "Ekran benim Miro ekranım", misheard: [], terms: []))
        XCTAssertFalse(MeetingCorrector.isConservative(
            original: "Üç ödak oluyor.", corrected: "Üç ödak oluyor.", misheard: ["ödak"], terms: []))
    }

    func testCallAppsHoldingTheMic() {
        let users: [MeetingDetector.MicUser] = [
            .init(pid: 10, bundleID: "us.zoom.xos"),
            .init(pid: 11, bundleID: "com.google.Chrome.helper"),
            .init(pid: 12, bundleID: "com.apple.WebKit.GPU"),
            .init(pid: 13, bundleID: "com.spotify.client"),
            .init(pid: 99, bundleID: "com.microsoft.teams2"),
        ]
        XCTAssertEqual(MeetingDetector.callAppNames(users, ownPID: 99), ["Zoom", "Chrome", "Safari"])
        XCTAssertEqual(MeetingDetector.callAppNames([.init(pid: 5, bundleID: "com.jarvis.app")], ownPID: 1), [])
    }

    func testSystemAudioModes() {
        XCTAssertNil(MeetingSystemAudio.all.bundleIDs)
        XCTAssertEqual(MeetingSystemAudio.off.bundleIDs, [])
        XCTAssertTrue(MeetingSystemAudio.callApps.bundleIDs?.contains("us.zoom.xos") == true)
        XCTAssertFalse(MeetingSystemAudio.callApps.bundleIDs?.contains("com.apple.Safari") == true)
        XCTAssertTrue(MeetingSystemAudio.callAppsAndBrowsers.bundleIDs?.contains("com.google.Chrome") == true)
        XCTAssertFalse(MeetingSystemAudio.callAppsAndBrowsers.bundleIDs?.contains("com.spotify.client") == true)
    }

    func testRecordRoundTrip() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000.25)
        let record = MeetingRecord(
            title: "T", startedAt: start, endedAt: start + 60, audioStartedAt: start + 1,
            pauses: [DateInterval(start: start + 10, end: start + 20)],
            lines: [MeetingLine(id: UUID(), start: start + 30, end: start + 32, source: .mic, speakerID: 1, text: "Selam")],
            speakers: [.init(id: 1, name: nil, nickname: "Kartal", isMe: false, source: .mic)],
            notes: [], summary: nil, addedTodos: ["x"]
        )
        let decoded = try JSONDecoder().decode(MeetingRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(decoded.lines, record.lines)
        XCTAssertEqual(decoded.startedAt, start)
        XCTAssertEqual(decoded.speakers.first?.nickname, "Kartal")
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

    func testCleanedCollapsesLoopsInsideAWord() {
        // Logged decodes from 10 Dec 2026.
        XCTAssertEqual(MeetingSession.cleaned("Selamünaleyküm" + String(repeating: "ün", count: 60)), "Selamünaleykümün")
        XCTAssertEqual(MeetingSession.cleaned("N" + String(repeating: "ön", count: 70) + "ö"), "Nö")
        XCTAssertEqual(MeetingSession.cleaned("Hahaha, çok iyi. Anneannem geldi."), "Hahaha, çok iyi. Anneannem geldi.")
    }

    func testSummaryChunksKeepLinesWhole() {
        let text = (1...100).map { "Konuşmacı 1: satır \($0) " + String(repeating: "x", count: 50) }.joined(separator: "\n")
        let chunks = MeetingSummarizer.split(text, size: 1_000)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= 1_000 })
        XCTAssertEqual(chunks.joined(separator: "\n"), text)
    }

    private func line(_ text: String, at start: Double, length: Double = 3) -> MeetingLine {
        let base = Date(timeIntervalSince1970: 0)
        return MeetingLine(id: UUID(), start: base.addingTimeInterval(start), end: base.addingTimeInterval(start + length),
                           source: .mic, speakerID: 1, text: text)
    }

    func testParagraphsJoinShortPausesAndSplitOnLongOnes() {
        let lines = [line("Merhaba.", at: 0), line("Nasılsın?", at: 4), line("Yeni konu.", at: 12)]
        XCTAssertEqual(MeetingParagraph.split(lines).map(\.text), ["Merhaba. Nasılsın?", "Yeni konu."])
    }

    func testParagraphsStayShort() {
        let sentence = String(repeating: "kelime ", count: 15) + "son."
        let unended = String(repeating: "kelime ", count: 20)
        let ended = (0..<20).map { line(sentence, at: Double($0) * 3.5) }
        let open = (0..<20).map { line(unended, at: Double($0) * 3.5) }
        for paragraphs in [MeetingParagraph.split(ended), MeetingParagraph.split(open)] {
            XCTAssertGreaterThan(paragraphs.count, 1)
            XCTAssertTrue(paragraphs.allSatisfy { $0.text.count <= MeetingParagraph.hardLimit })
        }
    }
}
