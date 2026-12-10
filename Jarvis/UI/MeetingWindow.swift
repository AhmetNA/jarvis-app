import SwiftUI
import AppKit
import AVFoundation

/// The meeting window, separate from Settings. Closing it never stops a meeting.
@MainActor
final class MeetingWindowController: NSObject, NSWindowDelegate {
    static let shared = MeetingWindowController()
    private var window: NSWindow?

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = MeetingView().environment(AppState.shared)
        // See-through window: SwiftUI sits on a behind-window blur.
        let effect = NSVisualEffectView()
        effect.material = .sidebar
        effect.blendingMode = .behindWindow
        effect.state = .active
        let hosting = NSHostingView(rootView: view)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: effect.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.contentView = effect
        window.title = "Toplantı"
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 900, height: 620))
        window.minSize = NSSize(width: 680, height: 420)
        window.center()
        window.setFrameAutosaveName("JarvisMeetingWindow")
        window.delegate = self
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

private let speakerColors: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .brown, .indigo, .mint, .red]

private func color(for speaker: MeetingSpeaker?) -> Color {
    guard let speaker else { return .secondary }
    if speaker.isMe { return .accentColor }
    return speakerColors[(speaker.id - 1) % speakerColors.count]
}

struct MeetingView: View {
    @Environment(AppState.self) private var appState
    /// An earlier meeting opened from "Geçmiş"; the live one keeps running meanwhile.
    @State private var viewing: MeetingSession?
    @State private var history: [MeetingHistory.Entry] = []
    @State private var scrollTarget: UUID?
    @FocusState private var focusedNote: UUID?

    private var displayed: MeetingSession? { viewing ?? appState.meeting }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let meeting = displayed {
                HStack(spacing: 0) {
                    MeetingTranscriptView(meeting: meeting, scrollTarget: $scrollTarget, focusedNote: $focusedNote)
                    Divider()
                    sidebar(meeting)
                        .frame(width: 300)
                }
                .id(ObjectIdentifier(meeting))
            } else {
                emptyState
            }
        }
        .frame(minWidth: 680, minHeight: 420)
        .onAppear { history = MeetingHistory.list() }
        .onChange(of: appState.meeting.map(ObjectIdentifier.init)) { _, _ in viewing = nil }
        .onChange(of: appState.meeting?.state) { _, _ in history = MeetingHistory.list() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            if let meeting = displayed {
                Circle()
                    .fill(meeting.state == .running ? Color.red : meeting.state == .paused ? .orange : .secondary)
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(meeting.title)
                        .font(.headline)
                    HStack(spacing: 8) {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(stateText(meeting, now: context.date))
                        }
                        if meeting.pendingCount > 0 {
                            Text("· \(meeting.pendingCount) konuşma yazılıyor")
                        }
                        if let status = meeting.status {
                            Text("· \(status)")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            } else {
                Text("Toplantı modu")
                    .font(.headline)
            }
            Spacer()
            historyMenu
            controls
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var historyMenu: some View {
        Menu {
            if history.isEmpty {
                Text("Kayıtlı toplantı yok")
            }
            ForEach(history) { entry in
                Button(historyLabel(entry)) { open(entry) }
            }
        } label: {
            Label("Geçmiş", systemImage: "clock.arrow.circlepath")
        }
        .fixedSize()
        .help("Önceki toplantılar")
    }

    private func historyLabel(_ entry: MeetingHistory.Entry) -> String {
        let date = MeetingMarkdown.formatter("d MMM yyyy HH:mm").string(from: entry.startedAt)
        let title = entry.title.hasPrefix("Toplantı ") ? "Toplantı" : entry.title
        return entry.hasRecord ? "\(title) · \(date)" : "\(entry.title) (yalnız dosya)"
    }

    private func open(_ entry: MeetingHistory.Entry) {
        if appState.meeting?.folderURL.standardizedFileURL == entry.folder.standardizedFileURL {
            viewing = nil
        } else if let record = MeetingHistory.load(entry.folder) {
            viewing = MeetingSession(record: record, folder: entry.folder)
        } else {
            // Meetings from before notes were saved: only the Markdown exists.
            NSWorkspace.shared.open(entry.folder.appendingPathComponent("Toplantı.md"))
        }
    }

    @ViewBuilder
    private var controls: some View {
        if let viewing {
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([viewing.transcriptURL])
            } label: {
                Label("Klasörde göster", systemImage: "folder")
            }
            Button {
                self.viewing = nil
            } label: {
                Label(appState.meeting?.isActive == true ? "Canlı toplantıya dön" : "Kapat", systemImage: "chevron.backward")
            }
            .buttonStyle(.borderedProminent)
        } else if let meeting = appState.meeting, meeting.isActive {
            if meeting.state == .paused {
                Button {
                    meeting.resume()
                } label: {
                    Label("Devam", systemImage: "play.fill")
                }
            } else {
                Button {
                    meeting.pause()
                } label: {
                    Label("Duraklat", systemImage: "pause.fill")
                }
                .disabled(meeting.state != .running)
            }
            Button {
                appState.stopMeeting()
            } label: {
                Label("Bitir ve kaydet", systemImage: "stop.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(meeting.state == .starting)
        } else {
            if let meeting = appState.meeting {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([meeting.transcriptURL])
                } label: {
                    Label("Klasörde göster", systemImage: "folder")
                }
                .disabled(meeting.state == .finishing)
            }
            Button {
                appState.startMeeting()
            } label: {
                Label("Toplantıyı başlat", systemImage: "record.circle")
            }
            .buttonStyle(.borderedProminent)
            .disabled(appState.meeting?.state == .finishing)
        }
    }

    private func stateText(_ meeting: MeetingSession, now: Date) -> String {
        switch meeting.state {
        case .starting: return "Başlıyor…"
        case .running: return "Kaydediliyor · \(elapsed(meeting.startedAt, now))"
        case .paused: return "Duraklatıldı · \(elapsed(meeting.startedAt, now))"
        case .finishing: return "Bitiriliyor"
        case .finished:
            let day = MeetingMarkdown.formatter("d MMMM yyyy, HH:mm").string(from: meeting.startedAt)
            return "\(day) · \(MeetingMarkdown.duration((meeting.endedAt ?? now).timeIntervalSince(meeting.startedAt)))"
        }
    }

    private func elapsed(_ start: Date, _ now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Konuşmayı canlı yazar, konuşanları ayırır, bitince kaydeder. Toplantıda Fn ve “Jarvis” kapalı.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error = appState.meetingStartError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            MeetingOptionsView()
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: 560, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func sidebar(_ meeting: MeetingSession) -> some View {
        VStack(spacing: 0) {
            MeetingNotesView(meeting: meeting, scrollTarget: $scrollTarget, focusedNote: $focusedNote)
            Divider()
            DisclosureGroup {
                speakersList(meeting)
                    .padding(.top, 8)
            } label: {
                Text("Konuşmacılar").font(.headline)
            }
            .padding(16)
        }
    }

    private func speakersList(_ meeting: MeetingSession) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            let speaking = meeting.speakers.filter { speaker in meeting.lines.contains { $0.speakerID == speaker.id } }
            if speaking.isEmpty {
                Text("Konuşma başlayınca görünür.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(speaking) { speaker in
                MeetingSpeakerRow(meeting: meeting, speaker: speaker, others: speaking.filter { $0.id != speaker.id })
            }
            if let problem = meeting.systemAudioProblem, meeting.isActive {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = appState.meetingStartError, viewing == nil {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Notes beside the transcript: each shows when it was written and what was said meanwhile.
private struct MeetingNotesView: View {
    let meeting: MeetingSession
    @Binding var scrollTarget: UUID?
    var focusedNote: FocusState<UUID?>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Notlar").font(.headline)
                Spacer()
                Button {
                    focusedNote.wrappedValue = meeting.addNote()
                } label: {
                    Label("Not ekle", systemImage: "plus")
                }
                .controlSize(.small)
                .keyboardShortcut("n", modifiers: .command)
                .help("⌘N")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if meeting.notes.isEmpty {
                            Text("⌘N ile not al.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(meeting.notes) { note in
                            MeetingNoteCard(meeting: meeting, note: note, scrollTarget: $scrollTarget, focusedNote: focusedNote)
                                .id(note.id)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
                .onChange(of: focusedNote.wrappedValue) { _, id in
                    if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

private struct MeetingNoteCard: View {
    let meeting: MeetingSession
    let note: MeetingNote
    @Binding var scrollTarget: UUID?
    var focusedNote: FocusState<UUID?>.Binding
    private let clock = MeetingMarkdown.formatter("HH:mm:ss")

    var body: some View {
        let heard = note.lines(in: meeting.lines)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(note.when(fallback: Date()))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if let first = heard.first {
                    Button {
                        scrollTarget = first.id
                    } label: {
                        Image(systemName: "text.line.first.and.arrowtriangle.forward")
                    }
                    .buttonStyle(.borderless)
                    .help("Konuşmada bu ana git")
                }
                Button {
                    meeting.deleteNote(note.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Notu sil")
            }
            TextEditor(text: Binding(get: { note.text }, set: { meeting.editNote(note.id, text: $0) }))
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 70)
                .focused(focusedNote, equals: note.id)
            if !heard.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(heard) { line in
                            Text("\(clock.string(from: line.start)) \(meeting.speaker(line.speakerID)?.displayName ?? "Konuşmacı \(line.speakerID)"): \(line.text)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .onTapGesture(count: 2) { scrollTarget = line.id }
                        }
                    }
                } label: {
                    Text("Konuşulanlar (\(heard.count))")
                        .font(.caption)
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct MeetingSpeakerRow: View {
    let meeting: MeetingSession
    let speaker: MeetingSpeaker
    let others: [MeetingSpeaker]
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(color(for: speaker))
                    .frame(width: 10, height: 10)
                if speaker.isMe {
                    Text(speaker.displayName)
                        .font(.body.weight(.semibold))
                } else {
                    TextField(speaker.nickname.isEmpty ? "Konuşmacı \(speaker.id)" : speaker.nickname, text: $name)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { meeting.rename(speaker.id, to: name) }
                }
                Spacer(minLength: 0)
                if !others.isEmpty {
                    Menu {
                        ForEach(others) { other in
                            Button("\(other.displayName) ile aynı kişi") {
                                meeting.merge(speaker.id, into: other.id)
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.triangle.merge")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Bu konuşmacıyı başka biriyle birleştir")
                }
            }
            if speaker.voiceID != nil, speaker.name != nil, !speaker.isMe {
                Text("Sesinden tanındı")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { name = speaker.name ?? "" }
        .onChange(of: speaker.name) { _, new in name = new ?? "" }
    }
}

private struct MeetingTranscriptView: View {
    let meeting: MeetingSession
    @Binding var scrollTarget: UUID?
    var focusedNote: FocusState<UUID?>.Binding
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    /// Off after a jump or a search, so new lines don't pull the view away.
    @State private var followLive = true
    @State private var hovered: UUID?
    @State private var editing: UUID?
    @State private var editText = ""
    @State private var player: AVAudioPlayer?
    @State private var stopPlayback: Task<Void, Never>?
    @State private var playing: UUID?
    @State private var todoError: String?
    @State private var renaming: UUID?
    @State private var renameText = ""
    /// Lines already on screen when the view opened, or fully revealed since: shown at once.
    @State private var revealed: Set<UUID> = []
    private let clock = MeetingMarkdown.formatter("HH:mm")
    private let fullClock = MeetingMarkdown.formatter("HH:mm:ss")

    private struct Turn: Identifiable {
        let speakerID: Int
        let start: Date
        var lines: [MeetingLine]
        var id: UUID { lines[0].id }
    }

    /// Consecutive lines of one speaker under one name.
    private var turns: [Turn] {
        var turns: [Turn] = []
        for line in meeting.lines {
            if let last = turns.last, last.speakerID == line.speakerID {
                turns[turns.count - 1].lines.append(line)
            } else {
                turns.append(Turn(speakerID: line.speakerID, start: line.start, lines: [line]))
            }
        }
        return turns
    }

    private var matches: [MeetingLine] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return meeting.lines.filter { $0.text.localizedStandardContains(q) || (meeting.speaker($0.speakerID)?.displayName.localizedStandardContains(q) ?? false) }
    }

    private var canPlay: Bool { !meeting.isActive && meeting.audioURL != nil && meeting.audioStartedAt != nil }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if query.trimmingCharacters(in: .whitespaces).isEmpty {
                            if let summary = meeting.summary { summaryBox(summary) }
                            if meeting.lines.isEmpty {
                                Text(meeting.isActive ? "Dinleniyor…" : "Hiç konuşma yazılmadı.")
                                    .foregroundStyle(.secondary)
                            }
                            let noted = notedLineIDs
                            ForEach(turns) { turn in
                                turnView(turn, noted: noted)
                            }
                        } else {
                            if matches.isEmpty {
                                Text("Eşleşen cümle yok.").foregroundStyle(.secondary)
                            }
                            ForEach(matches) { line in
                                Button {
                                    query = ""
                                    followLive = false
                                    scrollTarget = line.id
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(speakerName(line.speakerID)) · \(clock.string(from: line.start))")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(color(for: meeting.speaker(line.speakerID)))
                                        Text(line.text).foregroundStyle(.primary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 20)
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .overlay(alignment: .bottom) {
                    if !followLive, meeting.isActive, query.isEmpty {
                        Button {
                            followLive = true
                            withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                        } label: {
                            Label("Canlıya dön", systemImage: "arrow.down")
                        }
                        .buttonStyle(.borderedProminent)
                        .padding(12)
                    }
                }
                .onChange(of: meeting.lines.count) { _, _ in
                    guard followLive, query.isEmpty else { return }
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onChange(of: scrollTarget) { _, target in
                    guard let target else { return }
                    followLive = false
                    query = ""
                    DispatchQueue.main.async {
                        withAnimation { proxy.scrollTo(target, anchor: .center) }
                        hovered = target
                        scrollTarget = nil
                    }
                }
            }
        }
        .onAppear { revealed = Set(meeting.lines.map(\.id)) }
        .onDisappear { player?.stop() }
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Ara (⌘F)", text: $query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onExitCommand { query = ""; searchFocused = false }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
            Button("") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var notedLineIDs: Set<UUID> {
        Set(meeting.notes.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .flatMap { $0.lines(in: meeting.lines).map(\.id) })
    }

    private func speakerName(_ id: Int) -> String {
        meeting.speaker(id)?.displayName ?? "Konuşmacı \(id)"
    }

    private func turnView(_ turn: Turn, noted: Set<UUID>) -> some View {
        let speaker = meeting.speaker(turn.speakerID)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Button {
                    renameText = speaker?.name ?? ""
                    renaming = turn.id
                } label: {
                    Text(speaker?.displayName ?? "Konuşmacı \(turn.speakerID)")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(color(for: speaker))
                }
                .buttonStyle(.plain)
                .disabled(speaker?.isMe != false)
                .help("İsim ver")
                .popover(isPresented: Binding(get: { renaming == turn.id }, set: { if !$0 { renaming = nil } })) {
                    TextField(speaker?.nickname ?? "İsim", text: $renameText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                        .padding(10)
                        .onSubmit {
                            meeting.rename(turn.speakerID, to: renameText)
                            renaming = nil
                        }
                }
                Text(clock.string(from: turn.start))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            ForEach(turn.lines) { line in
                lineRow(line, noted: noted.contains(line.id))
                    .id(line.id)
            }
        }
        .padding(.vertical, 4)
    }

    private func lineRow(_ line: MeetingLine, noted: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if editing == line.id {
                TextField("", text: $editText, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        meeting.editLine(line.id, text: editText)
                        editing = nil
                    }
                    .onExitCommand { editing = nil }
            } else {
                RevealText(text: line.text, animate: meeting.isActive && !revealed.contains(line.id)) {
                    revealed.insert(line.id)
                }
                    .font(.body)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .background(
                        (playing == line.id ? Color.accentColor.opacity(0.15) : hovered == line.id ? Color.primary.opacity(0.05) : .clear),
                        in: RoundedRectangle(cornerRadius: 4)
                    )
                    .overlay(alignment: .leading) {
                        if noted {
                            Rectangle().fill(Color.yellow.opacity(0.8)).frame(width: 2).offset(x: -6)
                                .help("Bu sırada not aldın")
                        }
                    }
                    .onTapGesture(count: 2) { startEditing(line) }
                if hovered == line.id {
                    lineActions(line)
                }
            }
        }
        .onHover { inside in
            if inside { hovered = line.id } else if hovered == line.id { hovered = nil }
        }
        .contextMenu {
            Button("Nota ekle") { quote(line) }
            Button("Düzelt") { startEditing(line) }
            if canPlay { Button("Dinle") { play(line) } }
        }
    }

    private func lineActions(_ line: MeetingLine) -> some View {
        HStack(spacing: 6) {
            Button { quote(line) } label: { Image(systemName: "note.text.badge.plus") }
                .help("Nota ekle")
            Button { startEditing(line) } label: { Image(systemName: "pencil") }
                .help("Düzelt (çift tıkla)")
            if canPlay {
                Button { play(line) } label: { Image(systemName: playing == line.id ? "stop.fill" : "play.fill") }
                    .help("Bu anı dinle")
            }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .font(.caption)
    }

    private func quote(_ line: MeetingLine) {
        if let id = meeting.quoteIntoNote(line.id) { focusedNote.wrappedValue = id }
    }

    private func startEditing(_ line: MeetingLine) {
        editText = line.text
        editing = line.id
    }

    private func play(_ line: MeetingLine) {
        stopPlayback?.cancel()
        if playing == line.id {
            player?.stop()
            playing = nil
            return
        }
        guard let url = meeting.audioURL, let offset = meeting.audioOffset(of: line) else { return }
        if player?.url != url {
            player = try? AVAudioPlayer(contentsOf: url)
        }
        guard let player else { return }
        player.currentTime = min(offset, player.duration)
        player.play()
        playing = line.id
        let length = line.end.timeIntervalSince(line.start) + 0.8
        stopPlayback = Task { @MainActor in
            try? await Task.sleep(for: .seconds(length))
            guard !Task.isCancelled else { return }
            player.stop()
            playing = nil
        }
    }

    private func summaryBox(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Özet").font(.headline)
            Text((try? AttributedString(markdown: summary, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(summary))
                .textSelection(.enabled)
            let todos = meeting.todos
            if !todos.isEmpty {
                Divider().padding(.vertical, 4)
                Text("Yapılacaklar").font(.subheadline.weight(.semibold))
                ForEach(todos, id: \.self) { todo in
                    HStack(alignment: .firstTextBaseline) {
                        Text(todo).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if meeting.addedTodos.contains(todo) {
                            Label("Eklendi", systemImage: "checkmark")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Button("Ekle") {
                                Task {
                                    todoError = await meeting.addTodoToReminders(todo)
                                        ? nil : "Eklenemedi: Hatırlatıcılar izni yok."
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                }
                if let todoError {
                    Text(todoError).font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// A new transcript line appearing word by word instead of all at once. Hidden words keep
/// their space, so the paragraph doesn't reflow while it fills in.
private struct RevealText: View {
    let text: String
    let animate: Bool
    let onDone: () -> Void
    @State private var shown: Int?

    init(text: String, animate: Bool, onDone: @escaping () -> Void) {
        self.text = text
        self.animate = animate
        self.onDone = onDone
        // Start hidden so a new line doesn't flash in full before revealing.
        _shown = State(initialValue: animate ? 0 : nil)
    }

    private var words: [Substring] { text.split(separator: " ", omittingEmptySubsequences: true) }

    var body: some View {
        let count = shown ?? words.count
        let visible = words.prefix(count).joined(separator: " ")
        let rest = words.dropFirst(count).joined(separator: " ")
        (Text(visible) + Text(rest.isEmpty ? "" : (visible.isEmpty ? "" : " ") + rest).foregroundStyle(.clear))
            .task(id: text) {
                guard animate else { shown = nil; return }
                let total = words.count
                // About 15 words a second, but never longer than 2 s per line.
                let step = min(0.07, 2.0 / Double(max(total, 1)))
                for index in 0...total {
                    withAnimation(.easeOut(duration: 0.12)) { shown = index }
                    try? await Task.sleep(for: .seconds(step))
                    if Task.isCancelled { return }
                }
                shown = nil
                onDone()
            }
    }
}

/// Folder, audio file, call audio and summary; shared by the meeting window and Ayarlar › Toplantı.
struct MeetingOptionsView: View {
    @AppStorage(MeetingSettings.systemAudioKey) private var captureSystemAudio = true
    @AppStorage(MeetingSettings.saveAudioKey) private var saveAudio = false
    @AppStorage(MeetingSettings.summaryKey) private var summaryMode = MeetingSummaryMode.off.rawValue
    @AppStorage(MeetingSettings.folderKey) private var folderPath = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Kayıt klasörü")
                HStack {
                    Text(displayFolder)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Button("Değiştir…", action: chooseFolder)
                }
            }
            Toggle("Bilgisayar sesini de dinle (Zoom, Meet, Discord…)", isOn: $captureSystemAudio)
            Toggle("Ses kaydını da sakla (.m4a)", isOn: $saveAudio)
            Picker("Toplantı özeti", selection: $summaryMode) {
                ForEach(MeetingSummaryMode.allCases) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            }
        }
    }

    private var displayFolder: String {
        let path = folderPath.isEmpty ? MeetingSettings.defaultFolder.path : folderPath
        return (path as NSString).abbreviatingWithTildeInPath
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = MeetingSettings.folder
        panel.prompt = "Seç"
        if panel.runModal() == .OK, let url = panel.url {
            folderPath = url.path
        }
    }
}

/// Remembered voices, with a way to forget one.
struct MeetingVoicesView: View {
    @State private var voices: [MeetingVoice] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if voices.isEmpty {
                Text("Toplantıda isim verdiğin kişiler burada görünür ve sonraki toplantılarda sesinden tanınır.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(voices) { voice in
                HStack {
                    Text(voice.name)
                    Spacer()
                    Button("Unut") {
                        MeetingVoiceLibrary.shared.delete(voice.id)
                        voices = MeetingVoiceLibrary.shared.load()
                    }
                }
            }
        }
        .onAppear { voices = MeetingVoiceLibrary.shared.load() }
    }
}
