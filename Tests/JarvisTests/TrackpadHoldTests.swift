import XCTest
@testable import Jarvis

@MainActor
final class TrackpadHoldTests: XCTestCase {
    private var hold: TrackpadHold!
    private var events: [String] = []
    private let device = UnsafeMutableRawPointer(bitPattern: 0x1000)!

    override func setUp() async throws {
        events = []
        hold = TrackpadHold()
        hold.onBegan = { [weak self] in self?.events.append("began") }
        hold.onConfirmed = { [weak self] in self?.events.append("confirmed") }
        hold.onEnded = { [weak self] discard in self?.events.append(discard ? "discarded" : "ended") }
    }

    /// One frame of `fingers` contacts in the framework's 96-byte MTTouch layout.
    private func frame(at time: Double, fingers: Int, x: Float = 0.5) {
        let touches = UnsafeMutableRawPointer.allocate(byteCount: 96 * max(fingers, 1), alignment: 8)
        defer { touches.deallocate() }
        for i in 0..<fingers {
            touches.storeBytes(of: Int32(i), toByteOffset: i * 96 + 16, as: Int32.self)
            touches.storeBytes(of: 4, toByteOffset: i * 96 + 20, as: Int32.self)
            touches.storeBytes(of: x, toByteOffset: i * 96 + 32, as: Float.self)
            touches.storeBytes(of: 0.5, toByteOffset: i * 96 + 36, as: Float.self)
        }
        hold.handleFrame(device: device, touches: touches, count: fingers, timestamp: time)
    }

    private func delivered() async -> [String] {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        return events
    }

    func testAShortTouchStartsNothing() async {
        frame(at: 0, fingers: 4)
        frame(at: 0.11, fingers: 4)
        frame(at: 0.12, fingers: 0)
        let events = await delivered()
        XCTAssertEqual(events, [])
    }

    func testASwipeStartsNothingHoweverLongItLasts() async {
        frame(at: 0, fingers: 4)
        frame(at: 0.10, fingers: 4, x: 0.7)
        frame(at: 0.40, fingers: 4, x: 0.9)
        frame(at: 0.50, fingers: 0)
        let events = await delivered()
        XCTAssertEqual(events, [])
    }

    func testARestingHoldRecords() async {
        frame(at: 0, fingers: 4)
        frame(at: 0.16, fingers: 4)
        let started = await delivered()
        XCTAssertEqual(started, ["began"])
        frame(at: 0.31, fingers: 4)
        frame(at: 1, fingers: 0)
        let events = await delivered()
        XCTAssertEqual(events, ["began", "confirmed", "ended"])
    }

    func testMovingAfterTheStartDiscards() async {
        frame(at: 0, fingers: 4)
        frame(at: 0.16, fingers: 4)
        frame(at: 0.20, fingers: 4, x: 0.7)
        frame(at: 0.25, fingers: 0)
        let events = await delivered()
        XCTAssertEqual(events, ["began", "discarded"])
    }
}
