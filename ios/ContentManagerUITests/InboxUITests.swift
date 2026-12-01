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
        let close = app.buttons["share.close"]
        XCTAssertTrue(activityView.waitForExistence(timeout: 8), "Expected the iOS share sheet")
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: activityView)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 8), .completed)
        XCTAssertTrue(app.staticTexts["detail.metadata"].label.contains("Ready"))

        let mark = app.buttons["detail.markShared"]
        reveal(mark, in: app)
        mark.tap()
        let alert = app.alerts["Mark draft as shared?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        let confirmActions = alert.buttons.matching(identifier: "detail.confirmShared")
        let confirm = try XCTUnwrap(confirmActions.allElementsBoundByIndex.first(where: { $0.isHittable }))
        confirm.tap()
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
