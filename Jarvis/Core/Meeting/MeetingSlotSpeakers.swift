import Foundation

/// Ties the speaker stream's slots to meeting speakers. A slot is one voice for the whole
/// meeting. It is identified (the user, a remembered voice, or someone heard before) once it has
/// `decisionSeconds` of solo audio: short clips scored the user's own voice as low as 0.39, under
/// the profile gate. Until then its lines go to a placeholder speaker, which the caller merges
/// into the identified one if that turns out to be someone else. A mic slot decided as someone
/// other than the user is checked again against the own-voice profile as more of its voice comes
/// in, so one low first score doesn't keep the user's lines under a nickname all meeting.
struct MeetingSlotSpeakers {
    static let decisionSeconds = 3.0
    static let ownRecheckSeconds: [Double] = [6, 12, 24]

    struct Key: Hashable {
        let source: MeetingSource
        let slot: Int
    }

    private var decided: [Key: Int] = [:]
    private var placeholders: [Key: Int] = [:]
    private var pendingVoice: [Key: [Float]] = [:]
    /// Mic slots decided as not the user, still collecting voice for the own-voice rechecks.
    private var recheckVoice: [Key: [Float]] = [:]

    func isDecided(_ key: Key) -> Bool { decided[key] != nil }
    /// Slots still under a placeholder name.
    var undecidedCount: Int { placeholders.count }

    /// The speaker to write this slot's words under now.
    mutating func speaker(for key: Key, registry: inout MeetingSpeakerRegistry) -> Int {
        if let id = decided[key] { return id }
        if let id = placeholders[key] { return id }
        let id = registry.placeholder(source: key.source)
        placeholders[key] = id
        return id
    }

    /// Adds solo audio of a slot. Returns all of it once there is enough to identify an
    /// undecided slot, or, for a slot waiting on an own-voice recheck, at each recheck length.
    mutating func addVoice(_ samples: [Float], for key: Key) -> [Float]? {
        guard !samples.isEmpty else { return nil }
        if decided[key] != nil {
            guard let before = recheckVoice[key] else { return nil }
            let voice = before + samples
            recheckVoice[key] = voice
            let rate = Double(MeetingSegmenter.sampleRate)
            let crossed = Self.ownRecheckSeconds.contains {
                Double(before.count) / rate < $0 && Double(voice.count) / rate >= $0
            }
            if Double(voice.count) / rate >= Self.ownRecheckSeconds.last! { recheckVoice[key] = nil }
            return crossed ? voice : nil
        }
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
        let voice = pendingVoice.removeValue(forKey: key)
        let others = Set(decided.filter { $0.key.source == key.source && $0.key != key }.map(\.value))
        let id = registry.identify(embedding, seconds: seconds, source: key.source, placeholder: placeholder,
                                   excluding: others)
        decided[key] = id
        if key.source == .mic, registry.hasOwnProfile, registry.speaker(id)?.isMe != true {
            recheckVoice[key] = voice ?? []
        }
        return (id, placeholder.flatMap { $0 == id ? nil : $0 })
    }

    /// Own-voice recheck of a slot taken for someone else. Returns the speaker to merge into "Ben".
    mutating func recheckOwnVoice(_ key: Key, embedding: [Float], seconds: Double,
                                  registry: inout MeetingSpeakerRegistry) -> (from: Int, me: Int)? {
        guard let id = decided[key], registry.speaker(id)?.isMe != true,
              let me = registry.meIfOwnVoice(embedding, seconds: seconds), me != id else { return nil }
        recheckVoice[key] = nil
        decided[key] = me
        return (id, me)
    }

    /// A speaker merged away by the user or by `decide`: slots pointing at it follow.
    mutating func replace(_ old: Int, with new: Int) {
        for (key, id) in decided where id == old { decided[key] = new }
        for (key, id) in placeholders where id == old {
            // The user said who this voice is.
            placeholders[key] = nil
            pendingVoice[key] = nil
            recheckVoice[key] = nil
            decided[key] = new
        }
    }
}
