import AppKit
import XCTest
@testable import Jarvis

@MainActor
final class DictationUsageTests: XCTestCase {
    func testNetSavingsUsesTotalDeliveryTimeAndAdjustableTypingRate() {
        let usage = DictationUsage()
        let date = Date()
        usage.record("Bir iki üç! … 4", outcome: .pastedVerified, startedAt: date.addingTimeInterval(-2), at: date)
        usage.record("Beş altı", outcome: .pastedUnverified, startedAt: date.addingTimeInterval(-3), at: date)
        let day = usage.totals(on: date)
        XCTAssertEqual(day.words, 6)
        XCTAssertEqual(day.dictations, 2)
        XCTAssertEqual(day.seconds, 5)
        XCTAssertEqual(day.savedSeconds(at: 40), 4)
        XCTAssertEqual(day.savedSeconds(at: 60), 1)
        XCTAssertEqual(day.savedSeconds(at: 120), 0)
    }

    func testIgnoredDeliveriesAndTypedRequests() {
        let usage = DictationUsage()
        let now = Date()
        let session = RecordingTranscriptionSession(id: 1, targetApp: nil, targetSpeakerEnabled: false,
                                                    targetSpeakerProfile: nil, pasteContext: .initial(targetApp: .current))
        session.trigger = .typed
        XCTAssertNil(session.dictationStart)
        usage.record("Yazılı istek", outcome: .pastedVerified, startedAt: session.dictationStart)
        session.trigger = .fnHold
        XCTAssertNotNil(session.dictationStart)
        session.isCancelled = true
        XCTAssertNil(session.dictationStart)
        usage.record("Metin", outcome: .clipboardOnly(.targetFieldChanged), startedAt: now)
        usage.record("…", outcome: .pastedVerified, startedAt: now)
        usage.record("[BLANK_AUDIO]", outcome: .pastedVerified, startedAt: now)
        XCTAssertEqual(usage.totals(on: now).dictations, 0)
    }

    func testLocalMidnightAndPersistenceBeyondRecordingLimit() throws {
        let name = "DictationUsageTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Istanbul"))
        let midnight = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 12)))
        let before = midnight.addingTimeInterval(-1)
        let usage = DictationUsage(defaults: defaults)
        for _ in 0...RecordingHistoryStore.limit {
            usage.record("örnek", outcome: .pastedVerified, startedAt: before, at: before, calendar: calendar)
        }
        let restored = DictationUsage(defaults: defaults)
        XCTAssertEqual(restored.totals(on: before, calendar: calendar).words, RecordingHistoryStore.limit + 1)
        XCTAssertEqual(restored.totals(on: midnight, calendar: calendar).words, 0)
        restored.record("yeni gün", outcome: .pastedVerified, startedAt: before, at: midnight, calendar: calendar)
        let day = restored.totals(on: midnight, calendar: calendar)
        XCTAssertEqual(day.words, 2)
        XCTAssertEqual(day.dictations, 1)
        XCTAssertEqual(day.seconds, 1)
        let payload = try XCTUnwrap(defaults.persistentDomain(forName: name)?.values.first as? Data)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["date", "dictations", "seconds", "words"])
    }
}

private final class UsagePasteSpy: TextInjecting {
    var pasted: [String] = []
    func copyToClipboard(_ text: String) {}
    func pasteText(_ text: String, targetApp: NSRunningApplication?, onPasted: (() -> Void)?) {
        pasted.append(text)
        onPasted?()
    }
    func replaceInjectedText(oldText: String, newText: String, targetApp: NSRunningApplication?,
                             context: PasteContext?, onReplaced: (() -> Void)?) {}
}

extension DictationUsageTests {
    func testCompletedVoiceDictationIsCountedOnceAtDelivery() async throws {
        let spy = UsagePasteSpy()
        let state = AppState(profileStore: InMemoryTargetSpeakerProfileStore(), textInjector: spy)
        let previousAutoPaste = state.autoPasteEnabled
        let learning = CorrectionStore.shared.learningEnabled
        defer {
            state.autoPasteEnabled = previousAutoPaste
            CorrectionStore.shared.learningEnabled = learning
        }
        CorrectionStore.shared.learningEnabled = false
        state.autoPasteEnabled = true
        let session = RecordingTranscriptionSession(id: 90001, targetApp: nil, targetSpeakerEnabled: false,
                                                    targetSpeakerProfile: nil, pasteContext: .initial(targetApp: .current))
        session.queuedSampleCount = 32_000
        session.segmentTexts = ["Bugün hava çok güzel."]
        await state.finishTranscription(session)
        await state.finishTranscription(session)
        XCTAssertEqual(spy.pasted.count, 1)
        let day = state.dictationUsage.totals(on: .now)
        XCTAssertEqual(day.words, 4)
        XCTAssertEqual(day.dictations, 1)
    }
}
