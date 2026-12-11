import Foundation

/// The summary written at the top of a finished meeting: overview, decisions and to-dos.
/// Long meetings are summarized in parts first, so a small local context window never cuts
/// the transcript off silently.
enum MeetingSummarizer {
    static let localChunkCharacters = 6_000
    static let cloudChunkCharacters = 40_000

    static let instructions = """
    Sen bir toplantı not tutucususun. Sana bir toplantının konuşma dökümü verilecek; her satır "Konuşmacı: söz" biçiminde. \
    Konuşma metni otomatik yazıya döküldü, küçük yazım hataları olabilir.
    Türkçe ve kısa yaz, yalnızca dökümde geçenleri kullan, uydurma. Tam olarak şu biçimi kullan:

    **Özet**
    - (en önemli 3-6 madde)

    **Kararlar**
    - (alınan kararlar; yoksa "Yok")

    **Yapılacaklar**
    - (kim, ne yapacak; kişi belli değilse yalnızca iş; yoksa "Yok")

    Mesajın sonunda "Kullanıcının notları" varsa, kullanıcı o konuları önemli bulmuştur: özette onları öne al ve biraz daha ayrıntılı yaz.
    """

    /// Notes are kept short so a small local context still fits the transcript.
    static let notesCharacters = 2_000

    static func summarize(transcript: String, notes: [String] = [], mode: MeetingSummaryMode) async throws -> String? {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard mode != .off, !text.isEmpty else { return nil }
        let written = notes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let notesBlock = written.isEmpty ? "" : "\n\nKullanıcının notları:\n" + String(written.map { "- " + $0 }.joined(separator: "\n").prefix(notesCharacters))
        let chunkSize = mode == .cloud ? cloudChunkCharacters : localChunkCharacters
        let chunks = split(text, size: chunkSize)
        if chunks.count == 1 {
            return try await ask(mode: mode, system: instructions, user: text + notesBlock)
        }
        var parts: [String] = []
        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            let part = try await ask(
                mode: mode,
                system: "Bir toplantı dökümünün \(index + 1). bölümünü (toplam \(chunks.count)) kısa maddelerle not et: konuşulanlar, kararlar, kim ne yapacak. Türkçe yaz, uydurma.",
                user: chunk
            )
            parts.append("Bölüm \(index + 1):\n\(part)")
        }
        return try await ask(
            mode: mode,
            system: instructions + "\nDöküm yerine bölüm bölüm alınmış notlar verilecek; hepsini tek özette birleştir.",
            user: parts.joined(separator: "\n\n") + notesBlock
        )
    }

    /// Bullets under **Yapılacaklar**, without "Yok".
    static func todos(in summary: String) -> [String] { items(in: summary, heading: "yapılacak") }

    /// Bullets under **Kararlar**, without "Yok".
    static func decisions(in summary: String) -> [String] { items(in: summary, heading: "karar") }

    /// The whole summary to share: title, date, then the text without Markdown stars.
    static func shareText(title: String, startedAt: Date, summary: String) -> String {
        heading(title, startedAt) + "\n\n" + summary.replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Only the decisions and who does what; nil when the summary has neither.
    static func tasksText(title: String, startedAt: Date, summary: String) -> String? {
        let decisions = decisions(in: summary)
        let todos = todos(in: summary)
        guard !decisions.isEmpty || !todos.isEmpty else { return nil }
        var text = heading(title, startedAt)
        func list(_ items: [String]) -> String { items.map { "- " + $0.replacingOccurrences(of: "**", with: "") }.joined(separator: "\n") }
        if !decisions.isEmpty { text += "\n\nKararlar\n" + list(decisions) }
        if !todos.isEmpty { text += "\n\nKim ne yapacak\n" + list(todos) }
        return text
    }

    private static func heading(_ title: String, _ startedAt: Date) -> String {
        let date = MeetingMarkdown.formatter("d MMMM yyyy, HH:mm").string(from: startedAt)
        return title.contains(date) ? title : "\(title)\n\(date)"
    }

    private static func items(in summary: String, heading: String) -> [String] {
        var inside = false
        var items: [String] = []
        for raw in summary.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("**") || line.hasPrefix("#") {
                inside = line.lowercased(with: Locale(identifier: "tr_TR")).contains(heading)
                continue
            }
            guard inside, line.hasPrefix("- ") || line.hasPrefix("* ") else { continue }
            let item = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            if item.isEmpty || item.lowercased(with: Locale(identifier: "tr_TR")).hasPrefix("yok") { continue }
            items.append(item)
        }
        return items
    }

    /// Splits at line ends so no line is cut in half.
    static func split(_ text: String, size: Int) -> [String] {
        var chunks: [String] = []
        var current = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if !current.isEmpty, current.count + line.count + 1 > size {
                chunks.append(current)
                current = ""
            }
            current += (current.isEmpty ? "" : "\n") + line
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    private static func ask(mode: MeetingSummaryMode, system: String, user: String) async throws -> String {
        let messages = [["role": "system", "content": system], ["role": "user", "content": user]]
        switch mode {
        case .off:
            return ""
        case .local:
            return try await LLM.default.chat(LLMChatRequest(
                model: LLM.selectedModel, messages: messages, timeout: 300, temperature: 0.2, maxTokens: 900
            )).trimmingCharacters(in: .whitespacesAndNewlines)
        case .cloud:
            guard let (client, model) = CloudLLM.client() else { throw MeetingSummaryError.noCloud }
            return try await client.complete(model: model, messages: messages, timeout: 180, maxTokens: 1_200)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

enum MeetingSummaryError: LocalizedError {
    case noCloud

    var errorDescription: String? {
        switch self {
        case .noCloud: "Bulut LLM ayarlı değil (Ayarlar › Hesaplar)."
        }
    }
}
