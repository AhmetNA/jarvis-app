import SwiftUI
import os
import UserNotifications

enum JarvisNotification {
    /// Results such as "a song started" are useful briefly, but should not accumulate in
    /// Notification Center. Errors remain visible until the user clears them.
    static func post(title: String, body: String, isError: Bool, identifierPrefix: String) {
        let identifier = "\(identifierPrefix)-\(UUID().uuidString)"
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = isError ? .default : nil

        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: identifier, content: content, trigger: nil),
            withCompletionHandler: nil
        )

        guard !isError else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            // Remove both forms in case macOS delayed delivery while the app was busy.
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier])
        }
    }
}

private let owLogDateFormatter: DateFormatter = {
    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    return df
}()

/// `swift test` logs elsewhere: its fake sessions ("test transcript", synthetic enrollments)
/// in the app's log were mistaken for real use while diagnosing wake-word failures.
/// Dictations and replies are in it, so only this user may read it, one left by an older version too.
private let owLogPath: String = {
    let path = NSClassFromString("XCTestCase") != nil ? "/tmp/jarvis-tests.log" : "/tmp/jarvis.log"
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    return path
}()

/// Everything logged while the Mac plays audio (and for 15 s after it stops, so a session's
/// outcome is kept) also goes here: wake, echo cancellation and voice-profile lines of sessions
/// over music, kept across restarts for tuning. Follows the `[MediaActivity]` lines themselves.
private let owPlaybackLogPath = NSClassFromString("XCTestCase") != nil ? nil
    : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Jarvis/muzik-oturumlari.log").path
private let owPlaybackLogUntil = OSAllocatedUnfairLock<Date?>(initialState: nil)

private func owAppend(_ line: String, to path: String) {
    if let fh = FileHandle(forWritingAtPath: path) {
        fh.seekToEndOfFile()
        if let data = line.data(using: .utf8) { fh.write(data) }
        fh.closeFile()
    } else {
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: path, contents: line.data(using: .utf8),
                                       attributes: [.posixPermissions: 0o600])
    }
}

func owLog(_ msg: String) {
    VoiceEventLog.shared.appendToCurrent(msg)
    let now = Date()
    let line = "[\(owLogDateFormatter.string(from: now))] \(msg)\n"
    owAppend(line, to: owLogPath)
    guard let playbackPath = owPlaybackLogPath else { return }
    let duringPlayback = owPlaybackLogUntil.withLock { until -> Bool in
        if msg.hasPrefix("[MediaActivity] Audio playing") { until = .distantFuture }
        else if msg.hasPrefix("[MediaActivity] Audio stopped") { until = now.addingTimeInterval(15) }
        return until.map { now <= $0 } ?? false
    }
    if duringPlayback { owAppend(line, to: playbackPath) }
}

@main
struct JarvisApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        KeychainMigration.run()
        InterfaceLanguage.apply()
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView()
                .environment(AppState.shared)
        } label: {
            HStack(spacing: 4) {
                if let symbol = AppState.shared.menuBarIcon {
                    Image(systemName: symbol)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(AppState.shared.menuBarIconColor)
                } else {
                    Image(nsImage: .jarvisMenuBarLogo)
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Registered via Apple Events rather than SwiftUI's onOpenURL: the app only has a
        // MenuBarExtra scene, which doesn't reliably receive URL opens.
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: string) else { return }
        Task { @MainActor in AppState.shared.handleExternalURL(url) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        owLog("applicationDidFinishLaunching called")
        owLog("[Language] interface=\(InterfaceLanguage.current) strings=\(Bundle.main.preferredLocalizations) sample=\(loc("Genel"))")
        NSApplication.shared.setActivationPolicy(.accessory)

        // Set delegate so notifications show even when app is in foreground
        UNUserNotificationCenter.current().delegate = self

        Task { @MainActor in
            owLog("Starting setup...")
            await AppState.shared.setup()
        }
        AppUpdater.shared.start()
        DispatchQueue.global(qos: .utility).async { PocketVoiceInstaller.syncInstalledFiles() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        owLog("[Jarvis] applicationWillTerminate called — resuming paused media")
        RecordingMediaController.shared.end()
        DamgaNormalizer.shared.stop()
        RecordingMediaController.shared.waitUntilIdle()
        AudioDucker.shared.restoreImmediatelyForTermination()
        // Mics connected while the app ran count as seen now, not at the last device change.
        MainActor.assumeIsolated {
            AppState.shared.updateInputPriority(wasConnected: AppState.shared.availableInputDevices)
        }
    }

    // Show notifications as banners even when the app is active/foreground
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    // Timer notification buttons ("Kapat", "5 dk ertele") and a click on the banner.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let action = response.actionIdentifier
        let id = response.notification.request.identifier
        let category = response.notification.request.content.categoryIdentifier
        Task { @MainActor in
            if category == MeetingDetector.category {
                MeetingDetector.shared.handle(action: action)
            } else {
                TimerManager.shared.handleAction(action, notificationID: id)
            }
            completionHandler()
        }
    }
}
