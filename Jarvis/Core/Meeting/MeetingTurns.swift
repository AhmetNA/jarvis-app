import Foundation

/// Splits one meeting segment between the people heard in it. People in a lively talk don't
/// leave the 0.7 s pause the segmenter cuts on, so one 10–15 s segment often holds two or three
/// of them (10 Dec 2026). The speaker stream says who speaks when, overlaps included; each
/// Whisper word goes to the slot most active under it, and consecutive words of one slot form a
/// turn. In an overlap only the louder voice is written: Whisper decodes one stream of words.
enum MeetingTurns {
    /// A slot counts as a person in the segment from this much activity.
    static let minimumSlotSeconds = 0.8
    /// Shorter turns are folded into a neighbour: a label flipping word by word is noise.
    static let minimumTurnSeconds = 0.5

    struct Turn: Equatable {
        let slot: Int
        var words: [WhisperTimedWord]
        var start: Double { Double(words.first?.start ?? 0) }
        var end: Double { Double(words.last?.end ?? 0) }
    }

    /// Slots active for at least `minimumSeconds`, most active first.
    static func people(in frames: [TargetSpeakerActivityFrame], minimumSeconds: Double = minimumSlotSeconds) -> [Int] {
        var seconds: [Int: Double] = [:]
        for frame in frames {
            for slot in frame.activeSpeakerSlots { seconds[slot, default: 0] += frame.endTime - frame.startTime }
        }
        return seconds.filter { $0.value >= minimumSeconds }.sorted { $0.value > $1.value }.map(\.key)
    }

    /// Words in order, grouped into turns. A word goes to the person whose probability summed
    /// over the frames under it is highest; a word with no one active under it stays with the
    /// turn before it (or, at the start, the one after it).
    static func turns(words: [WhisperTimedWord], frames: [TargetSpeakerActivityFrame], people: [Int]) -> [Turn] {
        guard !words.isEmpty, !people.isEmpty else { return [] }
        let slots: [Int?] = words.map { word in
            let start = Double(word.start), end = max(Double(word.end), Double(word.start) + 0.01)
            var score: [Int: Float] = [:]
            for frame in frames where frame.endTime > start && frame.startTime < end {
                for slot in people where frame.activeSpeakerSlots.contains(slot) {
                    score[slot, default: 0] += frame.probabilities[slot]
                }
            }
            return score.max { $0.value < $1.value }?.key
        }
        let firstKnown = slots.compactMap { $0 }.first ?? people[0]
        var turns: [Turn] = []
        var current = slots[0] ?? firstKnown
        var group: [WhisperTimedWord] = []
        for (word, slot) in zip(words, slots) {
            let slot = slot ?? current
            if slot != current, !group.isEmpty {
                turns.append(Turn(slot: current, words: group))
                group = []
            }
            current = slot
            group.append(word)
        }
        if !group.isEmpty { turns.append(Turn(slot: current, words: group)) }
        return smoothed(turns)
    }

    /// Folds a one-word or under-`minimumTurnSeconds` turn into the turn before it (the one
    /// after it at the start), then joins neighbours of the same slot.
    static func smoothed(_ turns: [Turn]) -> [Turn] {
        guard turns.count > 1 else { return turns }
        var out: [Turn] = []
        var carry: [WhisperTimedWord] = []
        for turn in turns {
            let short = turn.words.count < 2 || turn.end - turn.start < minimumTurnSeconds
            if short {
                if out.isEmpty { carry += turn.words } else { out[out.count - 1].words += turn.words }
                continue
            }
            var turn = turn
            if !carry.isEmpty {
                turn.words = carry + turn.words
                carry = []
            }
            if let last = out.last, last.slot == turn.slot {
                out[out.count - 1].words += turn.words
            } else {
                out.append(turn)
            }
        }
        // Every turn was short: keep them as one, under the most frequent slot.
        if out.isEmpty {
            let slot = Dictionary(grouping: turns, by: \.slot).max { $0.value.count < $1.value.count }!.key
            return [Turn(slot: slot, words: carry)]
        }
        return out
    }

    /// The person's audio where only they speak, for identifying their voice.
    static func soloVoice(of slot: Int, frames: [TargetSpeakerActivityFrame], samples: [Float]) -> [Float] {
        let rate = Double(MeetingSegmenter.sampleRate)
        var out: [Float] = []
        for frame in frames where frame.activeSpeakerSlots == [slot] {
            let from = min(samples.count, max(0, Int(frame.startTime * rate)))
            let to = min(samples.count, max(0, Int(frame.endTime * rate)))
            if to > from { out.append(contentsOf: samples[from..<to]) }
        }
        return out
    }
}
