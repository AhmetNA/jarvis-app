import AppKit

/// Four fingers resting on the trackpad work like a held Fn key. Recording starts once the
/// fingers have rested for `startDelay`; a hold shorter than `minHold`, fingers that slide (a system swipe or
/// pinch) or a fifth finger throw the recording away instead of transcribing it.
///
/// The public API only reports touches to our own focused window, so raw contacts come from the
/// private MultitouchSupport framework (as in BetterTouchTool, MiddleClick). Undocumented: if a
/// macOS update changes it, the gesture simply never fires.
final class TrackpadHold {
    static let shared = TrackpadHold()

    /// Called on the main thread. `onConfirmed`: four still fingers for `minHold` — a real hold,
    /// not a swipe; until then the recording stays hidden.
    var onBegan: (() -> Void)?
    var onConfirmed: (() -> Void)?
    var onEnded: ((_ discard: Bool) -> Void)?

    private static let fingerCount = 4
    private static let minHold: Double = 0.30
    /// Nothing starts before this, so a system swipe doesn't open the microphone: 84% of 1005
    /// discarded gestures ended within it (16–21 Dec 2026).
    private static let startDelay: Double = 0.15
    /// Normalized trackpad units (0…1): beyond this a finger is sliding, not resting.
    private static let maxDrift: Float = 0.08
    /// Fewer fingers for this long ends the hold; one contact flickering out must not.
    private static let liftGrace: Double = 0.05

    private typealias ContactCallback = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32
    ) -> Int32
    private typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    private typealias Register = @convention(c) (UnsafeMutableRawPointer, ContactCallback) -> Void
    private typealias Start = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void
    private typealias Stop = @convention(c) (UnsafeMutableRawPointer) -> Void

    private struct API {
        let createList: CreateList
        let register: Register
        let unregister: Register
        let start: Start
        let stop: Stop
    }

    private lazy var api: API? = {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let handle = dlopen(path, RTLD_NOW) else {
            owLog("[TrackpadHold] MultitouchSupport unavailable")
            return nil
        }
        func sym<T>(_ name: String, _: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let createList = sym("MTDeviceCreateList", CreateList.self),
              let register = sym("MTRegisterContactFrameCallback", Register.self),
              let unregister = sym("MTUnregisterContactFrameCallback", Register.self),
              let start = sym("MTDeviceStart", Start.self),
              let stop = sym("MTDeviceStop", Stop.self) else {
            owLog("[TrackpadHold] MultitouchSupport symbols missing")
            return nil
        }
        return API(createList: createList, register: register, unregister: unregister, start: start, stop: stop)
    }()

    /// Kept retained while listening.
    private var deviceList: CFArray?
    private var devices: [UnsafeMutableRawPointer] = []
    private var wakeObserver: NSObjectProtocol?

    // Gesture state, touched only on the framework's callback thread(s) under `lock`.
    private let lock = NSLock()
    private var activeDevice: UnsafeMutableRawPointer?
    private var startTime: Double = 0
    private var startPositions: [Int32: (x: Float, y: Float)] = [:]
    private var began = false
    private var spoiled = false
    private var confirmed = false
    private var fewerSince: Double?

    private static let callback: ContactCallback = { device, touches, count, timestamp, _ in
        TrackpadHold.shared.handleFrame(device: device, touches: touches, count: Int(count), timestamp: timestamp)
        return 0
    }

    func start() {
        guard devices.isEmpty, let api else { return }
        guard let list = api.createList()?.takeRetainedValue() else { return }
        deviceList = list
        for i in 0..<CFArrayGetCount(list) {
            guard let raw = CFArrayGetValueAtIndex(list, i) else { continue }
            let device = UnsafeMutableRawPointer(mutating: raw)
            api.register(device, Self.callback)
            api.start(device, 0)
            devices.append(device)
        }
        owLog("[TrackpadHold] Listening on \(devices.count) trackpad(s)")
        // Multitouch devices stop delivering after sleep.
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self, !self.devices.isEmpty else { return }
                self.stop()
                self.start()
            }
        }
    }

    func stop() {
        if let api {
            for device in devices {
                api.unregister(device, Self.callback)
                api.stop(device)
            }
        }
        devices = []
        deviceList = nil
        lock.lock()
        let wasActive = activeDevice != nil && began
        activeDevice = nil
        lock.unlock()
        if wasActive { onEnded?(true) }
    }

    // MTTouch is 96 bytes: identifier at 16, state at 20, normalized position (x, y) at 32.
    // States 4 (make touch) and 5 (touching) are fingers on the surface.
    func handleFrame(device: UnsafeMutableRawPointer?, touches: UnsafeMutableRawPointer?,
                             count: Int, timestamp: Double) {
        guard let device else { return }
        var fingers: [(id: Int32, x: Float, y: Float)] = []
        if let touches {
            for i in 0..<count {
                let touch = touches + i * 96
                let state = touch.load(fromByteOffset: 20, as: Int32.self)
                guard state == 4 || state == 5 else { continue }
                fingers.append((touch.load(fromByteOffset: 16, as: Int32.self),
                                touch.load(fromByteOffset: 32, as: Float.self),
                                touch.load(fromByteOffset: 36, as: Float.self)))
            }
        }

        lock.lock()
        defer { lock.unlock() }

        guard let active = activeDevice else {
            guard fingers.count == Self.fingerCount else { return }
            activeDevice = device
            startTime = timestamp
            startPositions = Dictionary(uniqueKeysWithValues: fingers.map { ($0.id, ($0.x, $0.y)) })
            began = false
            spoiled = false
            confirmed = false
            fewerSince = nil
            return
        }
        guard active == device else { return }

        if fingers.count > Self.fingerCount { spoiled = true }
        for finger in fingers {
            guard let origin = startPositions[finger.id] else { continue }
            if hypotf(finger.x - origin.x, finger.y - origin.y) > Self.maxDrift { spoiled = true }
        }

        if fingers.count >= Self.fingerCount {
            fewerSince = nil
            if !began, !spoiled, timestamp - startTime >= Self.startDelay {
                began = true
                DispatchQueue.main.async { self.onBegan?() }
            }
            if !confirmed, !spoiled, timestamp - startTime >= Self.minHold {
                confirmed = true
                DispatchQueue.main.async { self.onConfirmed?() }
            }
            return
        }
        let liftTime = fewerSince ?? timestamp
        fewerSince = liftTime
        guard fingers.isEmpty || timestamp - liftTime >= Self.liftGrace else { return }

        let held = liftTime - startTime
        let discard = spoiled || !confirmed
        activeDevice = nil
        guard began else { return }
        owLog("[TrackpadHold] Released after \(Int(held * 1000)) ms\(discard ? (spoiled ? ", moved: discarded" : ", too short: discarded") : "")")
        DispatchQueue.main.async { self.onEnded?(discard) }
    }
}
