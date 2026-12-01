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
        XCTAssertTrue(activityView.waitForExistence(timeout: 8), "Expected the iOS share sheet")
        screenshot("03-System-share-sheet", app)
        dismissShareSheet(activityView, in: app)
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

    private func dismissShareSheet(_ activityView: XCUIElement, in app: XCUIApplication) {
        // UIKit uses different accessibility labels for the close control across iOS versions.
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Close", "Cancel", "Dismiss"]))
            .allElementsBoundByIndex.first(where: { $0.isHittable })
        if let cancel {
            cancel.tap()
        } else {
            // The native presentation starts at its medium detent, leaving a tappable backdrop.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.18)).tap()
        }
        let shareButton = app.buttons["detail.share"]
        let gone = NSPredicate { _, _ in
            (!activityView.exists || !activityView.isHittable) && shareButton.isHittable
        }
        if XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: gone, object: nil)], timeout: 3) == .completed {
            return
        }

        // Drag the native sheet from its top edge, above its scrolling activity collection.
        let sheet = app.sheets.firstMatch
        let top = sheet.exists ? sheet.frame.minY : app.frame.midY
        let start = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: app.frame.midX, dy: top + 8))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
        start.press(forDuration: 0.15, thenDragTo: end)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: gone, object: nil)], timeout: 8), .completed)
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
