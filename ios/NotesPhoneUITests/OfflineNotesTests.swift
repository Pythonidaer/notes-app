import XCTest

final class OfflineNotesTests: XCTestCase {
    @MainActor
    func testTestLibrariesShowsSavedLocalItemsByDefault() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let title = compose(app, prefix: "Saved for preview")
        goBack(in: app)
        goBack(in: app)
        openReview(in: app)
        XCTAssertEqual(app.buttons["review-scenario"].value as? String, "Test Libraries")
        XCTAssertTrue(app.buttons["review-detail-iPhone/writing"].exists)
        XCTAssertFalse(app.buttons["review-detail-talks"].exists)
        XCTAssertFalse(app.buttons["Apply Selected"].exists)
        let saved = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        reveal(saved, in: app)
        XCTAssertTrue(saved.label.contains("On iPhone"))
    }

    @MainActor
    func testReviewFirstCopyDefersAndConflictAppliesOnlyChosenRow() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-PhoneReviewPractice"]
        app.launch()
        openReview(in: app)
        selectReviewScenario("Empty iPhone", in: app)
        let estimate = app.staticTexts["review-first-copy-estimate"]
        XCTAssertTrue(estimate.waitForExistence(timeout: 5))
        XCTAssertTrue(estimate.label.contains("MB"))
        XCTAssertTrue(estimate.label.contains("recordings"))
        let apply = app.buttons["Apply Selected"]
        XCTAssertFalse(apply.isEnabled)
        let archive = app.buttons["review-select-archive"]
        reveal(archive, in: app)
        archive.tap()
        XCTAssertTrue(apply.isEnabled)
        app.buttons["Later"].tap()

        openReview(in: app)
        selectReviewScenario("Empty iPhone", in: app)
        XCTAssertTrue(estimate.exists)
        XCTAssertFalse(apply.isEnabled)
        captureReview("First copy estimate")
        selectReviewScenario("Changes on Both Devices", in: app)
        let conflict = app.buttons["review-detail-set-list"]
        reveal(conflict, in: app)
        conflict.tap()
        let lastShared = app.staticTexts["Last Shared Version"]
        reveal(lastShared, in: app)
        XCTAssertTrue(app.staticTexts["Mac Version"].exists)
        reveal(app.staticTexts["iPhone Version"], in: app)
        captureReview("Stacked note versions")
        let keepBoth = app.buttons["Keep Both"]
        reveal(keepBoth, in: app)
        XCTAssertTrue(app.buttons["Keep Mac Version"].exists)
        XCTAssertTrue(app.buttons["Keep iPhone Version"].exists)
        XCTAssertFalse(apply.isEnabled)
        keepBoth.tap()
        XCTAssertTrue(app.staticTexts["review-selection-count"].label.hasPrefix("1 selected"))
        apply.tap()
        XCTAssertTrue(conflict.waitForNonExistence(timeout: 5))
        let keepPending = app.buttons["review-detail-old-draft"]
        XCTAssertTrue(keepPending.exists)
        let completed = app.descendants(matching: .any)["review-completed"].firstMatch
        reveal(completed, in: app)
        XCTAssertTrue(completed.exists)

        app.terminate()
        app.launch()
        openReview(in: app)
        XCTAssertFalse(conflict.exists)
        XCTAssertTrue(keepPending.exists)
        XCTAssertFalse(apply.isEnabled)
    }

    @MainActor
    func testReviewIncludesSavedOfflineNoteAndPersistsReceipt() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-PhoneReviewPractice"]
        app.launch()
        let title = compose(app, prefix: "Review outgoing")
        goBack(in: app)
        goBack(in: app)
        openReview(in: app)
        selectReviewScenario("Offline iPhone Edits", in: app)
        let selection = app.buttons["Select \(title)"]
        reveal(selection, in: app)
        selection.tap()
        app.buttons["Apply Selected"].tap()
        XCTAssertTrue(selection.waitForNonExistence(timeout: 5))
        app.buttons["Later"].tap()

        app.terminate()
        app.launch()
        openReview(in: app)
        selectReviewScenario("Offline iPhone Edits", in: app)
        XCTAssertFalse(selection.exists)
        XCTAssertFalse(app.buttons["Apply Selected"].isEnabled)
        app.buttons["Later"].tap()
        app.buttons["folder-inbox"].tap()
        XCTAssertTrue(app.staticTexts[title].exists)
    }

    @MainActor
    private func openReview(in app: XCUIApplication) {
        let entry = app.buttons["review-changes"]
        if !entry.isHittable { app.swipeUp() }
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        XCTAssertTrue(app.navigationBars["Review Changes"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func selectReviewScenario(_ title: String, in app: XCUIApplication) {
        let scroll = app.scrollViews.firstMatch
        if !app.buttons["review-scenario"].isHittable { scroll.swipeDown(velocity: .fast) }
        app.buttons["review-scenario"].tap()
        app.buttons[title].tap()
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<9 where !element.isHittable {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }

    @MainActor
    private func captureReview(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testOfflineRecordingRemainsRecoverableAfterRemovingItsNoteLink() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-PhoneReviewPractice"]
        app.launch()
        app.buttons["audio-library"].tap()
        app.buttons["record-library-audio"].tap()
        let capture = app.buttons["recording-capture"]
        XCTAssertTrue(capture.waitForExistence(timeout: 5))
        capture.tap()
        let pause = NSPredicate(format: "label == %@", "Pause")
        expectation(for: pause, evaluatedWith: capture)
        waitForExpectations(timeout: 10)
        let clockIsRunning = NSPredicate(format: "label MATCHES %@", #"00:0[3-9]\.[0-9]{2}"#)
        expectation(for: clockIsRunning, evaluatedWith: app.staticTexts["recording-clock"])
        waitForExpectations(timeout: 10)
        capture.tap()
        let save = app.buttons["save-recording"]
        XCTAssertTrue(save.isEnabled)
        save.tap()

        let original = app.buttons["audio-actions-New Recording"]
        XCTAssertTrue(original.waitForExistence(timeout: 8))
        original.tap()
        app.buttons["Rename"].tap()
        let name = "Recovery take \(UUID().uuidString.prefix(5))"
        saveFolder(named: name, button: "Save", in: app)
        let actions = app.buttons["audio-actions-\(name)"]
        XCTAssertTrue(actions.waitForExistence(timeout: 5))
        actions.tap()
        app.buttons["Move to"].tap()
        tapMenu("Notes", in: app)
        tapMenu("For the weekend", in: app)
        goBack(in: app)

        app.buttons["folder-inbox"].tap()
        app.buttons["note-weekend"].tap()
        let card = app.webViews.staticTexts[name]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        app.buttons["Recording Options"].tap()
        app.buttons["Remove from Note"].tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 5))

        app.terminate()
        app.launch()
        app.buttons["audio-library"].tap()
        XCTAssertTrue(actions.waitForExistence(timeout: 5))
        XCTAssertEqual(app.images["audio-in-note-\(name)"].label, "Not in a note")
        let playback = app.buttons["audio-play-\(name)"]
        playback.tap()
        XCTAssertEqual(playback.label, "Pause \(name)")
        actions.tap()
        app.buttons["Delete"].tap()
        app.buttons["Delete"].tap()
        XCTAssertTrue(actions.waitForNonExistence(timeout: 5))
        goBack(in: app)

        let recentlyDeleted = app.buttons["recently-deleted"]
        if !recentlyDeleted.isHittable { app.swipeUp() }
        recentlyDeleted.tap()
        let restore = app.buttons["Restore \(name)"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        restore.tap()
        goBack(in: app)
        app.buttons["audio-library"].tap()
        XCTAssertTrue(app.buttons["audio-play-\(name)"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testMoveDeleteAndRestoreNoteAcrossRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-PhoneReviewPractice"]
        app.launch()
        let title = compose(app, prefix: "Offline recovery")
        app.buttons["note-actions"].tap()
        app.buttons["Move Note"].tap()
        let archive = app.buttons["Archive"]
        XCTAssertTrue(archive.waitForExistence(timeout: 5))
        archive.tap()
        goBack(in: app)
        goBack(in: app)
        app.buttons["folder-archive"].tap()
        app.staticTexts[title].tap()
        XCTAssertTrue(app.webViews.staticTexts[title].waitForExistence(timeout: 10))
        app.buttons["note-actions"].tap()
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.webViews.staticTexts[title].waitForNonExistence(timeout: 5))

        app.terminate()
        app.launch()
        let recentlyDeleted = app.buttons["recently-deleted"]
        XCTAssertTrue(recentlyDeleted.waitForExistence(timeout: 5))
        if !recentlyDeleted.isHittable { app.swipeUp() }
        recentlyDeleted.tap()
        let restore = app.buttons["Restore \(title)"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        restore.tap()
        XCTAssertTrue(restore.waitForNonExistence(timeout: 5))
        goBack(in: app)
        app.buttons["folder-archive"].tap()
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 5))
    }

    @MainActor
    func testNoteActionsAndEditingTransitions() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let titleText = "Transition review \(UUID().uuidString.prefix(5))"
        app.buttons["new-note"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let field = app.webViews.textViews["Note body"]
        field.typeText(titleText + "\n")
        field.typeText("Willow ")
        field.typeText("Birch ")
        field.typeText("Willow")
        XCTAssertTrue(app.webViews.staticTexts["Willow Birch Willow"].waitForExistence(timeout: 5))
        app.buttons["finish-editing"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        let title = app.webViews.staticTexts[titleText]
        let body = app.webViews.staticTexts["Willow Birch Willow"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let titleFrame = title.frame
        let bodyFrame = body.frame
        let actions = app.buttons["note-actions"]
        let readingActions = actions.frame
        for _ in 0..<2 {
            body.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            XCTAssertEqual(title.frame.minY, titleFrame.minY, accuracy: 1)
            XCTAssertEqual(title.frame.size.height, titleFrame.size.height, accuracy: 1)
            XCTAssertEqual(body.frame.minY, bodyFrame.minY, accuracy: 1)
            XCTAssertEqual(body.frame.width, bodyFrame.width, accuracy: 1)
            XCTAssertLessThan(actions.frame.midX, readingActions.midX - 40)
            XCTAssertEqual(actions.frame.midY, readingActions.midY, accuracy: 1)
            XCTAssertEqual(app.buttons["finish-editing"].frame.midY, readingActions.midY, accuracy: 1)
            XCTAssertEqual(app.buttons["finish-editing"].frame.midX, readingActions.midX, accuracy: 1)
            app.buttons["finish-editing"].tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            XCTAssertEqual(title.frame.minY, titleFrame.minY, accuracy: 1)
            XCTAssertEqual(body.frame.minY, bodyFrame.minY, accuracy: 1)
            XCTAssertEqual(actions.frame.midX, readingActions.midX, accuracy: 1)
        }
        actions.tap()
        XCTAssertTrue(app.buttons["Find in Note"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Move Note"].isEnabled)
        XCTAssertFalse(app.buttons["Use Light Background"].isEnabled)
        XCTAssertLessThan(app.buttons["Find in Note"].frame.minY, app.buttons["Move Note"].frame.minY)
        XCTAssertLessThan(app.buttons["Move Note"].frame.minY, app.buttons["Use Light Background"].frame.minY)
        XCTAssertLessThan(app.buttons["Use Light Background"].frame.minY, app.buttons["First Letter"].frame.minY)
        XCTAssertLessThan(app.buttons["First Letter"].frame.minY, app.buttons["Delete"].frame.minY)
        app.buttons["Find in Note"].tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.typeText("Willow")
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = "Find two matches in disposable note"
        capture.lifetime = .keepAlways
        add(capture)
        let result = app.staticTexts["find.resultLabel"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.label.hasSuffix("of 2"))
        app.buttons["find.previousButton"].tap()
        XCTAssertEqual(result.label, "1 of 2")
        app.buttons["find.nextButton"].tap()
        XCTAssertEqual(result.label, "2 of 2")
        search.buttons["Clear text"].tap()
        search.typeText("AbsentNeedle")
        XCTAssertEqual(result.label, "0")
        app.buttons["find.doneButton"].tap()
        actions.tap()
        app.buttons["Delete"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        app.terminate()
        app.launch()
        app.buttons["folder-inbox"].tap()
        XCTAssertFalse(app.staticTexts[titleText].exists)
    }

    @MainActor
    func testFirstLetterSetupAttemptAndResult() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        app.buttons["new-note"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let field = app.webViews.textViews["Note body"]
        field.typeText("Letter practice\n")
        field.typeText("Blue birds")
        app.buttons["finish-editing"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        app.buttons["note-actions"].tap()
        app.buttons["First Letter"].tap()
        let start = app.buttons["first-letter-start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["first-letter-easy"].isSelected)
        let explanation = app.descendants(matching: .any)["first-letter-explanation"]
        XCTAssertTrue(explanation.label.contains("full hints"))
        XCTAssertEqual(app.descendants(matching: .any)["first-letter-best"].label, "No completed score")
        app.buttons["first-letter-hard"].tap()
        XCTAssertTrue(explanation.label.contains("All unanswered words"))
        app.buttons["first-letter-easy"].tap()
        start.tap()
        let attempt = app.descendants(matching: .any)["first-letter-attempt"]
        let visible = app.staticTexts.allElementsBoundByIndex.prefix(30).map(\.label).joined(separator: " | ")
        XCTAssertTrue(attempt.waitForExistence(timeout: 5), "Practice did not open. Visible text: \(visible)")
        let input = app.textFields["first-letter-input"]
        if input.waitForExistence(timeout: 2) {
            input.tap()
            input.typeText("bb")
        } else {
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5),
                          "Practice keyboard did not open")
            app.keys["b"].tap()
            app.keys["b"].tap()
        }
        XCTAssertTrue(app.staticTexts["first-letter-recall"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["first-letter-recall"].label, "Perfect recall")
        let playAgain = app.buttons["first-letter-play-again"]
        XCTAssertTrue(playAgain.waitForExistence(timeout: 5))
        let enabled = NSPredicate(format: "isEnabled == true")
        expectation(for: enabled, evaluatedWith: playAgain)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(app.buttons["first-letter-harder"].isEnabled)
        XCTAssertFalse(app.buttons["Retry Save"].exists)
        XCTAssertFalse(app.buttons["Exit"].exists)
        XCTAssertFalse(app.buttons["first-letter-actions"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["note-actions"].waitForExistence(timeout: 5))
        app.buttons["note-actions"].tap()
        app.buttons["Delete"].tap()
        app.terminate()
    }

    @MainActor
    func testExistingNoteKeepsItsTextSizeWhenEditing() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        app.buttons["folder-studio"].tap()
        app.buttons["note-studio-light"].tap()
        let title = app.webViews.staticTexts["Window light"]
        let body = app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Put the lamp")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        XCTAssertTrue(body.exists)
        let readingTitle = title.frame
        let readingBody = body.frame
        let readingCapture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        readingCapture.name = "Window light while reading"
        readingCapture.lifetime = .keepAlways
        add(readingCapture)

        body.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(title.frame.width, readingTitle.width, accuracy: 1)
        XCTAssertEqual(title.frame.height, readingTitle.height, accuracy: 1)
        XCTAssertEqual(title.frame.minX, readingTitle.minX, accuracy: 1)
        XCTAssertEqual(body.frame.width, readingBody.width, accuracy: 1)
        XCTAssertEqual(body.frame.height, readingBody.height, accuracy: 1)
        let editingCapture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        editingCapture.name = "Window light with the keyboard open"
        editingCapture.lifetime = .keepAlways
        add(editingCapture)

        app.buttons["finish-editing"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(title.frame.width, readingTitle.width, accuracy: 1)
        XCTAssertEqual(title.frame.height, readingTitle.height, accuracy: 1)
    }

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
        XCTAssertTrue(sampleTitle.waitForExistence(timeout: 20))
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
        XCTAssertTrue(app.buttons["Close Format"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        let formatCapture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        formatCapture.name = "Format panel after keyboard dismissal"
        formatCapture.lifetime = .keepAlways
        add(formatCapture)
        app.buttons["Heading"].tap()
        XCTAssertTrue(app.buttons["Heading"].isSelected)
        app.buttons["Body"].tap()
        app.buttons["Bold"].tap()
        app.buttons["Highlight"].tap()
        XCTAssertTrue(app.buttons["Highlight"].isSelected)
        app.buttons["Close Format"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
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

    @MainActor
    func testHighlightColorsAndRemovalAcrossRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let title = "Highlight review \(UUID().uuidString.prefix(6))"
        app.launch()
        app.buttons["new-note"].tap()
        let body = app.webViews.textViews["Note body"]
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        body.typeText(title + "\nWillow Birch")

        let phrase = app.webViews.staticTexts["Willow Birch"]
        XCTAssertTrue(phrase.waitForExistence(timeout: 5))
        let willow = phrase.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 18, dy: 0))
        willow.doubleTap()
        app.buttons["Text Styles"].tap()

        let highlight = app.buttons["Highlight"]
        let palette = app.buttons["Highlight Color"]
        palette.tap()
        XCTAssertTrue(app.buttons["Pink"].isSelected)
        app.buttons["Purple"].tap()
        XCTAssertTrue(highlight.isSelected)
        XCTAssertEqual(palette.value as? String, "Purple")
        highlight.tap()
        XCTAssertFalse(highlight.isSelected)

        palette.tap()
        XCTAssertTrue(app.buttons["Purple"].isSelected)
        app.buttons["Blue"].tap()
        XCTAssertTrue(highlight.isSelected)
        app.buttons["finish-editing"].tap()

        app.terminate()
        app.launch()
        app.buttons["folder-inbox"].tap()
        app.staticTexts[title].tap()
        XCTAssertTrue(phrase.waitForExistence(timeout: 10))
        willow.tap()
        app.buttons["Text Styles"].tap()
        XCTAssertTrue(highlight.isSelected)
        XCTAssertEqual(palette.value as? String, "Blue")
        highlight.tap()
        XCTAssertFalse(highlight.isSelected)
        app.buttons["finish-editing"].tap()

        app.terminate()
        app.launch()
        app.buttons["folder-inbox"].tap()
        app.staticTexts[title].tap()
        XCTAssertTrue(phrase.waitForExistence(timeout: 10))
        willow.tap()
        app.buttons["Text Styles"].tap()
        XCTAssertFalse(highlight.isSelected)
    }

    @MainActor
    func testSharedSearchAndComposeInTheSourceFolder() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        let search = app.textFields["phone-search"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        XCTAssertFalse(app.buttons["New Folder"].exists)
        XCTAssertFalse(app.buttons["edit-folders"].exists)
        XCTAssertFalse(app.staticTexts["Search"].exists)
        search.typeText("field")
        XCTAssertTrue(keyboard.exists)
        XCTAssertTrue(app.buttons["top-hit-field-notes"].exists)
        XCTAssertTrue(app.buttons["search-attachment-field-guide"].exists)
        let topHits = app.descendants(matching: .any)["browse-section-Top Hits"].firstMatch
        XCTAssertTrue(topHits.exists)
        XCTAssertTrue(topHits.label.contains("1 Found"))
        search.typeText("\n")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["search-attachment-field-guide"].exists)
        app.buttons["Clear Search"].tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        search.typeText("Opening lines")
        app.buttons["top-hit-opening-lines"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Opening lines"].waitForExistence(timeout: 10))
        let searchDraft = compose(app, prefix: "Search draft")

        goBack(in: app)
        goBack(in: app)
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        app.buttons["Dismiss Search"].tap()
        XCTAssertTrue(app.buttons["New Folder"].exists)
        XCTAssertTrue(app.buttons["edit-folders"].exists)
        app.buttons["folder-all"].tap()
        XCTAssertTrue(app.buttons["note-opening-lines"].exists)
        app.buttons["note-opening-lines"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Opening lines"].waitForExistence(timeout: 10))
        let allNotesDraft = compose(app, prefix: "All Notes draft")

        app.terminate()
        app.launch()
        let rootDraft = compose(app, prefix: "Folders draft")
        goBack(in: app)
        XCTAssertTrue(app.staticTexts[rootDraft].exists)
        goBack(in: app)
        app.buttons["folder-writing"].tap()
        XCTAssertTrue(app.staticTexts[searchDraft].exists)
        XCTAssertTrue(app.staticTexts[allNotesDraft].exists)

        // The list entry point uses the same global search as Folders.
        app.textFields["phone-search"].tap()
        app.textFields["phone-search"].typeText("Park ambience")
        app.buttons["search-attachment-park-ambience"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Evening field notes"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testDragFolderIntoAndOutOfAnotherFolder() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        app.buttons["edit-folders"].tap()
        let observations = app.images["folder-reorder-observations"].firstMatch
        let studio = app.images["folder-reorder-studio"].firstMatch
        let writing = app.images["folder-reorder-writing"].firstMatch
        let archive = app.images["folder-reorder-archive"].firstMatch
        XCTAssertTrue(observations.waitForExistence(timeout: 5))

        drag(archive, onto: studio, y: 0)
        XCTAssertLessThan(archive.frame.minY, studio.frame.minY)
        drag(archive, onto: studio, y: 0)
        XCTAssertGreaterThan(archive.frame.minY, studio.frame.minY)

        drag(observations, onto: app.staticTexts["Studio"], y: 0)
        XCTAssertGreaterThan(observations.frame.minY, studio.frame.minY)

        drag(studio, onto: app.staticTexts["Observations"], y: 0)
        XCTAssertGreaterThan(observations.frame.minY, studio.frame.minY)

        drag(observations, onto: app.staticTexts["Studio"], y: -21)
        XCTAssertLessThan(observations.frame.minY, studio.frame.minY)
        app.buttons["Done Editing Folders"].tap()
        XCTAssertTrue(app.buttons["folder-observations"].exists)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["folder-observations"].exists)
        XCTAssertLessThan(app.buttons["folder-observations"].frame.minY, app.buttons["folder-studio"].frame.minY)

        app.buttons["edit-folders"].tap()
        drag(observations, onto: app.staticTexts["Writing Ideas"], y: 0)
        XCTAssertGreaterThan(observations.frame.minY, writing.frame.minY)
        app.buttons["Done Editing Folders"].tap()
        XCTAssertFalse(app.buttons["folder-observations"].exists)
        app.buttons["folder-writing"].tap()
        XCTAssertTrue(app.buttons["folder-observations"].exists)
    }

    @MainActor
    func testFolderEditsAndListArrangementPersistAcrossRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let suffix = UUID().uuidString.prefix(5)
        let parent = "Review \(suffix)"
        let child = "Child \(suffix)"
        let renamed = "Leaf \(suffix)"
        app.launch()

        app.buttons["New Folder"].tap()
        saveFolder(named: parent, button: "Add", in: app)
        app.buttons["edit-folders"].tap()
        app.buttons["Actions for \(parent)"].tap()
        app.buttons["Add Folder"].tap()
        saveFolder(named: child, button: "Add", in: app)
        app.buttons["Actions for \(child)"].tap()
        app.buttons["Rename"].tap()
        saveFolder(named: renamed, button: "Save", in: app)
        app.buttons["Done Editing Folders"].tap()

        app.staticTexts[parent].tap()
        XCTAssertTrue(app.staticTexts[renamed].exists)
        app.staticTexts[renamed].tap()
        let title = compose(app, prefix: "Keep this note")
        goBack(in: app)
        app.buttons["folder-options"].tap()
        app.buttons["Sort By"].tap()
        app.buttons["Title"].tap()
        XCTAssertEqual(app.buttons["Sort By"].value as? String, "Title")
        app.buttons["Sort By"].tap()
        app.buttons["Oldest First"].tap()
        app.buttons["Group By Date"].tap()
        app.buttons["Off"].tap()
        XCTAssertEqual(app.buttons["Group By Date"].value as? String, "Off")

        app.terminate()
        app.launch()
        app.staticTexts[parent].tap()
        app.staticTexts[renamed].tap()
        XCTAssertTrue(app.staticTexts[title].exists)
        XCTAssertFalse(app.staticTexts["Today"].exists)
        app.buttons["folder-options"].tap()
        XCTAssertEqual(app.buttons["Sort By"].value as? String, "Title")
        XCTAssertEqual(app.buttons["Group By Date"].value as? String, "Off")
        app.buttons["Sort By"].tap()
        XCTAssertTrue(app.buttons["Oldest First"].isSelected)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.20)).tap()
        XCTAssertTrue(app.buttons["Oldest First"].waitForNonExistence(timeout: 5))
        goBack(in: app)
        goBack(in: app)

        app.buttons["edit-folders"].tap()
        app.buttons["Actions for \(parent)"].tap()
        app.buttons["Delete"].tap()
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.buttons["Actions for \(parent)"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Actions for \(renamed)"].exists)
        app.buttons["Done Editing Folders"].tap()
        app.terminate()
        app.launch()
        XCTAssertFalse(app.staticTexts[parent].exists)
        app.buttons["folder-inbox"].tap()
        XCTAssertTrue(app.staticTexts[title].exists)
    }

    @MainActor
    func testFolderListDateSectionsAndMenuPlacement() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        app.buttons["folder-studio"].tap()
        XCTAssertTrue(app.staticTexts["Yesterday"].exists)
        XCTAssertTrue(app.staticTexts["Previous 7 Days"].exists)
        XCTAssertTrue(app.staticTexts["Previous 30 Days"].exists)
        let row = app.buttons["note-studio-light"]
        XCTAssertEqual(row.label, "Window light, Put the lamp on the shelf and read the first page from the doorway.")

        let options = app.buttons["folder-options"]
        let buttonBottom = options.frame.maxY
        options.tap()
        let add = app.buttons["Add Folder"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertLessThan(add.frame.minY, buttonBottom)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.20)).tap()
        XCTAssertTrue(add.waitForNonExistence(timeout: 5))
        XCTAssertTrue(options.isHittable)
    }

    @MainActor
    func testReadingChecklistAndAttachmentMenu() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        app.buttons["folder-inbox"].tap()
        app.buttons["note-field-notes"].tap()
        let sampleTitle = app.webViews.staticTexts["Evening field notes"]
        XCTAssertTrue(sampleTitle.waitForExistence(timeout: 10))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        app.buttons["Attachment"].tap()
        XCTAssertTrue(app.buttons["Record Audio"].waitForExistence(timeout: 3))
        app.buttons["Record Audio"].tap()
        XCTAssertTrue(app.staticTexts["New Recording"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts["Record Audio"].exists)
        app.buttons["Recording Options"].tap()
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 3))
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["New Recording"].waitForNonExistence(timeout: 5))

        let item = "Review checklist \(UUID().uuidString.prefix(5))"
        insertChecklistItem(item, in: app)
        XCTAssertTrue(sampleTitle.exists)
        XCTAssertTrue(app.webViews.staticTexts[item].exists)

        app.buttons["new-note"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.buttons["finish-editing"].tap()
        let emptyItem = "First checklist \(UUID().uuidString.prefix(5))"
        insertChecklistItem(emptyItem, in: app)

        app.terminate()
        app.launch()
        app.buttons["folder-inbox"].tap()
        let emptyDraft = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", emptyItem)).firstMatch
        XCTAssertTrue(emptyDraft.waitForExistence(timeout: 5))
        emptyDraft.tap()
        XCTAssertTrue(app.webViews.staticTexts[emptyItem].waitForExistence(timeout: 10))
        XCTAssertTrue(checklistItem(emptyItem, in: app).exists)
        goBack(in: app)
        app.buttons["note-field-notes"].tap()
        XCTAssertTrue(app.webViews.staticTexts[item].waitForExistence(timeout: 10))
        XCTAssertTrue(checklistItem(item, in: app).exists)
    }

    @MainActor
    private func compose(_ app: XCUIApplication, prefix: String) -> String {
        let title = "\(prefix) \(UUID().uuidString.prefix(5))"
        app.buttons["new-note"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Text Styles"].exists)
        app.webViews.textViews["Note body"].typeText(title)
        app.buttons["finish-editing"].tap()
        XCTAssertTrue(app.webViews.staticTexts[title].waitForExistence(timeout: 5))
        return title
    }

    @MainActor
    private func insertChecklistItem(_ item: String, in app: XCUIApplication) {
        app.buttons["Checklist"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.webViews.textViews["Note body"].typeText(item)
        app.buttons["finish-editing"].tap()
        XCTAssertTrue(checklistItem(item, in: app).waitForExistence(timeout: 5))
    }

    @MainActor
    private func saveFolder(named name: String, button: String, in app: XCUIApplication) {
        let field = app.textFields["folder-name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText(name)
        XCTAssertEqual(field.value as? String, name)
        let save = app.buttons[button]
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    }

    @MainActor
    private func checklistItem(_ text: String, in app: XCUIApplication) -> XCUIElement {
        app.webViews.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Task item checkbox for \(text)")).firstMatch
    }

    @MainActor
    private func goBack(in app: XCUIApplication) {
        app.navigationBars.buttons.firstMatch.tap()
    }

    @MainActor
    private func drag(_ handle: XCUIElement, onto label: XCUIElement, y: CGFloat) {
        let center = CGVector(dx: 0.5, dy: 0.5)
        let start = handle.coordinate(withNormalizedOffset: center)
        let destination = label.coordinate(withNormalizedOffset: center).withOffset(CGVector(dx: 0, dy: y))
        start.press(forDuration: 0.05, thenDragTo: destination, withVelocity: .slow, thenHoldForDuration: 0.15)
    }

    @MainActor
    func testAudioLibraryListsPlaysAndEditsSandboxRecordings() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        let audio = app.buttons["audio-library"]
        XCTAssertTrue(audio.waitForExistence(timeout: 10))
        XCTAssertEqual(audio.label, "Audio, 5 recordings")
        audio.tap()

        XCTAssertTrue(app.staticTexts["Shared callback"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Studio room"].exists)
        XCTAssertTrue(app.staticTexts["Unattached audio"].exists)
        XCTAssertTrue(app.staticTexts["Legacy tone"].exists)
        XCTAssertTrue(app.staticTexts["Unused legacy"].exists)
        XCTAssertEqual(app.staticTexts["audio-count"].label, "5 recordings")
        waitForDetail("audio-detail-Unattached audio", containing: "00:04", in: app)
        waitForDetail("audio-detail-Legacy tone", containing: "00:07", in: app)
        XCTAssertTrue(app.staticTexts["audio-detail-Shared callback"].label.contains("MP3"))
        XCTAssertTrue(app.staticTexts["audio-detail-Studio room"].label.contains("M4A"))
        XCTAssertTrue(app.staticTexts["audio-detail-Shared callback"].label.contains("Today at"))
        XCTAssertEqual(app.images["audio-in-note-Shared callback"].label, "In a note")
        XCTAssertEqual(app.images["audio-in-note-Unattached audio"].label, "Not in a note")

        let search = app.textFields["audio-search"]
        search.tap()
        search.typeText("Studio")
        XCTAssertEqual(app.staticTexts["audio-count"].label, "1 recordings")
        XCTAssertTrue(app.staticTexts["Studio room"].exists)
        XCTAssertFalse(app.staticTexts["Shared callback"].exists)
        app.buttons["Clear Search"].tap()
        search.typeText("mp3")
        XCTAssertTrue(app.staticTexts["Shared callback"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Studio room"].exists)
        app.buttons["Clear Search"].tap()
        search.typeText("zzz")
        XCTAssertEqual(app.staticTexts["audio-count"].label, "0 recordings")
        XCTAssertFalse(app.staticTexts["Shared callback"].exists)
        app.buttons["Clear Search"].tap()
        XCTAssertEqual(app.staticTexts["audio-count"].label, "5 recordings")

        let record = app.buttons["record-library-audio"]
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        XCTAssertLessThan(search.frame.maxX, record.frame.minX)
        XCTAssertEqual(record.frame.width, 52, accuracy: 2)
        record.tap()
        XCTAssertTrue(app.staticTexts["New Recording"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts["Record Audio"].exists)
        XCTAssertTrue(app.buttons["save-recording"].exists)
        app.buttons["Recording Options"].tap()
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 3))
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.buttons["record-library-audio"].waitForExistence(timeout: 5))

        app.buttons["audio-options"].tap()
        XCTAssertTrue(app.buttons["audio-new-recording"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["transcribe-missing-audio"].exists)
        XCTAssertTrue(app.buttons["Select Files"].exists)
        app.buttons["audio-new-recording"].tap()
        XCTAssertTrue(app.staticTexts["New Recording"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts["Record Audio"].exists)
        app.buttons["Recording Options"].tap()
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 3))
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.buttons["audio-options"].waitForExistence(timeout: 5))

        app.buttons["audio-options"].tap()
        app.buttons["Group By Date"].tap()
        app.buttons["Off"].tap()
        app.buttons["Sort By"].tap()
        app.buttons["Title"].tap()
        XCTAssertEqual(app.buttons["Sort By"].value as? String, "Title")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.20)).tap()
        XCTAssertTrue(app.buttons["Title"].waitForNonExistence(timeout: 5))
        assertVerticalOrder(["Legacy tone", "Shared callback", "Studio room", "Unattached audio", "Unused legacy"], in: app)

        app.buttons["audio-options"].tap()
        app.buttons["Sort By"].tap()
        app.buttons["Oldest First"].tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.20)).tap()
        XCTAssertTrue(app.buttons["Oldest First"].waitForNonExistence(timeout: 5))
        assertVerticalOrder(["Unused legacy", "Unattached audio", "Studio room", "Shared callback", "Legacy tone"], in: app)

        app.buttons["audio-options"].tap()
        app.buttons["Sort By"].tap()
        app.buttons["In Note"].tap()
        app.buttons["Sort By"].tap()
        app.buttons["Oldest First"].tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.20)).tap()
        XCTAssertTrue(app.buttons["Oldest First"].waitForNonExistence(timeout: 5))
        XCTAssertLessThan(app.staticTexts["Unattached audio"].frame.minY, app.staticTexts["Shared callback"].frame.minY)

        app.buttons["audio-options"].tap()
        app.buttons["Sort By"].tap()
        XCTAssertTrue(app.buttons["Length"].exists)
        XCTAssertTrue(app.buttons["Type"].exists)
        XCTAssertTrue(app.buttons["Date Created"].exists)
        app.buttons["Date Created"].tap()
        app.buttons["Sort By"].tap()
        app.buttons["Newest First"].tap()
        XCTAssertEqual(app.buttons["Sort By"].value as? String, "Date Created")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.20)).tap()
        XCTAssertTrue(app.buttons["Newest First"].waitForNonExistence(timeout: 5))

        app.buttons["audio-play-Legacy tone"].tap()
        XCTAssertTrue(app.buttons["Pause Legacy tone"].waitForExistence(timeout: 5))
        app.buttons["Pause Legacy tone"].tap()
        XCTAssertTrue(app.buttons["Play Legacy tone"].waitForExistence(timeout: 5))

        app.buttons["audio-actions-Studio room"].tap()
        app.buttons["Convert"].tap()
        XCTAssertFalse(app.buttons["Convert to M4A"].isEnabled)
        XCTAssertTrue(app.buttons["Convert to WAV"].isEnabled)
        XCTAssertFalse(app.buttons["Convert to MP3"].exists)
        app.staticTexts["Audio"].tap()

        app.buttons["audio-actions-Shared callback"].tap()
        app.buttons["Convert"].tap()
        XCTAssertFalse(app.buttons["Convert to MP3"].exists)
        XCTAssertTrue(app.buttons["Convert to WAV"].isEnabled)
        XCTAssertTrue(app.buttons["Convert to M4A"].isEnabled)
        app.staticTexts["Audio"].tap()

        app.buttons["audio-actions-Shared callback"].tap()
        app.buttons["In Notes"].tap()
        XCTAssertTrue(app.buttons["Evening field notes"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Opening lines"].exists)
        XCTAssertLessThan(app.buttons["Evening field notes"].frame.minY, app.buttons["Opening lines"].frame.minY)
        app.buttons["Evening field notes"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Evening field notes"].waitForExistence(timeout: 20))
        goBack(in: app)
        goBack(in: app)
        app.buttons["audio-library"].tap()

        app.buttons["audio-actions-Studio room"].tap()
        app.buttons["Rename"].tap()
        let name = app.textFields["folder-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Choose a name for this recording."].exists)
        if name.buttons["Clear text"].waitForExistence(timeout: 2) {
            name.buttons["Clear text"].tap()
        }
        name.typeText("Renamed studio")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Renamed studio"].waitForExistence(timeout: 5))
        app.buttons["audio-actions-Renamed studio"].tap()
        app.buttons["In Notes"].tap()
        app.buttons["Before the next session"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Renamed studio"].waitForExistence(timeout: 20))
        goBack(in: app)
        goBack(in: app)
        app.buttons["audio-library"].tap()

        app.buttons["audio-actions-Unattached audio"].tap()
        app.buttons["In Notes"].tap()
        XCTAssertTrue(app.buttons["Not in any note"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Not in any note"].isEnabled)
        app.staticTexts["Audio"].tap()
        app.buttons["audio-actions-Unattached audio"].tap()
        app.buttons["Convert"].tap()
        XCTAssertFalse(app.buttons["Convert to WAV"].isEnabled)
        app.buttons["Convert to M4A"].tap()
        waitForDetail("audio-detail-Unattached audio", containing: "M4A", in: app)
        XCTAssertTrue(app.staticTexts["audio-detail-Unattached audio"].label.contains("00:04"))

        app.buttons["audio-actions-Unattached audio"].tap()
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["Delete this recording? It isn’t in any note."].waitForExistence(timeout: 5))
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["Unattached audio"].waitForNonExistence(timeout: 5))

        app.buttons["audio-actions-Legacy tone"].tap()
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["Remove this recording from 1 note? The legacy original stays on disk."].waitForExistence(timeout: 5))
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["legacy-kept.wav"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.images["audio-in-note-legacy-kept.wav"].label, "Not in a note")
        XCTAssertFalse(app.staticTexts["Legacy tone"].exists)
    }

    @MainActor
    func testSavedRecordingOffersTrimBeforeATranscript() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        app.buttons["folder-studio"].tap()
        app.buttons["note-studio-check"].tap()
        let body = app.webViews.staticTexts["Print the draft and leave space between paragraphs for pencil marks."]
        XCTAssertTrue(body.waitForExistence(timeout: 10))
        let card = app.webViews.staticTexts["Studio room"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        let options = app.buttons["Recording Options"]
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        let trim = app.buttons["Trim"]
        XCTAssertTrue(trim.waitForExistence(timeout: 3))
        let transcribe = app.buttons["transcribe-recording"]
        XCTAssertTrue(transcribe.waitForExistence(timeout: 3))
        XCTAssertTrue(transcribe.label == "Transcribe" || transcribe.label == "Transcribe Again…")
        let addTranscript = app.buttons["add-transcript"]
        XCTAssertTrue(addTranscript.exists)
        XCTAssertEqual(addTranscript.isEnabled, transcribe.label != "Transcribe")
        let laugh = app.buttons["Laugh Detection"]
        XCTAssertTrue(laugh.waitForExistence(timeout: 3))
        let save = app.buttons["Save Audio to Files"]
        XCTAssertLessThan(save.frame.minY, laugh.frame.minY)
        XCTAssertLessThan(transcribe.frame.minY, laugh.frame.minY)
        XCTAssertLessThan(laugh.frame.minY, trim.frame.minY)
        let enabled = NSPredicate(format: "isEnabled == true")
        expectation(for: enabled, evaluatedWith: trim)
        waitForExpectations(timeout: 10)
        laugh.tap()
        let detecting = app.staticTexts["Detecting laughs…"]
        let laughs = app.staticTexts["Laughs"]
        XCTAssertTrue(detecting.waitForExistence(timeout: 2) || laughs.waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["laugh-recording-name"].label.contains("Studio room"))
        if !laughs.exists {
            XCTAssertTrue(laughs.waitForExistence(timeout: 90))
        }
        XCTAssertTrue(app.staticTexts["Laughs per minute"].exists)
        XCTAssertTrue(app.staticTexts["Laughter seconds"].exists)
        XCTAssertTrue(app.staticTexts["Laughter seconds per minute"].exists)
        XCTAssertTrue(app.staticTexts["Processing"].exists)
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", "Duration")).count, 1)
        if app.buttons["laugh-row-0"].exists {
            app.buttons["laugh-row-0"].tap()
            XCTAssertEqual(app.staticTexts["laugh-count"].label, "1")
            XCTAssertTrue(app.otherElements["laugh-rates-span"].exists)
            XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", "Duration")).count, 1)
            app.buttons["laugh-play-0"].tap()
            XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 8))
            app.buttons["Pause"].tap()
        }
        app.buttons["Close"].tap()
        XCTAssertTrue(app.otherElements["laugh-screen"].waitForNonExistence(timeout: 3))
        options.tap()
        let trimAgain = app.buttons["Trim"]
        XCTAssertTrue(trimAgain.waitForExistence(timeout: 3))
        trimAgain.tap()
        XCTAssertTrue(app.staticTexts["Trimming"].waitForExistence(timeout: 3))
        app.buttons["Close"].tap()
        XCTAssertTrue(app.staticTexts["Trimming"].waitForNonExistence(timeout: 3))
        let transcript = app.buttons["transcript-toggle"]
        XCTAssertTrue(transcript.waitForExistence(timeout: 3))
        XCTAssertEqual(transcript.value as? String, "Shown")
        XCTAssertTrue(app.descendants(matching: .any)["recording-transcript"].exists)
        transcript.tap()
        XCTAssertTrue(app.descendants(matching: .any)["recording-waveform"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons["transcript-toggle"].value as? String, "Hidden")
        app.buttons["transcript-toggle"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["recording-transcript"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons["transcript-toggle"].value as? String, "Shown")
        app.buttons["save-recording"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Before the next session"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testSavedTranscriptScrollsTheSolidControls() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-PhoneScrollTranscriptFixture"]
        app.launch()
        app.buttons["folder-studio"].tap()
        app.buttons["note-studio-check"].tap()
        let card = app.webViews.staticTexts["Studio room"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        let preview = app.webViews.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Ninety nine bottles")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        card.tap()
        let transcript = app.descendants(matching: .any)["recording-transcript"]
        XCTAssertTrue(transcript.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["transcript-toggle"].value as? String, "Shown")
        XCTAssertTrue(app.staticTexts["recording-clock"].waitForExistence(timeout: 3))
        let downStart = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
        let downEnd = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.18))
        downStart.press(forDuration: 0.05, thenDragTo: downEnd)
        XCTAssertTrue(app.buttons["transcript-search"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["transcript-toggle"].exists)
        let upStart = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22))
        let upEnd = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78))
        upStart.press(forDuration: 0.05, thenDragTo: upEnd)
        XCTAssertTrue(app.buttons["transcript-toggle"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["recording-clock"].exists)
        app.buttons["transcript-toggle"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["recording-waveform"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["recording-clock"].exists)
        XCTAssertEqual(app.buttons["transcript-toggle"].value as? String, "Hidden")
    }

    @MainActor
    func testMoveToPutsARecordingInAnotherNote() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        app.buttons["audio-library"].tap()

        let record = app.buttons["record-library-audio"]
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        record.tap()
        app.buttons["Recording Options"].tap()
        XCTAssertFalse(app.buttons["move-audio"].waitForExistence(timeout: 1))
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.buttons["audio-actions-Studio room"].waitForExistence(timeout: 5))

        app.buttons["audio-actions-Studio room"].tap()
        let rename = app.buttons["Rename"]
        let moveTo = app.buttons["Move to"]
        XCTAssertTrue(moveTo.waitForExistence(timeout: 3))
        XCTAssertLessThan(rename.frame.minY, moveTo.frame.minY)
        moveTo.tap()
        tapMenu("Studio", in: app)
        XCTAssertTrue(app.buttons["A different layout"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Before the next session"].exists)
        app.staticTexts["Audio"].tap()

        app.buttons["audio-actions-Unattached audio"].tap()
        app.buttons["Move to"].tap()
        tapMenu("Unfiled", in: app)
        let empty = app.buttons["No other notes"]
        XCTAssertTrue(empty.waitForExistence(timeout: 3))
        XCTAssertFalse(empty.isEnabled)
        app.staticTexts["Audio"].tap()
        goBack(in: app)

        app.buttons["folder-studio"].tap()
        app.buttons["note-studio-check"].tap()
        let card = app.webViews.staticTexts["Studio room"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        let options = app.buttons["Recording Options"]
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        let sheetRename = app.buttons["Rename"]
        let sheetMove = app.buttons["Move to"]
        XCTAssertTrue(sheetMove.waitForExistence(timeout: 3))
        XCTAssertLessThan(sheetRename.frame.minY, sheetMove.frame.minY)
        XCTAssertLessThan(sheetMove.frame.minY, app.buttons["Save Audio to Files"].frame.minY)
        sheetMove.tap()
        tapMenu("Notes", in: app)
        tapMenu("For the weekend", in: app)
        XCTAssertTrue(app.otherElements["audio-recorder"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.webViews.staticTexts["Studio room"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.webViews.staticTexts["Print the draft and leave space between paragraphs for pencil marks."].exists)
        goBack(in: app)
        goBack(in: app)

        app.buttons["folder-inbox"].tap()
        app.buttons["note-weekend"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Studio room"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.webViews.staticTexts["Borrow the field guide. Walk down to the river before lunch."].exists)
        goBack(in: app)
        goBack(in: app)

        app.buttons["audio-library"].tap()
        app.buttons["audio-actions-Unattached audio"].tap()
        app.buttons["Move to"].tap()
        tapMenu("Writing Ideas", in: app)
        tapMenu("Opening lines", in: app)
        XCTAssertEqual(app.images["audio-in-note-Unattached audio"].label, "In a note")
        app.buttons["audio-actions-Unattached audio"].tap()
        app.buttons["In Notes"].tap()
        app.buttons["Opening lines"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Unattached audio"].waitForExistence(timeout: 10))
        goBack(in: app)
        goBack(in: app)
        app.buttons["audio-library"].tap()

        app.buttons["audio-actions-Shared callback"].tap()
        app.buttons["Move to"].tap()
        tapMenu("  Observations", in: app)
        tapMenu("At the bus stop", in: app)
        app.buttons["audio-actions-Shared callback"].tap()
        app.buttons["In Notes"].tap()
        XCTAssertTrue(app.buttons["At the bus stop"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Evening field notes"].exists)
        XCTAssertFalse(app.buttons["Opening lines"].exists)
        app.buttons["At the bus stop"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Shared callback"].waitForExistence(timeout: 10))
        goBack(in: app)
        goBack(in: app)
        goBack(in: app)
        app.buttons["audio-library"].tap()

        app.buttons["audio-actions-Unused legacy"].tap()
        app.buttons["Move to"].tap()
        tapMenu("New Note", in: app)
        tapMenu("Archive", in: app)
        XCTAssertEqual(app.images["audio-in-note-Unused legacy"].label, "In a note")
        goBack(in: app)
        app.buttons["folder-archive"].tap()
        let created = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'note-' AND identifier != 'note-old-outline'")).firstMatch
        XCTAssertTrue(created.waitForExistence(timeout: 5))
        created.tap()
        XCTAssertTrue(app.webViews.staticTexts["Unused legacy"].waitForExistence(timeout: 10))
    }

    /// Menu rows inside Move to expose their titles. A cascaded row is the rightmost match.
    @MainActor
    private func tapMenu(_ label: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let matches = app.buttons.matching(NSPredicate(format: "label == %@", label))
        XCTAssertTrue(matches.firstMatch.waitForExistence(timeout: 5), "Missing menu item \(label)", file: file, line: line)
        let hittable = (0..<matches.count).map { matches.element(boundBy: $0) }.filter(\.isHittable)
        let choice = hittable.max { lhs, rhs in
            if lhs.frame.minX != rhs.frame.minX { return lhs.frame.minX < rhs.frame.minX }
            return lhs.frame.minY < rhs.frame.minY
        } ?? matches.firstMatch
        choice.tap()
    }

    @MainActor
    private func waitForDetail(_ identifier: String, containing text: String, in app: XCUIApplication) {
        let detail = app.staticTexts[identifier]
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        let matched = NSPredicate(format: "label CONTAINS %@", text)
        expectation(for: matched, evaluatedWith: detail)
        waitForExpectations(timeout: 10)
    }

    @MainActor
    private func assertVerticalOrder(_ names: [String], in app: XCUIApplication) {
        let rows = names.map { app.staticTexts[$0] }
        for index in rows.indices.dropLast() {
            XCTAssertLessThan(rows[index].frame.minY, rows[index + 1].frame.minY)
        }
    }
}
