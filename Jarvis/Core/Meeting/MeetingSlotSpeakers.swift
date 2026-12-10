import Foundation

/// Ties the speaker stream's slots to meeting speakers. A slot is one voice for the whole
/// meeting. It is identified (the user, a remembered voice, or someone heard before) once it has
/// `decisionSeconds` of solo audio: short clips scored the user's own voice as low as 0.39, under
/// the profile gate. Until then its lines go to a placeholder speaker, which the caller merges
/// into the identified one if that turns out to be someone else.
struct MeetingSlotSpeakers {
    static let decisionSeconds = 3.0

    struct Key: Hashable {
        let source: MeetingSource
        let slot: Int
    }

    private var decided: [Key: Int] = [:]
    private var placeholders: [Key: Int] = [:]
    private var pendingVoice: [Key: [Float]] = [:]

    /// The speaker to write this slot's words under now.
    mutating func speaker(for key: Key, registry: inout MeetingSpeakerRegistry) -> Int {
        if let id = decided[key] { return id }
        if let id = placeholders[key] { return id }
        let id = registry.placeholder(source: key.source)
        placeholders[key] = id
        return id
    }

    /// Adds solo audio of an undecided slot; returns all of it once there is enough to identify.
    mutating func addVoice(_ samples: [Float], for key: Key) -> [Float]? {
        guard decided[key] == nil, !samples.isEmpty else { return nil }
        pendingVoice[key, default: []].append(contentsOf: samples)
        let voice = pendingVoice[key]!
        guard Double(voice.count) / Double(MeetingSegmenter.sampleRate) >= Self.decisionSeconds else { return nil }
        return voice
    }

    /// Identifies the slot from its voice. Returns the placeholder to merge into the identified
    /// speaker, if they differ.
    mutating func decide(_ key: Key, embedding: [Float], seconds: Double,
                         registry: inout MeetingSpeakerRegistry) -> (speaker: Int, mergedPlaceholder: Int?) {
        let placeholder = placeholders.removeValue(forKey: key)
        pendingVoice[key] = nil
        let id = registry.identify(embedding, seconds: seconds, source: key.source, placeholder: placeholder)
        decided[key] = id
        return (id, placeholder.flatMap { $0 == id ? nil : $0 })
    }

    /// A speaker merged away by the user or by `decide`: slots pointing at it follow.
    mutating func replace(_ old: Int, with new: Int) {
        for (key, id) in decided where id == old { decided[key] = new }
        for (key, id) in placeholders where id == old {
            // The user said who this voice is.
            placeholders[key] = nil
            pendingVoice[key] = nil
            decided[key] = new
        }
    }
}
