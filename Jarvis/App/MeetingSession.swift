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
    /// Samples given to the speaker stream so far, and that count when the segmenter started,
    /// so a segment's position in the stream is known across pauses.
    private var streamSamples = 0
    private var segmenterBase = 0
    private let speakerStream: MeetingSpeakerStream?
    private let onSegment: @Sendable (MeetingSource, Date, Double, MeetingSegment) -> Void
    private let onAudio: @Sendable ([Float], MeetingSource) -> Void

    init(source: MeetingSource, speakerStream: MeetingSpeakerStream?,
         onSegment: @escaping @Sendable (MeetingSource, Date, Double, MeetingSegment) -> Void,
         onAudio: @escaping @Sendable ([Float], MeetingSource) -> Void) {
        self.source = source
        self.speakerStream = speakerStream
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
        let base = segmenterBase
        let segments = segmenter.ingest(samples)
        // Fed under the lock so the stream gets chunks in capture order.
        speakerStream?.feed(samples)
        streamSamples += samples.count
        lock.unlock()
        onAudio(samples, source)
        for segment in segments { onSegment(source, origin, Self.streamSeconds(base + segment.startSample), segment) }
    }

    private static func streamSeconds(_ sample: Int) -> Double {
        Double(sample) / Double(MeetingSegmenter.sampleRate)
    }

    func setPaused(_ value: Bool) {
        lock.lock()
        paused = value
        let last = segmenter.flush()
        let origin = self.origin
        let base = segmenterBase
        segmenter = MeetingSegmenter()
        segmenterBase = streamSamples
        self.origin = nil
        lock.unlock()
        if let last, let origin { onSegment(source, origin, Self.streamSeconds(base + last.startSample), last) }
    }
}

/// When Mac sound was last loud enough to be speech, fed from the capture queue.
private final class HeardClock: @unchecked Sendable {
    private let lock = NSLock()
    private var last = ProcessInfo.processInfo.systemUptime

    func reset() { lock.withLock { last = ProcessInfo.processInfo.systemUptime } }

    func note(_ samples: [Float]) {
        guard samples.contains(where: { abs($0) > 0.01 }) else { return }
        reset()
    }

    var quietSeconds: TimeInterval { ProcessInfo.processInfo.systemUptime - lock.withLock { last } }
}

/// When the mic last delivered a buffer, stamped by the capture callback. A mic that is merely
/// quiet keeps delivering; only a dead or removed device stops, so the user being silent while
/// others talk never counts.
private final class MicPulse: @unchecked Sendable {
    private let lock = NSLock()
    private var last = ProcessInfo.processInfo.systemUptime

    func beat() { lock.withLock { last = ProcessInfo.processInfo.systemUptime } }

    var silentSeconds: TimeInterval { ProcessInfo.processInfo.systemUptime - lock.withLock { last } }
}

private struct MeetingWork: Sendable {
    let source: MeetingSource
    let start: Date
    /// Where the segment starts in its source's speaker stream, in seconds.
    let streamStart: Double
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
    /// The mic stopped sending audio, or the meeting moved to another one.
    private(set) var micProblem: String?
    /// The mic delivered nothing for this long: the device is dead, not just quiet.
    static let deadMicSeconds: TimeInterval = 10
    @ObservationIgnored private let micPulse = MicPulse()
    @ObservationIgnored private var micDead = false
    /// The mic went dead while still listed: AppState moves the meeting to another mic if it can.
    @ObservationIgnored var onMicDead: (() -> Void)?
    private(set) var summary: String?
    /// "12/66" while the local model is correcting words after the meeting.
    private(set) var correcting: String?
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
    /// What the meeting hears besides the mic; changeable while it runs.
    private(set) var systemAudio: MeetingSystemAudio
    /// Mac sound was heard at some point (diagnostics).
    @ObservationIgnored private var capturedSystem = false
    /// A call app holds the mic but none of its sound arrives: its app may be missing from
    /// the list, so the window offers to hear the whole Mac.
    private(set) var systemAudioSilent = false
    static let silentCallSeconds: TimeInterval = 40
    @ObservationIgnored private let systemHeard = HeardClock()
    @ObservationIgnored private var silenceWatch: Task<Void, Never>?
    var title: String

    private var registry: MeetingSpeakerRegistry
    private let transcriber: WhisperTranscriptionService?
    private let speakerModel: TargetSpeakerModelProvider?
    @ObservationIgnored private var speakerStreams: [MeetingSource: MeetingSpeakerStream] = [:]
    @ObservationIgnored private var slots = MeetingSlotSpeakers()
    @ObservationIgnored private var diagnostics = MeetingDiagnostics()
    private let language: String
    private(set) var micDeviceID: AudioDeviceID
    private(set) var micName: String
    @ObservationIgnored private var mic: MeetingMicCapture?
    @ObservationIgnored private var system: SystemAudioCapture?
    @ObservationIgnored private var micPipeline: MeetingSourcePipeline?
    @ObservationIgnored private var systemPipeline: MeetingSourcePipeline?
    @ObservationIgnored private var audio: MeetingAudioRecorder?
    @ObservationIgnored private var work: AsyncStream<MeetingWork>.Continuation?
    @ObservationIgnored private var consumer: Task<Void, Never>?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var speakerModelReady = false
    /// ses-benzerleri.txt (lines for every app) and sozluk.txt names with a spoken form, read
    /// once when the meeting starts: "Grupes" → GruuPass as each line is written.
    @ObservationIgnored private var soundAlikes: [SoundAlikeCorrector.Entry] = []
    @ObservationIgnored private var spokenTerms: [SoundAlikeCorrector.Entry] = []
    /// Live word correction: one line at a time, in the order they were written. Lines it has
    /// looked at are skipped by the pass at the end.
    @ObservationIgnored private var liveCorrection: Task<Void, Never>?
    @ObservationIgnored private var liveChecked: Set<UUID> = []
    @ObservationIgnored private var liveCorrected = 0
    @ObservationIgnored private var glossaryTerms: [String] = []
    var onEnded: (() -> Void)?

    var isActive: Bool { state == .starting || state == .running || state == .paused }

    init(transcriber: WhisperTranscriptionService, speakerModel: TargetSpeakerModelProvider,
         language: String,
         micDeviceID: AudioDeviceID, micName: String, ownProfile: [[Float]]) throws {
        startedAt = Date()
        self.transcriber = transcriber
        self.speakerModel = speakerModel
        self.language = language
        self.micDeviceID = micDeviceID
        self.micName = micName
        systemAudio = MeetingSettings.systemAudio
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
        systemAudio = .off
        transcriber = nil
        speakerModel = nil
        language = ""
        micDeviceID = 0
        micName = ""
        state = .finished
    }

    // MARK: - Lifecycle

    func start() async throws {
        soundAlikes = SoundAlikeCorrector.loadEntries().filter { $0.app == nil }
        spokenTerms = GlossaryStore.spokenEntries()
        glossaryTerms = GlossaryStore.terms() ?? []
        if let audioURL {
            // Always mixes: Mac sound can be turned on during the meeting.
            audio = try MeetingAudioRecorder(
                url: audioURL,
                channelsURL: folderURL.appendingPathComponent(MeetingAudioRecorder.channelsFileName),
                mixesSystem: true
            )
        }
        let (stream, continuation) = AsyncStream<MeetingWork>.makeStream()
        work = continuation
        await makeSpeakerStreams()
        let micPipeline = makePipeline(.mic)
        self.micPipeline = micPipeline
        mic = try await openMic(micDeviceID, pipeline: micPipeline)
        audioStartedAt = Date()

        if systemAudio != .off {
            await turnOnSystemAudio()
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
        watchSilentCall()
        if let event = CalendarController.currentEventTitle() { title = event }
        save()
        owLog("[Meeting] Started: system audio=\(systemAudio.rawValue) audio file=\(audioURL != nil) folder=\(folderURL.path)")
    }

    /// Opens and starts `deviceID` for the mic pipeline. A call app starting at the same moment
    /// (e.g. buds switching to call mode) makes Core Audio rebuild its devices; for a moment the
    /// mic reports no format. Retry briefly.
    private func openMic(_ deviceID: AudioDeviceID, pipeline: MeetingSourcePipeline) async throws -> MeetingMicCapture {
        let pulse = micPulse
        var attempt = 0
        while true {
            do {
                let made = try MeetingMicCapture(deviceID: deviceID) { samples in
                    pulse.beat()
                    pipeline.ingest(samples)
                }
                if attempt > 0 { owLog("[Meeting] Mic ready after \(attempt) retries") }
                pulse.beat()
                try made.start()
                return made
            } catch HALInputCaptureError.noUsableFormat where attempt < 10 {
                attempt += 1
                try await Task.sleep(for: .milliseconds(300))
            } catch HALInputCaptureError.noUsableFormat {
                owLog("[Meeting] Mic \(deviceID) reported no usable format after \(attempt) retries")
                throw MeetingStartError.micNotReady
            }
        }
    }

    /// The meeting's mic was removed or went dead: go on with `deviceID`. The only time a
    /// meeting changes mic; the lines from here are timed from the new mic's first audio.
    func switchMic(to deviceID: AudioDeviceID, name: String, ownProfile: [[Float]]) async {
        guard isActive, deviceID != micDeviceID, let micPipeline else { return }
        let lost = micName
        mic?.stop()
        mic = nil
        // Flushes what the old mic had and restarts the clock, so a gap can't shift later lines.
        micPipeline.setPaused(true)
        if state != .paused { micPipeline.setPaused(false) }
        registry.setOwnProfile(ownProfile)
        micDeviceID = deviceID
        micName = name
        do {
            mic = try await openMic(deviceID, pipeline: micPipeline)
            micDead = false
            owLog("[Meeting] Mic switched: \(lost) → \(name)")
            showMicNotice("\(lost) koptu, \(name) ile devam ediliyor.")
        } catch {
            owLog("[Meeting] Mic switch to \(name) failed: \(error)")
            micProblem = "Mikrofon açılamadı: \(name)"
        }
    }

    /// The mic is gone and there is nothing to move to.
    func micLost() {
        guard isActive else { return }
        owLog("[Meeting] Mic \(micName) lost, no other mic")
        micProblem = "Mikrofon koptu: \(micName). Senin sesin yazılmıyor."
    }

    private func showMicNotice(_ text: String) {
        micProblem = text
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, self.micProblem == text else { return }
            self.micProblem = nil
        }
    }

    /// Every 5 s check: has the mic stopped delivering audio altogether?
    private func checkMicPulse() {
        guard state == .running, mic != nil else { return }
        let silent = micPulse.silentSeconds
        if silent >= Self.deadMicSeconds, !micDead {
            micDead = true
            owLog("[Meeting] Mic \(micName) sent no audio for \(Int(silent)) s")
            micProblem = "Mikrofondan ses gelmiyor: \(micName)"
            onMicDead?()
        } else if silent < Self.deadMicSeconds, micDead {
            micDead = false
            owLog("[Meeting] Mic \(micName) is sending audio again")
            micProblem = nil
        }
    }

    private func makePipeline(_ source: MeetingSource) -> MeetingSourcePipeline {
        let continuation = work
        let onSegment: @Sendable (MeetingSource, Date, Double, MeetingSegment) -> Void = { [weak self] source, origin, streamStart, segment in
            let start = origin.addingTimeInterval(Double(segment.startSample) / Double(MeetingSegmenter.sampleRate))
            continuation?.yield(MeetingWork(source: source, start: start, streamStart: streamStart, segment: segment))
            Task { @MainActor in self?.pendingCount += 1 }
        }
        let audio = self.audio
        return MeetingSourcePipeline(source: source, speakerStream: speakerStreams[source], onSegment: onSegment,
                                     onAudio: { samples, source in audio?.add(samples, from: source) })
    }

    /// Every 5 s while the meeting runs: is a call on (an app holds the mic) with no sound from it?
    private func watchSilentCall() {
        silenceWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, self.isActive else { return }
                self.checkMicPulse()
                let narrowed = self.systemAudio == .callApps || self.systemAudio == .callAppsAndBrowsers
                guard narrowed, self.state == .running, self.system != nil,
                      self.systemHeard.quietSeconds >= Self.silentCallSeconds else {
                    self.systemAudioSilent = false
                    continue
                }
                let calls = await Task.detached {
                    MeetingDetector.callAppNames(MeetingDetector.micUsers(), ownPID: ProcessInfo.processInfo.processIdentifier)
                }.value
                if !calls.isEmpty, !self.systemAudioSilent {
                    owLog("[Meeting] No sound from call apps for \(Int(Self.silentCallSeconds)) s while \(calls.sorted().joined(separator: ", ")) holds the mic")
                }
                self.systemAudioSilent = !calls.isEmpty
            }
        }
    }

    /// The silent-call warning's button: the whole Mac from now on, this meeting and the next.
    func listenToAllMacSound() {
        UserDefaults.standard.set(MeetingSystemAudio.all.rawValue, forKey: MeetingSettings.systemAudioKey)
        setSystemAudio(.all)
    }

    /// Ayarlar in the meeting window: Mac sound is turned on, off or narrowed at once.
    func setSystemAudio(_ mode: MeetingSystemAudio) {
        guard isActive, mode != systemAudio else { return }
        let old = systemAudio
        systemAudio = mode
        systemAudioSilent = false
        systemHeard.reset()
        owLog("[Meeting] System audio: \(old.rawValue) → \(mode.rawValue)")
        Task {
            if mode == .off {
                systemAudioProblem = nil
                let capture = system
                system = nil
                // Flushes the sentence in progress.
                systemPipeline?.setPaused(true)
                _ = await capture?.stop(tail: 0)
            } else if let system {
                await system.setIncludedBundleIDs(mode.bundleIDs)
            } else {
                await turnOnSystemAudio()
            }
        }
    }

    private func turnOnSystemAudio() async {
        if speakerStreams[.system] == nil, speakerStreams[.mic] != nil,
           let made = await MeetingSpeakerStream.make(count: 1) {
            speakerStreams[.system] = made[0]
        }
        let pipeline: MeetingSourcePipeline
        if let systemPipeline {
            pipeline = systemPipeline
            if state != .paused { pipeline.setPaused(false) }
        } else {
            pipeline = makePipeline(.system)
            systemPipeline = pipeline
            if state == .paused { pipeline.setPaused(true) }
        }
        capturedSystem = true
        await startSystemAudio(pipeline)
    }

    private func startSystemAudio(_ pipeline: MeetingSourcePipeline) async {
        let capture = SystemAudioCapture(includedBundleIDs: systemAudio.bundleIDs)
        let heard = systemHeard
        heard.reset()
        capture.onSamples = { samples in
            heard.note(samples)
            pipeline.ingest(samples)
        }
        capture.onError = { [weak self] message in
            Task { @MainActor [weak self] in self?.systemAudioFailed(message) }
        }
        do {
            try await capture.start()
            // Turned off while it was starting.
            guard systemAudio != .off, isActive else {
                _ = await capture.stop(tail: 0)
                return
            }
            system = capture
            // The audio file lines Mac sound up with the mic from here.
            audio?.alignSystem()
            systemAudioProblem = nil
        } catch {
            systemAudioFailed(error.localizedDescription)
        }
    }

    /// ScreenCaptureKit can stop when the screen locks or sleeps: the meeting goes on and the
    /// capture is restarted a little later.
    private func systemAudioFailed(_ message: String) {
        diagnostics.systemAudioFailures += 1
        // It retries every 3 s; a refused permission would otherwise log forever.
        if diagnostics.systemAudioFailures == 1 || message != diagnostics.lastSystemAudioError
            || diagnostics.systemAudioFailures % 20 == 0 {
            owLog("[Meeting] System audio stopped (\(diagnostics.systemAudioFailures)×): \(message)")
        }
        diagnostics.lastSystemAudioError = message
        systemAudioProblem = "Bilgisayar sesi kesildi, yeniden deneniyor: \(message)"
        let old = system
        system = nil
        Task { [weak self] in
            _ = await old?.stop(tail: 0)
            try? await Task.sleep(for: .seconds(3))
            guard let self, self.isActive, self.systemAudio != .off, self.system == nil, let pipeline = self.systemPipeline else { return }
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
        systemHeard.reset()
        micPulse.beat()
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
        silenceWatch?.cancel()
        silenceWatch = nil
        systemAudioSilent = false
        micProblem = nil
        state = .finishing
        status = "Son konuşmalar yazılıyor…"
        mic?.stop()
        mic = nil
        _ = await system?.stop(tail: 0)
        system = nil
        // Flushes the segments in progress into the queue.
        micPipeline?.setPaused(true)
        systemPipeline?.setPaused(true)
        for stream in speakerStreams.values { stream.finish() }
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
        logDiagnostics()

        if MeetingSettings.correctWords, !lines.isEmpty {
            await correctWords()
        }

        let summaryMode = MeetingSettings.summaryMode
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

    /// The local model fixes misheard words; the old text stays on screen until a line's fix
    /// arrives. A line the user edited meanwhile is left alone.
    private func correctWords() async {
        status = nil
        await liveCorrection?.value
        liveCorrection = nil
        let sent = lines.map { MeetingCorrector.Line(id: $0.id, text: $0.text) }
        let original = Dictionary(uniqueKeysWithValues: sent.map { ($0.id, $0.text) })
        let names = speakers.compactMap { $0.isMe ? nil : $0.name }
        let changed = await MeetingCorrector.correct(sent, names: names, skipping: liveChecked, onProgress: { [weak self] done, total in
            self?.correcting = total == 0 || done >= total ? nil : "\(done)/\(total)"
        }) { [weak self] id, text in
            guard let self, let index = self.lines.firstIndex(where: { $0.id == id }),
                  self.lines[index].text == original[id] else { return }
            self.lines[index].text = text
        }
        correcting = nil
        owLog("[Meeting] Word correction: \(liveCorrected) lines live, \(changed) at the end")
        if changed + liveCorrected > 0 { save() }
    }

    // MARK: - Speakers

    func rename(_ id: Int, to name: String) {
        registry.rename(id, to: name)
        speakers = registry.speakers
        save()
    }

    func merge(_ sourceID: Int, into targetID: Int) {
        registry.merge(sourceID, into: targetID)
        slots.replace(sourceID, with: targetID)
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

    /// One Sortformer stream per source, sharing the diarization model. Without it (model
    /// missing or failed to load) segments are assigned whole, by their own voice embedding.
    private func makeSpeakerStreams() async {
        let withSystem = systemAudio != .off
        guard let streams = await MeetingSpeakerStream.make(count: withSystem ? 2 : 1) else {
            owLog("[Meeting] Speaker stream unavailable, segments are assigned whole")
            return
        }
        speakerStreams[.mic] = streams[0]
        if withSystem { speakerStreams[.system] = streams[1] }
    }

    private func handle(_ item: MeetingWork) async {
        defer { pendingCount = max(0, pendingCount - 1) }
        guard let transcriber, speakerModel != nil else { return }
        diagnostics.maxQueue = max(diagnostics.maxQueue, pendingCount)
        diagnostics.sources[item.source, default: .init()].segments += 1
        diagnostics.sources[item.source, default: .init()].speechSeconds += item.segment.seconds
        defer {
            let lag = Date().timeIntervalSince(item.start.addingTimeInterval(item.segment.seconds))
            diagnostics.maxLag = max(diagnostics.maxLag, lag)
        }
        var note = ""
        if let stream = speakerStreams[item.source] {
            let waited = Date()
            let frames = await stream.frames(from: item.streamStart, to: item.streamStart + item.segment.seconds)
            let covered = (frames?.last?.endTime ?? 0) / max(item.segment.seconds, 0.01)
            if covered < MeetingDiagnostics.lateCoverage {
                diagnostics.sources[item.source, default: .init()].lateSegments += 1
            }
            if let frames, !frames.isEmpty {
                await handleBySlots(item, frames: frames, transcriber: transcriber,
                                    waited: Date().timeIntervalSince(waited), covered: covered)
                return
            }
            note = frames == nil ? " (speaker stream failed)"
                : " (no speaker frames after \(Self.format(Date().timeIntervalSince(waited))) s)"
        }
        diagnostics.sources[item.source, default: .init()].wholeSegments += 1
        let samples = item.segment.samples
        let embedding = await embedding(samples, seconds: item.segment.seconds)
        let raw: String
        let asrStart = Date()
        do {
            raw = try await transcriber.transcribe(audioData: samples, language: language, overlapSampleCount: 0)
        } catch {
            diagnostics.transcriptionFailures += 1
            owLog("[Meeting] Transcription failed: \(error)")
            return
        }
        let asr = Date().timeIntervalSince(asrStart)
        diagnostics.asrSeconds += asr
        let text = Self.cleaned(raw)
        guard !text.isEmpty else {
            diagnostics.sources[item.source, default: .init()].emptyDrops += 1
            owLog("[Meeting] \(segmentTag(item)) whole\(note): asr \(Self.format(asr)) s, no text after cleanup: \(raw.prefix(60))")
            return
        }
        let speakerID = registry.assign(embedding: embedding, seconds: item.segment.seconds, source: item.source)
        addLine(source: item.source, start: item.start, end: item.start.addingTimeInterval(item.segment.seconds),
                speakerID: speakerID, text: text)
        owLog("[Meeting] \(segmentTag(item)) whole\(note): asr \(Self.format(asr)) s, queue \(pendingCount) → \(registry.speaker(speakerID)?.displayName ?? "?")")
        speakers = registry.speakers
        save()
    }

    /// "mic seg @41.2+13.0s": source, position in the speaker stream and length.
    private func segmentTag(_ item: MeetingWork) -> String {
        "\(item.source.rawValue) seg @\(Self.format(item.streamStart))+\(Self.format(item.segment.seconds))s"
    }

    private nonisolated static func format(_ value: Double) -> String { String(format: "%.1f", value) }

    private func logDiagnostics() {
        let totals = registry.speakers.compactMap { speaker -> MeetingDiagnostics.SpeakerTotal? in
            let own = lines.filter { $0.speakerID == speaker.id }
            guard !own.isEmpty else { return nil }
            return .init(name: speaker.displayName, source: speaker.source, isMe: speaker.isMe, lines: own.count,
                         seconds: own.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) })
        }
        let duration = (endedAt ?? Date()).timeIntervalSince(startedAt)
        for line in diagnostics.report(duration: duration, capturesSystem: capturedSystem,
                                       hasSpeakerStream: !speakerStreams.isEmpty,
                                       hasOwnProfile: registry.hasOwnProfile, bestOwnScore: registry.bestOwnScore,
                                       undecidedSlots: slots.undecidedCount, speakers: totals) {
            owLog(line)
        }
    }

    /// One decode with word timings; each word goes to the stream slot speaking under it, and
    /// each run of one slot's words becomes a line under that slot's speaker.
    private func handleBySlots(_ item: MeetingWork, frames: [TargetSpeakerActivityFrame],
                               transcriber: WhisperTranscriptionService, waited: Double, covered: Double) async {
        let samples = item.segment.samples
        let timed: TimedTranscriptionResult
        let asrStart = Date()
        do {
            timed = try await transcriber.transcribeMeeting(audioData: samples, language: language)
        } catch {
            diagnostics.transcriptionFailures += 1
            owLog("[Meeting] Transcription failed: \(error)")
            return
        }
        let asr = Date().timeIntervalSince(asrStart)
        diagnostics.asrSeconds += asr
        let overlap = frames.filter(\.isOverlap).reduce(0) { $0 + $1.endTime - $1.startTime }
        diagnostics.sources[item.source, default: .init()].overlapSeconds += overlap
        let frameNote = "frames \(Int(min(covered, 1) * 100))% (waited \(Self.format(waited)) s)"
        guard !Self.cleaned(timed.text).isEmpty else {
            diagnostics.sources[item.source, default: .init()].emptyDrops += 1
            owLog("[Meeting] \(segmentTag(item)): asr \(Self.format(asr)) s, no text after cleanup: \(timed.text.prefix(60))")
            return
        }
        var people = MeetingTurns.people(in: frames)
        if people.isEmpty { people = MeetingTurns.people(in: frames, minimumSeconds: 0) }
        guard !people.isEmpty else {
            // Speech the stream heard no one in: the source's last speaker.
            let speakerID = registry.assign(embedding: nil, seconds: 0, source: item.source)
            owLog("[Meeting] \(segmentTag(item)): asr \(Self.format(asr)) s, \(frameNote), no one active → last speaker \(registry.speaker(speakerID)?.displayName ?? "?")")
            addLine(source: item.source, start: item.start, end: item.start.addingTimeInterval(item.segment.seconds),
                    speakerID: speakerID, text: Self.cleaned(timed.text))
            speakers = registry.speakers
            save()
            return
        }
        var turns = MeetingTurns.turns(words: timed.words, frames: frames, people: people)
        if turns.isEmpty {
            // Text without word timings: one line for the person heard most.
            turns = [MeetingTurns.Turn(slot: people[0], words: [])]
        }

        for slot in Set(turns.map(\.slot)) {
            let key = MeetingSlotSpeakers.Key(source: item.source, slot: slot)
            guard let voice = slots.addVoice(MeetingTurns.soloVoice(of: slot, frames: frames, samples: samples), for: key)
            else { continue }
            let seconds = Double(voice.count) / Double(MeetingSegmenter.sampleRate)
            let wasDecided = slots.isDecided(key)
            guard let vector = await embedding(voice, seconds: seconds) else { continue }
            if wasDecided {
                if let change = slots.recheckOwnVoice(key, embedding: vector, seconds: seconds, registry: &registry) {
                    owLog("[Meeting] \(registry.speaker(change.from)?.displayName ?? "?") is the user's own voice → Ben")
                    diagnostics.ownRechecks += 1
                    merge(change.from, into: change.me)
                }
                continue
            }
            let decision = slots.decide(key, embedding: vector, seconds: seconds, registry: &registry)
            if let placeholder = decision.mergedPlaceholder {
                registry.merge(placeholder, into: decision.speaker)
                for index in lines.indices where lines[index].speakerID == placeholder {
                    lines[index].speakerID = decision.speaker
                }
            }
        }
        var written: [String] = []
        for turn in turns {
            let key = MeetingSlotSpeakers.Key(source: item.source, slot: turn.slot)
            let speakerID = slots.speaker(for: key, registry: &registry)
            let text = Self.cleaned(turn.words.isEmpty ? timed.text : TargetSpeakerDiarizationResult.render(words: turn.words))
            guard !text.isEmpty else { continue }
            let start = turn.words.isEmpty ? item.start : item.start.addingTimeInterval(turn.start)
            let end = turn.words.isEmpty ? item.start.addingTimeInterval(item.segment.seconds)
                : item.start.addingTimeInterval(max(turn.end, turn.start))
            addLine(source: item.source, start: start, end: end, speakerID: speakerID, text: text)
            written.append("\(turn.slot)→\(registry.speaker(speakerID)?.displayName ?? "?") \(turn.words.count)w")
        }
        let active = people.map { slot in
            "\(slot):" + Self.format(frames.filter { $0.activeSpeakerSlots.contains(slot) }.reduce(0) { $0 + $1.endTime - $1.startTime })
        }
        owLog("[Meeting] \(segmentTag(item)): asr \(Self.format(asr)) s \(timed.words.count)w, \(frameNote), "
              + "people [\(active.joined(separator: " "))] overlap \(Self.format(overlap)) s, queue \(pendingCount) | "
              + written.joined(separator: ", "))
        speakers = registry.speakers
        save()
    }

    private func embedding(_ samples: [Float], seconds: Double) async -> [Float]? {
        guard let speakerModel, seconds >= MeetingSpeakerRegistry.minimumEmbeddingSeconds else { return nil }
        do {
            if !speakerModelReady {
                try await speakerModel.prepare(progressHandler: nil)
                speakerModelReady = true
            }
            return try await speakerModel.embedding(for: samples)
        } catch {
            owLog("[Meeting] Speaker embedding failed: \(error)")
            return nil
        }
    }

    /// Inserts a line in time order. A mic line that repeats what the call just said is the
    /// speakers' echo and is dropped; a call line removes such echoes heard before it.
    private func addLine(source: MeetingSource, start: Date, end: Date, speakerID: Int, text: String) {
        let isMe = registry.speaker(speakerID)?.isMe == true
        let near: (MeetingLine) -> Bool = { abs($0.start.timeIntervalSince(start)) <= MeetingEchoMatch.windowSeconds }
        if source == .mic, !isMe,
           lines.contains(where: { $0.source == .system && near($0) && MeetingEchoMatch.isEcho($0.text, text) }) {
            diagnostics.echoDrops += 1
            owLog("[Meeting] Mic line dropped as echo of the call: \(text.prefix(60))")
            return
        }
        if source == .system {
            lines.removeAll { line in
                line.source == .mic && near(line) && registry.speaker(line.speakerID)?.isMe != true
                    && MeetingEchoMatch.isEcho(line.text, text)
            }
        }
        let line = MeetingLine(id: UUID(), start: start, end: end, source: source, speakerID: speakerID,
                               text: soundAlikeFixed(text))
        let index = lines.lastIndex { $0.start <= line.start }.map { $0 + 1 } ?? 0
        lines.insert(line, at: index)
        if MeetingSettings.correctWords { correctLive(line.id) }
    }

    /// Queues `id` for the local model, behind the lines before it.
    private func correctLive(_ id: UUID) {
        let previous = liveCorrection
        liveCorrection = Task { [weak self] in
            await previous?.value
            guard let self, let index = self.lines.firstIndex(where: { $0.id == id }) else { return }
            let text = self.lines[index].text
            let before = index > 0 ? self.lines[index - 1].text : nil
            let names = self.speakers.compactMap { $0.isMe ? nil : $0.name }
            let corrected = await MeetingCorrector.correctLine(text, previous: before, next: nil,
                                                               names: names, terms: self.glossaryTerms)
            self.liveChecked.insert(id)
            // The line may have been edited, merged or dropped as an echo meanwhile.
            guard let corrected, let now = self.lines.firstIndex(where: { $0.id == id }),
                  self.lines[now].text == text else { return }
            self.lines[now].text = corrected
            self.liveCorrected += 1
        }
    }

    /// Names Whisper keeps mangling, fixed the way dictation fixes them.
    private func soundAlikeFixed(_ text: String) -> String {
        var (fixed, applied) = SoundAlikeCorrector.correct(text, entries: soundAlikes, keeping: GlossaryStore.multiWordTerms())
        let locale = Locale(identifier: "tr_TR")
        let unknown = Set(MisheardWordDetector.find(in: fixed).map { $0.text.lowercased(with: locale) })
        if !unknown.isEmpty {
            let glossary: [(String, String)]
            (fixed, glossary) = SoundAlikeCorrector.correct(fixed, glossary: spokenTerms) { word in
                MisheardWordDetector.words(in: word).first.map { unknown.contains($0.lowercased(with: locale)) } ?? false
            }
            applied += glossary
        }
        for (heard, written) in applied { owLog("[Meeting] Sound-alike \(heard) → \(written)") }
        return fixed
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
