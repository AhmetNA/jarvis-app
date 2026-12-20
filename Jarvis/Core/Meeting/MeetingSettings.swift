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

/// Which Mac sound a meeting listens to besides the mic. Call apps only keeps music and
/// videos out of the transcript; browsers are needed for Google Meet and other web calls.
enum MeetingSystemAudio: String, CaseIterable, Identifiable, Sendable {
    case off, callApps, callAppsAndBrowsers, all

    var id: Self { self }
    var title: String {
        switch self {
        case .off: "Kapalı"
        case .callApps: "Görüşme uygulamaları"
        case .callAppsAndBrowsers: "Görüşme uygulamaları ve tarayıcılar"
        case .all: "Tüm Mac sesi"
        }
    }

    static let callAppBundleIDs: Set<String> = [
        "us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams", "com.cisco.webexmeetingsapp",
        "com.webex.meetingmanager", "Cisco-Systems.Spark", "com.tinyspeck.slackmacgap", "com.hnc.Discord",
        "com.apple.FaceTime", "com.skype.skype", "net.whatsapp.WhatsApp", "desktop.WhatsApp",
        "ru.keepcoder.Telegram", "org.telegram.desktop",
    ]
    static let browserBundleIDs: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.canary",
        "company.thebrowser.Browser", "com.microsoft.edgemac", "org.mozilla.firefox", "com.brave.Browser",
        "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "app.zen-browser.zen",
    ]

    /// Apps whose sound is captured; nil captures everything.
    var bundleIDs: Set<String>? {
        switch self {
        case .off: []
        case .callApps: Self.callAppBundleIDs
        case .callAppsAndBrowsers: Self.callAppBundleIDs.union(Self.browserBundleIDs)
        case .all: nil
        }
    }
}

/// Meeting mode options, shared by Ayarlar › Toplantı and the meeting window.
enum MeetingSettings {
    static let folderKey = "meetingOutputFolder"
    static let saveAudioKey = "meetingSaveAudio"
    /// Older on/off switch, read once when the new choice was never made.
    static let legacySystemAudioKey = "meetingCaptureSystemAudio"
    static let systemAudioKey = "meetingSystemAudio"
    static let summaryKey = "meetingSummaryMode"
    static let detectCallsKey = "meetingDetectCalls"
    static let correctWordsKey = "meetingCorrectWords"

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

    static var systemAudio: MeetingSystemAudio {
        if let raw = UserDefaults.standard.string(forKey: systemAudioKey), let mode = MeetingSystemAudio(rawValue: raw) {
            return mode
        }
        return UserDefaults.standard.object(forKey: legacySystemAudioKey) as? Bool == false ? .off : .callAppsAndBrowsers
    }

    /// Ask with a notification when a call app starts using the mic.
    static var detectCalls: Bool {
        UserDefaults.standard.object(forKey: detectCallsKey) as? Bool ?? true
    }

    /// After the meeting, the local model fixes misheard words (`MeetingCorrector`).
    static var correctWords: Bool {
        UserDefaults.standard.object(forKey: correctWordsKey) as? Bool ?? true
    }

    static var summaryMode: MeetingSummaryMode {
        UserDefaults.standard.string(forKey: summaryKey).flatMap(MeetingSummaryMode.init(rawValue:)) ?? .off
    }
}
