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
    """

    static func summarize(transcript: String, mode: MeetingSummaryMode) async throws -> String? {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard mode != .off, !text.isEmpty else { return nil }
        let chunkSize = mode == .cloud ? cloudChunkCharacters : localChunkCharacters
        let chunks = split(text, size: chunkSize)
        if chunks.count == 1 {
            return try await ask(mode: mode, system: instructions, user: text)
        }
        var notes: [String] = []
        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            let part = try await ask(
                mode: mode,
                system: "Bir toplantı dökümünün \(index + 1). bölümünü (toplam \(chunks.count)) kısa maddelerle not et: konuşulanlar, kararlar, kim ne yapacak. Türkçe yaz, uydurma.",
                user: chunk
            )
            notes.append("Bölüm \(index + 1):\n\(part)")
        }
        return try await ask(
            mode: mode,
            system: instructions + "\nDöküm yerine bölüm bölüm alınmış notlar verilecek; hepsini tek özette birleştir.",
            user: notes.joined(separator: "\n\n")
        )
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
