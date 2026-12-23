import XCTest

final class InboxUITests: XCTestCase {
    func testLongXDraftResumesAtCopiedPartAndWaitsForConfirmation() {
        let app = openExample()
        app.buttons["profiles.item.example-x"].tap()
        app.buttons["Archived"].tap()
        let draft = row("example-4", in: app)
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        drag(draft, from: 0.75, to: 0.43)
        swipeAction("profile.restore.example-4", label: "Restore to Ready", in: app).tap()
        app.buttons["Ready"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        drag(draft, from: 0.04, to: 0.96)

        let thread = app.navigationBars["X thread"]
        XCTAssertTrue(thread.waitForExistence(timeout: 5))
        let position = app.staticTexts["thread.position"]
        XCTAssertEqual(position.label, "Part 1 of 3")
        XCTAssertTrue(app.staticTexts["thread.text"].label.hasPrefix("1/3 If you make"))
        XCTAssertTrue(app.buttons["detail.openX"].exists)
        XCTAssertFalse(app.buttons["detail.markShared"].exists)
        screenshot("Thread-first-post", app)

        app.buttons["thread.copyNext"].tap()
        XCTAssertEqual(position.label, "Part 2 of 3")
        XCTAssertTrue(app.staticTexts["thread.text"].label.hasPrefix("2/3 Say you cut"))
        XCTAssertEqual(app.buttons["thread.copy"].label, "Part 2 copied")
        XCTAssertFalse(app.buttons["detail.openX"].exists)
        thread.buttons["X AI"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertEqual(draft.value as? String, "Ready")
        draft.tap()
        XCTAssertTrue(thread.waitForExistence(timeout: 5))
        XCTAssertEqual(position.label, "Part 2 of 3")
        app.buttons["thread.reply"].tap()
        let reply = app.alerts["Reply in X"]
        XCTAssertTrue(reply.waitForExistence(timeout: 4))
        XCTAssertFalse(reply.buttons["Open reply"].isEnabled)
        reply.textFields.firstMatch.tap()
        reply.textFields.firstMatch.typeText("https://x.com/example/status/123")
        XCTAssertTrue(reply.buttons["Open reply"].isEnabled)
        reply.buttons["Cancel"].tap()

        app.buttons["Previous part"].tap()
        XCTAssertEqual(position.label, "Part 1 of 3")
        app.buttons["Next part"].tap()
        app.buttons["thread.copyNext"].tap()
        XCTAssertEqual(position.label, "Part 3 of 3")
        XCTAssertTrue(app.staticTexts["thread.text"].label.hasPrefix("3/3 Save that pair"))
        XCTAssertFalse(app.buttons["thread.copyNext"].exists)
        app.buttons["detail.markShared"].tap()
        app.alerts["Mark draft as shared?"].buttons["Mark as shared"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["X AI"].waitForExistence(timeout: 5))
        app.buttons["Shared"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
    }

    func testReadyFilterAndShareFromTheList() {
        let app = openExample()
        let profile = app.buttons["profiles.item.example-x"]
        XCTAssertTrue(profile.waitForExistence(timeout: 5))
        screenshot("01-Profiles", app)
        profile.tap()

        let draft = row("example-1", in: app)
        let shared = row("example-3", in: app)
        let archived = row("example-4", in: app)
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertEqual(draft.value as? String, "Ready")
        XCTAssertFalse(shared.exists)
        XCTAssertFalse(archived.exists)
        XCTAssertFalse(row("example-2", in: app).exists)
        screenshot("02-Ready-content", app)
        draft.tap()
        let detail = app.navigationBars["Draft"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["What a model card can tell you"].exists)
        XCTAssertTrue(app.staticTexts["detail.metadata"].label.contains("Ready"))
        XCTAssertTrue(app.buttons["detail.saveImageAndOpenX"].exists)
        XCTAssertTrue(app.buttons["detail.openX"].exists)
        XCTAssertTrue(app.buttons["detail.share"].exists)
        XCTAssertTrue(app.buttons["detail.markShared"].exists)
        detail.buttons["X AI"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))

        app.buttons["Shared"].tap()
        XCTAssertTrue(shared.waitForExistence(timeout: 5))
        XCTAssertFalse(draft.exists)
        app.buttons["Ready"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))

        drag(draft, from: 0.25, to: 0.57)
        let shareToX = app.buttons["profile.share-x.example-1"].firstMatch
        XCTAssertTrue(shareToX.isHittable)
        XCTAssertEqual(shareToX.label, "Share image to X")
        XCTAssertFalse(swipeAction("profile.share.example-1", label: "Share", in: app).isHittable)
        XCTAssertFalse(swipeAction("profile.archive.example-1", label: "Archive", in: app).isHittable)
        screenshot("03-Swipe-actions", app)
        shareToX.tap()
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["detail.saveImageAndOpenX"].exists)
    }

    func testNonXProfileKeepsStandardSwipeActions() {
        let app = openExample()
        app.buttons["profiles.item.example-linkedin"].tap()
        let draft = row("example-2", in: app)
        XCTAssertTrue(draft.waitForExistence(timeout: 5))

        drag(draft, from: 0.04, to: 0.96)
        let activityView = app.otherElements["ActivityListView"]
        XCTAssertTrue(activityView.waitForExistence(timeout: 8), "A full right swipe should open the iOS share sheet")
        screenshot("04-System-share-sheet", app)
        dismissShareSheet(activityView, in: app)
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertEqual(draft.value as? String, "Ready")

        drag(draft, from: 0.25, to: 0.57)
        let share = swipeAction("profile.share.example-2", label: "Share", in: app)
        XCTAssertTrue(share.isHittable)
        XCTAssertFalse(swipeAction("profile.archive.example-2", label: "Archive", in: app).isHittable)
        XCTAssertFalse(app.buttons["profile.share-x.example-2"].exists)
        XCTAssertFalse(app.buttons["Share to X"].exists)
        share.tap()
        XCTAssertTrue(activityView.waitForExistence(timeout: 8))
        let mark = activityAction("Mark as shared", in: activityView)
        XCTAssertTrue(mark.isHittable)
        mark.tap()
        let confirmation = app.alerts["Mark draft as shared?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["Mark as shared"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["No ready content"].waitForExistence(timeout: 5))
        app.buttons["Shared"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertEqual(draft.value as? String, "Shared")
    }

    func testSwipeArchiveAndRestoreDraft() {
        let app = openExample()
        app.buttons["profiles.item.example-x"].tap()
        let draft = row("example-1", in: app)
        XCTAssertTrue(draft.waitForExistence(timeout: 5))

        drag(draft, from: 0.75, to: 0.43)
        XCTAssertFalse(swipeAction("profile.share.example-1", label: "Share", in: app).isHittable)
        XCTAssertFalse(app.buttons["profile.share-x.example-1"].firstMatch.isHittable)
        XCTAssertEqual(draft.value as? String, "Ready")
        let archive = swipeAction("profile.archive.example-1", label: "Archive", in: app)
        XCTAssertTrue(archive.isHittable)
        archive.tap()
        XCTAssertTrue(app.staticTexts["No ready content"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.sheets["Delete draft?"].exists)

        app.buttons["Archived"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertEqual(draft.value as? String, "Archived")
        drag(draft, from: 0.75, to: 0.43)
        swipeAction("profile.restore.example-1", label: "Restore to Ready", in: app).tap()
        app.buttons["Ready"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertEqual(draft.value as? String, "Ready")

        drag(draft, from: 0.96, to: 0.04)
        XCTAssertTrue(app.staticTexts["No ready content"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.sheets["Delete draft?"].exists)
        app.buttons["Archived"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertEqual(draft.value as? String, "Archived")
    }

    func testArchiveAllDraftsMovesReadyAndSharedToArchived() {
        let app = openExample()
        app.buttons["profiles.item.example-x"].tap()
        let ready = row("example-1", in: app)
        let shared = row("example-3", in: app)
        let archived = row("example-4", in: app)
        XCTAssertTrue(ready.waitForExistence(timeout: 5))

        app.buttons["profile.content.manage"].tap()
        app.buttons["Archive all drafts"].tap()
        let confirmation = app.alerts["Archive all drafts?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["Cancel"].tap()
        XCTAssertTrue(ready.exists)

        app.buttons["Shared"].tap()
        XCTAssertTrue(shared.waitForExistence(timeout: 5))
        app.buttons["profile.content.manage"].tap()
        app.buttons["Archive all drafts"].tap()
        confirmation.buttons["Archive all drafts"].tap()
        XCTAssertTrue(app.staticTexts["No shared content"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["profile.content.manageFeedback"].label, "Archived 2 drafts.")
        app.buttons["Ready"].tap()
        XCTAssertTrue(app.staticTexts["No ready content"].waitForExistence(timeout: 5))
        app.buttons["Archived"].tap()
        for draft in [ready, shared, archived] {
            XCTAssertTrue(draft.waitForExistence(timeout: 5))
            XCTAssertEqual(draft.value as? String, "Archived")
        }
    }

    func testDeleteAllDraftsClearsEveryTabForOnlyTheSelectedProfile() {
        let app = openExample()
        app.buttons["profiles.item.example-x"].tap()
        app.buttons["Archived"].tap()
        let archived = row("example-4", in: app)
        XCTAssertTrue(archived.waitForExistence(timeout: 5))

        app.buttons["profile.content.manage"].tap()
        app.buttons["Delete all drafts"].tap()
        let confirmation = app.alerts["Delete all drafts permanently?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["Cancel"].tap()
        XCTAssertTrue(archived.exists)

        app.buttons["profile.content.manage"].tap()
        app.buttons["Delete all drafts"].tap()
        confirmation.buttons["Delete all drafts"].tap()
        XCTAssertTrue(app.staticTexts["No archived content"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["profile.content.manageFeedback"].label, "Deleted 3 drafts.")
        app.buttons["Ready"].tap()
        XCTAssertTrue(app.staticTexts["No ready content"].waitForExistence(timeout: 5))
        app.buttons["Shared"].tap()
        XCTAssertTrue(app.staticTexts["No shared content"].waitForExistence(timeout: 5))

        app.navigationBars["X AI"].buttons["Profiles"].tap()
        app.buttons["profiles.item.example-linkedin"].tap()
        XCTAssertTrue(row("example-2", in: app).waitForExistence(timeout: 5))
    }

    func testSavedContentSortsByCreationDate() {
        let app = openExample()
        app.buttons["profiles.item.example-x"].tap()
        app.buttons["Archived"].tap()
        let older = row("example-4", in: app)
        XCTAssertTrue(older.waitForExistence(timeout: 5))
        drag(older, from: 0.75, to: 0.43)
        swipeAction("profile.restore.example-4", label: "Restore to Ready", in: app).tap()
        app.buttons["Ready"].tap()

        let newest = row("example-1", in: app)
        XCTAssertTrue(newest.waitForExistence(timeout: 5))
        XCTAssertTrue(older.waitForExistence(timeout: 5))
        let sort = app.buttons["profile.content.sort"]
        sort.tap()
        app.buttons["Oldest first"].tap()
        XCTAssertLessThan(older.frame.minY, newest.frame.minY)
        sort.tap()
        app.buttons["Newest first"].tap()
        XCTAssertLessThan(newest.frame.minY, older.frame.minY)
    }

    func testCreateProfileAndOpenItsContent() {
        let app = openExample()
        app.buttons["profiles.create"].tap()

        let name = app.textFields["newProfile.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("My AI feed")
        let handle = app.textFields["newProfile.handle"]
        handle.tap()
        handle.typeText("@myaitest")
        app.buttons["newProfile.save"].tap()

        XCTAssertTrue(app.navigationBars["My AI feed"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No ready content"].exists)
        app.navigationBars["My AI feed"].buttons["Profiles"].tap()
        let profile = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "My AI feed")).firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout: 5))
    }

    func testConnectRequiresAnApplicationAPIKey() {
        let app = XCUIApplication()
        app.launch()
        let key = app.secureTextFields["connect.key"]
        let submit = app.buttons["connect.submit"]
        XCTAssertTrue(key.waitForExistence(timeout: 8))
        XCTAssertFalse(submit.isEnabled)

        let origin = app.textFields["connect.origin"]
        if origin.exists {
            origin.tap()
            if let text = origin.value as? String, text != origin.placeholderValue {
                origin.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count))
            }
            origin.typeText("https://connect.example.test")
        }
        key.tap()
        let wrongKey = "cm_mcp_" + String(repeating: "a", count: 43)
        key.typeText(wrongKey)
        XCTAssertFalse(submit.isEnabled)
        key.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: wrongKey.count))
        key.typeText("cm_app_" + String(repeating: "a", count: 43))
        XCTAssertTrue(submit.isEnabled)
    }

    private func openExample() -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        let demo = app.buttons["connect.demo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 8))
        demo.tap()
        return app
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
        let gone = NSPredicate { _, _ in !activityView.exists }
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

    private func row(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["profile.draft." + id].firstMatch
    }

    private func drag(_ element: XCUIElement, from startX: CGFloat, to endX: CGFloat) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: startX, dy: 0.5))
        let end = element.coordinate(withNormalizedOffset: CGVector(dx: endX, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: end)
    }

    private func activityAction(_ label: String, in activityView: XCUIElement) -> XCUIElement {
        let action = activityView.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", label)).firstMatch
        for _ in 0..<3 where !action.isHittable { activityView.swipeUp() }
        return action
    }

    private func swipeAction(_ id: String, label: String, in app: XCUIApplication) -> XCUIElement {
        let action = app.buttons[id].firstMatch
        return action.exists ? action : app.buttons[label].firstMatch
    }

    private func screenshot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
