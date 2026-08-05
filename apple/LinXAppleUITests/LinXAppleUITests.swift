import XCTest

final class LinXAppleUITests: XCTestCase {
    private enum FilesScenario: String {
        case populated
        case empty
        case listError
        case conflict
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testLaunchesToLogin() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["Continue with LinX Cloud"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testFilesFakeDefaultsToChatAndCanOpenFilesTab() {
        let app = launchFilesApp(scenario: .populated)

        XCTAssertTrue(tabButton(named: "Chat", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(tabButton(named: "Files", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Show chats"].waitForExistence(timeout: 5), "Chat should remain the default tab")

        openFilesTab(in: app)

        XCTAssertTrue(fileRow("https://pod.example.test/alice/Documents/", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(fileRow("https://pod.example.test/alice/Welcome.md", in: app).exists)
    }

    @MainActor
    func testPopulatedFilesBrowseFolderAndShowStructuredRDFTableAndRawSource() {
        let app = launchFilesApp(scenario: .populated)
        openFilesTab(in: app)

        let documents = fileRow("https://pod.example.test/alice/Documents/", in: app)
        XCTAssertTrue(documents.waitForExistence(timeout: 5))
        documents.tap()

        let profile = fileRow("https://pod.example.test/alice/Documents/profile.ttl", in: app)
        XCTAssertTrue(profile.waitForExistence(timeout: 5))
        profile.tap()

        XCTAssertTrue(
            app.descendants(matching: .any)["files.structured.table"].waitForExistence(timeout: 5)
        )
        let raw = app.buttons["Raw"]
        XCTAssertTrue(raw.exists)
        raw.tap()
        let source = app.descendants(matching: .any)["files.structured.raw"]
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        XCTAssertTrue(source.label.contains("foaf:name \"Alice\""))
    }

    @MainActor
    func testEmptyFilesShowsActionableEmptyState() {
        let app = launchFilesApp(scenario: .empty)
        openFilesTab(in: app)

        XCTAssertTrue(app.staticTexts["No Files"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Create a folder or upload a file to get started."].exists)
        XCTAssertTrue(app.buttons["Create Folder"].exists)
    }

    @MainActor
    func testListErrorCanRetryIntoEmptyState() {
        let app = launchFilesApp(scenario: .listError)
        openFilesTab(in: app)

        XCTAssertTrue(app.staticTexts["Unable to Load Files"].waitForExistence(timeout: 5))
        let retry = app.buttons["Try Again"]
        XCTAssertTrue(retry.exists)
        retry.tap()

        XCTAssertTrue(app.staticTexts["No Files"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCreatesFolderFromEmptyState() {
        let app = launchFilesApp(scenario: .empty)
        openFilesTab(in: app)

        let createFolder = app.buttons["Create Folder"]
        XCTAssertTrue(createFolder.waitForExistence(timeout: 5))
        createFolder.tap()

        let sheetBar = app.navigationBars["New Folder"]
        XCTAssertTrue(sheetBar.waitForExistence(timeout: 5))
        let nameField = app.textFields["Folder name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        nameField.tap()
        nameField.typeText("Projects")
        sheetBar.buttons["Create"].tap()

        XCTAssertTrue(fileRow("https://pod.example.test/alice/Projects/", in: app).waitForExistence(timeout: 5))
    }

    @MainActor
    func testTextEditorSurfacesETagConflict() {
        let app = launchFilesApp(scenario: .conflict)
        openFilesTab(in: app)

        let welcome = fileRow("https://pod.example.test/alice/Welcome.md", in: app)
        XCTAssertTrue(welcome.waitForExistence(timeout: 5))
        welcome.tap()

        let editSource = app.buttons["Edit Source"]
        XCTAssertTrue(editSource.waitForExistence(timeout: 5))
        editSource.tap()

        let editorBar = app.navigationBars["Welcome.md"]
        XCTAssertTrue(editorBar.waitForExistence(timeout: 5))
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.2)).tap()
        if app.keyboards.firstMatch.waitForExistence(timeout: 2) == false {
            editor.press(forDuration: 0.1)
        }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        editor.typeText("\nEdited in UI test")

        let save = editorBar.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 3))
        save.tap()

        XCTAssertTrue(app.staticTexts["The remote file changed."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Conflict"].exists)
        XCTAssertTrue(app.buttons["Reload"].exists)
    }

    @MainActor
    func testEditModeMultiSelectShowsDeleteConfirmation() {
        let app = launchFilesApp(scenario: .populated)
        openFilesTab(in: app)

        let documents = fileRow("https://pod.example.test/alice/Documents/", in: app)
        let welcome = fileRow("https://pod.example.test/alice/Welcome.md", in: app)
        XCTAssertTrue(documents.waitForExistence(timeout: 5))
        XCTAssertTrue(welcome.exists)

        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 3))
        edit.tap()
        documents.tap()
        welcome.tap()

        XCTAssertTrue(app.buttons["Copy"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Move"].exists)
        XCTAssertTrue(app.buttons["URI"].exists)
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.exists)
        delete.tap()

        let alert = app.alerts["Delete permanently?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        XCTAssertTrue(alert.staticTexts["Delete 2 items? This cannot be undone."].exists)
        alert.buttons["Cancel"].tap()

        XCTAssertTrue(documents.exists)
        XCTAssertTrue(welcome.exists)
    }

    @MainActor
    private func launchFilesApp(scenario: FilesScenario) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments.append("-LinXFilesUITest")
        app.launchEnvironment["LINX_FILES_SCENARIO"] = scenario.rawValue
        app.launch()
        return app
    }

    @MainActor
    private func openFilesTab(in app: XCUIApplication) {
        let files = tabButton(named: "Files", in: app)
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        files.tap()
        XCTAssertTrue(app.navigationBars["Files"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    private func tabButton(named name: String, in app: XCUIApplication) -> XCUIElement {
        let tabBarButton = app.tabBars.buttons[name].firstMatch
        if tabBarButton.exists { return tabBarButton }
        return app.buttons[name].firstMatch
    }

    @MainActor
    private func fileRow(_ url: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["files.row.\(url)"].firstMatch
    }
}
