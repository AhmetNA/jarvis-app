import Foundation

struct MeetingLine: Identifiable, Equatable, Sendable, Codable {
    let id: UUID
    let start: Date
    let end: Date
    let source: MeetingSource
    var speakerID: Int
    var text: String
}

/// Everything needed to open a meeting again; saved as `meeting.json` beside the Markdown.
struct MeetingRecord: Codable {
    struct Speaker: Codable {
        let id: Int
        var name: String?
        var nickname: String
        let isMe: Bool
        let source: MeetingSource
    }

    var title: String
    var startedAt: Date
    var endedAt: Date?
    var audioStartedAt: Date?
    var pauses: [DateInterval]
    var lines: [MeetingLine]
    var speakers: [Speaker]
    var notes: [MeetingNote]
    var summary: String?
    var addedTodos: [String]

    static let fileName = "meeting.json"
}

/// Earlier meetings in the meeting folder, newest first.
enum MeetingHistory {
    struct Entry: Identifiable {
        let folder: URL
        let title: String
        let startedAt: Date
        var endedAt: Date?
        /// Speakers who said something.
        var speakerCount = 0
        /// Older meetings only have the Markdown file.
        let hasRecord: Bool
        /// Lines (with speaker names), notes and summary, one per line, for search.
        var searchText = ""
        var id: URL { folder }
    }

    static func list() -> [Entry] {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: MeetingSettings.folder, includingPropertiesForKeys: [.creationDateKey],
                                                        options: .skipsHiddenFiles) else { return [] }
        return folders.compactMap { folder -> Entry? in
            guard folder.lastPathComponent.hasPrefix("Toplantı ") else { return nil }
            if let record = load(folder) {
                let speaking = record.speakers.filter { speaker in record.lines.contains { $0.speakerID == speaker.id } }
                return Entry(folder: folder, title: record.title, startedAt: record.startedAt, endedAt: record.endedAt,
                             speakerCount: speaking.count, hasRecord: true, searchText: searchText(record))
            }
            let markdown = folder.appendingPathComponent("Toplantı.md")
            guard fm.fileExists(atPath: markdown.path) else { return nil }
            let created = (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return Entry(folder: folder, title: folder.lastPathComponent, startedAt: created, hasRecord: false,
                         searchText: (try? String(contentsOf: markdown, encoding: .utf8)) ?? "")
        }
        .sorted { $0.startedAt > $1.startedAt }
    }

    static func searchText(_ record: MeetingRecord) -> String {
        let names = Dictionary(record.speakers.map { ($0.id, $0.name ?? $0.nickname) }, uniquingKeysWith: { first, _ in first })
        var parts = record.lines.map { line in (names[line.speakerID].map { "\($0): " } ?? "") + line.text }
        parts += record.notes.map(\.text)
        if let summary = record.summary { parts.append(summary.replacingOccurrences(of: "**", with: "")) }
        return parts.joined(separator: "\n")
    }

    static func load(_ folder: URL) -> MeetingRecord? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(MeetingRecord.fileName)) else { return nil }
        return try? JSONDecoder().decode(MeetingRecord.self, from: data)
    }
}

/// A note taken during the meeting. Each stretch of typing is a span; a pause longer than
/// `spanGap` starts a new one, so a note written in bits shows every time range.
struct MeetingNote: Identifiable, Equatable, Sendable, Codable {
    static let spanGap: TimeInterval = 30
    /// What was said just before typing started is usually what the note is about.
    static let lookback: TimeInterval = 30

    let id: UUID
    var text: String
    var spans: [DateInterval]

    /// Lines spoken while this note was being written.
    func lines(in all: [MeetingLine]) -> [MeetingLine] {
        all.filter { line in
            spans.contains { line.end >= $0.start.addingTimeInterval(-Self.lookback) && line.start <= $0.end }
        }
    }

    /// "9 Aralık 2026 · 14:03–14:05, 14:20"; a span on another day carries its own date.
    func when(fallback: Date) -> String {
        let dayFormat = MeetingMarkdown.formatter("d MMMM yyyy")
        let day = dayFormat.string(from: spans.first?.start ?? fallback)
        let clock = MeetingMarkdown.formatter("HH:mm")
        let ranges = spans.map { span -> String in
            let start = clock.string(from: span.start), end = clock.string(from: span.end)
            let range = start == end ? start : "\(start)–\(end)"
            let spanDay = dayFormat.string(from: span.start)
            return spanDay == day ? range : "\(spanDay) \(range)"
        }
        return ranges.isEmpty ? day : "\(day) · \(ranges.joined(separator: ", "))"
    }
}

/// Markdown for a meeting: header, optional summary, then who said what in time order.
/// Re-rendered whole after every change, since renames and merges rewrite earlier lines.
enum MeetingMarkdown {
    static func render(
        title: String,
        startedAt: Date,
        endedAt: Date?,
        lines: [MeetingLine],
        speakers: [MeetingSpeaker],
        summary: String?,
        notes: [MeetingNote] = []
    ) -> String {
        let names = Dictionary(uniqueKeysWithValues: speakers.map { ($0.id, $0.displayName) })
        var out = "# \(title)\n\n"
        let clock = Self.formatter("HH:mm")
        var meta = "- Tarih: \(Self.formatter("d MMMM yyyy").string(from: startedAt)) · Başlangıç: \(clock.string(from: startedAt))"
        if let endedAt {
            meta += " · Bitiş: \(clock.string(from: endedAt)) · Süre: \(duration(endedAt.timeIntervalSince(startedAt)))"
        } else {
            meta += " · sürüyor"
        }
        out += meta + "\n"
        let speaking = speakers.filter { speaker in lines.contains { $0.speakerID == speaker.id } }
        if !speaking.isEmpty {
            out += "- Katılımcılar: \(speaking.map(\.displayName).joined(separator: ", "))\n"
        }
        if let summary, !summary.isEmpty {
            out += "\n## Özet\n\n\(summary.trimmingCharacters(in: .whitespacesAndNewlines))\n"
        }
        let time = Self.formatter("HH:mm:ss")
        let written = notes.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !written.isEmpty {
            out += "\n## Notlar\n"
            for (index, note) in written.enumerated() {
                out += "\n### Not \(index + 1) · \(note.when(fallback: startedAt))\n\n"
                out += note.text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
                let heard = note.lines(in: lines)
                if !heard.isEmpty {
                    out += "\nBu sırada konuşulanlar:\n\n"
                    for line in heard {
                        out += "> [\(time.string(from: line.start))] \(names[line.speakerID] ?? "Konuşmacı \(line.speakerID)"): \(line.text)\n"
                    }
                }
            }
        }
        out += "\n## Konuşma\n\n"
        var previous: Int?
        var paragraph = ""
        for line in lines.sorted(by: { $0.start < $1.start }) {
            if line.speakerID == previous {
                paragraph += " " + line.text
            } else {
                if !paragraph.isEmpty { out += paragraph + "\n\n" }
                paragraph = "**[\(time.string(from: line.start))] \(names[line.speakerID] ?? "Konuşmacı \(line.speakerID)"):** \(line.text)"
                previous = line.speakerID
            }
        }
        if !paragraph.isEmpty { out += paragraph + "\n" }
        return out
    }

    /// Plain "Name: text" lines for the summary model.
    static func plainText(lines: [MeetingLine], speakers: [MeetingSpeaker]) -> String {
        let names = Dictionary(uniqueKeysWithValues: speakers.map { ($0.id, $0.displayName) })
        return lines.sorted { $0.start < $1.start }
            .map { "\(names[$0.speakerID] ?? "Konuşmacı \($0.speakerID)"): \($0.text)" }
            .joined(separator: "\n")
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(max(minutes, 0)) dk" }
        return "\(minutes / 60) sa \(minutes % 60) dk"
    }

    static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "tr_TR")
        formatter.dateFormat = format
        return formatter
    }
}

/// Text the mic and the system audio both heard: on speakers without headphones the mic picks
/// up the other side of the call, which would otherwise appear twice.
enum MeetingEchoMatch {
    static let windowSeconds: TimeInterval = 4

    static func isEcho(_ a: String, _ b: String) -> Bool {
        let wa = words(a), wb = words(b)
        guard !wa.isEmpty, !wb.isEmpty else { return false }
        let shared = Set(wa).intersection(wb).count
        return Double(shared) / Double(min(Set(wa).count, Set(wb).count)) >= 0.6
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased(with: Locale(identifier: "tr_TR"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count > 1 }
    }
}
