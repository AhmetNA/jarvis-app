import SwiftUI

/// Shown in Settings when the selected Ollama model isn't on this Mac: one button downloads it.
struct OllamaModelInstallRow: View {
    @Environment(AppState.self) private var appState
    private var puller: OllamaPuller { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !appState.ollamaAvailable {
                if ModelDownloads.isInstalled(.ollama) {
                    HStack {
                        Text("Ollama çalışmıyor.")
                            .font(.caption).foregroundStyle(.orange)
                        Button("Yeniden dene") { Task { await appState.refreshOllamaStatus() } }
                            .controlSize(.small)
                    }
                } else {
                    ModelDownloadRow(item: .ollama)
                }
            } else if let pulling = puller.model {
                Text("\(pulling) indiriliyor — \(puller.status ?? "")")
                    .font(.caption).foregroundStyle(.secondary)
                if let fraction = puller.fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView().controlSize(.small)
                }
            } else {
                HStack {
                    Text("Seçili model bu Mac'te yok.")
                        .font(.caption).foregroundStyle(.orange)
                    Button("İndir") {
                        puller.pull(appState.ollamaModel) { await appState.refreshOllamaStatus() }
                    }
                    .controlSize(.small)
                }
            }
            if let failure = puller.failure {
                Text("İndirilemedi: \(failure)")
                    .font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Shown in Settings when Pocket TTS is the chosen voice but isn't installed yet.
struct PocketVoiceInstallRow: View {
    private var installer: PocketVoiceInstaller { .shared }

    var body: some View {
        if !PocketVoiceInstaller.isInstalled || installer.installing || installer.failure != nil {
            VStack(alignment: .leading, spacing: 4) {
                if installer.installing {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(installer.status ?? "Kuruluyor…")
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else if PocketVoiceInstaller.canInstall {
                    HStack {
                        Text("Ses kurulu değil; kurulana kadar Jarvis sessiz cevap verir.")
                            .font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Kur (~1 GB)") { installer.install() }
                            .controlSize(.small)
                    }
                }
                if let failure = installer.failure {
                    Text("Kurulamadı: \(failure)")
                        .font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Settings › Modeller: everything Jarvis downloads, one button each.
struct ModelDownloadsSection: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(ModelDownloads.Item.allCases) { item in
                ModelDownloadRow(item: item)
            }
        }
    }
}

struct ModelDownloadRow: View {
    @Environment(AppState.self) private var appState
    let item: ModelDownloads.Item
    private var downloads: ModelDownloads { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(loc(item.title))
                Spacer()
                if let job = downloads.jobs[item] {
                    Text(job.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else if installed {
                    Label("İndirildi", systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(.green)
                } else {
                    Button(String(format: loc("İndir (%@)"), item.size)) {
                        downloads.install(item) { await finished() }
                    }
                    .controlSize(.small)
                    .disabled(item == .spotifyGemma && !appState.ollamaAvailable)
                }
            }
            if let job = downloads.jobs[item] {
                if let fraction = job.fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            } else if item == .spotifyGemma && !installed && !appState.ollamaAvailable {
                Text("Önce Ollama'yı indirin.").font(.caption).foregroundStyle(.secondary)
            }
            if let failure = downloads.failures[item] {
                Text(String(format: loc("İndirilemedi: %@"), failure))
                    .font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var installed: Bool {
        switch item {
        case .ollama: appState.ollamaAvailable || ModelDownloads.isInstalled(.ollama)
        case .spotifyGemma: appState.spotifyParserInstalled
        case .setfit: appState.setFitStatus.hasPrefix(loc("Hazır")) || ModelDownloads.isInstalled(.setfit)
        }
    }

    private func finished() async {
        switch item {
        case .ollama, .spotifyGemma: await appState.refreshOllamaStatus()
        case .setfit: appState.applyDecisionEngine()
        }
    }
}
