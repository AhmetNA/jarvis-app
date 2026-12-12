import Foundation
import Observation

/// Downloads an Ollama model from Settings (`POST /api/pull`), so nobody has to run
/// `ollama pull` in a terminal. Lives outside the view so a download keeps going and keeps
/// its progress while Settings is closed.
@MainActor
@Observable
final class OllamaPuller {
    static let shared = OllamaPuller()

    /// The model being downloaded, if any.
    private(set) var model: String?
    /// 0…1 while layers download; nil while Ollama reports no size.
    private(set) var fraction: Double?
    private(set) var status: String?
    private(set) var failure: String?

    func pull(_ model: String, then done: @escaping @MainActor () async -> Void) {
        guard self.model == nil else { return }
        self.model = model
        fraction = nil
        failure = nil
        status = "Başlıyor…"
        Task {
            do {
                try await download(model)
                owLog("[Ollama] Pulled \(model)")
            } catch {
                owLog("[Ollama] Pull \(model) failed: \(error.localizedDescription)")
                failure = error.localizedDescription
            }
            self.model = nil
            status = nil
            fraction = nil
            await done()
        }
    }

    private func download(_ model: String) async throws {
        var request = URLRequest(url: URL(string: "http://localhost:11434/api/pull")!, timeoutInterval: 3600)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "stream": true])
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw InstallError("Ollama HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        for try await line in bytes.lines {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let error = json["error"] as? String { throw InstallError(error) }
            if let total = json["total"] as? Double, total > 0, let completed = json["completed"] as? Double {
                fraction = completed / total
            }
            if let text = json["status"] as? String { status = text }
        }
    }
}
