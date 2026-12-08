import Foundation

enum MeetingSummaryMode: String, CaseIterable, Identifiable, Sendable {
    case off, local, cloud

    var id: Self { self }
    var title: String {
        switch self {
        case .off: "Kapalı"
        case .local: "Yerel model"
        case .cloud: "Bulut LLM"
        }
    }
}

/// Meeting mode options, shared by Ayarlar › Toplantı and the meeting window.
enum MeetingSettings {
    static let folderKey = "meetingOutputFolder"
    static let saveAudioKey = "meetingSaveAudio"
    static let systemAudioKey = "meetingCaptureSystemAudio"
    static let summaryKey = "meetingSummaryMode"

    static var defaultFolder: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    static var folder: URL {
        get {
            if let path = UserDefaults.standard.string(forKey: folderKey), !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            return defaultFolder
        }
        set { UserDefaults.standard.set(newValue.path, forKey: folderKey) }
    }

    static var saveAudio: Bool {
        UserDefaults.standard.object(forKey: saveAudioKey) as? Bool ?? false
    }

    static var captureSystemAudio: Bool {
        UserDefaults.standard.object(forKey: systemAudioKey) as? Bool ?? true
    }

    static var summaryMode: MeetingSummaryMode {
        UserDefaults.standard.string(forKey: summaryKey).flatMap(MeetingSummaryMode.init(rawValue:)) ?? .off
    }
}
