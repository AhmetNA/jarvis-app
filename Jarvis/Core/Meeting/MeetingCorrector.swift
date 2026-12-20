import Foundation

/// After a meeting: the local model fixes words speech-to-text got wrong. Only words that are
/// neither Turkish nor English (`MisheardWordDetector`) may change; a line whose answer touches
/// any other word, or drops a filler, keeps its text. Lines the user edited are never sent.
enum MeetingCorrector {
    /// A line with more unknown words than this is noise, not a few misheard words.
    static let maximumMisheard = 3

    static let instructions = """
    Bir toplantının otomatik yazıya dökümünden bir satır düzelteceksin. Konuşmadan yazıya geçirme bazı kelimeleri yanlış duymuş.
    Sana satır, ne Türkçe ne İngilizce olan kelimeleri ve bağlam için önceki ve sonraki satır verilecek.
    KURALLAR:
    1. Yalnızca listelenen kelimeleri değiştir: her birini konuşmacının büyük olasılıkla söylediği kelimeyle değiştir; sese ve cümleye bak. Türkçe kelimeyi tercih et.
    2. Bir kelime kişi, şirket, ürün ya da yer adıysa olduğu gibi bırak.
    3. Başka hiçbir kelimeyi değiştirme, silme, ekleme; "yani", "şey", "hani" gibi dolgu kelimelerini de silme. Dilbilgisini düzeltme, cümleyi yeniden yazma.
    4. Emin değilsen kelimeyi olduğu gibi bırak.
    5. Yalnızca düzeltilmiş satırı yaz, başka bir şey yazma.
    """

    struct Line: Sendable {
        let id: UUID
        let text: String
    }

    /// The prompt for one line. `names` are the meeting's speaker names, `terms` the glossary.
    static func prompt(line: String, misheard: [String], previous: String?, next: String?,
                       names: [String], terms: [String]) -> String {
        var text = instructions
        if !terms.isEmpty || !names.isEmpty {
            text += "\nBilinen adlar ve terimler (yanlış duyulmuş hâlleri bunlara düzelt): " + (names + terms).joined(separator: ", ")
        }
        text += "\n\nÖnceki satır: \(previous ?? "-")\nSonraki satır: \(next ?? "-")"
        text += "\nDeğiştirilebilecek kelimeler: " + misheard.map { "\"\($0)\"" }.joined(separator: "; ")
        text += "\n\nSATIR: \(line)\nDÜZELTİLMİŞ SATIR:"
        return text
    }

    /// Whether `corrected` changes only `misheard` words (or swaps in a known term) and keeps
    /// every filler of `original`.
    @MainActor
    static func isConservative(original: String, corrected: String, misheard: [String], terms: [String]) -> Bool {
        guard !LLMCleanup.sameWords(original, corrected) else { return false }
        let misheardWords = Set(misheard.flatMap { LLMCleanup.normalizedWords(from: $0) })
        let known = Set(LLMCleanup.normalizedWords(from: corrected).filter(MisheardWordDetector.isKnown))
        guard LLMCleanup.isFaithfulCleanup(original: original, cleaned: corrected, glossaryTerms: terms,
                                           misheardWords: misheardWords,
                                           isKnownWord: known.contains) else { return false }
        func fillers(_ text: String) -> Int {
            LLMCleanup.normalizedWords(from: text).filter(LLMCleanup.fillerWords.contains).count
        }
        return fillers(corrected) >= fillers(original)
    }

    /// Corrects `lines` one by one, calling `onCorrected` for each line that changed and
    /// `onProgress` with (done, total). Returns how many lines changed.
    @MainActor
    static func correct(_ lines: [Line], names: [String], client: any LLMClient = LLM.default,
                        model: String = LLM.selectedModel,
                        onProgress: (Int, Int) -> Void,
                        onCorrected: (UUID, String) -> Void) async -> Int {
        let terms = GlossaryStore.terms() ?? []
        let ignoring = Set((names + terms).flatMap { LLMCleanup.normalizedWords(from: $0) })
        let work = lines.indices.compactMap { index -> (Int, [String])? in
            let misheard = MisheardWordDetector.find(in: lines[index].text, ignoring: ignoring).map(\.text)
            return misheard.isEmpty || misheard.count > maximumMisheard ? nil : (index, misheard)
        }
        var changed = 0
        for (done, (index, misheard)) in work.enumerated() {
            if Task.isCancelled { break }
            onProgress(done, work.count)
            let line = lines[index]
            let request = LLMRequest(
                model: model,
                prompt: prompt(line: line.text, misheard: misheard,
                               previous: index > 0 ? lines[index - 1].text : nil,
                               next: index + 1 < lines.count ? lines[index + 1].text : nil,
                               names: names, terms: terms),
                timeout: 60, temperature: 0.0,
                maxTokens: min(max(50, line.text.count + 30), 800),
                stop: ["\n", "</think>"]
            )
            guard let answer = try? await client.generate(request) else { continue }
            let corrected = answer.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            guard !corrected.isEmpty, isConservative(original: line.text, corrected: corrected,
                                                     misheard: misheard, terms: terms) else {
                owLog("[MeetingCorrect] kept: \(line.text.prefix(80)) | model: \(corrected.prefix(80))")
                continue
            }
            owLog("[MeetingCorrect] \(line.text) → \(corrected)")
            onCorrected(line.id, corrected)
            changed += 1
        }
        onProgress(work.count, work.count)
        return changed
    }
}
