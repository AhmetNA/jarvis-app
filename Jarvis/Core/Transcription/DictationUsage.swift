import Foundation
import Observation

/// One local calendar day's totals. No transcript, app identifier or audio is saved here.
@MainActor
@Observable
final class DictationUsage {
    struct Day: Codable, Equatable {
        let date: Date
        var words = 0
        var dictations = 0
        var seconds: TimeInterval = 0

        func typingSeconds(at wordsPerMinute: Int) -> TimeInterval {
            Double(words) * 60 / Double(max(1, wordsPerMinute))
        }

        func savedSeconds(at wordsPerMinute: Int) -> TimeInterval {
            max(0, typingSeconds(at: wordsPerMinute) - seconds)
        }
    }

    private static let key = "dailyDictationUsage"
    private let defaults: UserDefaults?
    private var latest: Day?

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.key) {
            latest = try? JSONDecoder().decode(Day.self, from: data)
        }
    }

    func totals(on date: Date, calendar: Calendar = .current) -> Day {
        if let latest, calendar.isDate(latest.date, inSameDayAs: date) { return latest }
        return Day(date: date)
    }

    /// Count the initial delivery, never a background rewrite, a replay or a clipboard fallback.
    func record(_ text: String, outcome: PasteOutcome, startedAt: Date?, at date: Date = .now,
                calendar: Calendar = .current) {
        guard let startedAt, date >= startedAt,
              outcome == .pastedVerified || outcome == .pastedUnverified,
              let words = RecordingStats.wordCount(in: text), words > 0 else { return }
        var day = totals(on: date, calendar: calendar)
        day.words += words
        day.dictations += 1
        day.seconds += date.timeIntervalSince(startedAt)
        latest = day
        if let defaults, let data = try? JSONEncoder().encode(day) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
