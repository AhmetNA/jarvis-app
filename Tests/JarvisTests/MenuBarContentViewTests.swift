import SwiftUI
import XCTest
@testable import Jarvis

@MainActor
final class MenuBarContentViewTests: XCTestCase {
    func testMenuMinimumHeightIncludesControlsWithAndWithoutHistory() {
        let state = AppState(profileStore: InMemoryTargetSpeakerProfileStore())
        state.accessibilityGranted = true
        state.whisperSuspendedForIdle = true
        for count in [0, 2] {
            state.savedRecordings = (0..<count).map { _ in
                SavedRecording(id: UUID(), createdAt: .now, sampleCount: 32_000,
                               previewText: "Örnek", transcript: "Örnek")
            }
            let host = NSHostingController(rootView: MenuBarContentView().environment(state))
            let ideal = host.view.intrinsicContentSize
            let minimum = host.sizeThatFits(in: CGSize(width: ideal.width, height: 0))
            XCTAssertGreaterThan(minimum.height, 200)
            XCTAssertEqual(minimum.height, ideal.height, accuracy: 1)
        }
    }
}
