import SwiftUI

/// Shown in Settings when the selected Ollama model isn't on this Mac: one button downloads it.
struct OllamaModelInstallRow: View {
    @Environment(AppState.self) private var appState
    private var puller: OllamaPuller { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !appState.ollamaAvailable {
                HStack {
                    Text("Ollama kurulu değil ya da çalışmıyor.")
                        .font(.caption).foregroundStyle(.orange)
                    Button("Ollama'yı indir") { NSWorkspace.shared.open(URL(string: "https://ollama.com/download")!) }
                        .controlSize(.small)
                    Button("Yeniden dene") { Task { await appState.refreshOllamaStatus() } }
                        .controlSize(.small)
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
