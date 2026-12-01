import XCTest

final class InboxUITests: XCTestCase {
    func testShareAndRecordDemoDraft() throws {
        let app = XCUIApplication()
        app.launch()

        let demo = app.buttons["signIn.demo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 8))
        demo.tap()

        let draft = app.buttons["inbox.draft.example-1"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        screenshot("01-Inbox", app)
        draft.tap()

        screenshot("02-Draft", app)
        reveal(app.buttons["detail.openX"], in: app)
        let share = app.buttons["detail.share"]
        reveal(share, in: app)
        share.tap()
        let activityView = app.otherElements["ActivityListView"]
        let close = app.buttons["Close"].firstMatch
        let cancel = app.buttons["Cancel"].firstMatch
        let shareVisible = activityView.waitForExistence(timeout: 3) || close.exists || cancel.exists
        XCTAssertTrue(shareVisible, "Expected the iOS share sheet")
        if close.exists {
            close.tap()
        } else if cancel.exists {
            cancel.tap()
        } else {
            activityView.swipeDown()
        }

        let mark = app.buttons["detail.markShared"]
        reveal(mark, in: app)
        mark.tap()
        let confirm = app.buttons["detail.confirmShared"]
        if confirm.waitForExistence(timeout: 2) {
            confirm.tap()
        } else {
            app.alerts.buttons["Mark as shared"].tap()
        }
        if !app.buttons["inbox.status.shared"].exists {
            app.navigationBars.buttons.firstMatch.tap()
        }
        let shared = app.buttons["inbox.status.shared"]
        XCTAssertTrue(shared.waitForExistence(timeout: 5))
        shared.tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 {
            if element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }

    private func screenshot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
