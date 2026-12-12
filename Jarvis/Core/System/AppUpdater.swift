import AppKit
import Observation
import Security

/// Checks GitHub for a newer Jarvis release and installs it on request. The check runs a
/// minute after launch and every 6 hours; the menu shows "Güncelleme var" when one is found.
/// Installing downloads the release zip, accepts it only when it is signed with the same
/// certificate as the running app (a different signature would make macOS ask for the
/// microphone and accessibility permissions again), then a small shell helper waits for
/// Jarvis to quit, swaps the app and opens the new one.
@MainActor
@Observable
final class AppUpdater {
    static let shared = AppUpdater()

    struct Release: Equatable {
        let version: String
        let zipURL: URL
    }

    private(set) var available: Release?
    private(set) var installing = false
    /// Progress or the last failure, shown under the menu row.
    private(set) var status: String?

    private static let latestURL = URL(string: "https://api.github.com/repos/AhmetNA/jarvis-app/releases/latest")!
    private static let assetName = "Jarvis-arm64.zip"
    private var loop: Task<Void, Never>?

    nonisolated static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }

    func check() async {
        var request = URLRequest(url: Self.latestURL, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String else { return }
            let assets = json["assets"] as? [[String: Any]] ?? []
            guard let zip = assets.first(where: { $0["name"] as? String == Self.assetName }),
                  let link = zip["browser_download_url"] as? String, let url = URL(string: link),
                  Self.isNewer(tag, than: Self.currentVersion) else {
                available = nil
                return
            }
            if available?.version != tag { owLog("[Update] \(tag) available (running \(Self.currentVersion))") }
            available = Release(version: tag, zipURL: url)
        } catch {
            owLog("[Update] Check failed: \(error.localizedDescription)")
        }
    }

    /// "v1.3" > "1.2.0". Tags that aren't plain version numbers never count as newer.
    nonisolated static func isNewer(_ tag: String, than current: String) -> Bool {
        guard let new = numbers(tag), let old = numbers(current) else { return false }
        for i in 0..<max(new.count, old.count) {
            let a = i < new.count ? new[i] : 0, b = i < old.count ? old[i] : 0
            if a != b { return a > b }
        }
        return false
    }

    private nonisolated static func numbers(_ version: String) -> [Int]? {
        let trimmed = version.hasPrefix("v") ? String(version.dropFirst()) : version
        let parts = trimmed.split(separator: ".").map { Int($0) }
        guard !parts.isEmpty, !parts.contains(nil) else { return nil }
        return parts.compactMap { $0 }
    }

    // MARK: - Install

    func install() {
        guard let release = available, !installing else { return }
        installing = true
        status = "İndiriliyor…"
        Task {
            do {
                try await performInstall(release)
            } catch {
                owLog("[Update] Install failed: \(error)")
                status = "Güncellenemedi: \(error.localizedDescription)"
                installing = false
            }
        }
    }

    private func performInstall(_ release: Release) async throws {
        let target = Bundle.main.bundleURL
        guard FileManager.default.isWritableFile(atPath: target.deletingLastPathComponent().path) else {
            throw InstallError("\(target.deletingLastPathComponent().path) klasörüne yazılamıyor")
        }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

        let (download, _) = try await URLSession.shared.download(from: release.zipURL)
        let zip = work.appendingPathComponent(Self.assetName)
        try FileManager.default.moveItem(at: download, to: zip)

        status = "Hazırlanıyor…"
        let unpacked = work.appendingPathComponent("app")
        try await Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
        guard let newApp = try FileManager.default.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" }) else {
            throw InstallError("indirilen dosyada uygulama yok")
        }

        guard let newCert = Self.signingCertificate(of: newApp) else {
            throw InstallError("yeni sürümün imzası doğrulanamadı")
        }
        guard newCert == Self.signingCertificate(of: target) else {
            throw InstallError("yeni sürüm farklı bir sertifikayla imzalanmış; install.sh ile güncelleyin")
        }

        // Waits for Jarvis to quit, keeps the old app until the copy succeeds, then opens the new one.
        let script = """
        while kill -0 "$JARVIS_PID" 2>/dev/null; do sleep 0.2; done
        rm -rf "$OLD_APP"
        mv "$TARGET_APP" "$OLD_APP" || exit 1
        if ditto "$NEW_APP" "$TARGET_APP"; then rm -rf "$OLD_APP"; else rm -rf "$TARGET_APP"; mv "$OLD_APP" "$TARGET_APP"; fi
        open "$TARGET_APP"
        rm -rf "$WORK_DIR"
        """
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", script]
        helper.environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "JARVIS_PID": "\(ProcessInfo.processInfo.processIdentifier)",
            "TARGET_APP": target.path,
            "OLD_APP": work.appendingPathComponent("old.app").path,
            "NEW_APP": newApp.path,
            "WORK_DIR": work.path
        ]
        try helper.run()
        owLog("[Update] Installing \(release.version); quitting")
        NSApp.terminate(nil)
    }

    /// The leaf certificate of a validly signed app, or nil (unsigned, ad-hoc or broken).
    nonisolated static func signingCertificate(of app: URL) -> Data? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil) == errSecSuccess
        else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let certificates = (info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first else { return nil }
        return SecCertificateCopyData(leaf) as Data
    }

    private static func run(_ tool: String, _ arguments: [String]) async throws {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw InstallError("\((tool as NSString).lastPathComponent) çıkış kodu \(process.terminationStatus)")
            }
        }.value
    }
}

struct InstallError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
