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

    /// uv from Homebrew or an earlier install; otherwise Astral's installer puts it in
    /// `Application Support/Jarvis/bin` without touching shell profiles.
    private func ensureUV() async throws -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let own = JarvisVoice.supportDirectory.appendingPathComponent("bin")
        let candidates = [own.appendingPathComponent("uv").path, "/opt/homebrew/bin/uv", "/usr/local/bin/uv", home + "/.local/bin/uv"]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return URL(fileURLWithPath: found)
        }
        status = "uv indiriliyor…"
        try await runLogged("/bin/sh", ["-c", "curl -LsSf https://astral.sh/uv/install.sh | sh"], path: "",
                            extraEnvironment: ["UV_INSTALL_DIR": own.path, "UV_NO_MODIFY_PATH": "1"])
        let uv = own.appendingPathComponent("uv")
        guard FileManager.default.isExecutableFile(atPath: uv.path) else { throw InstallError("uv kurulamadı") }
        return uv
    }

    /// Runs a tool, appending its output to the install log and showing its latest line.
    private func runLogged(_ tool: String, _ arguments: [String], path: String,
                           extraEnvironment: [String: String] = [:]) async throws {
        try FileManager.default.createDirectory(at: JarvisVoice.supportDirectory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: Self.logPath) {
            FileManager.default.createFile(atPath: Self.logPath, contents: nil)
        }
        let log = try FileHandle(forWritingTo: URL(fileURLWithPath: Self.logPath))
        log.seekToEndOfFile()
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        let base = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        environment["PATH"] = path.isEmpty ? base : path + ":" + base
        environment.merge(extraEnvironment) { $1 }
        process.environment = environment
        process.standardOutput = pipe
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            log.write(data)
            let last = String(decoding: data, as: UTF8.self)
                .split(whereSeparator: \.isNewline).last.map(String.init)?
                .trimmingCharacters(in: .whitespaces)
            if let last, !last.isEmpty {
                Task { @MainActor in PocketVoiceInstaller.shared.status = String(last.prefix(90)) }
            }
        }
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        try? log.close()
        guard status == 0 else { throw InstallError("kurulum yarıda kaldı (kod \(status)); ayrıntı: \(Self.logPath)") }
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
