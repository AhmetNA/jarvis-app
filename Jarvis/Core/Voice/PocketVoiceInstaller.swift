import Foundation
import Observation

/// Installs the default Pocket TTS voice from Settings. The app carries
/// `servers/tts_pocket_server` (setup.sh, server.py, requirements.txt) and the Jarvis
/// reference clip in its Resources; installing gets `uv` if the Mac has none (into
/// `Application Support/Jarvis/bin`) and runs that setup.sh, which builds the venv and
/// downloads the model (~1 GB in all). After an app update, `syncInstalledFiles()` copies the
/// new server.py over the installed one.
@MainActor
@Observable
final class PocketVoiceInstaller {
    static let shared = PocketVoiceInstaller()

    private(set) var installing = false
    /// The last line setup.sh printed while installing.
    private(set) var status: String?
    private(set) var failure: String?

    nonisolated static var bundledServers: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("servers")
    }
    nonisolated static var installDirectory: URL {
        JarvisVoice.supportDirectory.appendingPathComponent("tts-pocket")
    }
    nonisolated static var logPath: String {
        JarvisVoice.supportDirectory.appendingPathComponent("tts-pocket-install.log").path
    }

    nonisolated static var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: installDirectory.appendingPathComponent(".venv/bin/python").path)
            && FileManager.default.fileExists(atPath: installDirectory.appendingPathComponent("server.py").path)
    }

    nonisolated static var canInstall: Bool {
        guard let servers = bundledServers else { return false }
        return FileManager.default.fileExists(atPath: servers.appendingPathComponent("tts_pocket_server/setup.sh").path)
    }

    func install() {
        guard !installing, let servers = Self.bundledServers else { return }
        installing = true
        failure = nil
        status = "Başlıyor…"
        Task {
            do {
                let uv = try await ensureUV()
                status = "Ses kuruluyor…"
                try await runLogged("/bin/bash", [servers.appendingPathComponent("tts_pocket_server/setup.sh").path],
                                    path: uv.deletingLastPathComponent().path)
                owLog("[Voice] Pocket TTS installed from Settings")
                status = nil
                installing = false
                await LocalPocketTTSProvider.shared.prepare()
            } catch {
                owLog("[Voice] Pocket TTS install failed: \(error.localizedDescription). Log: \(Self.logPath)")
                failure = error.localizedDescription
                status = nil
                installing = false
            }
        }
    }

    private func ensureUV() async throws -> URL {
        try await SetupProcess.ensureUV(log: Self.logPath, onLine: Self.show)
    }

    private func runLogged(_ tool: String, _ arguments: [String], path: String) async throws {
        try await SetupProcess.run(tool, arguments, log: Self.logPath, path: path, onLine: Self.show)
    }

    private nonisolated static func show(_ line: String) {
        Task { @MainActor in PocketVoiceInstaller.shared.status = line }
    }

    /// Keeps an installed voice's server.py and reference clip in step with this app version.
    nonisolated static func syncInstalledFiles() {
        guard isInstalled, let servers = bundledServers else { return }
        let files = [servers.appendingPathComponent("tts_pocket_server/server.py"),
                     servers.appendingPathComponent("tts_server/jarvis_ref.wav")]
        for source in files {
            guard let new = FileManager.default.contents(atPath: source.path) else { continue }
            let destination = installDirectory.appendingPathComponent(source.lastPathComponent)
            if FileManager.default.contents(atPath: destination.path) != new {
                try? new.write(to: destination)
                owLog("[Voice] Updated installed Pocket TTS \(source.lastPathComponent)")
            }
        }
    }
}
