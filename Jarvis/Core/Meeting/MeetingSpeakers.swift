import Foundation

enum MeetingSource: String, Sendable, Codable {
    /// The Mac's microphone: people in the room, and the user.
    case mic
    /// What the Mac plays: the other side of a Zoom, Meet or Discord call.
    case system
}

struct MeetingSpeaker: Identifiable, Equatable, Sendable {
    let id: Int
    /// Given by the user, from a remembered voice, or "Ben"; nil shows the nickname.
    var name: String?
    /// Random placeholder until the user names the speaker; never remembered as a voice.
    var nickname = ""
    let isMe: Bool
    let source: MeetingSource
    /// Normalized running mean of the speaker's embeddings, weighted by seconds.
    var centroid: [Float]?
    var seconds: Double = 0
    /// The remembered voice this speaker was matched to or saved as.
    var voiceID: UUID?
    /// Remembered voices were already tried once with enough audio.
    var libraryChecked = false

    var displayName: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        return nickname.isEmpty ? "Konuşmacı \(id)" : nickname
    }

    /// Short, easy-to-tell-apart placeholders.
    static let nicknames = ["Kartal", "Tilki", "Baykuş", "Yunus", "Ceylan", "Panda", "Kaplan", "Sincap",
                            "Penguen", "Zürafa", "Ahtapot", "Flamingo", "Kirpi", "Kunduz", "Leylek",
                            "Martı", "Papağan", "Tavşan", "Kaplumbağa", "Arı"]
}

/// Online speaker clustering for a meeting. Each segment's 256-dim voice embedding is compared
/// with the speakers heard so far; close enough joins that speaker, otherwise a new one starts.
/// Mic segments may be the user (own-voice profile); system-audio speakers never are.
struct MeetingSpeakerRegistry {
    /// Joining an existing speaker. The own-voice gate uses 0.47; this is a little looser because
    /// short meeting segments score lower against a centroid than enrollment clips do.
    static let joinThreshold: Float = 0.45
    static let ownThreshold: Float = TargetSpeakerFilterConfiguration.cosineThreshold
    static let libraryThreshold: Float = 0.55
    /// Below this, an embedding is unreliable: the segment keeps the source's previous speaker.
    static let minimumEmbeddingSeconds = 1.5
    /// Remembered voices are tried once a speaker has this much audio.
    static let libraryCheckSeconds = 4.0

    private(set) var speakers: [MeetingSpeaker] = []
    private var lastSpeaker: [MeetingSource: Int] = [:]
    /// Speakers opened for a voice that doesn't have enough audio yet (see `MeetingSlotSpeakers`).
    private var placeholders: Set<Int> = []
    private var nextID = 1
    private(set) var ownProfile: [[Float]]
    /// Highest own-voice score heard this meeting, for the end-of-meeting diagnostics.
    private(set) var bestOwnScore: Float?
    let library: [MeetingVoice]

    init(ownProfile: [[Float]], library: [MeetingVoice]) {
        self.ownProfile = ownProfile
        self.library = library
    }

    /// A saved meeting's speakers, for renaming and merging after it ended.
    init(restoring saved: [MeetingSpeaker]) {
        ownProfile = []
        library = []
        speakers = saved
        nextID = (saved.map(\.id).max() ?? 0) + 1
    }

    func speaker(_ id: Int) -> MeetingSpeaker? { speakers.first { $0.id == id } }

    /// The speaker for one segment. `embedding` is nil for segments too short to embed.
    mutating func assign(embedding: [Float]?, seconds: Double, source: MeetingSource) -> Int {
        guard let embedding, seconds >= Self.minimumEmbeddingSeconds else {
            if let last = lastSpeaker[source] { return last }
            return newSpeaker(source: source, embedding: embedding, seconds: seconds, isMe: false)
        }
        return identify(embedding, seconds: seconds, source: source, placeholder: nil)
    }

    /// "Ben" when this voice passes the own-voice gate, else nil. For a mic voice first taken for
    /// someone else on too little audio.
    mutating func meIfOwnVoice(_ embedding: [Float], seconds: Double) -> Int? {
        guard !ownProfile.isEmpty else { return nil }
        let own = ownScore(embedding)
        bestOwnScore = max(bestOwnScore ?? own, own)
        owLog(String(format: "[Meeting] Speaker recheck: own %.2f over %.0f s", own, seconds))
        guard own >= Self.ownThreshold else { return nil }
        let me = speakers.first(where: \.isMe)?.id ?? newSpeaker(source: .mic, embedding: nil, seconds: 0, isMe: true)
        add(embedding, seconds: seconds, to: me)
        return me
    }

    var hasOwnProfile: Bool { !ownProfile.isEmpty }

    /// The meeting moved to another mic: its own-voice profile from here on.
    mutating func setOwnProfile(_ profile: [[Float]]) { ownProfile = profile }

    /// A speaker for a voice heard too briefly to identify yet; `identify` later gives it the voice
    /// or tells the caller which speaker it really is.
    mutating func placeholder(source: MeetingSource) -> Int {
        let id = newSpeaker(source: source, embedding: nil, seconds: 0, isMe: false)
        placeholders.insert(id)
        return id
    }

    /// The speaker a voice belongs to: the user, someone already heard on this source, else
    /// `placeholder` (or a new speaker) taking this voice.
    /// `excluding`: speakers another slot of the same stream already holds. The diarizer says
    /// those are different voices, so a voice-print match must not join them (two people came
    /// out under one name, 11 Dec 2026). The own-voice profile still can: it is enrolled evidence.
    mutating func identify(_ embedding: [Float], seconds: Double, source: MeetingSource, placeholder: Int?,
                           excluding: Set<Int> = []) -> Int {
        if let placeholder { placeholders.remove(placeholder) }
        let own = source == .mic && !ownProfile.isEmpty ? ownScore(embedding) : nil
        if let own { bestOwnScore = max(bestOwnScore ?? own, own) }
        if let own, own >= Self.ownThreshold {
            let me = speakers.first(where: \.isMe)?.id ?? newSpeaker(source: .mic, embedding: nil, seconds: 0, isMe: true)
            add(embedding, seconds: seconds, to: me)
            lastSpeaker[source] = me
            owLog(String(format: "[Meeting] Speaker: own %.2f → Ben", own))
            return me
        }
        // "Ben" is a candidate too, by this meeting's own voice: segments of the user's voice
        // often score 0.39–0.46 against the enrolled profile, just under its gate, and each one
        // used to open a new speaker.
        let candidates = speakers.filter { $0.source == source && $0.centroid != nil && !excluding.contains($0.id) }
        let best = candidates
            .map { ($0.id, Self.cosine(embedding, $0.centroid!)) }
            .max { $0.1 < $1.1 }
        let id: Int
        if let best, best.1 >= Self.joinThreshold {
            id = best.0
            add(embedding, seconds: seconds, to: id)
        } else if let placeholder {
            id = placeholder
            add(embedding, seconds: seconds, to: id)
        } else if let unheard = speakers.firstIndex(where: {
            $0.source == source && !$0.isMe && $0.centroid == nil && !placeholders.contains($0.id)
                && !excluding.contains($0.id)
        }) {
            // A speaker opened by a short first segment gets its voice from this one.
            id = speakers[unheard].id
            add(embedding, seconds: seconds, to: id)
        } else {
            id = newSpeaker(source: source, embedding: embedding, seconds: seconds, isMe: false)
        }
        owLog(String(format: "[Meeting] Speaker: own %@ best %@ %.2f → %@",
                     own.map { String(format: "%.2f", $0) } ?? "-",
                     best.flatMap { speaker($0.0)?.displayName } ?? "-", best?.1 ?? 0,
                     speaker(id)?.displayName ?? "?"))
        lastSpeaker[source] = id
        matchLibraryIfReady(id)
        return id
    }

    mutating func rename(_ id: Int, to name: String) {
        guard let index = speakers.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        speakers[index].name = trimmed.isEmpty ? nil : trimmed
        // A new name is a new person to remember, unless it's the voice it was matched to.
        if let voiceID = speakers[index].voiceID,
           library.first(where: { $0.id == voiceID })?.name != speakers[index].name {
            speakers[index].voiceID = nil
        }
    }

    /// Folds `source` into `target`; the caller relabels the lines.
    mutating func merge(_ sourceID: Int, into targetID: Int) {
        guard sourceID != targetID,
              let from = speakers.firstIndex(where: { $0.id == sourceID }),
              let to = speakers.firstIndex(where: { $0.id == targetID }) else { return }
        let removed = speakers[from]
        if let centroid = removed.centroid {
            if let existing = speakers[to].centroid {
                speakers[to].centroid = Self.blend(existing, speakers[to].seconds, centroid, removed.seconds)
            } else {
                speakers[to].centroid = centroid
            }
        }
        speakers[to].seconds += removed.seconds
        if speakers[to].name == nil { speakers[to].name = removed.name }
        if speakers[to].voiceID == nil { speakers[to].voiceID = removed.voiceID }
        speakers.remove(at: from)
        placeholders.remove(sourceID)
        for (source, id) in lastSpeaker where id == sourceID { lastSpeaker[source] = targetID }
    }

    mutating func setVoiceID(_ voiceID: UUID, for id: Int) {
        guard let index = speakers.firstIndex(where: { $0.id == id }) else { return }
        speakers[index].voiceID = voiceID
    }

    private mutating func newSpeaker(source: MeetingSource, embedding: [Float]?, seconds: Double, isMe: Bool) -> Int {
        let id = nextID
        nextID += 1
        var speaker = MeetingSpeaker(
            id: id, name: isMe ? "Ben" : nil, isMe: isMe, source: source,
            centroid: embedding.map(Self.normalized), seconds: embedding == nil ? 0 : seconds
        )
        if !isMe { speaker.nickname = unusedNickname() }
        speakers.append(speaker)
        return id
    }

    private func unusedNickname() -> String {
        let used = Set(speakers.map(\.nickname))
        if let free = MeetingSpeaker.nicknames.filter({ !used.contains($0) }).randomElement() { return free }
        let base = MeetingSpeaker.nicknames.randomElement()!
        var number = 2
        while used.contains("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }

    private mutating func add(_ embedding: [Float], seconds: Double, to id: Int) {
        guard let index = speakers.firstIndex(where: { $0.id == id }) else { return }
        if let centroid = speakers[index].centroid {
            speakers[index].centroid = Self.blend(centroid, speakers[index].seconds, embedding, seconds)
        } else {
            speakers[index].centroid = Self.normalized(embedding)
        }
        speakers[index].seconds += seconds
    }

    private mutating func matchLibraryIfReady(_ id: Int) {
        guard let index = speakers.firstIndex(where: { $0.id == id }),
              !speakers[index].libraryChecked, !speakers[index].isMe,
              speakers[index].name == nil,
              speakers[index].seconds >= Self.libraryCheckSeconds,
              let centroid = speakers[index].centroid else { return }
        speakers[index].libraryChecked = true
        let taken = Set(speakers.compactMap(\.voiceID))
        let best = library
            .filter { !taken.contains($0.id) }
            .map { ($0, Self.cosine(centroid, $0.centroid)) }
            .max { $0.1 < $1.1 }
        if let best, best.1 >= Self.libraryThreshold {
            speakers[index].name = best.0.name
            speakers[index].voiceID = best.0.id
        }
    }

    private func ownScore(_ embedding: [Float]) -> Float {
        // Mean of the three closest enrollment embeddings: one lucky match is not enough.
        let scores = ownProfile.map { Self.cosine(embedding, $0) }.sorted(by: >)
        let top = scores.prefix(3)
        return top.reduce(0, +) / Float(max(top.count, 1))
    }

    static func cosine(_ lhs: [Float], _ rhs: [Float]) -> Float {
        TargetSpeakerFilter.cosineSimilarity(lhs, rhs)
    }

    static func normalized(_ vector: [Float]) -> [Float] {
        let norm = sqrt(vector.reduce(0) { $0 + $1 * $1 })
        guard norm > 0 else { return vector }
        return vector.map { $0 / norm }
    }

    static func blend(_ a: [Float], _ aWeight: Double, _ b: [Float], _ bWeight: Double) -> [Float] {
        let total = max(aWeight + bWeight, 1e-6)
        let wa = Float(max(aWeight, 1e-6) / total)
        let wb = Float(max(bWeight, 1e-6) / total)
        let na = normalized(a), nb = normalized(b)
        return normalized(zip(na, nb).map { $0 * wa + $1 * wb })
    }
}
