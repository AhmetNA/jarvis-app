import Foundation

/// Runs the tools an in-app install needs (uv, setup scripts, tar), appending their output to
/// an install log and handing the latest printed line to the caller for Settings.
enum SetupProcess {
    /// uv from Homebrew or an earlier install; otherwise Astral's installer puts it in
    /// `Application Support/Jarvis/bin` without touching shell profiles.
    static func ensureUV(log: String, onLine: @escaping @Sendable (String) -> Void) async throws -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let own = JarvisVoice.supportDirectory.appendingPathComponent("bin")
        let candidates = [own.appendingPathComponent("uv").path, "/opt/homebrew/bin/uv", "/usr/local/bin/uv", home + "/.local/bin/uv"]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return URL(fileURLWithPath: found)
        }
        onLine("uv indiriliyor…")
        try await run("/bin/sh", ["-c", "curl -LsSf https://astral.sh/uv/install.sh | sh"], log: log,
                      extraEnvironment: ["UV_INSTALL_DIR": own.path, "UV_NO_MODIFY_PATH": "1"], onLine: onLine)
        let uv = own.appendingPathComponent("uv")
        guard FileManager.default.isExecutableFile(atPath: uv.path) else { throw InstallError("uv kurulamadı") }
        return uv
    }

    /// Runs a tool, appending its output to `log` and passing on its latest line.
    static func run(_ tool: String, _ arguments: [String], log logPath: String, path: String = "",
                    directory: URL? = nil, extraEnvironment: [String: String] = [:],
                    onLine: @escaping @Sendable (String) -> Void) async throws {
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: logPath).deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: logPath) {
            FileManager.default.createFile(atPath: logPath, contents: nil)
        }
        let log = try FileHandle(forWritingTo: URL(fileURLWithPath: logPath))
        log.seekToEndOfFile()
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        if let directory { process.currentDirectoryURL = directory }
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
            if let last, !last.isEmpty { onLine(String(last.prefix(90))) }
        }
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        try? log.close()
        guard status == 0 else { throw InstallError("kurulum yarıda kaldı (kod \(status)); ayrıntı: \(logPath)") }
    }
}
