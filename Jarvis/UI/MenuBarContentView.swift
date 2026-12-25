import SwiftUI

struct MenuBarContentView: View {
    @Environment(AppState.self) private var appState
    @State private var usageExpanded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(nsImage: .jarvisMenuBarLogo)
                    .resizable()
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
                Text("Jarvis").font(.system(size: 23, design: .serif))
                Spacer(minLength: 4)
                Circle().fill(status.color).frame(width: 7, height: 7)
                Text(loc(status.text)).font(Ink.small).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 14)

            Divider().padding(.horizontal, 10)
            ViewThatFits(in: .vertical) {
                controls.fixedSize(horizontal: false, vertical: true)
                ScrollView { controls }
            }
            .frame(maxHeight: max(120, (NSScreen.main?.visibleFrame.height ?? 800) - 156))

            Divider().padding(.horizontal, 10)
            HStack {
                Button {
                    showWindow { SettingsWindowController.shared.show() }
                } label: {
                    Label("Ayarlar…", systemImage: "gearshape")
                }
                .keyboardShortcut(",", modifiers: .command)
                Spacer()
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Label("Çıkış", systemImage: "power")
                }
            }
            .font(Ink.small)
            .foregroundStyle(.secondary)
            .buttonStyle(MenuRowStyle())
            .padding(.vertical, 5)
        }
        .padding(.horizontal, 10)
        .frame(width: 334)
        // MenuBarExtra probes the minimum height. Use the capped content's ideal
        // height so the ScrollView fallback can't collapse the controls to zero.
        .fixedSize(horizontal: false, vertical: true)
        .background(Ink.background)
        .task(id: appState.modelLoaded) {
            if appState.modelLoaded { appState.prepareRecordingPreviews() }
        }
        .task(id: appState.replayStatus) {
            guard appState.replayStatus == "Kopyalandı" else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled, appState.replayStatus == "Kopyalandı" { appState.replayStatus = nil }
        }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            if !appState.accessibilityGranted {
                accessibilityRow
            }
            if let release = AppUpdater.shared.available {
                updateRow(release)
            }
            HStack(spacing: 10) {
                symbol("ear", color: appState.wakeWordBlocked ? Ink.warning : appState.wakeWordListening ? .accentColor : Ink.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Sesle başlat")
                    if appState.wakeWordBlocked {
                        Text(loc(appState.wakeWordStatus))
                            .font(Ink.small).foregroundStyle(Ink.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 4)
                Toggle("“Jarvis” sözcüğünü dinle", isOn: Binding(
                    get: { appState.wakeWordEnabled }, set: { appState.wakeWordEnabled = $0 }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .help(loc(appState.wakeWordStatus))
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            systemAudioRow
            meetingRow
            TimersSection()
            recordingsSection
            if let message = appState.replayStatus, message != "Kopyalandı" {
                Text(loc(message))
                    .font(Ink.small)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
            }
            Divider().padding(.horizontal, 10).padding(.vertical, 5)
            DailyUsageView(usage: appState.dictationUsage, expanded: $usageExpanded)
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.vertical, 6)
    }

    private func symbol(_ name: String, color: Color = Ink.secondary) -> some View {
        Image(systemName: name)
            .font(.system(size: 15))
            .foregroundStyle(color)
            .frame(width: 22)
            .accessibilityHidden(true)
    }

    private func updateRow(_ release: AppUpdater.Release) -> some View {
        let updater = AppUpdater.shared
        return HStack(spacing: 10) {
            symbol("arrow.down.circle.fill", color: .accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text("Güncelleme var: \(release.version)")
                if let status = updater.status {
                    Text(status)
                        .font(Ink.small).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            Button("Güncelle") { updater.install() }
                .controlSize(.small)
                .disabled(updater.installing)
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
    }

    private var accessibilityRow: some View {
        HStack(spacing: 10) {
            symbol("exclamationmark.triangle.fill", color: Ink.warning)
            VStack(alignment: .leading, spacing: 2) {
                Text("Fn çalışmıyor")
                Text("Erişilebilirlik izni gerekli")
                    .font(Ink.small).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button("İzin ver") {
                Task { await PermissionsManager().request(.accessibility) }
                NSApp.keyWindow?.close()
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(Ink.warning.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
    }

    /// Opening another window changes which window is key.
    private func showWindow(_ open: () -> Void) {
        let panel = NSApp.keyWindow
        open()
        panel?.close()
    }

    private var meetingRow: some View {
        HStack(spacing: 4) {
            Button {
                showWindow { MeetingWindowController.shared.show() }
            } label: {
                HStack(spacing: 10) {
                    symbol("person.2", color: appState.meetingActive ? status.color : Ink.secondary)
                    Text("Toplantılar")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(MenuRowStyle())
            .help("Toplantı penceresini aç")
            Button {
                showWindow {
                    if appState.meetingActive { MeetingWindowController.shared.show() }
                    else { appState.startMeeting() }
                }
            } label: {
                Label {
                    Text(loc(appState.meetingActive ? "Aç" : "Başlat"))
                } icon: {
                    Image(systemName: appState.meetingActive ? "macwindow" : "record.circle")
                }
                .frame(minWidth: 60)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .accessibilityLabel(loc(appState.meetingActive ? "Toplantı penceresini aç" : "Toplantı başlat"))
            .disabled(!appState.meetingActive && !modelReady)
            .padding(.trailing, 10)
        }
        .frame(minHeight: 44)
    }

    private var systemAudioRow: some View {
        HStack(spacing: 10) {
            symbol("speaker.wave.2", color: appState.systemAudioEnabled ? Ink.live : Ink.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text("Bilgisayar sesi")
                if appState.systemAudioIsRecording, let start = appState.systemAudioStartedAt {
                    Text(start, style: .timer)
                        .monospacedDigit().font(Ink.small).foregroundStyle(Ink.live)
                } else if appState.systemAudioStatus != "Kapalı" {
                    Text(loc(appState.systemAudioStatus))
                        .font(Ink.small).foregroundStyle(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(loc(appState.systemAudioStatus))
                }
            }
            Spacer(minLength: 4)
            Button {
                if appState.systemAudioEnabled {
                    appState.stopSystemAudioListening()
                } else {
                    appState.startSystemAudioListening()
                    NSApp.keyWindow?.close()
                }
            } label: {
                Label {
                    Text(loc(appState.systemAudioEnabled ? "Bitir" : "Başlat"))
                } icon: {
                    Image(systemName: appState.systemAudioEnabled ? "stop.fill" : "play.fill")
                        .font(.system(size: 10))
                }
                .frame(minWidth: 60)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .foregroundStyle(appState.systemAudioEnabled ? Ink.live : Ink.text)
            .accessibilityLabel(loc(appState.systemAudioEnabled ? "Kaydı bitir ve metni panoya kopyala" : "Bilgisayar sesini kaydetmeye başla"))
            .disabled(appState.meetingActive || (!modelReady && !appState.systemAudioEnabled))
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 44)
    }

    /// Recordings that gave no text (a too-short or silent Fn press) stay on disk but not here.
    private var shownRecordings: [SavedRecording] {
        appState.savedRecordings.filter { $0.previewText?.isEmpty != true }
    }

    @ViewBuilder
    private var recordingsSection: some View {
        let recordings = shownRecordings
        if let latest = recordings.first {
            Divider().padding(.horizontal, 10).padding(.vertical, 6)
            let copied = appState.replayStatus == "Kopyalandı"
            Button {
                appState.copyRecordingTranscript(latest)
            } label: {
                HStack(spacing: 10) {
                    symbol("doc.text")
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(loc(copied ? "Kopyalandı" : "Son kayıt"))
                            Text(latest.durationLabel)
                                .monospacedDigit().font(.caption).foregroundStyle(.secondary)
                        }
                        Text(loc(latest.previewLabel))
                            .font(Ink.small)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(copied ? Color.green : Ink.secondary)
                }
            }
            .buttonStyle(MenuRowStyle())
            .disabled(latest.transcript?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            .help("Metni kopyala")
            .accessibilityHint("Metni kopyala")

            if recordings.count > 1 {
                HStack(spacing: 10) {
                    symbol("clock.arrow.circlepath")
                    Menu("Önceki kayıtlar") {
                        ForEach(recordings.dropFirst()) { recording in
                            Button(recording.menuLabel) { appState.replayRecording(recording) }
                                .disabled(isBusy)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    Spacer()
                    Text("\(recordings.count - 1)")
                        .font(Ink.small.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 34)
            }
        }
    }

    private var modelReady: Bool { appState.modelLoaded || appState.whisperSuspendedForIdle }

    private var isBusy: Bool {
        appState.replayingRecordingID != nil || appState.recordingState != .idle || appState.systemAudioIsTranscribing
    }

    private var status: (text: String, color: Color) {
        if appState.meetingActive {
            switch appState.meeting?.state {
            case .running: return ("Toplantı kaydediliyor", Ink.live)
            case .paused: return ("Duraklatıldı", Ink.warning)
            case .finishing: return ("Kayıt bitiriliyor…", Ink.warning)
            default: return ("Toplantı başlıyor…", Ink.warning)
            }
        }
        if appState.modelLoading { return ("Model yükleniyor", Ink.warning) }
        switch appState.shownRecordingState {
        case .recording: return ("Kaydediliyor", Ink.live)
        case .transcribing: return ("İşleniyor", Ink.warning)
        case .idle:
            if appState.systemAudioIsRecording { return ("Bilgisayar sesi kaydediliyor", Ink.live) }
            if appState.systemAudioIsTranscribing { return ("Bilgisayar sesi işleniyor", Ink.warning) }
            if appState.systemAudioEnabled { return ("Bilgisayar sesi açılıyor", Ink.warning) }
            return modelReady ? ("Hazır", .green) : ("Model hazır değil", Ink.warning)
        }
    }
}

private struct DailyUsageView: View {
    let usage: DictationUsage
    @Binding var expanded: Bool
    @AppStorage("dictationTypingWordsPerMinute") private var typingSpeed = 40

    var body: some View {
        TimelineView(.everyMinute) { context in
            let day = usage.totals(on: context.date)
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 8) {
                        metric("Bugün", value: day.words == 1 ? Text("1 kelime") : Text("\(day.words) kelime"))
                        metric("Tahmini kazanç", value: Text(duration(day.savedSeconds(at: typingSpeed))))
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .monospacedDigit()
                }
                .buttonStyle(MenuRowStyle())
                .accessibilityHint(expanded ? "Ayrıntıları gizle" : "Ayrıntıları göster")
                if expanded {
                    VStack(spacing: 9) {
                        detail("Dikte sayısı", value: day.dictations.formatted())
                        detail("Dikte süresi", value: duration(day.seconds))
                        detail("Klavyeyle tahmini süre", value: duration(day.typingSeconds(at: typingSpeed)))
                        Divider()
                        HStack {
                            Text("Yazma hızı")
                            Spacer()
                            Text("\(typingSpeed) kelime/dk")
                            Stepper("Yazma hızı", value: $typingSpeed, in: 10...150, step: 5)
                                .labelsHidden()
                                .accessibilityValue(Text("\(typingSpeed) kelime/dk"))
                        }
                        Text("Yalnızca yapıştırılan dikteler sayılır. Tahmini yazma süresinden kayıt ve işleme süresi düşülür.")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(Ink.small)
                    .monospacedDigit()
                    .padding(10)
                    .background(Ink.fill, in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    private func metric(_ title: LocalizedStringKey, value: Text) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Ink.small).foregroundStyle(.secondary)
            value.font(.system(size: 15, weight: .semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detail(_ title: LocalizedStringKey, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).fontWeight(.medium)
        }
    }

    private func duration(_ seconds: TimeInterval) -> String {
        let locale = Locale(identifier: InterfaceLanguage.launched)
        return Duration.seconds(seconds.rounded()).formatted(
            .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)
            .locale(locale)
        )
    }
}

private struct MenuRowStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .background(Color.primary.opacity(configuration.isPressed ? 0.10 : hovering && enabled ? 0.055 : 0),
                        in: RoundedRectangle(cornerRadius: 8))
            .onHover { hovering = $0 }
    }
}

extension View {
    /// Liquid Glass on macOS 26+, falls back to a translucent material on older systems.
    @ViewBuilder
    func liquidGlass<S: Shape>(in shape: S, tint: Color? = nil, clear: Bool = false, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect((clear ? Glass.clear : Glass.regular).tint(tint).interactive(interactive), in: shape)
        } else {
            self
                .background((tint ?? .clear).opacity(0.85), in: shape)
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Color.white.opacity(0.18), lineWidth: 0.5))
        }
    }
}

/// Running timers and alarms, with the time left; hidden when there are none.
private struct TimersSection: View {
    private var manager: TimerManager { TimerManager.shared }

    var body: some View {
        if manager.ringing != nil || !manager.timers.isEmpty {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 6) {
                    if let ringing = manager.ringing {
                        row(icon: "alarm.waves.left.and.right.fill", title: ringing.label ?? "Alarm çalıyor",
                            detail: "Şimdi", tint: .orange, action: "Kapat") { manager.stopRinging() }
                    }
                    ForEach(manager.timers) { timer in
                        row(icon: timer.seconds == nil ? "alarm" : "timer",
                            title: timer.label ?? (timer.seconds.map { "\(SpokenDuration.spoken($0)) zamanlayıcı" } ?? "Alarm"),
                            detail: "\(TimerManager.clock(timer.fireDate, sayDay: false)) · \(TimerManager.spokenLeft(timer.fireDate.timeIntervalSince(context.date))) kaldı",
                            tint: .accentColor, action: "İptal") { manager.cancel(timer) }
                    }
                }
                .padding(10)
                .background(Ink.fill, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private func row(icon: String, title: String, detail: String, tint: Color, action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(loc(action), action: perform)
                .controlSize(.small)
        }
    }
}
