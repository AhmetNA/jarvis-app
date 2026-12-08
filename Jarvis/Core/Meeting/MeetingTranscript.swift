import Foundation

struct MeetingLine: Identifiable, Equatable, Sendable {
    let id: UUID
    let start: Date
    let end: Date
    let source: MeetingSource
    var speakerID: Int
    let text: String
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
        summary: String?
    ) -> String {
        let names = Dictionary(uniqueKeysWithValues: speakers.map { ($0.id, $0.displayName) })
        var out = "# \(title)\n\n"
        let clock = Self.formatter("HH:mm")
        var meta = "- Başlangıç: \(clock.string(from: startedAt))"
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
        out += "\n## Konuşma\n\n"
        let time = Self.formatter("HH:mm:ss")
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
