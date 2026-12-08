import SwiftUI
import AppKit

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
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Toplantı"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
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

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let meeting = appState.meeting {
                HStack(spacing: 0) {
                    MeetingTranscriptView(meeting: meeting)
                    Divider()
                    sidebar(meeting)
                        .frame(width: 270)
                }
            } else {
                emptyState
            }
        }
        .frame(minWidth: 680, minHeight: 420)
    }

    private var header: some View {
        HStack(spacing: 12) {
            if let meeting = appState.meeting {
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
            controls
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var controls: some View {
        if let meeting = appState.meeting, meeting.isActive {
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
            return "Kaydedildi · \(MeetingMarkdown.duration((meeting.endedAt ?? now).timeIntervalSince(meeting.startedAt)))"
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
            Text("Konuşmaları canlı yazıya döker, konuşanları ayırır ve bitince klasöre kaydeder. Toplantı sürerken Fn ile kayıt ve “Jarvis” kapalıdır.")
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
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Konuşmacılar")
                    .font(.headline)
                let speaking = meeting.speakers.filter { speaker in meeting.lines.contains { $0.speakerID == speaker.id } }
                if speaking.isEmpty {
                    Text("Konuşma başlayınca burada görünür.")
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
                if let error = appState.meetingStartError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                Text("Seçenekler")
                    .font(.headline)
                MeetingOptionsView()
                    .font(.callout)
                    .controlSize(.small)
                    .disabled(appState.meeting?.isActive == true)
            }
            .padding(16)
        }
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
                    TextField("Konuşmacı \(speaker.id)", text: $name)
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
    private let clock = MeetingMarkdown.formatter("HH:mm:ss")

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if let summary = meeting.summary {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Özet").font(.headline)
                            Text((try? AttributedString(markdown: summary, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(summary))
                                .textSelection(.enabled)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                    }
                    if meeting.lines.isEmpty {
                        Text(meeting.isActive ? "Dinleniyor…" : "Hiç konuşma yazılmadı.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(meeting.lines) { line in
                        let speaker = meeting.speaker(line.speakerID)
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(clock.string(from: line.start))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(speaker?.displayName ?? "Konuşmacı \(line.speakerID)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(color(for: speaker))
                                Text(line.text)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .id(line.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: meeting.lines.count) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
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
