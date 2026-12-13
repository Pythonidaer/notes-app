import XCTest

final class OfflineNotesTests: XCTestCase {
    @MainActor
    func testBrowseAndSaveNoteAcrossRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        app.buttons["folder-writing"].tap()
        XCTAssertTrue(app.staticTexts["Opening lines"].exists)
        app.buttons["folder-observations"].tap()
        XCTAssertTrue(app.staticTexts["At the bus stop"].exists)

        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["folder-inbox"].tap()
        app.buttons["note-field-notes"].tap()
        let sampleTitle = app.webViews.staticTexts["Evening field notes"]
        XCTAssertTrue(sampleTitle.waitForExistence(timeout: 10))
        XCTAssertFalse(app.navigationBars.staticTexts["Notes"].exists)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        sampleTitle.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.buttons["finish-editing"].tap()

        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["new-note"].tap()
        let editor = app.webViews.textViews["Note body"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let title = "Offline draft \(UUID().uuidString.prefix(6))"
        let body = "This sentence was saved on the iPhone."
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Text Styles"].waitForExistence(timeout: 5))
        editor.typeText(title + "\n")
        app.buttons["Text Styles"].tap()
        app.buttons["Bold"].tap()
        editor.typeText(body)
        app.buttons["finish-editing"].tap()
        XCTAssertFalse(app.buttons["Text Styles"].exists)

        app.terminate()
        app.launch()
        app.buttons["folder-inbox"].tap()
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 5))
        app.staticTexts[title].tap()
        let savedBody = app.webViews.staticTexts[body]
        XCTAssertTrue(savedBody.waitForExistence(timeout: 10))
        savedBody.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.buttons["finish-editing"].tap()
    }
}
