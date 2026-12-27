import XCTest

/// Walks through the app in the simulator and saves a picture of every screen, then types
/// with the keyboard if the simulator lets us enable it (see .github/workflows/ios.yml).
@MainActor
final class ScreensTests: XCTestCase {
    private var step = 0

    private func save(_ name: String) {
        step += 1
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] else { return }
        let file = URL(fileURLWithPath: dir).appendingPathComponent(String(format: "%02d-%@.png", step, name))
        try? shot.pngRepresentation.write(to: file)
    }

    private func pause(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    func testScreens() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launch()
        pause(2)
        save("home")

        app.staticTexts["外观与字体"].tap()
        pause(1)
        save("appearance")
        app.swipeUp()
        pause(1)
        save("appearance-font")
        let fontRow = app.staticTexts["字体"].firstMatch
        if fontRow.waitForExistence(timeout: 3) {
            fontRow.tap()
            pause(1)
            save("fonts")
            app.staticTexts["AtlanYuey Sans R"].firstMatch.tap()
            pause(1)
            app.navigationBars.buttons.firstMatch.tap()
            pause(1)
            app.swipeDown()
            pause(1)
            save("appearance-rounded")
        } else {
            XCTFail("no font row")
        }
        app.navigationBars.buttons.firstMatch.tap()

        // The first deployment compiles every dictionary.
        let deploying = app.staticTexts["正在准备词库…"]
        let limit = Date().addingTimeInterval(240)
        while deploying.exists, Date() < limit { pause(2) }
        XCTAssertFalse(app.staticTexts["词库没有编译成功"].exists, "deployment failed")
        save("deployed")
    }

    func testAiPages() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launch()
        pause(2)
        let row = app.staticTexts["AI 翻译"].firstMatch
        for _ in 0..<3 where !row.isHittable { app.swipeUp() }
        row.tap()
        pause(2)
        save("ai")
        app.swipeUp()
        pause(1)
        save("ai-services")
        let add = app.buttons["添加服务"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 3), "no add button")
        add.tap()
        pause(2)
        save("ai-providers")
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("kimi")
        pause(1)
        save("ai-search")
        app.staticTexts["月之暗面 · Kimi"].firstMatch.tap()
        pause(1)
        save("ai-edit")
        let test = app.buttons["保存并测试"].firstMatch
        for _ in 0..<3 where !test.isHittable { app.swipeUp() }
        test.tap()
        pause(1)
        XCTAssertTrue(app.staticTexts["请填写 API Key"].exists, "saved without a key")
        save("ai-edit-no-key")
    }

    func testKeyboard() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launch()
        let deploying = app.staticTexts["正在准备词库…"]
        pause(2)
        let limit = Date().addingTimeInterval(240)
        while deploying.exists, Date() < limit { pause(2) }

        app.swipeUp()
        let field = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no text field")
        field.tap()
        pause(4)
        save("keyboard")
        for _ in 0..<3 where !app.keys["空格"].exists && !app.keys["分词"].exists {
            let globe = app.buttons["Next keyboard"].firstMatch
            guard globe.exists else { break }
            globe.tap()
            pause(3)
            save("keyboard-switched")
        }
        print("KEYS:", app.keys.allElementsBoundByIndex.prefix(60).map { $0.label })
        type("nihao", in: app)
        pause(1)
        save("typed-nihao")

        app.keys["空格"].firstMatch.tap()
        pause(1)
        print("VALUE:", String(describing: field.value))

        // A changed setting compiles in the background; the keyboard must type on and pick it up.
        app.swipeDown()
        app.swipeDown()
        app.staticTexts["输入"].firstMatch.tap()
        pause(1)
        let fuzzy = app.switches["z = zh"].firstMatch
        for _ in 0..<4 where !fuzzy.isHittable { app.swipeUp() }
        XCTAssertTrue(fuzzy.isHittable, "no fuzzy switch")
        let knob = fuzzy.switches.firstMatch
        if knob.exists { knob.tap() } else { fuzzy.tap() }
        app.navigationBars.buttons.firstMatch.tap()
        pause(3)
        let again = Date().addingTimeInterval(120)
        let updating = app.staticTexts["正在后台更新词库…"]
        while updating.exists, Date() < again { pause(1) }
        app.swipeUp()
        field.tap()
        pause(4)
        type("shijie", in: app)
        pause(1)
        save("typed-after-change")
        app.keys["空格"].firstMatch.tap()
        pause(1)
        print("VALUE:", String(describing: field.value))
    }

    private func type(_ text: String, in app: XCUIApplication) {
        for ch in text {
            let key = app.keys[String(ch).uppercased()].exists ? app.keys[String(ch).uppercased()] : app.keys[String(ch)]
            guard key.exists else { print("NO KEY", ch); return }
            key.tap()
        }
    }
}
