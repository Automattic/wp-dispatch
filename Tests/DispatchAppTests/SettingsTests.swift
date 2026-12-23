import XCTest
@testable import DispatchApp

/// Settings → Reader → Comments open: the two places, and the words the Settings window shows for them.
final class SettingsTests: XCTestCase {
    func testCommentsPlacesInOrder() {
        XCTAssertEqual(PanelController.CommentsPlace.allCases, [.below, .right])
        XCTAssertEqual(PanelController.CommentsPlace.below.title, "Below the post")
        XCTAssertEqual(PanelController.CommentsPlace.right.title, "In a panel on the right")
    }

    func testUnknownSavedPlaceFallsBackToBelow() {
        // A missing or unknown saved value keeps today's behaviour: comments under the post.
        XCTAssertNil(PanelController.CommentsPlace(rawValue: ""))
        XCTAssertNil(PanelController.CommentsPlace(rawValue: "left"))
        XCTAssertEqual(PanelController.CommentsPlace(rawValue: "right"), .right)
    }

    @MainActor
    func testSettingsTabs() {
        XCTAssertEqual(SettingsWindow.Tab.allCases.map(\.title), ["General", "Notifications", "Reader"])
    }
}
