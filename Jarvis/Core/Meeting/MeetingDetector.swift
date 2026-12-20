import AppKit
import CoreAudio
import UserNotifications

/// Notices a call starting (Zoom, Teams, Google Meet in a browser…) by which apps hold a mic
/// open, and asks with a notification whether to record it. Never starts a meeting by itself.
@MainActor
final class MeetingDetector {
    static let shared = MeetingDetector()

    static let category = "jarvis.meeting.detected"
    static let recordAction = "jarvis.meeting.record"
    private static let notificationPrefix = "meeting-detected-"
    private static let insideApp = Bundle.main.bundleURL.pathExtension == "app"
    /// A mic held this long counts as a call, so a short voice search does not ask.
    static let settleSeconds: TimeInterval = 4

    struct MicUser: Equatable {
        let pid: pid_t
        let bundleID: String
    }

    /// Bundle id prefixes of apps whose mic use means a call. Browsers hold the mic for Google
    /// Meet, Teams and Zoom on the web; their audio runs in helper processes, hence prefixes.
    /// Safari's mic runs in `com.apple.WebKit.GPU`.
    static let callApps: [(prefix: String, name: String)] = [
        ("us.zoom", "Zoom"), ("com.microsoft.teams", "Teams"), ("com.cisco", "Webex"),
        ("Cisco-Systems", "Webex"), ("com.webex", "Webex"), ("com.tinyspeck.slackmacgap", "Slack"),
        ("com.hnc.Discord", "Discord"), ("com.apple.FaceTime", "FaceTime"), ("com.apple.avconferenced", "FaceTime"),
        ("com.skype", "Skype"), ("net.whatsapp", "WhatsApp"), ("desktop.WhatsApp", "WhatsApp"),
        ("ru.keepcoder.Telegram", "Telegram"), ("org.telegram", "Telegram"),
        ("com.google.Chrome", "Chrome"), ("com.apple.Safari", "Safari"), ("com.apple.WebKit.GPU", "Safari"),
        ("company.thebrowser", "Arc"), ("com.microsoft.edgemac", "Edge"), ("org.mozilla.firefox", "Firefox"),
        ("com.brave.Browser", "Brave"), ("com.operasoftware", "Opera"), ("com.vivaldi", "Vivaldi"),
        ("app.zen-browser", "Zen"),
    ]

    /// Names of the call apps among the mic users, without Jarvis itself.
    nonisolated static func callAppNames(_ users: [MicUser], ownPID: pid_t) -> Set<String> {
        Set(users.compactMap { user in
            guard user.pid != ownPID else { return nil }
            return callApps.first { user.bundleID.hasPrefix($0.prefix) }?.name
        })
    }

    private var timer: Timer?
    /// When each call app was first seen holding the mic, in its current stretch.
    private var seen: [String: Date] = [:]
    /// Asked about (or already being recorded) until the app lets go of the mic.
    private var handled: Set<String> = []

    func start() {
        guard Self.insideApp, timer == nil else { return }
        let record = UNNotificationAction(identifier: Self.recordAction, title: "Kaydet")
        let category = UNNotificationCategory(identifier: Self.category, actions: [record], intentIdentifiers: [])
        Task {
            let center = UNUserNotificationCenter.current()
            let others = await center.notificationCategories().filter { $0.identifier != Self.category }
            center.setNotificationCategories(others.union([category]))
        }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            Task { @MainActor in MeetingDetector.shared.tick() }
        }
    }

    private func tick(now: Date = Date()) {
        guard MeetingSettings.detectCalls else {
            seen.removeAll()
            return
        }
        let names = Self.callAppNames(Self.micUsers(), ownPID: ProcessInfo.processInfo.processIdentifier)
        for name in Set(seen.keys).subtracting(names) {
            seen[name] = nil
            if handled.remove(name) != nil {
                owLog("[MeetingDetect] \(name) released the mic")
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.notificationPrefix + name])
            }
        }
        let recording = AppState.shared.meetingActive
        for name in names {
            if seen[name] == nil { seen[name] = now }
            guard !handled.contains(name) else { continue }
            if recording {
                handled.insert(name)
            } else if now.timeIntervalSince(seen[name]!) >= Self.settleSeconds {
                handled.insert(name)
                ask(name)
            }
        }
    }

    private func ask(_ name: String) {
        owLog("[MeetingDetect] \(name) holds the mic: asking to record")
        let content = UNMutableNotificationContent()
        content.title = "Görüşme algılandı"
        content.body = "\(name) mikrofonu kullanıyor. Toplantı kaydı başlatılsın mı?"
        content.categoryIdentifier = Self.category
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: Self.notificationPrefix + name, content: content, trigger: nil),
            withCompletionHandler: nil
        )
    }

    /// "Kaydet" on the notification; a click on the banner only opens the meeting window.
    func handle(action: String) {
        owLog("[MeetingDetect] Notification action \(action)")
        if action == Self.recordAction {
            AppState.shared.startMeeting()
        } else if action == UNNotificationDefaultActionIdentifier {
            MeetingWindowController.shared.show()
        }
    }

    /// Processes that have a mic input running right now (macOS 14.2+ Core Audio process objects).
    nonisolated static func micUsers() -> [MicUser] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return [] }
        return objects.compactMap { object in
            var running: UInt32 = 0
            guard read(object, kAudioProcessPropertyIsRunningInput, &running), running != 0 else { return nil }
            var pid: pid_t = 0
            guard read(object, kAudioProcessPropertyPID, &pid) else { return nil }
            var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var bundle: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(object, &address, 0, nil, &bundleSize, &bundle) == noErr,
                  let id = bundle?.takeRetainedValue() as String?, !id.isEmpty else { return nil }
            return MicUser(pid: pid, bundleID: id)
        }
    }

    /// Input devices the call apps' processes are capturing from right now (not Jarvis), so a
    /// meeting records the mic the call itself uses.
    nonisolated static func callInputDeviceIDs(ownPID: pid_t) -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return [] }
        var result: [AudioDeviceID] = []
        for object in objects {
            var running: UInt32 = 0
            guard read(object, kAudioProcessPropertyIsRunningInput, &running), running != 0 else { continue }
            var pid: pid_t = 0
            guard read(object, kAudioProcessPropertyPID, &pid), pid != ownPID else { continue }
            var bundleAddress = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID,
                                                           mScope: kAudioObjectPropertyScopeGlobal,
                                                           mElement: kAudioObjectPropertyElementMain)
            var bundle: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(object, &bundleAddress, 0, nil, &bundleSize, &bundle) == noErr,
                  let id = bundle?.takeRetainedValue() as String?,
                  callApps.contains(where: { id.hasPrefix($0.prefix) }) else { continue }
            var devicesAddress = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyDevices,
                                                            mScope: kAudioObjectPropertyScopeInput,
                                                            mElement: kAudioObjectPropertyElementMain)
            var devicesSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(object, &devicesAddress, 0, nil, &devicesSize) == noErr,
                  devicesSize > 0 else { continue }
            var devices = [AudioDeviceID](repeating: 0, count: Int(devicesSize) / MemoryLayout<AudioDeviceID>.size)
            guard AudioObjectGetPropertyData(object, &devicesAddress, 0, nil, &devicesSize, &devices) == noErr else { continue }
            result.append(contentsOf: devices.filter { !result.contains($0) })
        }
        return result
    }

    private nonisolated static func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    }
}
