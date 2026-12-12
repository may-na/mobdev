import XCTest

final class ChatScenarios: XCTestCase {
    let app = XCUIApplication()
    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--demo", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    }

    func signIn(_ name: String = "Student", password: String = "1234") {
        app.textFields["login"].tap()
        app.textFields["login"].typeText(name)
        app.secureTextFields["password"].tap()
        enterDigits(password, in: app.secureTextFields["password"])
        app.buttons["signIn"].tap()
    }

    func open(_ name: String) {
        let row = app.buttons["channel-" + name]
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let later = springboard.buttons["Не сейчас"]
        if later.exists && later.isHittable { later.tap() }
        tapCenter(row)
        XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8))
    }

    func tapCenter(_ element: XCUIElement) {
        let frame = element.frame
        let point = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY))
        point.tap()
    }

    func enterDigits(_ value: String, in field: XCUIElement) {
        if !app.keys["1"].isHittable {
            guard app.frame.intersects(app.keys["more"].frame), app.keys["more"].isHittable else { field.typeText(value); return }
            app.keys["more"].tap()
        }
        for digit in value { app.keys[String(digit)].tap() }
    }

    func back() {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.008, dy: 0.43))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.43))
        start.press(forDuration: 0.04, thenDragTo: end)
    }

    func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func start(_ flags: [String] = []) {
        app.launchArguments += flags
        app.launch()
        if app.buttons["logout"].waitForExistence(timeout: 2) { app.buttons["logout"].tap() }
    }

    func testLoginPagesPhotoAndRotation() {
        start()
        signIn(password: "5555")
        XCTAssertTrue(app.staticTexts["Неверный логин или пароль"].waitForExistence(timeout: 6))
        app.terminate()
        app.launch()
        signIn()
        open("design@channel")
        let image = app.buttons["Открыть картинку"]
        XCTAssertTrue(image.waitForExistence(timeout: 5))
        image.tap()
        XCTAssertTrue(app.buttons["Закрыть"].waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .landscapeLeft
        capture("01-photo-landscape")
        app.buttons["Закрыть"].tap()
        XCTAssertTrue(app.buttons["channel-swift@channel"].waitForExistence(timeout: 4))
        open("swift@channel")
        capture("02-split-view")
        XCUIDevice.shared.orientation = .portrait
        let older = app.buttons["Предыдущие сообщения"]
        for _ in 0..<12 where !older.isHittable { app.scrollViews.firstMatch.swipeDown() }
        XCTAssertTrue(older.isHittable)
        older.tap()
        for _ in 0..<12 where !older.isHittable { app.scrollViews.firstMatch.swipeDown() }
        older.tap()
        for _ in 0..<12 where !app.staticTexts["swift@channel · 1"].isHittable { app.scrollViews.firstMatch.swipeDown() }
        XCTAssertEqual(app.staticTexts.matching(identifier: "swift@channel · 1").count, 1)
        capture("03-earlier-history")
    }

    func testDraftsRelaunchRetryAndExpiry() {
        start(["--fail-first-send"])
        signIn()
        open("design@channel")
        let draft = app.descendants(matching: .any)["draft"].firstMatch
        draft.tap()
        enterDigits("2026", in: draft)
        back()
        open("swift@channel")
        draft.tap()
        enterDigits("31415", in: draft)
        app.terminate()
        app.launch()
        open("design@channel")
        XCTAssertEqual(draft.value as? String, "2026")
        back()
        open("swift@channel")
        XCTAssertEqual(draft.value as? String, "31415")
        app.buttons["send"].tap()
        let retry = app.buttons["Повторить отправку"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        capture("04-unconfirmed-send")
        retry.tap()
        app.alerts.buttons["Отправить ещё раз"].tap()
        XCTAssertTrue(app.staticTexts["Отправлено"].waitForExistence(timeout: 5))
        XCTAssertNotEqual(draft.value as? String, "31415")
        capture("05-confirmed-send")
        app.terminate()
        app.launchArguments += ["--expire-send"]
        app.launch()
        open("design@channel")
        app.buttons["send"].tap()
        XCTAssertTrue(app.staticTexts["Сессия истекла. Войдите снова."].waitForExistence(timeout: 5))
        signIn("Other")
        open("design@channel")
        XCTAssertNotEqual(draft.value as? String, "2026")
        back()
        app.buttons["logout"].tap()
        XCTAssertTrue(app.textFields["login"].waitForExistence(timeout: 5))
    }
}
