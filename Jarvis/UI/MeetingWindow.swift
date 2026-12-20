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
        let hosting = NSHostingView(rootView: MeetingView().environment(AppState.shared))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 700),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.contentView = hosting
        window.title = "Toplantı"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = Ink.backgroundNS
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1060, height: 700))
        window.minSize = NSSize(width: 860, height: 480)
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

// MARK: - Look

/// Calm, flat colors and type for the meeting window, in light and dark.
private enum Ink {
    static let backgroundNS = dynamic(light: 0xFAFAF8, dark: 0x242424)
    static let background = Color(nsColor: backgroundNS)
    static let sidebar = Color(nsColor: dynamic(light: 0xF1F1EE, dark: 0x1C1C1C))
    static let text = Color.primary.opacity(0.88)
    static let secondary = Color.primary.opacity(0.55)
    static let tertiary = Color.primary.opacity(0.35)
    static let hairline = Color.primary.opacity(0.08)
    static let fill = Color.primary.opacity(0.06)
    static let live = Color(nsColor: dynamic(light: 0xD9473F, dark: 0xE8675F))
    static let warning = Color(nsColor: dynamic(light: 0xA8701C, dark: 0xD9A54F))
    static let note = Color(nsColor: dynamic(light: 0xD8B23A, dark: 0xC9A63D))

    static let title = Font.system(size: 30, weight: .regular, design: .serif)
    static let body = Font.system(size: 15)
    static let heading = Font.system(size: 16, weight: .semibold)
    static let label = Font.system(size: 12, weight: .semibold)
    static let small = Font.system(size: 12)

    static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return rgb(hex)
        }
    }

    static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

private let speakerColors: [Color] = [0x5B7DB1, 0xC0714F, 0x6E9A6E, 0x9370A8, 0xC0698A,
                                      0x4E9A9A, 0xB08A3E, 0x6A6FC0, 0x7D8F4A, 0xB55A5A]
    .map { Color(nsColor: Ink.rgb($0)) }

private func color(for speaker: MeetingSpeaker?) -> Color {
    guard let speaker else { return Ink.secondary }
    if speaker.isMe { return .accentColor }
    return speakerColors[(speaker.id - 1) % speakerColors.count]
}

private func elapsed(_ start: Date, _ now: Date) -> String {
    let seconds = max(0, Int(now.timeIntervalSince(start)))
    return seconds >= 3600
        ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        : String(format: "%02d:%02d", seconds / 60, seconds % 60)
}

/// A borderless icon button; the tooltip says what it does.
private struct IconButton: View {
    let symbol: String
    let help: String
    var tint: Color = Ink.secondary
    var size: CGFloat = 28
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(hovering && isEnabled ? Ink.fill : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .opacity(isEnabled ? 1 : 0.35)
        .help(help)
        .onHover { hovering = $0 }
    }
}

/// A small rounded chip under the title: date, length, people.
private struct Pill<Label: View>: View {
    let symbol: String
    @ViewBuilder let label: Label

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 11))
            label.font(.system(size: 12.5))
        }
        .foregroundStyle(Ink.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Ink.fill, in: Capsule())
    }
}

// MARK: - Window

struct MeetingView: View {
    @Environment(AppState.self) private var appState
    /// An earlier meeting picked in the list; nil shows the current one.
    @State private var selected: URL?
    /// The picked meeting, opened from its record; the live one keeps running meanwhile.
    @State private var viewing: MeetingSession?
    @State private var history: [MeetingHistory.Entry] = []
    /// Search over all meetings, in the list.
    @State private var historyQuery = ""
    @State private var scrollTarget: UUID?
    @FocusState private var focusedNote: UUID?
    /// Closed each time the window opens.
    @State private var sidebarShown = false

    private var displayed: MeetingSession? { selected == nil ? appState.meeting : viewing }

    private var pastMeetings: [MeetingHistory.Entry] {
        let current = appState.meeting?.folderURL.standardizedFileURL
        return history.filter { $0.folder.standardizedFileURL != current }
    }

    var body: some View {
        HStack(spacing: 0) {
            if sidebarShown {
                MeetingSidebar(current: appState.meeting, history: pastMeetings, selected: $selected, query: $historyQuery,
                               canStart: appState.meeting.map { !$0.isActive && $0.state != .finishing } ?? true,
                               start: start)
                    .frame(width: 236)
                    .transition(.move(edge: .leading))
                Rectangle().fill(Ink.hairline).frame(width: 1).ignoresSafeArea()
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Ink.background.ignoresSafeArea())
        .overlay(alignment: .topLeading) {
            // In the title bar, right of the window buttons.
            IconButton(symbol: "sidebar.left", help: sidebarShown ? "Listeyi gizle (⌃⌘S)" : "Listeyi göster (⌃⌘S)") {
                withAnimation(.easeOut(duration: 0.2)) { sidebarShown.toggle() }
            }
            .keyboardShortcut("s", modifiers: [.control, .command])
            .padding(.leading, 76)
            .padding(.top, 3)
            .ignoresSafeArea()
        }
        .frame(minWidth: 860, minHeight: 480)
        .onAppear { history = MeetingHistory.list() }
        .onChange(of: appState.meeting.map(ObjectIdentifier.init)) { _, _ in selected = nil }
        .onChange(of: appState.meeting?.state) { _, _ in history = MeetingHistory.list() }
        .onChange(of: selected) { _, folder in
            viewing = folder.flatMap { folder in MeetingHistory.load(folder).map { MeetingSession(record: $0, folder: folder) } }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let meeting = displayed {
            HStack(spacing: 0) {
                MeetingTranscriptView(meeting: meeting, isCurrent: selected == nil,
                                      initialQuery: selected == nil ? "" : historyQuery.trimmingCharacters(in: .whitespaces),
                                      scrollTarget: $scrollTarget, focusedNote: $focusedNote)
                Rectangle().fill(Ink.hairline).frame(width: 1).ignoresSafeArea()
                MeetingNotesView(meeting: meeting, scrollTarget: $scrollTarget, focusedNote: $focusedNote)
                    .frame(width: 280)
            }
            .id(ObjectIdentifier(meeting))
        } else if let folder = selected, let entry = history.first(where: { $0.folder == folder }) {
            MeetingFileOnlyView(entry: entry)
        } else if appState.meetingActive {
            // Başlat was pressed; the session appears once the speech model is back.
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Toplantı başlıyor…")
                    .font(Ink.body)
                    .foregroundStyle(Ink.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            MeetingStartView(start: start)
        }
    }

    private func start() {
        selected = nil
        appState.startMeeting()
    }
}

// MARK: - Sidebar

private struct MeetingSidebar: View {
    let current: MeetingSession?
    let history: [MeetingHistory.Entry]
    @Binding var selected: URL?
    @Binding var query: String
    let canStart: Bool
    let start: () -> Void

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }

    private var shown: [MeetingHistory.Entry] {
        let q = trimmedQuery
        guard !q.isEmpty else { return history }
        return history.filter { $0.title.localizedStandardContains(q) || $0.searchText.localizedStandardContains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Toplantılar")
                    .font(Ink.label)
                    .foregroundStyle(Ink.secondary)
                Spacer()
                IconButton(symbol: "plus", help: "Yeni toplantı", action: start)
                    .disabled(!canStart)
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.bottom, 6)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(Ink.secondary)
                TextField("Tüm toplantılarda ara", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .onExitCommand { query = "" }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Ink.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let current, trimmedQuery.isEmpty {
                        currentRow(current)
                    }
                    if !trimmedQuery.isEmpty, shown.isEmpty {
                        Text("Eşleşme yok")
                            .font(.system(size: 12))
                            .foregroundStyle(Ink.tertiary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                    }
                    ForEach(shown) { entry in
                        SidebarRow(title: title(entry), isSelected: selected == entry.folder, dot: nil) {
                            if let snippet = snippet(entry) {
                                Text(snippet)
                            } else {
                                Text(subtitle(entry))
                            }
                        } action: {
                            selected = entry.folder
                        }
                        .contextMenu {
                            Button("Klasörde göster") { NSWorkspace.shared.activateFileViewerSelecting([entry.folder]) }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
        }
        .padding(.top, 6)
        .background(Ink.sidebar.ignoresSafeArea())
    }

    private func currentRow(_ meeting: MeetingSession) -> some View {
        let dot: Color? = meeting.state == .running || meeting.state == .starting ? Ink.live
            : meeting.state == .paused ? Ink.warning : nil
        return SidebarRow(title: shortTitle(meeting.title, meeting.startedAt), isSelected: selected == nil, dot: dot) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(currentSubtitle(meeting, now: context.date))
            }
        } action: {
            selected = nil
        }
        .contextMenu {
            Button("Klasörde göster") { NSWorkspace.shared.activateFileViewerSelecting([meeting.transcriptURL]) }
                .disabled(meeting.isActive || meeting.state == .finishing)
        }
    }

    private func currentSubtitle(_ meeting: MeetingSession, now: Date) -> String {
        switch meeting.state {
        case .starting: return "Başlıyor…"
        case .running: return "Kaydediliyor · \(elapsed(meeting.startedAt, now))"
        case .paused: return "Duraklatıldı · \(elapsed(meeting.startedAt, now))"
        case .finishing: return "Kaydediliyor…"
        case .finished:
            return "\(MeetingMarkdown.formatter("HH:mm").string(from: meeting.startedAt)) · "
                + MeetingMarkdown.duration((meeting.endedAt ?? now).timeIntervalSince(meeting.startedAt))
        }
    }

    /// Untitled meetings read better by their date than as a list of "Toplantı …".
    private func shortTitle(_ title: String, _ date: Date) -> String {
        title.hasPrefix("Toplantı ") ? MeetingMarkdown.formatter("d MMMM, EEEE").string(from: date) : title
    }

    private func title(_ entry: MeetingHistory.Entry) -> String {
        shortTitle(entry.hasRecord ? entry.title : "Toplantı ", entry.startedAt)
    }

    /// The words around the first match, for the row under a search.
    private func snippet(_ entry: MeetingHistory.Entry) -> String? {
        let q = trimmedQuery
        guard !q.isEmpty, let range = entry.searchText.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
        let line = entry.searchText[..<range.lowerBound].lastIndex(of: "\n").map { entry.searchText.index(after: $0) }
            ?? entry.searchText.startIndex
        let start = entry.searchText.distance(from: line, to: range.lowerBound) > 24
            ? entry.searchText.index(range.lowerBound, offsetBy: -20) : line
        let tail = entry.searchText[start...].prefix { $0 != "\n" }
        return (start == line ? "" : "…") + tail.trimmingCharacters(in: .whitespaces)
    }

    private func subtitle(_ entry: MeetingHistory.Entry) -> String {
        var parts = [MeetingMarkdown.formatter("HH:mm").string(from: entry.startedAt)]
        guard entry.hasRecord else { return parts[0] + " · yalnız dosya" }
        if let end = entry.endedAt { parts.append(MeetingMarkdown.duration(end.timeIntervalSince(entry.startedAt))) }
        if entry.speakerCount > 0 { parts.append("\(entry.speakerCount) kişi") }
        return parts.joined(separator: " · ")
    }
}

private struct SidebarRow<Subtitle: View>: View {
    let title: String
    let isSelected: Bool
    let dot: Color?
    @ViewBuilder let subtitle: Subtitle
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let dot {
                    Circle().fill(dot).frame(width: 7, height: 7)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(Ink.text)
                        .lineLimit(1)
                    subtitle
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Ink.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(isSelected ? Color.primary.opacity(0.09) : hovering ? Color.primary.opacity(0.045) : .clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
    }
}

// MARK: - Empty and file-only

private struct MeetingStartView: View {
    @Environment(AppState.self) private var appState
    let start: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Yeni toplantı")
                .font(Ink.title)
                .foregroundStyle(Ink.text)
            if let error = appState.meetingStartError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(Ink.small)
                    .foregroundStyle(Ink.warning)
            }
            Button(action: start) {
                Label("Başlat", systemImage: "record.circle")
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(appState.meeting?.state == .finishing)
            Spacer()
        }
        .padding(.horizontal, 48)
        .padding(.top, 36)
        .frame(maxWidth: 560, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Meetings from before notes were saved: only the Markdown exists.
private struct MeetingFileOnlyView: View {
    let entry: MeetingHistory.Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(entry.title)
                .font(Ink.title)
                .foregroundStyle(Ink.text)
            Pill(symbol: "calendar") {
                Text(MeetingMarkdown.formatter("d MMMM yyyy, HH:mm").string(from: entry.startedAt))
            }
            Text("Bu toplantının yalnız metin dosyası var.")
                .font(Ink.body)
                .foregroundStyle(Ink.secondary)
            HStack(spacing: 8) {
                Button("Dosyayı aç") {
                    NSWorkspace.shared.open(entry.folder.appendingPathComponent("Toplantı.md"))
                }
                IconButton(symbol: "folder", help: "Klasörde göster") {
                    NSWorkspace.shared.activateFileViewerSelecting([entry.folder])
                }
            }
            Spacer()
        }
        .padding(.horizontal, 48)
        .padding(.top, 36)
        .frame(maxWidth: 720, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Header

/// Title and the chips under it, at the top of the transcript.
private struct MeetingHeader: View {
    @Environment(AppState.self) private var appState
    let meeting: MeetingSession
    let isCurrent: Bool
    @State private var showSpeakers = false

    private var speaking: [MeetingSpeaker] {
        meeting.speakers.filter { speaker in meeting.lines.contains { $0.speakerID == speaker.id } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(meeting.title)
                .font(Ink.title)
                .foregroundStyle(Ink.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Pill(symbol: "calendar") {
                    Text(MeetingMarkdown.formatter("d MMM, HH:mm").string(from: meeting.startedAt))
                }
                Pill(symbol: "clock") {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(length(now: context.date)).monospacedDigit()
                    }
                }
                Button { showSpeakers = true } label: {
                    Pill(symbol: "person.2") {
                        Text(speaking.isEmpty ? "Kişiler" : "\(speaking.count) kişi")
                    }
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help("Konuşmacılar")
                .popover(isPresented: $showSpeakers, arrowEdge: .bottom) {
                    MeetingSpeakersList(meeting: meeting, speaking: speaking)
                }
                if let status = meeting.status {
                    Text(status)
                        .font(Ink.small)
                        .foregroundStyle(Ink.secondary)
                        .padding(.leading, 4)
                }
            }
            if let problem = meeting.micProblem, meeting.isActive {
                warning(problem)
            }
            if let problem = meeting.systemAudioProblem, meeting.isActive {
                warning(problem)
            }
            if meeting.systemAudioSilent, meeting.isActive, isCurrent {
                HStack(spacing: 10) {
                    warning("Görüşmenin sesi gelmiyor.")
                    Button("Tüm Mac sesini dinle") { meeting.listenToAllMacSound() }
                        .controlSize(.small)
                }
            }
            if let error = appState.meetingStartError, isCurrent {
                warning(error)
            }
        }
        .padding(.bottom, 12)
    }

    private func length(now: Date) -> String {
        meeting.isActive || meeting.state == .finishing
            ? elapsed(meeting.startedAt, now)
            : MeetingMarkdown.duration((meeting.endedAt ?? now).timeIntervalSince(meeting.startedAt))
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(Ink.small)
            .foregroundStyle(Ink.warning)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct MeetingSpeakersList: View {
    let meeting: MeetingSession
    let speaking: [MeetingSpeaker]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if speaking.isEmpty {
                Text("Henüz konuşan yok")
                    .font(Ink.small)
                    .foregroundStyle(Ink.secondary)
            }
            ForEach(speaking) { speaker in
                MeetingSpeakerRow(meeting: meeting, speaker: speaker, others: speaking.filter { $0.id != speaker.id })
            }
        }
        .padding(14)
        .frame(width: 280, alignment: .leading)
    }
}

private struct MeetingSpeakerRow: View {
    let meeting: MeetingSession
    let speaker: MeetingSpeaker
    let others: [MeetingSpeaker]
    @State private var name = ""

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color(for: speaker))
                .frame(width: 8, height: 8)
            if speaker.isMe {
                Text(speaker.displayName)
                    .font(.system(size: 13, weight: .semibold))
            } else {
                TextField(speaker.nickname.isEmpty ? "Konuşmacı \(speaker.id)" : speaker.nickname, text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { meeting.rename(speaker.id, to: name) }
            }
            Spacer(minLength: 0)
            if speaker.voiceID != nil, speaker.name != nil, !speaker.isMe {
                Image(systemName: "waveform")
                    .font(.system(size: 11))
                    .foregroundStyle(Ink.tertiary)
                    .help("Sesinden tanındı")
            }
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
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Başka biriyle birleştir")
            }
        }
        .onAppear { name = speaker.name ?? "" }
        .onChange(of: speaker.name) { _, new in name = new ?? "" }
    }
}

/// A speaker to merge into, in the rename popover.
private struct SpeakerChoiceRow: View {
    let speaker: MeetingSpeaker
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Circle().fill(color(for: speaker)).frame(width: 8, height: 8)
                Text(speaker.displayName)
                    .font(.system(size: 13))
                    .foregroundStyle(Ink.text)
                Spacer(minLength: 0)
                if hovering {
                    Image(systemName: "arrow.triangle.merge")
                        .font(.system(size: 11))
                        .foregroundStyle(Ink.secondary)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(hovering ? Ink.fill : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help("\(speaker.displayName) ile birleştir")
        .onHover { hovering = $0 }
    }
}

// MARK: - Notes

/// Notes beside the transcript: each shows when it was written and what was said meanwhile.
private struct MeetingNotesView: View {
    let meeting: MeetingSession
    @Binding var scrollTarget: UUID?
    var focusedNote: FocusState<UUID?>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Notlar")
                    .font(Ink.label)
                    .foregroundStyle(Ink.secondary)
                Spacer()
                IconButton(symbol: "square.and.pencil", help: "Not ekle (⌘N)") {
                    focusedNote.wrappedValue = meeting.addNote()
                }
                .keyboardShortcut("n", modifiers: .command)
            }
            .padding(.leading, 20)
            .padding(.trailing, 10)
            .padding(.top, 6)
            .padding(.bottom, 4)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(meeting.notes) { note in
                            MeetingNoteRow(meeting: meeting, note: note, scrollTarget: $scrollTarget, focusedNote: focusedNote)
                                .id(note.id)
                            Rectangle().fill(Ink.hairline).frame(height: 1).padding(.horizontal, 20)
                        }
                    }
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

private struct MeetingNoteRow: View {
    let meeting: MeetingSession
    let note: MeetingNote
    @Binding var scrollTarget: UUID?
    var focusedNote: FocusState<UUID?>.Binding
    @State private var hovering = false
    @State private var showHeard = false
    private let clock = MeetingMarkdown.formatter("HH:mm:ss")

    var body: some View {
        let heard = note.lines(in: meeting.lines)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 2) {
                Text(note.when(fallback: Date()))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Ink.tertiary)
                Spacer(minLength: 4)
                if hovering {
                    if let first = heard.first {
                        IconButton(symbol: "arrow.turn.down.right", help: "Konuşmada bu ana git", size: 22) {
                            scrollTarget = first.id
                        }
                    }
                    IconButton(symbol: "trash", help: "Notu sil", size: 22) {
                        meeting.deleteNote(note.id)
                    }
                }
            }
            .frame(height: 22)
            TextEditor(text: Binding(get: { note.text }, set: { meeting.editNote(note.id, text: $0) }))
                .font(.system(size: 14))
                .foregroundStyle(Ink.text)
                .lineSpacing(3)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 44)
                .padding(.horizontal, -5)
                .focused(focusedNote, equals: note.id)
            if !heard.isEmpty {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { showHeard.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(showHeard ? 90 : 0))
                        Text("Konuşulanlar · \(heard.count)")
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(Ink.tertiary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showHeard {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(heard) { line in
                            Text("\(clock.string(from: line.start)) \(meeting.speaker(line.speakerID)?.displayName ?? "Konuşmacı \(line.speakerID)"): \(line.text)")
                                .font(.system(size: 12))
                                .foregroundStyle(Ink.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .onTapGesture(count: 2) { scrollTarget = line.id }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

// MARK: - Transcript

private struct MeetingTranscriptView: View {
    @Environment(AppState.self) private var appState
    let meeting: MeetingSession
    let isCurrent: Bool
    /// A search from the meeting list, shown when this meeting opens.
    var initialQuery = ""
    @Binding var scrollTarget: UUID?
    var focusedNote: FocusState<UUID?>.Binding
    @State private var showOptions = false
    @State private var copied: String?
    @State private var query = ""
    @State private var searching = false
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

    private struct Turn: Identifiable {
        let speakerID: Int
        let start: Date
        var lines: [MeetingLine]
        var id: UUID { lines[0].id }
        var paragraphs: [MeetingParagraph] { MeetingParagraph.split(lines) }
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

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }

    private var matches: [MeetingLine] {
        let q = trimmedQuery
        guard !q.isEmpty else { return [] }
        return meeting.lines.filter { $0.text.localizedStandardContains(q) || (meeting.speaker($0.speakerID)?.displayName.localizedStandardContains(q) ?? false) }
    }

    private var canPlay: Bool { !meeting.isActive && meeting.audioURL != nil && meeting.audioStartedAt != nil }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    MeetingHeader(meeting: meeting, isCurrent: isCurrent)
                    if trimmedQuery.isEmpty {
                        transcript
                    } else {
                        searchResults
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 48)
                .padding(.top, 8)
                .padding(.bottom, 96)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .followsLiveScroll($followLive)
            .overlay(alignment: .bottom) {
                VStack(spacing: 10) {
                    if !followLive, meeting.isActive, trimmedQuery.isEmpty {
                        IconButton(symbol: "arrow.down", help: "Canlıya dön", tint: Ink.text, size: 30) {
                            followLive = true
                            withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                        }
                        .liquidGlass(in: Circle())
                    }
                    if let progress = meeting.correcting {
                        Text("Metin yeniden işleniyor, daha doğru sonuç hazırlanıyor · \(progress)")
                            .font(Ink.small)
                            .foregroundStyle(Ink.secondary)
                    }
                    controlBar
                }
                .padding(.bottom, 18)
            }
            .onChange(of: meeting.lines.count) { _, _ in
                guard followLive, trimmedQuery.isEmpty else { return }
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: scrollTarget) { _, target in
                guard let target else { return }
                followLive = false
                closeSearch()
                // Lines sit inside paragraphs; jump to the paragraph holding this one.
                let paragraph = turns.lazy.flatMap(\.paragraphs).first { $0.ids.contains(target) }?.id ?? target
                DispatchQueue.main.async {
                    withAnimation { proxy.scrollTo(paragraph, anchor: .center) }
                    hovered = paragraph
                    scrollTarget = nil
                }
            }
        }
        .onAppear {
            revealed = Set(meeting.lines.map(\.id))
            if !initialQuery.isEmpty {
                query = initialQuery
                searching = true
                followLive = false
            }
        }
        .onDisappear { player?.stop() }
    }

    // MARK: Content

    @ViewBuilder
    private var transcript: some View {
        if let summary = meeting.summary {
            summarySection(summary)
            Text("Konuşma")
                .font(Ink.heading)
                .foregroundStyle(Ink.text)
                .padding(.top, 28)
                .padding(.bottom, 12)
        }
        if meeting.lines.isEmpty {
            Text(meeting.isActive ? "Dinleniyor…" : "Konuşma yazılmadı.")
                .font(Ink.body)
                .foregroundStyle(Ink.tertiary)
                .padding(.top, 8)
        }
        let noted = notedLineIDs
        ForEach(turns) { turn in
            turnView(turn, noted: noted)
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        if matches.isEmpty {
            Text("Eşleşme yok")
                .font(Ink.body)
                .foregroundStyle(Ink.tertiary)
                .padding(.top, 8)
        }
        ForEach(matches) { line in
            Button {
                followLive = false
                scrollTarget = line.id
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(speakerName(line.speakerID)) · \(clock.string(from: line.start))")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(color(for: meeting.speaker(line.speakerID)))
                    Text(line.text)
                        .font(Ink.body)
                        .foregroundStyle(Ink.text)
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: Control bar

    /// One floating bar for everything: recording, search, folder.
    private var controlBar: some View {
        HStack(spacing: 4) {
            if searching {
                searchField
            } else {
                if meeting.isActive || meeting.state == .finishing {
                    recordingControls
                    Rectangle().fill(Ink.hairline).frame(width: 1, height: 18).padding(.horizontal, 4)
                }
                IconButton(symbol: "magnifyingglass", help: "Ara (⌘F)", action: openSearch)
                if isCurrent, meeting.isActive {
                    IconButton(symbol: "gearshape", help: "Ayarlar") { showOptions = true }
                        .popover(isPresented: $showOptions, arrowEdge: .top) {
                            MeetingOptionsView(showsFileOptions: false) { meeting.setSystemAudio($0) }
                                .font(.system(size: 13))
                                .padding(16)
                                .frame(width: 380)
                        }
                }
                if !meeting.isActive {
                    IconButton(symbol: "folder", help: "Klasörde göster") {
                        NSWorkspace.shared.activateFileViewerSelecting([meeting.transcriptURL])
                    }
                    .disabled(meeting.state == .finishing)
                }
            }
            Button("", action: openSearch)
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .liquidGlass(in: Capsule())
        .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
        .animation(.easeOut(duration: 0.15), value: searching)
    }

    @ViewBuilder
    private var recordingControls: some View {
        HStack(spacing: 7) {
            if meeting.state == .finishing {
                ProgressView().controlSize(.mini)
            } else {
                Circle()
                    .fill(meeting.state == .paused ? Ink.warning : Ink.live)
                    .frame(width: 8, height: 8)
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(elapsed(meeting.startedAt, context.date))
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(Ink.text)
            }
            if meeting.pendingCount > 0 {
                ProgressView()
                    .controlSize(.mini)
                    .help("\(meeting.pendingCount) konuşma yazılıyor")
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 4)
        if meeting.isActive {
            if meeting.state == .paused {
                IconButton(symbol: "play.fill", help: "Devam et", tint: Ink.text) { meeting.resume() }
            } else {
                IconButton(symbol: "pause.fill", help: "Duraklat", tint: Ink.text) { meeting.pause() }
                    .disabled(meeting.state != .running)
            }
            IconButton(symbol: "stop.fill", help: "Bitir ve kaydet", tint: Ink.live) { appState.stopMeeting() }
                .disabled(meeting.state == .starting)
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(Ink.secondary)
            TextField("Ara", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .frame(width: 220)
                .focused($searchFocused)
                .onExitCommand(perform: closeSearch)
            IconButton(symbol: "xmark", help: "Kapat (Esc)", size: 24, action: closeSearch)
        }
        .padding(.leading, 8)
    }

    private func openSearch() {
        searching = true
        DispatchQueue.main.async { searchFocused = true }
    }

    private func closeSearch() {
        query = ""
        searching = false
        searchFocused = false
    }

    // MARK: Lines

    private var notedLineIDs: Set<UUID> {
        Set(meeting.notes.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .flatMap { $0.lines(in: meeting.lines).map(\.id) })
    }

    private func speakerName(_ id: Int) -> String {
        meeting.speaker(id)?.displayName ?? "Konuşmacı \(id)"
    }

    private func turnView(_ turn: Turn, noted: Set<UUID>) -> some View {
        let speaker = meeting.speaker(turn.speakerID)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button {
                    renameText = speaker?.name ?? ""
                    renaming = turn.id
                } label: {
                    Text(speaker?.displayName ?? "Konuşmacı \(turn.speakerID)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(color(for: speaker))
                }
                .buttonStyle(.plain)
                .disabled(speaker?.isMe != false)
                .help("İsim ver")
                .popover(isPresented: Binding(get: { renaming == turn.id }, set: { if !$0 { renaming = nil } })) {
                    renamePopover(turn.speakerID, placeholder: speaker?.nickname ?? "İsim")
                }
                Text(clock.string(from: turn.start))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Ink.tertiary)
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(turn.paragraphs) { paragraph in
                    paragraphRow(paragraph, noted: paragraph.ids.contains(where: noted.contains))
                        .id(paragraph.id)
                }
            }
        }
        .padding(.vertical, 10)
    }

    /// The speakers heard so far on top, one click merges into them; a new name below.
    private func renamePopover(_ speakerID: Int, placeholder: String) -> some View {
        let others = meeting.speakers.filter { speaker in
            speaker.id != speakerID && meeting.lines.contains { $0.speakerID == speaker.id }
        }
        return VStack(alignment: .leading, spacing: 8) {
            if !others.isEmpty {
                Text("Aynı kişi")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Ink.tertiary)
                    .padding(.horizontal, 6)
                VStack(spacing: 0) {
                    ForEach(others) { other in
                        SpeakerChoiceRow(speaker: other) {
                            meeting.merge(speakerID, into: other.id)
                            renaming = nil
                        }
                    }
                }
                Rectangle().fill(Ink.hairline).frame(height: 1).padding(.vertical, 2)
            }
            TextField(placeholder, text: $renameText)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    meeting.rename(speakerID, to: renameText)
                    renaming = nil
                }
        }
        .padding(10)
        .frame(width: 230)
    }

    private func paragraphRow(_ paragraph: MeetingParagraph, noted: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if editing == paragraph.id {
                TextField("", text: $editText, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .font(Ink.body)
                    .onSubmit {
                        meeting.editLines(paragraph.ids, text: editText)
                        editing = nil
                    }
                    .onExitCommand { editing = nil }
            } else {
                RevealText(text: paragraph.text, from: revealFrom(paragraph)) {
                    revealed.formUnion(paragraph.ids)
                }
                    .font(Ink.body)
                    .foregroundStyle(Ink.text)
                    .lineSpacing(5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(
                        (playing == paragraph.id ? Color.accentColor.opacity(0.14) : hovered == paragraph.id ? Ink.fill : .clear),
                        in: RoundedRectangle(cornerRadius: 5)
                    )
                    .overlay(alignment: .leading) {
                        if noted {
                            Capsule().fill(Ink.note).frame(width: 2.5).offset(x: -8)
                                .help("Bu sırada not aldın")
                        }
                    }
                    .padding(.horizontal, -6)
                    .onTapGesture(count: 2) { startEditing(paragraph) }
                if hovered == paragraph.id {
                    paragraphActions(paragraph)
                }
            }
        }
        .onHover { inside in
            if inside { hovered = paragraph.id } else if hovered == paragraph.id { hovered = nil }
        }
        .contextMenu {
            Button("Nota ekle") { quote(paragraph) }
            Button("Düzelt") { startEditing(paragraph) }
            if canPlay { Button("Dinle") { play(paragraph) } }
        }
    }

    /// Words of the paragraph already on screen; nil when nothing new is being revealed.
    private func revealFrom(_ paragraph: MeetingParagraph) -> Int? {
        guard meeting.isActive else { return nil }
        let shown = paragraph.lines.prefix { revealed.contains($0.id) }
        return shown.reduce(0) { $0 + $1.text.split(separator: " ").count }
    }

    private func paragraphActions(_ paragraph: MeetingParagraph) -> some View {
        HStack(spacing: 0) {
            IconButton(symbol: "note.text.badge.plus", help: "Nota ekle", size: 22) { quote(paragraph) }
            IconButton(symbol: "pencil", help: "Düzelt (çift tıkla)", size: 22) { startEditing(paragraph) }
            if canPlay {
                IconButton(symbol: playing == paragraph.id ? "stop.fill" : "play.fill", help: "Bu anı dinle", size: 22) { play(paragraph) }
            }
        }
    }

    private func quote(_ paragraph: MeetingParagraph) {
        if let id = meeting.quoteIntoNote(paragraph.ids) { focusedNote.wrappedValue = id }
    }

    private func startEditing(_ paragraph: MeetingParagraph) {
        editText = paragraph.text
        editing = paragraph.id
    }

    private func play(_ paragraph: MeetingParagraph) {
        stopPlayback?.cancel()
        if playing == paragraph.id {
            player?.stop()
            playing = nil
            return
        }
        guard let first = paragraph.lines.first, let last = paragraph.lines.last,
              let url = meeting.audioURL, let offset = meeting.audioOffset(of: first) else { return }
        if player?.url != url {
            player = try? AVAudioPlayer(contentsOf: url)
        }
        guard let player else { return }
        player.currentTime = min(offset, player.duration)
        player.play()
        playing = paragraph.id
        let length = last.end.timeIntervalSince(first.start) + 0.8
        stopPlayback = Task { @MainActor in
            try? await Task.sleep(for: .seconds(length))
            guard !Task.isCancelled else { return }
            player.stop()
            playing = nil
        }
    }

    // MARK: Summary

    private func summarySection(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Özet")
                    .font(Ink.heading)
                    .foregroundStyle(Ink.text)
                Spacer()
                if let tasks = MeetingSummarizer.tasksText(title: meeting.title, startedAt: meeting.startedAt, summary: summary) {
                    shareMenu("Görevleri paylaş", symbol: "checklist", text: tasks)
                        .help("Kararlar ve kimin ne yapacağı")
                }
                shareMenu("Özeti paylaş", symbol: "square.and.arrow.up",
                          text: MeetingSummarizer.shareText(title: meeting.title, startedAt: meeting.startedAt, summary: summary))
            }
            Text((try? AttributedString(markdown: summary, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(summary))
                .font(Ink.body)
                .foregroundStyle(Ink.text)
                .lineSpacing(5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            let todos = meeting.todos
            if !todos.isEmpty {
                Text("Yapılacaklar")
                    .font(Ink.heading)
                    .foregroundStyle(Ink.text)
                    .padding(.top, 14)
                ForEach(todos, id: \.self) { todo in
                    todoRow(todo)
                }
                if let todoError {
                    Text(todoError)
                        .font(Ink.small)
                        .foregroundStyle(Ink.warning)
                }
            }
        }
        .padding(.top, 10)
    }

    /// Copy, or any share service (Mail, Mesajlar, Notlar…); nothing is sent without the user.
    private func shareMenu(_ title: String, symbol: String, text: String) -> some View {
        Menu {
            Button(copied == title ? "Kopyalandı" : "Kopyala") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = title
            }
            ShareLink("Paylaş", item: text, subject: Text(meeting.title))
        } label: {
            Label(title, systemImage: symbol)
                .font(Ink.small)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func todoRow(_ todo: String) -> some View {
        let added = meeting.addedTodos.contains(todo)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: added ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 12))
                .foregroundStyle(added ? Ink.secondary : Ink.tertiary)
            Text(todo)
                .font(Ink.body)
                .foregroundStyle(Ink.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if !added {
                IconButton(symbol: "plus", help: "Hatırlatıcılara ekle", size: 24) {
                    Task {
                        todoError = await meeting.addTodoToReminders(todo)
                            ? nil : "Eklenemedi: Hatırlatıcılar izni yok."
                    }
                }
            }
        }
    }
}

/// A paragraph filling in word by word as new lines join it. Hidden words keep their space,
/// so the paragraph doesn't reflow while it fills in.
private struct RevealText: View {
    let text: String
    /// Words already shown; nil shows everything at once.
    let from: Int?
    let onDone: () -> Void
    /// How far the reveal got, and for which text.
    @State private var progress: (text: String, count: Int)?

    private var words: [Substring] { text.split(separator: " ", omittingEmptySubsequences: true) }

    var body: some View {
        let total = words.count
        let count: Int = {
            guard let from else { return total }
            if let progress, progress.text == text { return progress.count }
            return min(from, total)
        }()
        let visible = words.prefix(count).joined(separator: " ")
        let rest = words.dropFirst(count).joined(separator: " ")
        (Text(visible) + Text(rest.isEmpty ? "" : (visible.isEmpty ? "" : " ") + rest).foregroundStyle(.clear))
            .task(id: text) {
                guard let from, from < total else { return }
                // About 15 words a second, but never longer than 2 s per new line.
                let step = min(0.07, 2.0 / Double(max(total - from, 1)))
                for index in from...total {
                    withAnimation(.easeOut(duration: 0.12)) { progress = (text, index) }
                    try? await Task.sleep(for: .seconds(step))
                    if Task.isCancelled { return }
                }
                onDone()
            }
    }
}

/// Consecutive lines of one speaker read as paragraphs instead of a line per pause.
struct MeetingParagraph: Identifiable {
    /// About five lines: the next sentence end closes the paragraph.
    static let softLimit = 360
    /// Never longer than this, even with no sentence end.
    static let hardLimit = 520
    /// A longer silence starts a new paragraph.
    static let pauseLimit: TimeInterval = 4

    var lines: [MeetingLine]
    var id: UUID { lines[0].id }
    var ids: [UUID] { lines.map(\.id) }
    var text: String { lines.map(\.text).joined(separator: " ") }

    static func split(_ lines: [MeetingLine]) -> [MeetingParagraph] {
        var paragraphs: [MeetingParagraph] = []
        var length = 0
        for line in lines {
            if let last = paragraphs.last?.lines.last {
                let pause = line.start.timeIntervalSince(last.end)
                let endsSentence = last.text.last.map { ".?!…".contains($0) } ?? false
                let full = length + 1 + line.text.count > hardLimit || (length >= softLimit && endsSentence)
                if pause <= pauseLimit, !full {
                    paragraphs[paragraphs.count - 1].lines.append(line)
                    length += 1 + line.text.count
                    continue
                }
            }
            paragraphs.append(MeetingParagraph(lines: [line]))
            length = line.text.count
        }
        return paragraphs
    }
}

/// Folder, audio file, call audio and summary; shared by the meeting window and Ayarlar › Toplantı.
struct MeetingOptionsView: View {
    /// Off in a running meeting: folder and audio file are fixed when it starts.
    var showsFileOptions = true
    var onSystemAudioChange: ((MeetingSystemAudio) -> Void)?
    @AppStorage(MeetingSettings.systemAudioKey) private var systemAudio = MeetingSettings.systemAudio.rawValue
    @AppStorage(MeetingSettings.saveAudioKey) private var saveAudio = false
    @AppStorage(MeetingSettings.detectCallsKey) private var detectCalls = true
    @AppStorage(MeetingSettings.summaryKey) private var summaryMode = MeetingSummaryMode.off.rawValue
    @AppStorage(MeetingSettings.correctWordsKey) private var correctWords = true
    @AppStorage(MeetingSettings.folderKey) private var folderPath = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsFileOptions {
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
            }
            Picker("Bilgisayar sesi", selection: $systemAudio) {
                ForEach(MeetingSystemAudio.allCases) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            }
            .onChange(of: systemAudio) { _, raw in
                if let mode = MeetingSystemAudio(rawValue: raw) { onSystemAudioChange?(mode) }
            }
            if showsFileOptions {
                Toggle("Ses kaydını da sakla (.m4a)", isOn: $saveAudio)
                Toggle("Görüşme başlayınca kaydetmeyi sor (Zoom, Meet, Teams…)", isOn: $detectCalls)
            }
            Toggle("Bitince yanlış duyulan kelimeleri düzelt (yerel model)", isOn: $correctWords)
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

// MARK: - Live follow

private extension View {
    /// A user scroll stops following the live transcript; scrolling back to the bottom resumes it.
    @ViewBuilder
    func followsLiveScroll(_ follow: Binding<Bool>) -> some View {
        if #available(macOS 15.0, *) {
            modifier(LiveScrollFollow(follow: follow))
        } else {
            self
        }
    }
}

@available(macOS 15.0, *)
private struct LiveScrollFollow: ViewModifier {
    @Binding var follow: Bool
    @State private var atBottom = true

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { geo in
                geo.contentOffset.y + geo.containerSize.height >= geo.contentSize.height - 40
            } action: { _, isAtBottom in
                atBottom = isAtBottom
            }
            .onScrollPhaseChange { old, new in
                switch new {
                case .tracking, .interacting:
                    follow = false
                case .idle where old == .interacting || old == .decelerating || old == .tracking:
                    follow = atBottom
                default:
                    break
                }
            }
    }
}
