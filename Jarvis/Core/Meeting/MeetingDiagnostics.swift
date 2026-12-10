import Foundation

/// One meeting's counters, logged as a summary and `[Meeting] WARN` lines when it ends, so a bad
/// transcript can be traced to its cause from /tmp/jarvis.log alone: the speaker model lagging,
/// transcription falling behind, heavy crosstalk, a voice split in two, system audio missing.
struct MeetingDiagnostics {
    /// Thresholds for the warnings.
    static let lateCoverage = 0.95
    static let heavyOverlapShare = 0.25
    static let lagSeconds = 20.0
    static let manyVoices = 5

    struct Source {
        var segments = 0
        var speechSeconds = 0.0
        var overlapSeconds = 0.0
        /// Segments written whole, without speaker frames.
        var wholeSegments = 0
        /// Segments whose speaker frames didn't cover them in time.
        var lateSegments = 0
        var emptyDrops = 0
    }

    var sources: [MeetingSource: Source] = [:]
    var asrSeconds = 0.0
    var maxQueue = 0
    var maxLag = 0.0
    var echoDrops = 0
    var transcriptionFailures = 0
    var ownRechecks = 0
    var systemAudioFailures = 0
    var lastSystemAudioError: String?

    struct SpeakerTotal {
        let name: String
        let source: MeetingSource
        let isMe: Bool
        let lines: Int
        let seconds: Double
    }

    /// The summary line and the warnings, for the end of the meeting.
    func report(duration: Double, capturesSystem: Bool, hasSpeakerStream: Bool, hasOwnProfile: Bool,
                bestOwnScore: Float?, undecidedSlots: Int, speakers: [SpeakerTotal]) -> [String] {
        func f(_ value: Double) -> String { String(format: "%.1f", value) }
        let speech = sources.values.reduce(0) { $0 + $1.speechSeconds }
        var parts = ["\(f(duration)) s"]
        for source in [MeetingSource.mic, .system] where source == .mic || capturesSystem {
            let s = sources[source] ?? Source()
            parts.append("\(source.rawValue) \(s.segments) segs \(f(s.speechSeconds)) s speech, overlap \(f(s.overlapSeconds)) s"
                         + (s.wholeSegments > 0 ? ", \(s.wholeSegments) whole" : "")
                         + (s.emptyDrops > 0 ? ", \(s.emptyDrops) empty" : ""))
        }
        parts.append("asr \(f(asrSeconds)) s" + (speech > 0 ? " (\(String(format: "%.2f", asrSeconds / speech))x)" : ""))
        parts.append("max queue \(maxQueue), max lag \(f(maxLag)) s")
        if echoDrops > 0 { parts.append("\(echoDrops) echo drops") }
        if ownRechecks > 0 { parts.append("\(ownRechecks) recheck→Ben") }
        let people = speakers.map { "\($0.name)(\($0.source.rawValue)) \($0.lines)L \(f($0.seconds)) s" }
        parts.append("speakers: " + (people.isEmpty ? "-" : people.joined(separator: ", ")))
        var out = ["[Meeting] Summary: " + parts.joined(separator: " | ")]

        func warn(_ text: String) { out.append("[Meeting] WARN " + text) }
        if !hasSpeakerStream {
            warn("no speaker stream: segments were assigned whole, people in one segment share a line")
        }
        for (source, s) in sources.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            if s.lateSegments > 0 {
                warn("\(source.rawValue): speaker frames late on \(s.lateSegments)/\(s.segments) segments (model behind the audio)")
            }
            if s.speechSeconds > 10, s.overlapSeconds / s.speechSeconds > Self.heavyOverlapShare {
                warn("\(source.rawValue): \(Int(s.overlapSeconds / s.speechSeconds * 100))% overlap; the quieter voice's words are lost there")
            }
            if s.segments >= 3, Double(s.emptyDrops) / Double(s.segments) > 0.3 {
                warn("\(source.rawValue): \(s.emptyDrops)/\(s.segments) segments gave no text (noise, music or Whisper inventions)")
            }
        }
        if maxLag > Self.lagSeconds { warn("transcript fell \(f(maxLag)) s behind the audio (max queue \(maxQueue))") }
        if transcriptionFailures > 0 { warn("\(transcriptionFailures) segments failed to transcribe") }
        if capturesSystem {
            if systemAudioFailures > 0 {
                warn("system audio stopped \(systemAudioFailures)×: \(lastSystemAudioError ?? "?")")
            }
            if (sources[.system]?.segments ?? 0) == 0 {
                warn("no speech heard from system audio (no call running, or screen recording permission missing)")
            }
        }
        for source in [MeetingSource.mic, .system] {
            let count = speakers.filter { $0.source == source }.count
            if count >= Self.manyVoices {
                warn("\(source.rawValue): \(count) voices; if fewer people spoke, one was split (merge by hand)")
            }
        }
        if undecidedSlots > 0 {
            warn("\(undecidedSlots) voices never had 3 s alone; their lines keep a temporary name")
        }
        let micSpeech = sources[.mic]?.speechSeconds ?? 0
        if micSpeech > 20, !speakers.contains(where: \.isMe) {
            warn(hasOwnProfile
                 ? "own voice never matched on the mic (best own score \(bestOwnScore.map { String(format: "%.2f", $0) } ?? "-"), gate \(MeetingSpeakerRegistry.ownThreshold))"
                 : "no own-voice profile: \"Ben\" only by renaming")
        }
        return out
    }
}
