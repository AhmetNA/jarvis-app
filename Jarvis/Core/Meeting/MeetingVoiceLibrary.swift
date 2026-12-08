import Foundation

/// A named voice from an earlier meeting, recognized again in later ones.
struct MeetingVoice: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    var centroid: [Float]
    /// Seconds of speech behind the centroid, used to weight later updates.
    var seconds: Double
    var updatedAt: Date
}

/// Remembered meeting voices, kept only on this Mac (Application Support/Jarvis), never in the repo.
final class MeetingVoiceLibrary: @unchecked Sendable {
    static let shared = MeetingVoiceLibrary()

    private let url: URL
    private let lock = NSLock()

    init(url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Jarvis/meeting_voices.json")) {
        self.url = url
    }

    func load() -> [MeetingVoice] {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([MeetingVoice].self, from: data)) ?? []
    }

    /// Saves a named speaker: updates the voice it came from (or one with the same name), else adds it.
    @discardableResult
    func remember(name: String, centroid: [Float], seconds: Double, voiceID: UUID?) -> UUID {
        var voices = load()
        lock.lock(); defer { lock.unlock() }
        let index = voiceID.flatMap { id in voices.firstIndex { $0.id == id } }
            ?? voices.firstIndex { $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        let id: UUID
        if let index {
            let old = voices[index]
            // Capped so a long-remembered voice still adapts to how the person sounds now.
            let oldWeight = min(old.seconds, 120)
            voices[index].centroid = MeetingSpeakerRegistry.blend(old.centroid, oldWeight, centroid, seconds)
            voices[index].seconds = min(old.seconds + seconds, 600)
            voices[index].name = name
            voices[index].updatedAt = Date()
            id = old.id
        } else {
            id = UUID()
            voices.append(MeetingVoice(id: id, name: name, centroid: MeetingSpeakerRegistry.normalized(centroid),
                                       seconds: seconds, updatedAt: Date()))
        }
        write(voices)
        return id
    }

    func delete(_ id: UUID) {
        var voices = load()
        lock.lock(); defer { lock.unlock() }
        voices.removeAll { $0.id == id }
        write(voices)
    }

    private func write(_ voices: [MeetingVoice]) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(voices).write(to: url, options: [.atomic])
        } catch {
            owLog("[Meeting] Voice library write failed: \(error)")
        }
    }
}
