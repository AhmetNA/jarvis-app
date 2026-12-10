import AVFoundation
import Observation

/// One source's path from capture to segments: counts samples, cuts utterances, stamps them
/// with wall-clock time. Runs on the capture's own queue; pausing drops audio and restarts
/// the clock on resume.
private final class MeetingSourcePipeline: @unchecked Sendable {
    let source: MeetingSource
    private let lock = NSLock()
    private var segmenter = MeetingSegmenter()
    private var origin: Date?
    private var paused = false
    private let onSegment: @Sendable (MeetingSource, Date, MeetingSegment) -> Void
    private let onAudio: @Sendable ([Float], MeetingSource) -> Void

    init(source: MeetingSource,
         onSegment: @escaping @Sendable (MeetingSource, Date, MeetingSegment) -> Void,
         onAudio: @escaping @Sendable ([Float], MeetingSource) -> Void) {
        self.source = source
        self.onSegment = onSegment
        self.onAudio = onAudio
    }

    func ingest(_ samples: [Float]) {
        lock.lock()
        guard !paused, !samples.isEmpty else { lock.unlock(); return }
        if origin == nil {
            origin = Date().addingTimeInterval(-Double(samples.count) / Double(MeetingSegmenter.sampleRate))
        }
        let origin = self.origin!
        let segments = segmenter.ingest(samples)
        lock.unlock()
        onAudio(samples, source)
        for segment in segments { onSegment(source, origin, segment) }
    }

    func setPaused(_ value: Bool) {
        lock.lock()
        paused = value
        let last = segmenter.flush()
        let origin = self.origin
        segmenter = MeetingSegmenter()
        self.origin = nil
        lock.unlock()
        if let last, let origin { onSegment(source, origin, last) }
    }
}

private struct MeetingWork: Sendable {
    let source: MeetingSource
    let start: Date
    let segment: MeetingSegment
}

@Observable
@MainActor
final class MeetingSession {
    enum State: Equatable {
        case starting, running, paused, finishing, finished
    }

    private(set) var state: State = .starting
    let startedAt: Date
    private(set) var endedAt: Date?
    private(set) var lines: [MeetingLine] = []
    private(set) var speakers: [MeetingSpeaker] = []
    /// Segments heard but not yet written.
    private(set) var pendingCount = 0
    private(set) var status: String?
    private(set) var systemAudioProblem: String?
    private(set) var summary: String?
    private(set) var notes: [MeetingNote] = []
    /// The note "Nota ekle" writes into: the one last added or edited.
    private(set) var lastNoteID: UUID?
    /// Summary to-dos already sent to Reminders.
    private(set) var addedTodos: Set<String> = []
    /// First audio and paused stretches, to find a line's place in the audio file.
    private(set) var audioStartedAt: Date?
    private(set) var pauses: [DateInterval] = []
    @ObservationIgnored private var pauseBegan: Date?
    let folderURL: URL
    let transcriptURL: URL
    let audioURL: URL?
    let capturesSystem: Bool
    let summaryMode: MeetingSummaryMode
    var title: String

    private var registry: MeetingSpeakerRegistry
    private let transcriber: WhisperTranscriptionService?
    private let speakerModel: TargetSpeakerModelProvider?
    private let language: String
    private let micDeviceID: AudioDeviceID
    @ObservationIgnored private var mic: MeetingMicCapture?
    @ObservationIgnored private var system: SystemAudioCapture?
    @ObservationIgnored private var micPipeline: MeetingSourcePipeline?
    @ObservationIgnored private var systemPipeline: MeetingSourcePipeline?
    @ObservationIgnored private var audio: MeetingAudioRecorder?
    @ObservationIgnored private var work: AsyncStream<MeetingWork>.Continuation?
    @ObservationIgnored private var consumer: Task<Void, Never>?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var speakerModelReady = false
    var onEnded: (() -> Void)?

    var isActive: Bool { state == .starting || state == .running || state == .paused }

    init(transcriber: WhisperTranscriptionService, speakerModel: TargetSpeakerModelProvider, language: String,
         micDeviceID: AudioDeviceID, ownProfile: [[Float]]) throws {
        startedAt = Date()
        self.transcriber = transcriber
        self.speakerModel = speakerModel
        self.language = language
        self.micDeviceID = micDeviceID
        capturesSystem = MeetingSettings.captureSystemAudio
        summaryMode = MeetingSettings.summaryMode
        registry = MeetingSpeakerRegistry(ownProfile: ownProfile, library: MeetingVoiceLibrary.shared.load())

        let stamp = MeetingMarkdown.formatter("yyyy-MM-dd HH.mm").string(from: startedAt)
        title = "Toplantı " + MeetingMarkdown.formatter("d MMMM yyyy, HH:mm").string(from: startedAt)
        var folder = MeetingSettings.folder.appendingPathComponent("Toplantı \(stamp)", isDirectory: true)
        var suffix = 2
        while FileManager.default.fileExists(atPath: folder.path) {
            folder = MeetingSettings.folder.appendingPathComponent("Toplantı \(stamp) (\(suffix))", isDirectory: true)
            suffix += 1
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folderURL = folder
        transcriptURL = folder.appendingPathComponent("Toplantı.md")
        audioURL = MeetingSettings.saveAudio ? folder.appendingPathComponent("Ses.m4a") : nil
    }

    /// A finished meeting opened from its folder: notes, names and lines can still be edited.
    init(record: MeetingRecord, folder: URL) {
        startedAt = record.startedAt
        endedAt = record.endedAt
        title = record.title
        lines = record.lines
        notes = record.notes
        summary = record.summary
        addedTodos = Set(record.addedTodos)
        audioStartedAt = record.audioStartedAt
        pauses = record.pauses
        let restored = record.speakers.map { saved in
            var speaker = MeetingSpeaker(id: saved.id, name: saved.name, isMe: saved.isMe, source: saved.source)
            speaker.nickname = saved.nickname
            return speaker
        }
        registry = MeetingSpeakerRegistry(restoring: restored)
        speakers = restored
        folderURL = folder
        transcriptURL = folder.appendingPathComponent("Toplantı.md")
        let audio = folder.appendingPathComponent("Ses.m4a")
        audioURL = FileManager.default.fileExists(atPath: audio.path) ? audio : nil
        capturesSystem = false
        summaryMode = .off
        transcriber = nil
        speakerModel = nil
        language = ""
        micDeviceID = 0
        state = .finished
    }

    // MARK: - Lifecycle

    func start() async throws {
        if let audioURL {
            audio = try MeetingAudioRecorder(url: audioURL, mixesSystem: capturesSystem)
        }
        let (stream, continuation) = AsyncStream<MeetingWork>.makeStream()
        work = continuation
        let onSegment: @Sendable (MeetingSource, Date, MeetingSegment) -> Void = { [weak self] source, origin, segment in
            let start = origin.addingTimeInterval(Double(segment.startSample) / Double(MeetingSegmenter.sampleRate))
            continuation.yield(MeetingWork(source: source, start: start, segment: segment))
            Task { @MainActor in self?.pendingCount += 1 }
        }
        let audio = self.audio
        let onAudio: @Sendable ([Float], MeetingSource) -> Void = { samples, source in audio?.add(samples, from: source) }

        let micPipeline = MeetingSourcePipeline(source: .mic, onSegment: onSegment, onAudio: onAudio)
        self.micPipeline = micPipeline
        let mic = try MeetingMicCapture(deviceID: micDeviceID) { micPipeline.ingest($0) }
        try mic.start()
        self.mic = mic
        audioStartedAt = Date()

        if capturesSystem {
            let systemPipeline = MeetingSourcePipeline(source: .system, onSegment: onSegment, onAudio: onAudio)
            self.systemPipeline = systemPipeline
            await startSystemAudio(systemPipeline)
        }

        activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .userInitiated], reason: "Toplantı kaydı"
        )
        consumer = Task { [weak self] in
            for await item in stream {
                await self?.handle(item)
            }
        }
        state = .running
        if let event = CalendarController.currentEventTitle() { title = event }
        save()
        owLog("[Meeting] Started: system audio=\(capturesSystem) audio file=\(audioURL != nil) summary=\(summaryMode.rawValue) folder=\(folderURL.path)")
    }

    private func startSystemAudio(_ pipeline: MeetingSourcePipeline) async {
        let capture = SystemAudioCapture()
        capture.onSamples = { pipeline.ingest($0) }
        capture.onError = { [weak self] message in
            Task { @MainActor [weak self] in self?.systemAudioFailed(message) }
        }
        do {
            try await capture.start()
            system = capture
            systemAudioProblem = nil
        } catch {
            systemAudioFailed(error.localizedDescription)
        }
    }

    /// ScreenCaptureKit can stop when the screen locks or sleeps: the meeting goes on and the
    /// capture is restarted a little later.
    private func systemAudioFailed(_ message: String) {
        owLog("[Meeting] System audio stopped: \(message)")
        systemAudioProblem = "Bilgisayar sesi kesildi, yeniden deneniyor: \(message)"
        let old = system
        system = nil
        Task { [weak self] in
            _ = await old?.stop(tail: 0)
            try? await Task.sleep(for: .seconds(3))
            guard let self, self.isActive, self.system == nil, let pipeline = self.systemPipeline else { return }
            await self.startSystemAudio(pipeline)
        }
    }

    func pause() {
        guard state == .running else { return }
        state = .paused
        pauseBegan = Date()
        micPipeline?.setPaused(true)
        systemPipeline?.setPaused(true)
        audio?.flush()
        save()
    }

    func resume() {
        guard state == .paused else { return }
        micPipeline?.setPaused(false)
        systemPipeline?.setPaused(false)
        closePause()
        state = .running
    }

    private func closePause() {
        if let began = pauseBegan { pauses.append(DateInterval(start: began, end: Date())) }
        pauseBegan = nil
    }

    /// Stops listening, writes what is still queued, saves, then adds the summary if chosen.
    func stop() async {
        guard isActive else { return }
        closePause()
        state = .finishing
        status = "Son konuşmalar yazılıyor…"
        mic?.stop()
        mic = nil
        _ = await system?.stop(tail: 0)
        system = nil
        // Flushes the segments in progress into the queue.
        micPipeline?.setPaused(true)
        systemPipeline?.setPaused(true)
        work?.finish()
        await consumer?.value
        consumer = nil
        audio?.close()
        audio = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        endedAt = Date()
        rememberNamedVoices()
        save()
        onEnded?()
        owLog("[Meeting] Ended: \(lines.count) lines, \(speakers.count) speakers")

        if summaryMode != .off, !lines.isEmpty {
            status = "Özet yazılıyor…"
            do {
                let text = MeetingMarkdown.plainText(lines: lines, speakers: speakers)
                summary = try await MeetingSummarizer.summarize(transcript: text, notes: notes.map(\.text), mode: summaryMode)
                status = nil
                save()
            } catch {
                owLog("[Meeting] Summary failed: \(error)")
                status = "Özet yazılamadı: \(error.localizedDescription)"
            }
        } else {
            status = nil
        }
        state = .finished
    }

    // MARK: - Speakers

    func rename(_ id: Int, to name: String) {
        registry.rename(id, to: name)
        speakers = registry.speakers
        save()
    }

    func merge(_ sourceID: Int, into targetID: Int) {
        registry.merge(sourceID, into: targetID)
        for index in lines.indices where lines[index].speakerID == sourceID {
            lines[index].speakerID = targetID
        }
        speakers = registry.speakers
        save()
    }

    func speaker(_ id: Int) -> MeetingSpeaker? { speakers.first { $0.id == id } }

    /// Named speakers are remembered for later meetings ("Ben" is the own-voice profile already).
    private func rememberNamedVoices() {
        for speaker in registry.speakers where !speaker.isMe {
            guard let name = speaker.name, let centroid = speaker.centroid,
                  speaker.seconds >= MeetingSpeakerRegistry.minimumEmbeddingSeconds else { continue }
            let id = MeetingVoiceLibrary.shared.remember(name: name, centroid: centroid, seconds: speaker.seconds,
                                                         voiceID: speaker.voiceID)
            registry.setVoiceID(id, for: speaker.id)
        }
        speakers = registry.speakers
    }

    // MARK: - Notes

    @discardableResult
    func addNote() -> UUID {
        let note = MeetingNote(id: UUID(), text: "", spans: [])
        notes.append(note)
        lastNoteID = note.id
        return note.id
    }

    /// Appends a transcript line as a quote to the last note (or a new one); returns that note.
    @discardableResult
    func quoteIntoNote(_ lineIDs: [UUID]) -> UUID? {
        let quoted = lines.filter { lineIDs.contains($0.id) }
        guard let line = quoted.first else { return nil }
        let target = lastNoteID.flatMap { id in notes.contains { $0.id == id } ? id : nil } ?? addNote()
        let who = speaker(line.speakerID)?.displayName ?? "Konuşmacı \(line.speakerID)"
        let said = quoted.map(\.text).joined(separator: " ")
        let quote = "«\(said)» (\(who), \(MeetingMarkdown.formatter("HH:mm").string(from: line.start)))"
        let old = notes.first { $0.id == target }?.text ?? ""
        editNote(target, text: old.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? quote + "\n" : old + (old.hasSuffix("\n") ? "" : "\n") + quote + "\n")
        return target
    }

    func deleteNote(_ id: UUID) {
        notes.removeAll { $0.id == id }
        save()
    }

    /// Typing extends the note's last span, or opens a new one after a pause; also after the meeting ends.
    func editNote(_ id: UUID, text: String) {
        guard let index = notes.firstIndex(where: { $0.id == id }), notes[index].text != text else { return }
        notes[index].text = text
        lastNoteID = id
        let now = Date()
        if let last = notes[index].spans.last, now.timeIntervalSince(last.end) <= MeetingNote.spanGap {
            notes[index].spans[notes[index].spans.count - 1] = DateInterval(start: last.start, end: now)
        } else {
            notes[index].spans.append(DateInterval(start: now, end: now))
        }
        save()
    }

    // MARK: - Lines, audio, to-dos

    /// A corrected paragraph: its text goes into the first line, which then spans them all.
    func editLines(_ ids: [UUID], text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let group = lines.filter { ids.contains($0.id) }
        guard !trimmed.isEmpty, let first = group.first, group.map(\.text).joined(separator: " ") != trimmed,
              let index = lines.firstIndex(where: { $0.id == first.id }) else { return }
        let end = group.map(\.end).max() ?? first.end
        lines[index] = MeetingLine(id: first.id, start: first.start, end: end, source: first.source,
                                   speakerID: first.speakerID, text: trimmed)
        let merged = Set(group.dropFirst().map(\.id))
        lines.removeAll { merged.contains($0.id) }
        save()
    }

    /// Where a line starts in Ses.m4a: paused time isn't in the file.
    func audioOffset(of line: MeetingLine) -> TimeInterval? {
        guard let audioStartedAt else { return nil }
        let paused = pauses.filter { $0.end <= line.start }.reduce(0) { $0 + $1.duration }
        return max(0, line.start.timeIntervalSince(audioStartedAt) - paused - 0.3)
    }

    var todos: [String] { summary.map(MeetingSummarizer.todos(in:)) ?? [] }

    func addTodoToReminders(_ todo: String) async -> Bool {
        guard !addedTodos.contains(todo) else { return true }
        guard await ReminderManager.shared.addUndatedAppleReminder(todo) else { return false }
        addedTodos.insert(todo)
        save()
        return true
    }

    // MARK: - Processing

    private func handle(_ item: MeetingWork) async {
        defer { pendingCount = max(0, pendingCount - 1) }
        guard let transcriber, let speakerModel else { return }
        let samples = item.segment.samples
        var embedding: [Float]?
        if item.segment.seconds >= MeetingSpeakerRegistry.minimumEmbeddingSeconds {
            do {
                if !speakerModelReady {
                    try await speakerModel.prepare(progressHandler: nil)
                    speakerModelReady = true
                }
                embedding = try await speakerModel.embedding(for: samples)
            } catch {
                owLog("[Meeting] Speaker embedding failed: \(error)")
            }
        }
        let raw: String
        do {
            raw = try await transcriber.transcribe(audioData: samples, language: language, overlapSampleCount: 0)
        } catch {
            owLog("[Meeting] Transcription failed: \(error)")
            return
        }
        let text = Self.cleaned(raw)
        guard !text.isEmpty else { return }

        let speakerID = registry.assign(embedding: embedding, seconds: item.segment.seconds, source: item.source)
        let isMe = registry.speaker(speakerID)?.isMe == true
        let end = item.start.addingTimeInterval(item.segment.seconds)
        let near: (MeetingLine) -> Bool = { abs($0.start.timeIntervalSince(item.start)) <= MeetingEchoMatch.windowSeconds }
        if item.source == .mic, !isMe,
           lines.contains(where: { $0.source == .system && near($0) && MeetingEchoMatch.isEcho($0.text, text) }) {
            owLog("[Meeting] Mic line dropped as echo of the call")
            speakers = registry.speakers
            return
        }
        if item.source == .system {
            lines.removeAll { line in
                line.source == .mic && near(line) && registry.speaker(line.speakerID)?.isMe != true
                    && MeetingEchoMatch.isEcho(line.text, text)
            }
        }
        let line = MeetingLine(id: UUID(), start: item.start, end: end, source: item.source, speakerID: speakerID, text: text)
        let index = lines.lastIndex { $0.start <= line.start }.map { $0 + 1 } ?? 0
        lines.insert(line, at: index)
        speakers = registry.speakers
        save()
    }

    /// Whisper's usual inventions on noise or silence, and the forbidden artifacts.
    nonisolated static func cleaned(_ raw: String) -> String {
        let text = collapsedSyllableLoops(TranscriptSanitizer.removeForbiddenArtifacts(from: raw))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased(with: Locale(identifier: "tr_TR"))
        let inventions = ["altyazı m.k", "altyazı: m.k", "izlediğiniz için teşekkür", "abone olmayı unutmayın",
                          "thanks for watching", "thank you for watching", "subtitles by"]
        if inventions.contains(where: { lower.contains($0) }) { return "" }
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return "" }
        return text
    }

    /// Whisper sometimes loops inside a single word ("Selamünaleykümününününün…", "Nönönönö…",
    /// compression ratio 26–58 on both decode passes, 10 Dec 2026). The word-level loop collapse
    /// can't see that; this keeps one copy of a 1–4 letter unit repeated five or more times.
    nonisolated static func collapsedSyllableLoops(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return syllableLoop.stringByReplacingMatches(in: text, range: range, withTemplate: "$1")
    }

    // NSRegularExpression is safe to share across threads.
    private nonisolated(unsafe) static let syllableLoop = try! NSRegularExpression(
        pattern: #"(\p{L}{1,4}?)\1{4,}"#, options: [.caseInsensitive]
    )

    // MARK: - Saving

    /// Whole file, atomically, after every change: renames rewrite earlier lines, and a crash
    /// loses at most the line being written.
    func save() {
        let markdown = MeetingMarkdown.render(title: title, startedAt: startedAt, endedAt: endedAt,
                                              lines: lines, speakers: speakers, summary: summary, notes: notes)
        let record = MeetingRecord(
            title: title, startedAt: startedAt, endedAt: endedAt, audioStartedAt: audioStartedAt, pauses: pauses,
            lines: lines,
            speakers: speakers.map { .init(id: $0.id, name: $0.name, nickname: $0.nickname, isMe: $0.isMe, source: $0.source) },
            notes: notes, summary: summary, addedTodos: addedTodos.sorted()
        )
        do {
            try markdown.write(to: transcriptURL, atomically: true, encoding: .utf8)
            try JSONEncoder().encode(record).write(to: folderURL.appendingPathComponent(MeetingRecord.fileName), options: .atomic)
        } catch {
            owLog("[Meeting] Save failed: \(error)")
            status = "Kaydedilemedi: \(error.localizedDescription)"
        }
    }
}
