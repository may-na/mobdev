import XCTest

final class ChatScenarios: XCTestCase {
    let app = XCUIApplication()
    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--demo", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    }

    func signIn(_ name: String = "Student", password: String = "1234") {
        if name != "Student" {
            let field = app.textFields["login"]
            field.tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 7) + name)
        }
        if password != "1234" {
            let field = app.secureTextFields["password"]
            field.tap()
            enterDigits(password, in: field)
        }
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
        if !app.keys["1"].exists || !app.keys["1"].isHittable {
            guard app.keys["more"].exists, app.frame.intersects(app.keys["more"].frame), app.keys["more"].isHittable else { field.typeText(value); return }
            app.keys["more"].tap()
        }
        for digit in value { app.keys[String(digit)].tap() }
    }

    func back() {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.008, dy: 0.43))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.43))
        start.press(forDuration: 0.04, thenDragTo: end)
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
        app.buttons["Закрыть"].tap()
        XCTAssertTrue(app.buttons["channel-swift@channel"].waitForExistence(timeout: 4))
        open("swift@channel")
        XCUIDevice.shared.orientation = .portrait
        let older = app.buttons["Предыдущие сообщения"]
        for _ in 0..<12 where !older.isHittable { app.scrollViews.firstMatch.swipeDown() }
        XCTAssertTrue(older.isHittable)
        older.tap()
        for _ in 0..<12 where !older.isHittable { app.scrollViews.firstMatch.swipeDown() }
        older.tap()
        for _ in 0..<12 where !app.staticTexts["swift@channel · 1"].isHittable { app.scrollViews.firstMatch.swipeDown() }
        XCTAssertEqual(app.staticTexts.matching(identifier: "swift@channel · 1").count, 1)
    }

    func testDraftsRelaunchRetryAndExpiry() {
        start(["--fail-first-send"])
        signIn()
        open("design@channel")
        let draft = app.descendants(matching: .any)["draft"].firstMatch
        tapCenter(draft)
        enterDigits("2026", in: draft)
        back()
        open("swift@channel")
        tapCenter(draft)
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
        retry.tap()
        app.alerts.buttons["Отправить ещё раз"].tap()
        XCTAssertTrue(app.staticTexts["Отправлено"].waitForExistence(timeout: 5))
        XCTAssertNotEqual(draft.value as? String, "31415")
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

extension ChatScenarios {
    func testNotificationOpensChannelWarmAndCold() throws {
        start()
        signIn()
        XCTAssertTrue(app.buttons["channel-design@channel"].waitForExistence(timeout: 8))
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        app.buttons["channelOptions"].tap()
        app.buttons["Включить уведомления"].tap()
        let allow = springboard.buttons.matching(NSPredicate(format: "label IN %@", ["Разрешить", "Allow"])).firstMatch
        let pending = app.descendants(matching: .any)["authPending"].firstMatch
        for _ in 0..<18 {
            if allow.waitForExistence(timeout: 3) { allow.tap(); break }
            let inApp = app.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Разрешить", "Allow"])).firstMatch
            if inApp.exists { inApp.tap(); break }
            if !pending.exists { break }
        }
        XCTAssertTrue(pending.waitForNonExistence(timeout: 10), "Notification permission is still pending")

        func createIncoming() {
            app.buttons["channelOptions"].tap()
            app.buttons["Новое сообщение в демо-канале"].tap()
        }

        let match = NSPredicate(format: "label CONTAINS[c] %@ AND label CONTAINS[c] %@", "design@channel", "Новых сообщений")
        let banner = springboard.descendants(matching: .any).matching(match).firstMatch
        createIncoming()
        XCTAssertTrue(banner.waitForExistence(timeout: 12), springboard.debugDescription)
        banner.tap()
        XCTAssertTrue(app.navigationBars["design@channel"].waitForExistence(timeout: 8))
        back()
        createIncoming()
        XCTAssertTrue(banner.waitForExistence(timeout: 12))
        app.terminate()
        let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.005))
        let bottom = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.85))
        top.press(forDuration: 0.05, thenDragTo: bottom)
        let delivered = springboard.buttons.matching(match).firstMatch
        XCTAssertTrue(delivered.waitForExistence(timeout: 8), springboard.debugDescription)
        // Notification Center may expand a stack on the first tap.
        for _ in 0..<2 {
            let frame = delivered.frame
            let point = springboard.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX, dy: frame.midY))
            point.tap()
            if app.wait(for: .runningForeground, timeout: 4) { break }
        }
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(app.navigationBars["design@channel"].waitForExistence(timeout: 12), app.debugDescription)
    }
}
