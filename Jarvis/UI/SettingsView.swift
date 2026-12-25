import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Environment(AppState.self) var appState

    @State private var spotifyClientID: String = ""
    @State private var spotifyClientSecret: String = ""
    @State private var spotifyTestState: SpotifyTestState = .idle
    @State private var spotifyHasStoredSecret: Bool = false
    @State private var spotifyConnected: Bool = false
    @State private var voiceAPIKeyStored: Bool = false
    @State private var sentenceTestState: SentenceTestState = .idle
    @State private var sentenceTestTask: Task<Void, Never>?

    private enum SentenceTestState: Equatable {
        case idle, preparing, done
        case playing(Int)
        case failure(String)
    }
    @State private var spotifyConnectState: SpotifyConnectState = .idle

    @State private var checkpointsInput: String = DictationSnapshot.shared.checkpointsString
    @State private var checkpointsWarning: String? = nil
    @State private var spotifyConnectTask: Task<Void, Never>?

    /// Provider approval state lives in UserDefaults, not an @Observable stored property, so
    /// approve/revoke actions bump this to force `transcriptionModelSection` to recompute its
    /// pending/approved provider lists.
    @State private var providerApprovalRefreshToken = UUID()

    enum SpotifyTestState: Equatable {
        case idle
        case testing
        case success
        case failure(String)
    }

    enum SpotifyConnectState: Equatable {
        case idle
        case connecting
        case failure(String)
    }

    enum Tab: String, CaseIterable, Identifiable {
        case general, models, dictation, corrections, jarvis, voice, meeting, accounts, permissions

        var id: Self { self }
        var title: String {
            switch self {
            case .general: "Genel"
            case .models: "Modeller"
            case .dictation: "Yazıya dökme"
            case .corrections: "Düzeltmeler"
            case .jarvis: "Jarvis"
            case .voice: "Sesim"
            case .meeting: "Toplantı"
            case .accounts: "Hesaplar"
            case .permissions: "İzinler"
            }
        }
        var symbol: String {
            switch self {
            case .general: "slider.horizontal.3"
            case .models: "cpu"
            case .dictation: "waveform"
            case .corrections: "text.badge.checkmark"
            case .jarvis: "ear"
            case .voice: "person.wave.2"
            case .meeting: "person.2"
            case .accounts: "key"
            case .permissions: "lock.shield"
            }
        }
        /// Sidebar heading shown above the first tab of each group.
        var group: String? {
            switch self {
            case .general, .models: nil
            case .dictation, .corrections: "Dikte"
            case .jarvis, .voice, .meeting: "Asistan"
            case .accounts, .permissions: "Sistem"
            }
        }
    }

    @State private var selectedTab: Tab = .general
    /// Tabs whose "Gelişmiş" disclosure is open.
    @State private var advancedOpen: Set<Tab> = []
    @State private var interfaceLanguage = InterfaceLanguage.current

    // Read live by `WakeWordListener` / `TargetSpeakerFilter` on every score, so no restart needed.
    @AppStorage("wakeWordThreshold") private var wakeWordThreshold: Double = 0.25
    @AppStorage("wakeWordCandidateThreshold") private var wakeWordCandidateThreshold: Double = 0.12
    @AppStorage("wakeWordConfirmedScore") private var wakeWordConfirmedScore: Double = 0.5
    @AppStorage("targetSpeakerWakeThreshold") private var targetSpeakerWakeThreshold: Double = 0.40
    @AppStorage(DefaultInputGuard.defaultsKey) private var keepBuiltInMicAsDefault = true
    @AppStorage(SpotifyController.likedSongsShuffleKey) private var likedSongsShuffle = true

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Ink.hairline).frame(width: 1).ignoresSafeArea()
            if selectedTab == .corrections {
                CorrectionsManagementView(settings: correctionsSection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        Text(loc(selectedTab.title))
                            .font(Ink.title)
                            .foregroundStyle(Ink.text)
                            .accessibilityAddTraits(.isHeader)
                        tabContent
                    }
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding(.horizontal, 28)
                    .padding(.top, 14)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity)
                }
                .id(selectedTab)
            }
        }
        .frame(minWidth: 760, minHeight: 508)
        .background(Ink.background.ignoresSafeArea())
        .onAppear { appState.refreshPermissions() }
    }

    @State private var hoveredTab: Tab?

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(nsImage: .jarvisMenuBarLogo)
                    .resizable()
                    .frame(width: 22, height: 22)
                    .accessibilityHidden(true)
                Text("Jarvis").font(.system(size: 22, design: .serif))
            }
            .padding(.leading, 12)
            .padding(.vertical, 18)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Tab.allCases) { tab in
                        if let group = tab.group, Tab.allCases.first(where: { $0.group == group }) == tab {
                            Text(loc(group))
                                .font(Ink.label)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 12)
                                .padding(.top, 14)
                                .padding(.bottom, 3)
                                .accessibilityAddTraits(.isHeader)
                        }
                        tabButton(tab)
                    }
                }
            }
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                Text("v" + version)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(12)
            }
        }
        .padding(.horizontal, 12)
        .frame(width: 202)
        .background(Ink.sidebar.ignoresSafeArea())
    }

    private func tabButton(_ tab: Tab) -> some View {
        let selected = selectedTab == tab
        return Button {
            selectedTab = tab
        } label: {
            HStack(spacing: 10) {
                Image(systemName: tab.symbol)
                    .foregroundStyle(selected ? Ink.text : Ink.secondary)
                    .frame(width: 18)
                Text(loc(tab.title))
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                Spacer(minLength: 0)
                if tab == .corrections {
                    let count = CorrectionStore.shared.records.filter { $0.status == .candidate }.count
                    if count > 0 {
                        Text("\(count)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Ink.warning)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Ink.warning.opacity(0.12), in: Capsule())
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Color.primary.opacity(selected ? 0.09 : hoveredTab == tab ? 0.045 : 0),
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering { hoveredTab = tab }
            else if hoveredTab == tab { hoveredTab = nil }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case .general:
            settingsGroup("Ses girişi") {
                inputDeviceSection
                Divider()
                audioDuckingSection
            }
            if let error = appState.lastError {
                Label(loc(error), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            settingsGroup("Dil ve başlangıç") {
                languageSection
                Divider()
                interfaceLanguageSection
                Divider()
                launchAtLoginSection
            }
            advancedGroup(.general) {
                audioProcessingSection
                Divider()
                keepBuiltInMicSection
            }
        case .models:
            settingsGroup("İndirilecek modeller") {
                ModelDownloadsSection()
            }
            settingsGroup("Yazıya dökme") {
                VStack(alignment: .leading, spacing: 6) {
                    transcriptionModelSection
                    if appState.modelLoading {
                        ProgressView("Model yükleniyor…")
                    } else if appState.whisperSuspendedForIdle {
                        Text("Konuşma modeli beklemede · seslenince veya kayıt başlayınca yüklenir.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if !appState.modelLoaded {
                        Label("Model hazır değil", systemImage: "exclamationmark.circle")
                            .foregroundStyle(.orange)
                    }
                }
                pendingProviderApprovalSection
                approvedProviderSection
            }
            settingsGroup("Seslendirme") {
                voiceSelectionSection
            }
            settingsGroup("Sohbet") {
                chatModelSection
            }
            settingsGroup("Yerel dil modeli") {
                localModelSection
            }
            settingsGroup("Komutları anlama") {
                decisionSection
            }
        case .dictation:
            settingsGroup("Kayıt başlatma") {
                trackpadHoldSection
            }
            settingsGroup("Metin temizleme") {
                cleanupSection
                modelSettingsLink
            }
            settingsGroup("Biçimlendirme") {
                textFormattingSection
            }
        case .corrections:
            EmptyView()  // Full-height layout, drawn by `body`.
        case .jarvis:
            settingsGroup("Ses ve konuşma") {
                voiceRepliesSection
            }
            settingsGroup("Başlatma ve kısayollar") {
                wakeWordSection
                Divider()
                JarvisHotkeyRecorder()
                JarvisHotkeyRecorder(slot: .typedRequest)
            }
            settingsGroup("Bildirimler ve müzik") {
                jarvisIntegrationsSection
                Divider()
                musicSection
            }
            settingsGroup("Kilit ekranı ve uzaktan kullanım") {
                jarvisRemoteSection
            }
            advancedGroup(.jarvis) {
                wakeThresholdsSection
            }
        case .meeting:
            settingsGroup("Toplantı modu") {
                MeetingOptionsView()
            }
            settingsGroup("Tanınan sesler") {
                MeetingVoicesView()
            }
        case .voice:
            settingsGroup("Ses profilleri") {
                targetSpeakerSection
            }
            settingsGroup("Nerede geçerli") {
                targetSpeakerScopeSection
            }
            advancedGroup(.voice) {
                targetSpeakerThresholdSection
            }
        case .accounts:
            settingsGroup("API anahtarları") {
                APIKeysView { provider in
                    guard provider.id == APIKeys.gemini.id else { return }
                    refreshVoiceAPIKeyState()
                    if provider.hasKey, appState.voiceRepliesEnabled { Task { await JarvisVoice.shared.prepare() } }
                }
            }
            settingsGroup("Spotify") {
                spotifySection
            }
        case .permissions:
            PermissionsView()
        }
    }

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(loc(title))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Ink.text)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 12) {
                content()
            }
            .font(.body)
            .controlSize(.regular)
            .settingsSurface()
        }
    }

    /// Fine-tuning, folded away under "Gelişmiş" at the bottom of the page.
    private func advancedGroup<Content: View>(_ tab: Tab, @ViewBuilder _ content: @escaping () -> Content) -> some View {
        DisclosureGroup(isExpanded: Binding(
            get: { advancedOpen.contains(tab) },
            set: { if $0 { advancedOpen.insert(tab) } else { advancedOpen.remove(tab) } }
        )) {
            VStack(alignment: .leading, spacing: 16) {
                content()
            }
            .font(.callout)
            .controlSize(.small)
            .padding(.top, 10)
        } label: {
            Text("Gelişmiş")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .settingsSurface()
    }

    private var languageSection: some View {
        @Bindable var appState = appState
        let locale = Locale(identifier: InterfaceLanguage.launched)
        let languages = ["en", "es", "fr", "de", "hi", "te", "ta", "kn", "ml", "bn", "mr", "gu", "ur", "pa",
                         "ja", "zh", "ko", "ru", "pt", "ar", "it", "nl", "tr", "pl", "th", "vi", "id", "uk", "sv"]
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Yazıya dökme dili", systemImage: "globe")
                Spacer()
                Picker("Yazıya dökme dili", selection: $appState.language) {
                    Text("Otomatik algıla").tag("")
                    ForEach(languages, id: \.self) { code in
                        Text(locale.localizedString(forLanguageCode: code) ?? code).tag(code)
                    }
                }
                .labelsHidden()
                .frame(width: 150, alignment: .trailing)
            }
            if appState.language == "en" {
                Text("Jarvis İngilizce konuşur (Phonon 31m sesi).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var interfaceLanguageSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Arayüz dili", systemImage: "character.bubble")
                Spacer()
                Picker("Arayüz dili", selection: Binding(get: { interfaceLanguage }, set: {
                    interfaceLanguage = $0
                    InterfaceLanguage.set($0)
                })) {
                    Text(verbatim: "Türkçe").tag("tr")
                    Text(verbatim: "English").tag("en")
                }
                .labelsHidden()
                .frame(width: 150, alignment: .trailing)
            }
            if interfaceLanguage != InterfaceLanguage.launched {
                HStack {
                    Text("Yeniden başlatınca uygulanır.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Yeniden başlat") { InterfaceLanguage.relaunch() }
                        .controlSize(.small)
                }
            }
        }
    }

    private var trackpadHoldSection: some View {
        @Bindable var appState = appState
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Trackpad'de 4 parmakla basılı tut", systemImage: "hand.raised.fingers.spread")
                Spacer()
                Toggle("Trackpad'de 4 parmakla basılı tut", isOn: $appState.trackpadHoldEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            Text("Dört parmağı trackpad'de tuttuğunuz sürece kaydeder, kaldırınca yazar; Fn'yi basılı tutmak gibi.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var cleanupSection: some View {
        @Bindable var appState = appState
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("LLM ile temizleme", systemImage: "sparkles")
                Spacer()
                Toggle("LLM ile temizleme", isOn: $appState.llmCleanupEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            if appState.llmCleanupEnabled {
                Text("Yerel model: \(localModelLabel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !appState.cleanupAvailable {
                    OllamaModelInstallRow()
                }
            }
        }
    }

    private var textFormattingSection: some View {
        @Bindable var appState = appState
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Türkçe sayı ve tarih biçimlendirme (Damga)")
                Spacer()
                Toggle("Türkçe sayı ve tarih biçimlendirme (Damga)", isOn: $appState.damgaEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            Text("“Yüz elli lira” → “150 TL”. Sayı, tarih, saat ve iletişim bilgilerini biçimlendirir.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if appState.damgaEnabled {
                Text(loc(appState.language == "tr" ? DamgaNormalizer.shared.status : "Türkçe seçildiğinde çalışır."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Divider().padding(.vertical, 6)
            HStack {
                Text("Gülmeyi rastgele harflere çevir")
                Spacer()
                Toggle("Gülmeyi rastgele harflere çevir", isOn: $appState.laughterToRandomEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            Text("“Ha ha ha” gibi gülmeleri “asdfghjk” gibi rastgele harflere çevirir.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Audio Processing Section

    private var audioProcessingSection: some View {
        @Bindable var appState = appState
        return VStack(alignment: .leading, spacing: 7) {
            Label("Ses işleme", systemImage: "waveform.and.mic")

            Toggle("Sesi işlemeden kullan", isOn: $appState.bypassAudioProcessing)
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(appState.recordingState != .idle)

            HStack {
                Text("DeepFilter")
                Spacer()
                if appState.bypassAudioProcessing {
                    Text("Uygulanmıyor")
                        .foregroundStyle(.secondary)
                } else {
                    Text(appState.displayedDeepFilterDecision.enabled ? "Açık" : "Kapalı")
                        .foregroundStyle(appState.displayedDeepFilterDecision.enabled ? Color.green : Color.secondary)
                }
            }
            .font(.caption)

            // Raw mic skips DeepFilter, so the picker shows that instead of the saved choice.
            Picker("DeepFilter", selection: Binding(
                get: { appState.bypassAudioProcessing ? .off : appState.deepFilterSetting },
                set: { appState.deepFilterSetting = $0 }
            )) {
                Text("Otomatik").tag(DeepFilterSetting.automatic)
                Text("Açık").tag(DeepFilterSetting.on)
                Text("Kapalı").tag(DeepFilterSetting.off)
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .disabled(appState.recordingState != .idle || appState.bypassAudioProcessing)

            Text(loc(deepFilterSettingDescription))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var deepFilterSettingDescription: String {
        let decision = appState.displayedDeepFilterDecision
        if appState.bypassAudioProcessing || decision.reason == "unprocessed" {
            return "Ses işlenmeden kullanılıyor; gürültü filtresi ve ses yükseltme kapalı."
        }
        if decision.reason == "model unavailable" {
            return "Model hazır değil; kapalı."
        }
        switch appState.deepFilterSetting {
        case .automatic:
            let reason: String
            switch decision.reason {
            case "clean": reason = "Son kayıtta ortam sessiz; kapalı."
            case "noisy": reason = "Son kayıtta ortam gürültülü; açık."
            case "in band, kept": reason = "Ortam sesi benzer; durum korundu."
            case "media playing", "echo cancellation": reason = "Medya sesi var; açık."
            case "floor stale": reason = "Ölçüm eski; şimdilik açık."
            default: reason = "Ölçüm bekleniyor; açık."
            }
            return reason
        case .on: return "Gürültü her kayıtta temizlenir."
        case .off: return "Gürültü temizlenmez."
        }
    }

    // MARK: - Whisper Model Section

    private var transcriptionModelSection: some View {
        @Bindable var appState = appState
        let switching = appState.modelLoading || appState.recordingState != .idle
        let downloaded = Set(appState.downloadedTranscriptionModelNames())
        let catalog = appState.transcriptionModelCatalog()
        let extraDownloaded = downloaded
            .subtracting(catalog.map(\.name))
            .sorted()

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Konuşma modeli", systemImage: "waveform")
                Spacer()
                Picker("", selection: Binding(
                    get: { appState.transcriptionModel },
                    set: { newValue in
                        guard newValue != appState.transcriptionModel else { return }
                        appState.transcriptionModel = newValue
                        Task { await appState.loadModel() }
                    }
                )) {
                    ForEach(catalog, id: \.name) { entry in
                        Text(downloaded.contains(entry.name) ? entry.label : "☁️ \(entry.label)")
                            .tag(entry.name)
                    }
                    ForEach(extraDownloaded, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .labelsHidden()
                .frame(width: 280, alignment: .trailing)
                .disabled(switching)
            }

            Text("☁️ = seçince indirilir.")
                .font(.caption)
                .foregroundStyle(.secondary)

        }
    }

    /// User-installed speech providers awaiting approval; kept on the page so they're not missed.
    @ViewBuilder
    private var pendingProviderApprovalSection: some View {
        let pendingApprovals = appState.pendingProviderApprovals()
        if !pendingApprovals.isEmpty {
            Divider()
            modelCategory("Ek konuşma sağlayıcıları")
            providerApprovalRows(pendingApprovals)
                .id(providerApprovalRefreshToken)
        }
    }

    /// User-installed speech providers that were granted approval.
    @ViewBuilder
    private var approvedProviderSection: some View {
        let approvedUserInstalledIDs = appState.approvedUserInstalledProviderIDs()
        if !approvedUserInstalledIDs.isEmpty {
            Divider()
            modelCategory("Ek konuşma sağlayıcıları")
            approvedProviderRevokeRows(approvedUserInstalledIDs)
                .id(providerApprovalRefreshToken)
        }
    }

    /// One row per user-installed provider awaiting explicit approval. `manifestPath` is always
    /// shown -- the row itself must never disappear, even for a manifest whose bridge/python
    /// failed the security checks in `ExternalSTTProvider.resolveRuntime()` (that's the most
    /// suspicious case, and the one most important to surface). When the interpreter or bridge
    /// couldn't be resolved, that field reads "çözümlenemedi / reddedildi" and no approve button
    /// is offered -- there is nothing to approve (`approve()` would silently no-op since it can't
    /// compute a fingerprint), so we show a rejection notice pointing at the log instead.
    private func providerApprovalRows(_ approvals: [PendingProviderApproval]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(approvals) { approval in
                let isResolved = approval.pythonPath != nil && approval.bridgePath != nil

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Image(systemName: isResolved ? "exclamationmark.shield" : "xmark.shield")
                            .foregroundStyle(isResolved ? .orange : .red)
                        Text(isResolved
                             ? "\(approval.displayName) onay bekliyor"
                             : "\(approval.displayName) reddedildi")
                            .font(.caption)
                            .fontWeight(.semibold)
                    }

                    Group {
                        Text("Manifest: \(approval.manifestPath)")
                        Text("Yorumlayıcı: \(approval.pythonPath ?? "çözümlenemedi / reddedildi")")
                        Text("Bridge: \(approval.bridgePath ?? "çözümlenemedi / reddedildi")")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)

                    if isResolved {
                        Text("Onaylarsanız bu yorumlayıcı Jarvis'in mikrofon ve erişilebilirlik izinleriyle çalışır.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Button("Çalıştırmaya izin ver") {
                            appState.approveProvider(id: approval.id)
                            providerApprovalRefreshToken = UUID()
                        }
                        .font(.caption)
                    } else {
                        Text("Güvenlik kontrolünden geçemediği için çalıştırılamaz. Ayrıntı: /tmp/jarvis.log")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill((isResolved ? Color.orange : Color.red).opacity(0.10)))
            }
        }
    }

    /// Lets the user revoke a previously granted approval for a user-installed provider.
    private func approvedProviderRevokeRows(_ ids: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(ids, id: \.self) { id in
                HStack {
                    Text("\(id): çalıştırılmasına izin verildi")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("İzni kaldır") {
                        appState.revokeProviderApproval(id: id)
                        providerApprovalRefreshToken = UUID()
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.red)
                }
            }
        }
    }

    // MARK: - Input Device Section

    private var inputDeviceSection: some View {
        @Bindable var appState = appState
        return VStack(alignment: .leading, spacing: 6) {
            Label("Mikrofon sırası", systemImage: "mic.and.signal.meter")
            VStack(spacing: 0) {
                ForEach(Array(appState.inputPriority.enumerated()), id: \.element.uid) { index, entry in
                    inputPriorityRow(index: index, entry: entry)
                    if index < appState.inputPriority.count - 1 { Divider() }
                }
            }
            .background(Ink.fill, in: RoundedRectangle(cornerRadius: 8))
            .padding(.leading, 22)
            Text("Bağlı olan en üstteki mikrofon kaydeder.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 22)

            if appState.resolvedInputIsBluetooth {
                HStack(alignment: .top, spacing: 4) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                    Text("Kulaklık mikrofonu kullanılırken kulaklık sesi düşük kaliteye geçer.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 22)
            }
        }
        .onAppear {
            appState.refreshInputDevices()
        }
    }

    private var keepBuiltInMicSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Sistem girişini Mac mikrofonunda tut", isOn: $keepBuiltInMicAsDefault)
                .onChange(of: keepBuiltInMicAsDefault) { _, on in
                    if on { DefaultInputGuard.shared.enforce() }
                    appState.refreshInputDevices()
                }
            Text("Bluetooth kulaklık bağlanınca da giriş Mac mikrofonunda kalır, kulaklık sesi yüksek kalitede çalar.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func inputPriorityRow(index: Int, entry: MicPriorityEntry) -> some View {
        let connected = appState.availableInputDevices.contains { $0.uid == entry.uid }
        let inUse = connected && appState.resolvedInputDeviceUID == entry.uid
        let isBuiltIn = appState.builtInInputDevice?.uid == entry.uid
        return HStack(spacing: 8) {
            Text("\(index + 1)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Image(systemName: isBuiltIn ? "laptopcomputer" : entry.isBluetooth ? "headphones" : "mic")
                .frame(width: 16)
            Text(isBuiltIn ? loc("Mac Mikrofonu") : entry.name)
                .lineLimit(1)
            if inUse {
                Text("kullanılıyor")
                    .font(.caption)
                    .foregroundStyle(.green)
            } else if !connected {
                Text("bağlı değil")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                appState.moveInputPriority(uid: entry.uid, by: -1)
            } label: {
                Image(systemName: "chevron.up")
            }
            .disabled(index == 0)
            .help("Yukarı taşı")
            Button {
                appState.moveInputPriority(uid: entry.uid, by: 1)
            } label: {
                Image(systemName: "chevron.down")
            }
            .disabled(index == appState.inputPriority.count - 1)
            .help("Aşağı taşı")
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .opacity(connected ? 1 : 0.5)
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
    }

    // MARK: - Audio Ducking Section

    private var audioDuckingSection: some View {
        @Bindable var appState = appState
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Kayıtta medyayı duraklat", systemImage: "pause.circle")
                Spacer()
                Toggle("Kayıtta medyayı duraklat", isOn: $appState.audioDuckingEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
        }
    }

    // MARK: - Jarvis Section

    private var wakeWordSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("“Jarvis” ile sesle başlat", systemImage: "ear")
                Spacer()
                Toggle("", isOn: Binding(get: { appState.wakeWordEnabled },
                                         set: { appState.wakeWordEnabled = $0 }))
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            if appState.wakeWordBlocked {
                Label(loc(appState.wakeWordStatus), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                if appState.wakeWordStatus.contains("Mikrofon izni") {
                    Button("Mikrofon ayarlarını aç") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.small)
                }
            } else {
                Text(loc(appState.wakeWordStatus))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("“Jarvis”, “Hey Jarvis” ya da “Selam Jarvis” deyince dinler. İmleç bir yazı alanındaysa oraya yazar, değilse cevap verir. “Buraya yaz…” ya da “Bana cevap ver…” diyerek seçebilirsiniz.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Image(systemName: jarvisSpeakerCheckOn ? "checkmark.circle.fill" : "person.wave.2")
                    .foregroundStyle(jarvisSpeakerCheckOn ? .green : .secondary)
                Text(jarvisSpeakerCheckOn ? "Yalnızca sizin sesinizle uyanır." : "Herkesin sesiyle uyanır.")
                Button("Sesim'de değiştir") { selectedTab = .voice }
                    .buttonStyle(.link)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var jarvisRemoteSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Kilit ekranında göster", systemImage: "lock.display")
                    Spacer()
                    Toggle("", isOn: Binding(get: { appState.lockScreenIndicatorEnabled },
                                             set: { appState.lockScreenIndicatorEnabled = $0 }))
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                Text("Mac kilitliyken Jarvis'in uyanık olup olmadığını gösterir.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Ekran kapalıyken dinle", systemImage: "dot.radiowaves.left.and.right")
                    Spacer()
                    // Remote control needs the "Jarvis" listener: switching it on switches that on too.
                    Toggle("", isOn: Binding(get: { appState.remoteControlEnabled && appState.wakeWordEnabled },
                                             set: {
                                                 appState.remoteControlEnabled = $0
                                                 if $0 { appState.wakeWordEnabled = true }
                                             }))
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                if appState.remoteControlEnabled && appState.wakeWordEnabled {
                    Toggle("Pildeyken de uyanık tut", isOn: Binding(get: { appState.remoteControlOnBattery },
                                                                     set: { appState.remoteControlOnBattery = $0 }))
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
                if appState.remoteControl.waitingForPower {
                    Group {
                        if appState.remoteControlOnBattery {
                            Label("Pil %\(RemoteControl.minimumBatteryPercent)'nin altında: şarja takınca Mac'i uyanık tutar.", systemImage: "battery.25percent")
                        } else {
                            Label("Pilde çalışıyor: şarja takınca Mac'i uyanık tutar.", systemImage: "battery.25percent")
                        }
                    }
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Group {
                    if appState.remoteControlOnBattery {
                        Text("Ekran kapalıyken de “Jarvis”i dinler ve Mac'i uykuya geçirmez. “Ekranı aç” deyince ekran açılır. Pilde %\(RemoteControl.minimumBatteryPercent)'nin altında Mac yine uyuyabilir.")
                    } else {
                        Text("Şarjdayken ekran kapalı olsa da “Jarvis”i dinler ve Mac'i uykuya geçirmez. “Ekranı aç” deyince ekran açılır.")
                    }
                }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

        }
    }

    private var jarvisIntegrationsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Claude izinlerini sesle sor", systemImage: "checkmark.shield")
                    Spacer()
                    Toggle("", isOn: Binding(get: { appState.claudeVoicePermissionsEnabled },
                                             set: { appState.claudeVoicePermissionsEnabled = $0 }))
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                Text("“Jarvis” dinlemesi açıkken Claude Code bir işlem için izin isteyince soruyu sesli okur. “Evet”, “her zaman” ya da “hayır, …” diyebilirsiniz; cevap vermezseniz karar Claude'un penceresinde kalır.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("WhatsApp mesajlarını haber ver", systemImage: "message")
                    Spacer()
                    Toggle("", isOn: Binding(get: { appState.whatsAppAnnouncementsEnabled },
                                             set: { appState.whatsAppAnnouncementsEnabled = $0 }))
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                Text("WhatsApp'tan mesaj gelince altta kimden kaç mesaj geldiğini gösterir.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var wakeThresholdsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            modelCategory("Jarvis uyanma hassasiyeti")
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Spacer()
                    Button("Varsayılanlar") {
                        for key in ["wakeWordThreshold", "wakeWordCandidateThreshold", "wakeWordConfirmedScore"] {
                            UserDefaults.standard.removeObject(forKey: key)
                        }
                        wakeWordThreshold = 0.25
                        wakeWordCandidateThreshold = 0.12
                        wakeWordConfirmedScore = 0.5
                    }
                    .controlSize(.small)
                }
                jarvisSlider("Aday", value: $wakeWordCandidateThreshold, range: 0.05...0.50,
                             help: "Bu puanla doğrudan uyanma puanı arasındaki sesler önce doğrulanır; “Jarvis” denmişse uyanır.")
                jarvisSlider("Doğrudan uyanma", value: $wakeWordThreshold, range: 0.10...0.90,
                             help: "Bu puanın üstünde hemen dinlemeye başlar. Doğrulamasız uyanma puanının altındaysa “Jarvis” aynı anda doğrulanır; doğrulanmazsa kayıt iptal edilir. Düşürürseniz daha az kaçırır ama yanlış uyanma artar.")
                jarvisSlider("Doğrulamasız uyanma", value: $wakeWordConfirmedScore, range: 0.10...0.95,
                             help: "Bu puanın üstünde “Jarvis” hiç doğrulanmadan uyanır. Düşürürseniz daha hızlı uyanır ama yanlış uyanma artar.")
                if wakeWordCandidateThreshold >= wakeWordThreshold {
                    Label("Aday eşiği doğrudan uyanma eşiğinden düşük olmalı.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if wakeWordConfirmedScore < wakeWordThreshold {
                    Label("Doğrulamasız uyanma eşiği doğrudan uyanma eşiğinden düşük olmamalı; şu an her doğrudan uyanma doğrulamasız geçer.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// One Ollama model for cleanup, Jarvis's local chat and its fallbacks.
    private var localModelSection: some View {
        @Bindable var appState = appState
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Yerel model (Ollama)")
                Spacer()
                Picker("", selection: $appState.ollamaModel) {
                    ForEach(LLMCleanup.supportedModels, id: \.tag) { option in
                        Text(loc(option.label)).tag(option.tag)
                    }
                }
                .labelsHidden()
                .frame(width: 260, alignment: .trailing)
            }
            Text("Metin temizleme, yerel sohbet, çeviri, hatırlatıcılar, Spotify ve karar motoru bu modeli kullanır.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !appState.cleanupAvailable {
                OllamaModelInstallRow()
            }
        }
    }

    private var localModelLabel: String {
        LLMCleanup.supportedModels.first { $0.tag == appState.ollamaModel }?.label ?? appState.ollamaModel
    }

    private var launchAtLoginSection: some View {
        @Bindable var appState = appState
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Oturum açılışında başlat", systemImage: "power")
                Spacer()
                Toggle("Oturum açılışında başlat", isOn: $appState.launchAtLogin)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
        }
    }

    private var musicSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Beğenilen şarkıları karışık çal", systemImage: "shuffle")
                Spacer()
                Toggle("", isOn: $likedSongsShuffle)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
        }
    }

    // MARK: Sesli cevaplar

    private var voiceProvider: SpeechProviderDescriptor {
        SpeechProviders.descriptor(for: appState.voiceProviderID)
    }

    private func modelCategory(_ title: String) -> some View {
        Text(loc(title).uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    private var chatModelSection: some View {
        CloudChatSettingsView(ollamaModel: appState.ollamaModel) { selectedTab = .accounts }
    }

    private var decisionSection: some View {
        @Bindable var appState = appState
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Karar motoru")
                Spacer()
                Picker("", selection: $appState.decisionEngine) {
                    ForEach(SetFitDecider.Engine.allCases) { engine in
                        Text(loc(engine.label)).tag(engine)
                    }
                }
                .labelsHidden()
                .frame(width: 260, alignment: .trailing)
            }
            Text("Jarvis çağrısı, Spotify komutları ve onaylar için karar verir.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if appState.decisionEngine.usesSetFit {
                Text("SetFit: " + appState.setFitStatus)
                    .font(.caption)
                    .foregroundStyle(appState.setFitStatus.hasPrefix(loc("Hazır")) ? Color.secondary : Color.orange)
            }
        }
    }

    private var voiceRepliesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Sesli cevap", systemImage: "speaker.wave.2")
                Spacer()
                Toggle("", isOn: Binding(get: { appState.voiceRepliesEnabled },
                                         set: { appState.voiceRepliesEnabled = $0 }))
                    .toggleStyle(.switch)
                    .labelsHidden()
            }

            modelSettingsLink
        }
    }

    private var modelSettingsLink: some View {
        Button("Modelleri seç ve dene") { selectedTab = .models }
            .buttonStyle(.link)
            .font(.callout)
    }

    private var voiceSelectionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            voiceProviderSection

            if !voiceProvider.voices.isEmpty {
                HStack {
                    Text("Ses")
                    Spacer()
                    Picker("Ses", selection: Binding(get: { appState.voiceID },
                                                  set: { appState.voiceID = $0 })) {
                        ForEach(voiceProvider.voices) { voice in
                            Text("\(voice.id) — \(voice.trait)").tag(voice.id)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 280, alignment: .trailing)
                }
            }
            if voiceProvider.needsAPIKey && !voiceAPIKeyStored {
                HStack {
                    Label("API anahtarı yok. Anahtar girilene kadar Jarvis sessiz kalır.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Ekle") { selectedTab = .accounts }
                        .controlSize(.small)
                }
            }
            if appState.voiceProviderID == LocalPocketTTSProvider.descriptor.id {
                PocketVoiceInstallRow()
            }
            sentenceTestRow
        }
        .onDisappear(perform: stopSentenceTest)
        .onAppear(perform: refreshVoiceAPIKeyState)
        .onChange(of: appState.voiceProviderID) { _, _ in refreshVoiceAPIKeyState(); stopSentenceTest() }
    }

    private var voiceProviderSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Jarvis’in sesi")
                Spacer()
                Picker("Jarvis’in sesi", selection: Binding(get: { appState.voiceProviderID },
                                              set: { appState.voiceProviderID = $0 })) {
                    ForEach(SpeechProviders.all) { provider in
                        Text(loc(provider.title)).tag(provider.id)
                    }
                }
                .labelsHidden()
                .frame(width: 280, alignment: .trailing)
            }
            if voiceProvider.models.count > 1 {
                HStack {
                    Text("Model")
                    Spacer()
                    Picker("Model", selection: Binding(get: { appState.voiceModelID },
                                                  set: { appState.voiceModelID = $0 })) {
                        ForEach(voiceProvider.models) { model in
                            Text(loc(model.title)).tag(model.id)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 280, alignment: .trailing)
                }
                Text(loc(voiceProvider.model(id: appState.voiceModelID).detail))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(voiceProvider.needsAPIKey ? "İnternet bağlantısı ve API anahtarı kullanır." : "Bu Mac’te çalışır. Kurulumdan sonra internet gerekmez.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Reads `JarvisVoice.testSentences` with the chosen provider/model/voice, so voices can be
    /// compared by ear without speaking. Works for local providers too (waits for the server).
    private var sentenceTestRow: some View {
        HStack(spacing: 8) {
            if sentenceTestTask == nil {
                Button("Test cümlelerini oku", action: startSentenceTest)
                    .disabled(voiceProvider.needsAPIKey && !voiceAPIKeyStored)
            } else {
                Button("Durdur", action: stopSentenceTest)
            }
            switch sentenceTestState {
            case .idle:
                EmptyView()
            case .preparing:
                ProgressView().controlSize(.small)
                Text("Ses hazırlanıyor…").foregroundStyle(.secondary)
            case .playing(let index):
                Label("Cümle \(index)/\(JarvisVoice.testSentences.count)", systemImage: "speaker.wave.2.fill")
            case .done:
                Label("Bitti", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .failure(let message):
                Label(message, systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .controlSize(.small)
        .font(.caption)
    }

    private func startSentenceTest() {
        sentenceTestState = .preparing
        sentenceTestTask = Task {
            let error = await JarvisVoice.shared.speakTestSentences { index in
                sentenceTestState = .playing(index)
            }
            switch error {
            case nil: sentenceTestState = .done
            case .cancelled?: sentenceTestState = .idle
            case .notReady?:
                sentenceTestState = .failure(voiceProvider.needsAPIKey
                    ? "API anahtarı yok."
                    : "Yerel ses sunucusu açılamadı. Kurulumu kontrol edin.")
            case let error?: sentenceTestState = .failure(error.userMessage)
            }
            sentenceTestTask = nil
        }
    }

    private func stopSentenceTest() {
        guard let task = sentenceTestTask else { return }
        task.cancel()
        JarvisVoice.shared.stop()
        sentenceTestTask = nil
        sentenceTestState = .idle
    }

    private func refreshVoiceAPIKeyState() {
        voiceAPIKeyStored = SpeechSettingsStore.standard.hasAPIKey(for: voiceProvider.id)
    }

    private var jarvisSpeakerCheckOn: Bool {
        appState.targetSpeakerEnabled && appState.targetSpeakerScope.coversWakeWord
    }

    private func jarvisSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, help: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(loc(title)).font(.caption)
                Slider(value: value, in: range, step: 0.01)
                Text(String(format: "%.2f", value.wrappedValue))
                    .font(.caption.monospacedDigit())
                    .frame(width: 36, alignment: .trailing)
            }
            Text(loc(help))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Target Speaker Section

    private var targetSpeakerSection: some View {
        @Bindable var appState = appState
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Yalnızca Benim Sesim", systemImage: "person.wave.2")
                Spacer()
                Toggle("Yalnızca Benim Sesim", isOn: $appState.targetSpeakerEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(!appState.hasTargetSpeakerProfile && !appState.targetSpeakerEnabled)
            }

            micSpeakerProfileRow(.mac)
            micSpeakerProfileRow(.buds)
            micSpeakerProfileRow(.external)

            if appState.targetSpeakerSampleIsRecording
                || appState.targetSpeakerSampleIsProcessing
                || !appState.targetSpeakerSampleStatus.isEmpty {
                Text(appState.targetSpeakerSampleIsRecording
                     ? String(format: loc("Ses örneği: %ld/30 sn — %@"), Int(appState.recordingDuration), loc(appState.targetSpeakerSampleStatus))
                     : loc(appState.targetSpeakerSampleStatus))
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                if appState.targetSpeakerSampleIsRecording, !appState.targetSpeakerSampleReadingText.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Sesli oku:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(appState.targetSpeakerSampleReadingText)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                }

                if appState.targetSpeakerSampleIsProcessing {
                    ProgressView()
                }
            }

            // Adding one sample to the profile of the mic in use, available any time rather than
            // only through the short-lived offer that follows a rejected dictation.
            if appState.hasStoredTargetSpeakerProfile && !appState.targetSpeakerEnrollmentActive {
                HStack(spacing: 8) {
                    Button(appState.targetSpeakerSampleIsRecording ? "Örneği bitir" : "Ses örneği ekle") {
                        if appState.targetSpeakerSampleIsRecording {
                            owLog("[TargetSpeaker] User clicked 'Örneği bitir' in SettingsView")
                            appState.stopTargetSpeakerSampleRecording()
                        } else {
                            owLog("[TargetSpeaker] User clicked 'Ses örneği ekle' in SettingsView")
                            appState.startTargetSpeakerSampleRecording()
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!appState.targetSpeakerSampleIsRecording
                              && !appState.canCaptureTargetSpeakerSample)

                    if appState.canUndoTargetSpeakerAppend {
                        Button("Son eklemeyi geri al") {
                            owLog("[TargetSpeaker] User clicked 'Son eklemeyi geri al' in SettingsView")
                            appState.undoLastConfirmedTargetSpeakerAppend()
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    private var targetSpeakerScopeSection: some View {
        @Bindable var appState = appState
        return VStack(alignment: .leading, spacing: 6) {
            Picker("Nerede geçerli", selection: $appState.targetSpeakerScope) {
                ForEach(TargetSpeakerScope.allCases) { scope in
                    Text(loc(scope.title)).tag(scope)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(!appState.targetSpeakerEnabled)
            Text(loc(appState.targetSpeakerScope.detail))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var targetSpeakerThresholdSection: some View {
        HStack(alignment: .top) {
            jarvisSlider("“Jarvis” için ses benzerliği", value: $targetSpeakerWakeThreshold, range: 0.20...0.80,
                         help: "Sesiniz tanınmıyorsa düşürün, başkası uyandırıyorsa yükseltin.")
            Button("Varsayılan") {
                UserDefaults.standard.removeObject(forKey: "targetSpeakerWakeThreshold")
                targetSpeakerWakeThreshold = Double(TargetSpeakerFilterConfiguration.uncertainSimilarityFloor)
            }
            .controlSize(.small)
        }
        .disabled(!jarvisSpeakerCheckOn)
    }

    /// One card per mic: each keeps its own profile, since the Mac mic, buds and an external mic
    /// sound different, and a recording is only filtered against its own mic's profile.
    private func micSpeakerProfileRow(_ mic: TargetSpeakerMic) -> some View {
        let connected = mic == .mac
            ? appState.builtInInputDevice != nil
            : appState.availableInputDevices.contains { TargetSpeakerMic(device: $0) == mic }
        let enrolling = appState.targetSpeakerEnrollmentActive && appState.targetSpeakerEnrollmentMic == mic
        let ready: Bool
        let stored: Bool
        let status: String
        switch mic {
        case .mac:
            ready = appState.hasTargetSpeakerProfile
            stored = appState.hasStoredTargetSpeakerProfile
            status = appState.targetSpeakerProfileStatus
        case .buds:
            ready = appState.hasBudsTargetSpeakerProfile
            stored = appState.hasStoredBudsTargetSpeakerProfile
            status = appState.budsTargetSpeakerProfileStatus
        case .external:
            ready = appState.hasExternalTargetSpeakerProfile
            stored = appState.hasStoredExternalTargetSpeakerProfile
            status = appState.externalTargetSpeakerProfileStatus
        }
        let name = mic == .mac ? "Mac mikrofonu" : mic == .buds ? "Kulaklık" : "Harici mikrofon"
        let icon = mic == .mac ? "laptopcomputer" : mic == .buds ? "airpodspro" : "mic"
        let lowScore = stored ? appState.targetSpeakerLowScores[mic.rawValue] : nil
        return VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .frame(width: 16)
                Text(loc(name))
                    .font(.callout.weight(.medium))
                Image(systemName: ready ? "checkmark.circle.fill" : "circle.dashed")
                    .foregroundStyle(ready ? .green : .secondary)
                    .font(.caption)
                Spacer()
                if !connected {
                    Text("bağlı değil")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text(loc(status) + (stored ? " · \(appState.targetSpeakerProfile(for: mic)?.embeddings.count ?? 0) örnek" : ""))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            if let lowScore {
                HStack(alignment: .top, spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                    Text("Bu profil düşük ses eşleşmesiyle (\(String(format: "%.2f", lowScore))) kaydedildi; sesin tanınmayabilir ya da başkalarının sesi geçebilir. Sessiz bir ortamda yeniden kaydetmek daha iyi sonuç verir.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if enrolling {
                micEnrollmentProgress
            }

            micProfileButtons(mic, connected: connected, enrolling: enrolling, stored: stored)
        }
    }

    /// Reading prompt and progress while a profile is being recorded.
    @ViewBuilder
    private var micEnrollmentProgress: some View {
        Text(appState.targetSpeakerEnrollmentIsRecording
             ? String(format: loc("Kayıt %ld/2: %ld/30 sn — %@"), appState.targetSpeakerEnrollmentStep + 1,
                      Int(appState.recordingDuration), loc(appState.targetSpeakerEnrollmentPrompt))
             : loc(appState.targetSpeakerEnrollmentStatus))
            .font(.caption)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)

        if appState.targetSpeakerEnrollmentIsRecording,
           AppState.targetSpeakerEnrollmentReadingTexts.indices.contains(appState.targetSpeakerEnrollmentStep) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Sesli oku:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(AppState.targetSpeakerEnrollmentReadingTexts[appState.targetSpeakerEnrollmentStep])
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        }

        if let progress = appState.targetSpeakerPreparationProgress {
            ProgressView(value: progress)
        } else if appState.targetSpeakerEnrollmentIsProcessing {
            ProgressView()
        }
        if !appState.targetSpeakerPreparationMessage.isEmpty {
            Text(loc(appState.targetSpeakerPreparationMessage))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func micProfileButtons(_ mic: TargetSpeakerMic, connected: Bool, enrolling: Bool, stored: Bool) -> some View {
        HStack(spacing: 8) {
            Button(enrolling && appState.targetSpeakerEnrollmentIsRecording
                   ? "Kaydı bitir"
                   : stored && !enrolling ? "Yeniden kaydet" : "Sesimi kaydet") {
                if enrolling && appState.targetSpeakerEnrollmentIsRecording {
                    owLog("[TargetSpeaker] User clicked 'Kaydı bitir' (\(mic)) in SettingsView")
                    appState.stopTargetSpeakerEnrollmentRecording()
                } else {
                    owLog("[TargetSpeaker] User clicked enroll (\(mic)) in SettingsView")
                    if !enrolling {
                        appState.beginTargetSpeakerEnrollment(for: mic)
                    }
                    appState.startTargetSpeakerEnrollmentRecording()
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!connected
                      || appState.targetSpeakerEnrollmentIsProcessing
                      || appState.targetSpeakerSampleIsRecording
                      || appState.targetSpeakerSampleIsProcessing
                      || (appState.targetSpeakerEnrollmentActive && !enrolling))

            if enrolling, let rejected = appState.targetSpeakerRejectedEnrollment,
               !appState.targetSpeakerEnrollmentIsRecording {
                Button("Olduğu gibi kabul et (\(String(format: "%.2f", rejected.score)))") {
                    appState.acceptRejectedTargetSpeakerEnrollment()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(appState.targetSpeakerEnrollmentIsProcessing)
            }

            if enrolling {
                Button("İptal") {
                    owLog("[TargetSpeaker] User clicked 'İptal' enrollment in SettingsView")
                    appState.cancelTargetSpeakerEnrollment()
                }
                .buttonStyle(.plain)
                .font(.caption)
            }

            if stored {
                Button("Sil") {
                    owLog("[TargetSpeaker] User clicked 'Sil' \(mic) profile in SettingsView")
                    if mic == .mac {
                        appState.deleteTargetSpeakerProfile()
                    } else {
                        appState.deleteMicTargetSpeakerProfile(mic)
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)
                .font(.caption)
                .disabled(appState.targetSpeakerEnrollmentIsProcessing)
            }
        }
    }

    // MARK: - Spotify Section

    private var spotifySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Client ID")
                    .font(.caption)
                    .frame(width: 90, alignment: .leading)
                TextField("", text: $spotifyClientID)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .autocorrectionDisabled()
            }

            HStack {
                Text("Client Secret")
                    .font(.caption)
                    .frame(width: 90, alignment: .leading)
                SecureField(spotifyHasStoredSecret ? "••••••••" : "", text: $spotifyClientSecret)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
            }

            HStack(spacing: 8) {
                Button("Kaydet") {
                    saveSpotifyCredentials()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Bağlantıyı test et") {
                    testSpotifyConnection()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(spotifyTestState == .testing)

                Spacer()

                spotifyTestStatusView
            }

            // Only needed to register the app in Spotify's dashboard, before connecting.
            if !spotifyConnected {
                HStack {
                    Text("Redirect URI")
                        .font(.caption)
                        .frame(width: 90, alignment: .leading)
                    Text(SpotifyWebAPI.redirectURI)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 4).fill(.quaternary))
                    Button {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString(SpotifyWebAPI.redirectURI, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.plain)
                    .help("Kopyala")
                }
            }

            spotifyAccountRow
        }
        .onAppear {
            spotifyClientID = SpotifyCredentialsStore.loadClientID()
            spotifyHasStoredSecret = SpotifyCredentialsStore.hasClientSecret()
            spotifyConnected = SpotifyCredentialsStore.hasRefreshToken()
        }
    }

    /// Connect / cancel / disconnect the Spotify account.
    private var spotifyAccountRow: some View {
        HStack(spacing: 8) {
            if spotifyConnected {
                Label("Bağlı", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                Spacer()
                Button("Bağlantıyı kaldır") {
                    disconnectSpotifyAccount()
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)
                .font(.caption)
            } else if spotifyConnectState == .connecting {
                Button("İptal") {
                    cancelSpotifyConnect()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                spotifyConnectStatusView
            } else {
                Button("Spotify hesabını bağla") {
                    connectSpotifyAccount()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                spotifyConnectStatusView
            }
        }
    }

    @ViewBuilder
    private var spotifyConnectStatusView: some View {
        switch spotifyConnectState {
        case .idle:
            EmptyView()
        case .connecting:
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.small)
                Text("Tarayıcıda Spotify girişini tamamlayın...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .failure(let message):
            Label(message, systemImage: "xmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
        }
    }

    @ViewBuilder
    private var spotifyTestStatusView: some View {
        switch spotifyTestState {
        case .idle:
            EmptyView()
        case .testing:
            ProgressView()
                .controlSize(.small)
        case .success:
            Label("Bağlandı", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case .failure(let message):
            Label(message, systemImage: "xmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
        }
    }

    private func saveSpotifyCredentials() {
        let id = spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = spotifyClientSecret.trimmingCharacters(in: .whitespacesAndNewlines)

        // An empty secret field means "keep the existing stored secret" (SecureField never
        // pre-fills with the real value, so re-saving after just editing the Client ID
        // would otherwise wipe the secret). Only overwrite the secret when the user typed
        // a new one.
        var didSave = true
        if secret.isEmpty {
            if !id.isEmpty {
                let existing = SpotifyCredentialsStore.load()
                didSave = SpotifyCredentialsStore.save(clientID: id, clientSecret: existing?.clientSecret ?? "")
            }
        } else {
            didSave = SpotifyCredentialsStore.save(clientID: id, clientSecret: secret)
        }

        spotifyHasStoredSecret = SpotifyCredentialsStore.hasClientSecret()
        spotifyClientSecret = ""

        // Surface a Keychain write failure rather than silently pretending it worked —
        // otherwise every later command fails with a confusing "missing credentials"
        // message instead of the real cause.
        spotifyTestState = didSave ? .idle : .failure("Keychain'e kaydedilemedi")
    }

    private func testSpotifyConnection() {
        spotifyTestState = .testing
        Task {
            // Drop any cached token first: if the user just replaced the credentials, a
            // still-valid old token would make this button report "Bağlandı" without
            // actually checking the new ones.
            await SpotifyWebAPI.shared.invalidateAllCaches()
            do {
                try await SpotifyWebAPI.shared.testConnection()
                await MainActor.run { spotifyTestState = .success }
            } catch let error as SpotifyWebAPI.SpotifyAPIError {
                await MainActor.run { spotifyTestState = .failure(error.userMessage) }
            } catch {
                await MainActor.run { spotifyTestState = .failure("Bilinmeyen hata") }
            }
        }
    }

    /// Authentication opens the system browser. The task remains active in the
    /// dedicated settings window; a notification also reports the outcome if it closes.
    private func connectSpotifyAccount() {
        spotifyConnectState = .connecting
        spotifyConnectTask = Task {
            do {
                try await SpotifyWebAPI.shared.connectUserAccount()
                await MainActor.run {
                    spotifyConnected = true
                    spotifyConnectState = .idle
                }
                postSpotifyConnectNotification(body: "Spotify hesabı bağlandı — beğenilen şarkılar artık aramalarda önceliklendirilecek.")
            } catch is CancellationError {
                // User-initiated via the "İptal" button — not an error to surface.
                await MainActor.run {
                    spotifyConnected = SpotifyCredentialsStore.hasRefreshToken()
                    spotifyConnectState = .idle
                }
            } catch let error as SpotifyWebAPI.SpotifyAPIError {
                await MainActor.run {
                    spotifyConnected = SpotifyCredentialsStore.hasRefreshToken()
                    spotifyConnectState = .failure(error.userMessage)
                }
                postSpotifyConnectNotification(body: "Spotify bağlantısı başarısız: \(error.userMessage)")
            } catch {
                await MainActor.run {
                    spotifyConnected = SpotifyCredentialsStore.hasRefreshToken()
                    spotifyConnectState = .failure("Bilinmeyen hata")
                }
                postSpotifyConnectNotification(body: "Spotify bağlantısı başarısız: bilinmeyen hata")
            }
            spotifyConnectTask = nil
        }
    }

    private func cancelSpotifyConnect() {
        spotifyConnectTask?.cancel()
    }

    private func postSpotifyConnectNotification(body: String) {
        let isError = body.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).contains("başarısız")
        JarvisNotification.post(title: "🎵 Spotify", body: body, isError: isError, identifierPrefix: "spotify-connect")
    }

    private func disconnectSpotifyAccount() {
        Task {
            await SpotifyWebAPI.shared.disconnectUserAccount()
            await MainActor.run {
                spotifyConnected = false
                spotifyConnectState = .idle
            }
        }
    }

    // MARK: - Learned Corrections Section

    private var correctionsSection: some View {
        let store = CorrectionStore.shared
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Düzeltmeleri öğren")
                    .font(.body.weight(.medium))
                Spacer()
                Toggle("", isOn: Binding(
                    get: { store.learningEnabled },
                    set: { store.learningEnabled = $0 }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
            }

            if store.learningEnabled {
                Text("Düzenledikten sonra ⌥⇧C ile düzeltmeleri hemen onaya gönderin.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                correctionCheckpointsSection
            }
        }
    }

    private var correctionCheckpointsSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Kontrol noktaları (sn)")
                    .font(.caption)
                    .foregroundStyle(.primary)
                Spacer()
                TextField("5, 10, 40", text: Binding(
                    get: { checkpointsInput },
                    set: { newValue in
                        checkpointsInput = newValue
                        if let _ = CorrectionEngine.parseCheckpoints(newValue) {
                            DictationSnapshot.shared.checkpointsString = newValue
                            checkpointsWarning = nil
                        } else {
                            checkpointsWarning = "Geçersiz girdi. En fazla 60 adet, 1-300 saniye arası virgülle ayrılmış sayı girin (örn: 1, 2, 3... 30)."
                        }
                    }
                ))
                .textFieldStyle(.roundedBorder)
                .font(.caption)
                .frame(width: 110)
            }

            Text("Yapıştırdıktan sonra düzeltmelerinize bakılan saniyeler.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let warning = checkpointsWarning {
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            checkpointsInput = DictationSnapshot.shared.checkpointsString
        }
    }
}

// MARK: - Corrections tab (settings + approvals)

struct CorrectionsManagementView<Settings: View>: View {
    /// Learning switch and checkpoints, shown above the list.
    let settings: Settings
    @State private var newWrong = ""
    @State private var newRight = ""
    @State private var filter: Filter = .candidate
    @State private var pendingDeleteID: String?
    @State private var retainedStatuses: [String: CorrectionStore.Status] = [:]

    enum Filter: String, CaseIterable, Identifiable {
        case candidate, all, active, disabled
        var id: Self { self }

        var title: String {
            switch self {
            case .candidate: "Bekleyen"
            case .all: "Tümü"
            case .active: "Aktif"
            case .disabled: "Reddedilen"
            }
        }

        var symbol: String {
            switch self {
            case .candidate: "clock.badge.exclamationmark"
            case .all: "square.stack.3d.up"
            case .active: "checkmark.circle"
            case .disabled: "xmark.circle"
            }
        }

        var tint: Color {
            switch self {
            case .candidate: .orange
            case .all: .accentColor
            case .active: .green
            case .disabled: .secondary
            }
        }
    }

    private var records: [CorrectionStore.Record] { CorrectionStore.shared.records }
    private var pendingCount: Int { records.filter { $0.status == .candidate }.count }

    private var filteredRecords: [CorrectionStore.Record] {
        records.filter { record in
            if retainedStatuses[record.id] != nil { return true }
            return switch filter {
            case .candidate: record.status == .candidate
            case .all: true
            case .active: record.status == .active
            case .disabled: record.status == .disabled
            }
        }
        .sorted { left, right in
            let leftPriority = statusPriority(retainedStatuses[left.id] ?? left.status)
            let rightPriority = statusPriority(retainedStatuses[right.id] ?? right.status)
            return leftPriority == rightPriority ? left.lastSeen > right.lastSeen : leftPriority < rightPriority
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 28)
                .padding(.top, 14)
                .padding(.bottom, 18)

            settings
                .settingsSurface()
                .padding(.horizontal, 28)
                .padding(.bottom, 12)

            HStack(spacing: 8) {
                ForEach(Filter.allCases) { option in
                    filterCard(option)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)

            Divider()

            if filteredRecords.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredRecords) { record in
                            correctionCard(record)
                            Divider()
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity)
                }
            }

            Divider()
            manualAddSection
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
                .background(Ink.sidebar)
        }
        .frame(minWidth: 520, minHeight: 420)
        .confirmationDialog(
            "Düzeltme silinsin mi?",
            isPresented: Binding(
                get: { pendingDeleteID != nil },
                set: { if !$0 { pendingDeleteID = nil } }
            )
        ) {
            Button("Düzeltmeyi sil", role: .destructive) {
                if let id = pendingDeleteID { CorrectionStore.shared.delete(id: id) }
                pendingDeleteID = nil
            }
        } message: {
            Text("Bu düzeltme kayıtlı listeden kaldırılacak.")
        }
        .onChange(of: filter) { _, _ in retainedStatuses.removeAll() }
        .onAppear {
            filter = pendingCount > 0 ? .candidate : .all
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Text("Düzeltmeler")
                .font(Ink.title)
                .foregroundStyle(Ink.text)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Label(pendingCount == 0 ? "Bekleyen yok" : "\(pendingCount) bekliyor",
                  systemImage: pendingCount == 0 ? "checkmark.circle" : "clock")
                .font(.caption.weight(.semibold))
                .foregroundStyle(pendingCount == 0 ? Color.green : Color.orange)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background((pendingCount == 0 ? Color.green : Color.orange).opacity(0.10), in: Capsule())
        }
    }

    private func filterCard(_ option: Filter) -> some View {
        let count: Int = {
            switch option {
            case .candidate: pendingCount
            case .all: records.count
            case .active: records.filter { $0.status == .active }.count
            case .disabled: records.filter { $0.status == .disabled }.count
            }
        }()
        let isSelected = filter == option
        return Button {
            filter = option
        } label: {
            HStack(spacing: 6) {
                Text(loc(option.title))
                Text("\(count)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.caption.weight(isSelected ? .semibold : .regular))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(isSelected ? Ink.fill : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(option.title): \(count)")
        .accessibilityValue(isSelected ? "Seçili" : "")
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: filter == .candidate ? "checkmark.seal" : "tray")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.tertiary)
            Text(loc(emptyTitle))
                .font(.headline)
            Text(filter == .candidate
                 ? "Yeni bir düzeltme önerildiğinde burada görünecek."
                 : "Bu durumda kayıtlı bir düzeltme bulunmuyor.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(24)
    }

    private var emptyTitle: String {
        switch filter {
        case .candidate: "Onay bekleyen düzeltme yok"
        case .all: "Henüz düzeltme yok"
        case .active: "Aktif düzeltme yok"
        case .disabled: "Reddedilen düzeltme yok"
        }
    }

    private func correctionCard(_ record: CorrectionStore.Record) -> some View {
        let store = CorrectionStore.shared
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(record.wrong)
                        .foregroundStyle(.secondary)
                        .strikethrough()
                    Image(systemName: "arrow.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(record.right)
                        .fontWeight(.medium)
                }
                .font(.system(size: 13))
                .lineLimit(2)
                .help("\(record.wrong) → \(record.right)")
                Text("\(record.count) gözlem · \(record.appliedCount) uygulama")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            switch record.status {
            case .candidate:
                Button("Onayla") {
                    retainRow(record)
                    store.approve(id: record.id)
                }
                .buttonStyle(.borderedProminent)
                Button("Reddet") {
                    retainRow(record)
                    store.reject(id: record.id)
                }
                .buttonStyle(.bordered)
                Button { store.discard(id: record.id) } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help("Öneriyi kaldır")
                .accessibilityLabel("Öneriyi kaldır")
            case .active, .disabled:
                Toggle(record.status == .active ? "Aktif" : "Kapalı", isOn: Binding(
                    get: { store.records.first(where: { $0.id == record.id })?.status == .active },
                    set: {
                        retainRow(record)
                        store.setDisabled(id: record.id, disabled: !$0)
                    }
                ))
                .toggleStyle(.switch)
                .font(.caption)
                .help("Durum değişince satır 3 saniye burada kalır.")
                Button { pendingDeleteID = record.id } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Düzeltmeyi sil")
                .accessibilityLabel("Düzeltmeyi sil")
            }
        }
        .controlSize(.small)
        .padding(.vertical, 9)
        .task(id: record.status) {
            guard retainedStatuses[record.id] != nil else { return }
            do {
                try await Task.sleep(for: .seconds(3))
                retainedStatuses.removeValue(forKey: record.id)
            } catch {
                // Repeated toggles restart the grace period; leaving the list cancels it.
            }
        }
    }

    private func retainRow(_ record: CorrectionStore.Record) {
        if retainedStatuses[record.id] == nil {
            retainedStatuses[record.id] = record.status
        }
    }

    private var manualAddSection: some View {
        let store = CorrectionStore.shared
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                TextField("Yanlış duyulan", text: $newWrong)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Yanlış duyulan metin")
                Image(systemName: "arrow.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                TextField("Doğru yazım", text: $newRight)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Doğru yazım")
                Button("Ekle") {
                    store.addManual(wrong: newWrong, right: newRight)
                    newWrong = ""
                    newRight = ""
                    filter = .active
                }
                .buttonStyle(.borderedProminent)
                .disabled(newWrong.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || newRight.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func statusPriority(_ status: CorrectionStore.Status) -> Int {
        switch status {
        case .candidate: 0
        case .active: 1
        case .disabled: 2
        }
    }

    private func statusText(_ status: CorrectionStore.Status) -> String {
        switch status {
        case .candidate: "Onay bekliyor"
        case .active: "Aktif"
        case .disabled: "Kapalı"
        }
    }

    private func statusSymbol(_ status: CorrectionStore.Status) -> String {
        switch status {
        case .candidate: "clock"
        case .active: "checkmark.circle"
        case .disabled: "xmark.circle"
        }
    }

    private func statusColor(_ status: CorrectionStore.Status) -> Color {
        switch status {
        case .candidate: .orange
        case .active: .green
        case .disabled: .secondary
        }
    }
}

extension View {
    func settingsSurface(padding: CGFloat = 16) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return self
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .background(Color(nsColor: Ink.dynamic(light: 0xFFFFFF, dark: 0x2E2E2E)), in: shape)
            .overlay(shape.strokeBorder(Ink.hairline, lineWidth: 1).allowsHitTesting(false))
    }
}
