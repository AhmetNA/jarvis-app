import Foundation
import Observation

/// One-click downloads from Settings › Modeller, with no browser: Ollama itself (the official
/// GitHub release), the SetFit decision models and the fine-tuned Spotify Gemma (both from the
/// public Hugging Face repo `repo`).
///
/// An install made here records which Hub file versions it holds. At launch, newer files on
/// the Hub replace them in the background, so a model published with `tools/hf_upload.sh`
/// reaches users without them doing anything. Installs made by hand (`decision_model/install.sh`,
/// `ollama create`) have no record and are never touched.
@MainActor
@Observable
final class ModelDownloads {
    static let shared = ModelDownloads()
    nonisolated static let repo = "AhmetNA/JarvisModels"

    enum Item: String, CaseIterable, Identifiable {
        case ollama, setfit, spotifyGemma
        var id: String { rawValue }
        var title: String {
            switch self {
            case .ollama: "Ollama (yerel dil modeli çalıştırıcısı)"
            case .setfit: "Karar modeli (SetFit)"
            case .spotifyGemma: "Spotify komut modeli (Jarvis Gemma)"
            }
        }
        var size: String {
            switch self {
            case .ollama: "~100 MB"
            case .setfit: "~250 MB"
            case .spotifyGemma: "~5 GB"
            }
        }
    }

    struct Job {
        var status: String
        var fraction: Double?
    }

    private(set) var jobs: [Item: Job] = [:]
    private(set) var failures: [Item: String] = [:]
    private var warned: Set<String> = []
    private var ollamaProcess: Process?

    // MARK: - State

    nonisolated static func isInstalled(_ item: Item) -> Bool {
        let files = FileManager.default
        switch item {
        case .ollama:
            let home = files.homeDirectoryForCurrentUser.path
            return ownOllama != nil
                || ["/Applications/Ollama.app", home + "/Applications/Ollama.app",
                    "/opt/homebrew/bin/ollama", "/usr/local/bin/ollama"].contains { files.fileExists(atPath: $0) }
        case .setfit:
            let folder = SetFitDecider.supportDirectory
            return files.isExecutableFile(atPath: folder.appendingPathComponent(".venv/bin/python").path)
                && files.fileExists(atPath: folder.appendingPathComponent("server.py").path)
                && files.fileExists(atPath: folder.appendingPathComponent("shared/current/manifest.json").path)
        case .spotifyGemma:
            return SpotifyManager.parserInstalled
        }
    }

    /// "X indirilmemiş — Ayarlar › Modeller'den indirin", once per launch for each `key`.
    func missingNotice(_ key: String, _ message: String) -> String? {
        warned.insert(key).inserted ? message : nil
    }

    // MARK: - Install

    func install(_ item: Item, then done: @escaping @MainActor () async -> Void = {}) {
        guard jobs[item] == nil else { return }
        jobs[item] = Job(status: "Başlıyor…")
        failures[item] = nil
        Task {
            do {
                switch item {
                case .ollama: try await installOllama()
                case .setfit: try await installHubFolder(.setfit)
                case .spotifyGemma: try await installSpotifyGemma()
                }
                owLog("[Models] Installed \(item.rawValue)")
            } catch {
                owLog("[Models] Install \(item.rawValue) failed: \(error.localizedDescription)")
                failures[item] = error.localizedDescription
            }
            jobs[item] = nil
            await done()
        }
    }

    /// At launch: brings models this app downloaded up to the versions on the Hub.
    func updateInstalledModels(then done: @escaping @MainActor () async -> Void) async {
        var updated = false
        for item in [Item.setfit, .spotifyGemma] where !Self.record(item).isEmpty && jobs[item] == nil {
            guard let files = try? await Self.hubFiles(item), !files.isEmpty else { continue }
            let record = Self.record(item)
            guard files.contains(where: { record[$0.path] != $0.oid }) else { continue }
            owLog("[Models] Updating \(item.rawValue) from the Hub")
            jobs[item] = Job(status: "Güncelleniyor…")
            do {
                if item == .setfit {
                    try await installHubFolder(.setfit)
                    if SetFitDecider.isReady { await SetFitDecider.shared.reload() }
                } else {
                    try await installSpotifyGemma()
                }
                updated = true
                owLog("[Models] Updated \(item.rawValue)")
            } catch {
                owLog("[Models] Update \(item.rawValue) failed: \(error.localizedDescription)")
            }
            jobs[item] = nil
        }
        if updated { await done() }
    }

    private func progress(_ item: Item, _ status: String) -> @Sendable (Int64, Int64) -> Void {
        { written, expected in
            Task { @MainActor in
                ModelDownloads.shared.jobs[item] = Job(status: status,
                                                       fraction: expected > 0 ? Double(written) / Double(expected) : nil)
            }
        }
    }

    // MARK: - Ollama

    nonisolated static var ollamaDirectory: URL { JarvisVoice.supportDirectory.appendingPathComponent("ollama") }
    nonisolated static var ownOllama: URL? {
        ["ollama", "bin/ollama"].map { ollamaDirectory.appendingPathComponent($0) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private func installOllama() async throws {
        let downloads = JarvisVoice.supportDirectory.appendingPathComponent("downloads")
        let archive = downloads.appendingPathComponent("ollama-darwin.tgz")
        try await FileDownload.run(URL(string: "https://github.com/ollama/ollama/releases/latest/download/ollama-darwin.tgz")!,
                                   to: archive, progress: progress(.ollama, "İndiriliyor…"))
        jobs[.ollama] = Job(status: "Açılıyor…")
        try? FileManager.default.removeItem(at: Self.ollamaDirectory)
        try FileManager.default.createDirectory(at: Self.ollamaDirectory, withIntermediateDirectories: true)
        try await SetupProcess.run("/usr/bin/tar", ["-xzf", archive.path, "-C", Self.ollamaDirectory.path],
                                   log: downloads.appendingPathComponent("ollama-install.log").path) { _ in }
        try? FileManager.default.removeItem(at: archive)
        guard Self.ownOllama != nil else { throw InstallError("indirilen dosyada ollama yok") }
        jobs[.ollama] = Job(status: "Başlatılıyor…")
        try startOwnOllama()
        for _ in 0..<40 {
            if await LLMCleanup.checkAvailability() { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw InstallError("Ollama başlamadı")
    }

    /// At launch: starts the Ollama this app installed when no Ollama answers.
    func startOwnOllamaIfNeeded() async {
        guard Self.ownOllama != nil, ollamaProcess?.isRunning != true,
              !(await LLMCleanup.checkAvailability()) else { return }
        do {
            try startOwnOllama()
            for _ in 0..<20 {
                if await LLMCleanup.checkAvailability() { return }
                try await Task.sleep(for: .milliseconds(500))
            }
        } catch {
            owLog("[Models] Could not start Ollama: \(error.localizedDescription)")
        }
    }

    private func startOwnOllama() throws {
        guard let binary = Self.ownOllama else { return }
        let logURL = Self.ollamaDirectory.appendingPathComponent("serve.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let process = Process()
        process.executableURL = binary
        process.arguments = ["serve"]
        process.currentDirectoryURL = binary.deletingLastPathComponent()
        if let log = try? FileHandle(forWritingTo: logURL) {
            process.standardOutput = log
            process.standardError = log
        }
        try process.run()
        ollamaProcess = process
        owLog("[Models] Started own Ollama (pid \(process.processIdentifier))")
    }

    // MARK: - Hugging Face

    struct HubFile: Sendable {
        let path: String
        let size: Int64
        /// Changes whenever the file does (git oid, or the LFS sha256 for large files).
        let oid: String
        let sha256: String?
    }

    nonisolated private static func folder(_ item: Item) -> String {
        item == .setfit ? "setfit" : "spotify-gemma"
    }

    nonisolated static func hubFiles(_ item: Item) async throws -> [HubFile] {
        let url = URL(string: "https://huggingface.co/api/models/\(repo)/tree/main/\(folder(item))?recursive=true")!
        let (data, response) = try await URLSession.shared.data(from: url)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw InstallError("Hugging Face HTTP \(code)") }
        let entries = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        return entries.compactMap { entry in
            guard entry["type"] as? String == "file", let path = entry["path"] as? String,
                  let oid = entry["oid"] as? String else { return nil }
            let lfs = entry["lfs"] as? [String: Any]
            let sha256 = lfs?["oid"] as? String
            let size = (entry["size"] as? NSNumber)?.int64Value ?? 0
            return HubFile(path: path, size: size, oid: sha256 ?? oid, sha256: sha256)
        }
    }

    nonisolated private static func hubURL(_ path: String) -> URL {
        URL(string: "https://huggingface.co/\(repo)/resolve/main/\(path)")!
    }

    /// Which Hub file versions an install made here holds: path → oid.
    nonisolated private static func recordURL(_ item: Item) -> URL {
        JarvisVoice.supportDirectory.appendingPathComponent("models-installed/\(item.rawValue).json")
    }
    nonisolated static func record(_ item: Item) -> [String: String] {
        guard let data = try? Data(contentsOf: recordURL(item)) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: String]) ?? [:]
    }
    nonisolated private static func saveRecord(_ item: Item, _ record: [String: String]) throws {
        let url = recordURL(item)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]).write(to: url)
    }

    /// SetFit: the Hub's `setfit/` folder is the decision server folder (server.py,
    /// requirements.txt, all_decisions_cloud/, shared/current/). Only changed files download.
    private func installHubFolder(_ item: Item) async throws {
        let destination = SetFitDecider.supportDirectory
        let prefix = Self.folder(item) + "/"
        let files = try await Self.hubFiles(item)
        guard files.contains(where: { $0.path.hasSuffix("server.py") }) else {
            throw InstallError("Hugging Face'te model yok")
        }
        var record = Self.record(item)
        let changed = files.filter { record[$0.path] != $0.oid }
        let total = max(changed.reduce(0) { $0 + $1.size }, 1)
        var done: Int64 = 0
        for file in changed {
            let target = destination.appendingPathComponent(String(file.path.dropFirst(prefix.count)))
            let before = done
            try await FileDownload.run(Self.hubURL(file.path), to: target) { written, _ in
                Task { @MainActor in
                    ModelDownloads.shared.jobs[item] = Job(status: "İndiriliyor…", fraction: Double(before + written) / Double(total))
                }
            }
            done += file.size
            record[file.path] = file.oid
            try Self.saveRecord(item, record)
        }
        for path in record.keys where !files.contains(where: { $0.path == path }) {
            try? FileManager.default.removeItem(at: destination.appendingPathComponent(String(path.dropFirst(prefix.count))))
            record[path] = nil
        }
        try Self.saveRecord(item, record)

        let python = destination.appendingPathComponent(".venv/bin/python")
        let requirementsChanged = changed.contains { $0.path.hasSuffix("requirements.txt") }
        guard requirementsChanged || !FileManager.default.isExecutableFile(atPath: python.path) else { return }
        jobs[item] = Job(status: "Python ortamı kuruluyor…")
        let log = destination.appendingPathComponent("install.log").path
        let show: @Sendable (String) -> Void = { line in
            Task { @MainActor in ModelDownloads.shared.jobs[item] = Job(status: line) }
        }
        let uv = try await SetupProcess.ensureUV(log: log, onLine: show)
        try await SetupProcess.run(uv.path, ["venv", "--allow-existing", "--python", "3.12", ".venv"],
                                   log: log, directory: destination, onLine: show)
        try await SetupProcess.run(uv.path, ["pip", "install", "--python", python.path, "-r", "requirements.txt"],
                                   log: log, directory: destination, onLine: show)
    }

    /// The fine-tuned Spotify Gemma: a GGUF plus `ollama.json` (template, renderer, parser,
    /// parameters), handed to the running Ollama under `SpotifyRequestParser.parserModel`.
    private func installSpotifyGemma() async throws {
        guard await LLMCleanup.checkAvailability() else { throw InstallError("önce Ollama'yı indirin") }
        let files = try await Self.hubFiles(.spotifyGemma)
        guard let gguf = files.first(where: { $0.path.hasSuffix(".gguf") }), let digest = gguf.sha256,
              let config = files.first(where: { $0.path.hasSuffix("ollama.json") }) else {
            throw InstallError("Hugging Face'te model yok")
        }
        let downloads = JarvisVoice.supportDirectory.appendingPathComponent("downloads")
        let configFile = downloads.appendingPathComponent("spotify-gemma-ollama.json")
        try await FileDownload.run(Self.hubURL(config.path), to: configFile) { _, _ in }
        var body = try JSONSerialization.jsonObject(with: Data(contentsOf: configFile)) as? [String: Any] ?? [:]
        try? FileManager.default.removeItem(at: configFile)

        let ollama = URL(string: "http://localhost:11434")!
        let blob = ollama.appendingPathComponent("api/blobs/sha256:\(digest)")
        var head = URLRequest(url: blob)
        head.httpMethod = "HEAD"
        let known = (try? await URLSession.shared.data(for: head)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode } == 200
        if !known {
            let model = downloads.appendingPathComponent("spotify-gemma.gguf")
            defer { try? FileManager.default.removeItem(at: model) }
            try await FileDownload.run(Self.hubURL(gguf.path), to: model, progress: progress(.spotifyGemma, "İndiriliyor…"))
            jobs[.spotifyGemma] = Job(status: "Ollama'ya ekleniyor…")
            var upload = URLRequest(url: blob, timeoutInterval: 3600)
            upload.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.upload(for: upload, fromFile: model)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 || code == 201 else { throw InstallError("Ollama HTTP \(code)") }
        }
        jobs[.spotifyGemma] = Job(status: "Ollama'ya ekleniyor…")
        body["model"] = SpotifyRequestParser.parserModel
        body["files"] = ["model.gguf": "sha256:\(digest)"]
        body["stream"] = false
        var create = URLRequest(url: ollama.appendingPathComponent("api/create"), timeoutInterval: 600)
        create.httpMethod = "POST"
        create.setValue("application/json", forHTTPHeaderField: "Content-Type")
        create.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: create)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw InstallError(message ?? "Ollama modeli oluşturamadı")
        }
        try Self.saveRecord(.spotifyGemma, [gguf.path: gguf.oid, config.path: config.oid])
        await SpotifyManager.refreshParserInstalled()
    }
}

/// One file download with progress, moved to `destination` when complete.
final class FileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @Sendable (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var finishError: Error?
    private var lastReport = Date.distantPast

    private init(destination: URL, progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    static func run(_ url: URL, to destination: URL,
                    progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        let download = FileDownload(destination: destination, progress: progress)
        let session = URLSession(configuration: .default, delegate: download, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            download.continuation = continuation
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard Date().timeIntervalSince(lastReport) > 0.25 else { return }
        lastReport = Date()
        progress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            finishError = InstallError("indirilemedi (HTTP \(code))")
            return
        }
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            finishError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error ?? finishError {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
        continuation = nil
    }
}
