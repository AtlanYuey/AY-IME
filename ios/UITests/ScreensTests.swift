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

    /// The app icon on the Home Screen and the mark in the app, light and dark.
    func testIcon() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launch()
        pause(2)
        let row = app.staticTexts["关于"].firstMatch
        for _ in 0..<4 where !row.isHittable { app.swipeUp() }
        row.tap()
        pause(1)
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for (name, appearance) in [("light", XCUIDevice.Appearance.light), ("dark", .dark)] {
            XCUIDevice.shared.appearance = appearance
            app.activate()
            pause(2)
            save("about-\(name)")
            XCUIDevice.shared.press(.home)
            pause(2)
            let icon = home.icons["月影输入法"].firstMatch
            for _ in 0..<3 where !icon.isHittable {
                home.swipeLeft()
                pause(1)
            }
            pause(2)
            save("icon-\(name)")
        }
        XCUIDevice.shared.appearance = .light
    }

    func testAiPages() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launch()
        pause(2)
        let row = app.staticTexts["AI 翻译"].firstMatch
        for _ in 0..<3 where !row.isHittable { app.swipeUp() }
        row.tap()
        // Right after the launch the list may still move under the finger.
        if !app.navigationBars["AI 翻译"].waitForExistence(timeout: 5), row.isHittable { row.tap() }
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

    // MARK: other devices

    /// Pairs with the computer that the workflow runs next to the simulator (computer.py); what is
    /// copied there has to show up here, and the other way round.
    func testDevices() throws {
        guard let link = ProcessInfo.processInfo.environment["PAIR_URL"], let url = URL(string: link) else { throw XCTSkip("no computer") }
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launch()
        pause(1)
        app.open(url)
        let pair = app.buttons["配对"].firstMatch
        XCTAssertTrue(pair.waitForExistence(timeout: 8), "no pairing sheet")
        save("pairing")
        pair.tap()
        XCTAssertTrue(app.staticTexts["配对成功"].waitForExistence(timeout: 20), "not paired")
        save("paired")
        app.buttons["完成"].firstMatch.tap()
        pause(1)
        let row = app.staticTexts["设备互联"].firstMatch
        for _ in 0..<3 where !row.isHittable { app.swipeUp() }
        row.tap()
        XCTAssertTrue(app.staticTexts["书房电脑"].waitForExistence(timeout: 5), "no device")
        pause(2)
        save("devices")
        app.swipeUp()
        pause(1)
        save("devices-more")
        app.swipeDown()
        app.swipeDown()
        app.buttons["添加设备"].firstMatch.tap()
        pause(1)
        save("add-computer")
        app.buttons["添加手机或平板"].firstMatch.tap()
        XCTAssertTrue(app.images["配对二维码"].waitForExistence(timeout: 8), "no QR code")
        pause(1)
        save("add-phone")
        app.buttons["完成"].firstMatch.tap()

        guard let text = openTestPage(app) else { return XCTFail("no keyboard") }
        let chip = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH '粘贴另一台设备上复制的'")).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 12), "nothing offered")
        save("copied-elsewhere")
        chip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        expect(text, "电脑上刚复制的一句话", "one tap types it")
        letters("nihao", in: app)
        pause(0.5)
        press("空格", in: app)
        expect(text, "电脑上刚复制的一句话你好", "typed after it")
        text.press(forDuration: 1.2)
        pause(1)
        save("long-press")
        for name in ["全选", "Select All"] where app.menuItems[name].exists { app.menuItems[name].tap(); break }
        pause(1)
        for name in ["拷贝", "Copy"] where app.menuItems[name].exists { app.menuItems[name].tap(); break }
        pause(3)
        save("copied-here")
        // iOS asks before the keyboard may read what another app copied.
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["允许粘贴"].firstMatch
        if allow.exists { allow.tap() }
        pause(2)
        press("剪贴板", in: app)
        pause(2)
        XCTAssertTrue(app.staticTexts["电脑上刚复制的一句话你好"].exists, "the copy is not in the list")
        save("clipboard")
    }

    // MARK: the real keyboard, on the test page of the app

    private func element(_ label: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    @discardableResult
    private func press(_ label: String, in app: XCUIApplication, for seconds: TimeInterval? = nil) -> Bool {
        let e = element(label, in: app)
        guard e.waitForExistence(timeout: 3) else {
            XCTFail("no element \(label)")
            return false
        }
        // By place: what lies on the keyboard is not always "hittable" for the test.
        let middle = e.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        if let seconds { middle.press(forDuration: seconds) } else { middle.tap() }
        return true
    }

    private func letters(_ text: String, in app: XCUIApplication) {
        for c in text { press(String(c).uppercased(), in: app) }
    }

    private func expect(_ field: XCUIElement, _ wanted: String, _ what: String) {
        pause(0.6)
        let value = field.value as? String ?? "nil"
        print("VALUE: \(what): [\(value)]")
        XCTAssertEqual(value, wanted, what)
    }

    /// The page with our keyboard; its text view, or nil if the keyboard does not show.
    private func openTestPage(_ app: XCUIApplication) -> XCUIElement? {
        let text = app.textViews["text"]
        for way in [[], ["-fixedKeyboard"]] {
            app.launchArguments = ["-keyboardTest"] + way
            app.launch()
            XCTAssertTrue(app.staticTexts["准备好了"].waitForExistence(timeout: 300), "not deployed")
            app.buttons["拼音在候选栏"].tap()
            text.tap()
            pause(5)
            save("own-keyboard")
            print("VALUE: keyboard \(way): \(element("空格", in: app).exists)")
            if element("空格", in: app).exists { break }
            if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
                try? app.debugDescription.write(toFile: dir + "/tree\(way.count).txt", atomically: true, encoding: .utf8)
            }
        }
        return element("空格", in: app).exists ? text : nil
    }

    /// The number page, paired symbols, both bottom rows, in dark and light.
    func testOwnSymbols() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        guard let text = openTestPage(app) else { return XCTFail("the keyboard is not there") }
        app.buttons["深色"].tap()
        pause(1)
        save("dark-toolbar")
        letters("yueying", in: app)
        pause(1)
        save("dark-typing")
        press("展开候选", in: app)
        pause(1)
        save("dark-panel")
        press("收起候选", in: app)
        pause(0.5)
        press("空格", in: app)
        press("123", in: app)
        pause(1)
        save("dark-numbers")
        press("“”", in: app)
        expect(text, "月影“”", "a pair from the row")
        press("1", in: app)
        press("2", in: app)
        pause(0.5)
        save("dark-after-digits")
        press("%", in: app)
        expect(text, "月影“12%”", "typed inside the pair")
        press("”", in: app)
        press("。", in: app)
        expect(text, "月影“12%”。", "stepped over the closing quote")
        press("符号", in: app)
        pause(0.5)
        save("dark-symbols")
        press("《", in: app)
        expect(text, "月影“12%”。《》", "a pair from the symbol page")
        press("删除", in: app)
        expect(text, "月影“12%”。", "delete takes both halves")
        press("返回", in: app)
        press("返回", in: app)
        pause(0.5)
        app.buttons["符号在左"].tap()
        pause(1)
        save("dark-row-symbols")
        press("123", in: app)
        pause(0.5)
        save("dark-row-symbols-numbers")
        press("返回", in: app)
        press("符号", in: app)
        pause(0.5)
        save("dark-row-symbols-symbols")
        press("返回", in: app)
        press("切换到九键", in: app)
        pause(1)
        save("dark-t9")
        app.buttons["123 在左"].tap()
        app.buttons["浅色"].tap()
        pause(1)
        save("light-t9")
        press("切换到全键盘", in: app)
        press("123", in: app)
        pause(1)
        save("light-numbers")
        press("关闭标点", in: app)
        pause(0.5)
        save("light-numbers-toolbar")
        press("打开设置", in: app)
        pause(1)
        XCTAssertFalse(element("请从主屏幕打开「月影输入法」", in: app).exists, "the settings open")
        save("light-settings")
    }

    func testOwnKeyboard() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        guard let text = openTestPage(app) else { return XCTFail("the keyboard is not there") }

        // Pinyin above the candidates, then words that may follow.
        letters("nihao", in: app)
        pause(1)
        save("own-typing")
        expect(text, "", "pinyin stays out of the field")
        press("空格", in: app)
        expect(text, "你好", "a word")
        letters("rengong", in: app)
        press("人工", in: app)
        pause(0.5)
        save("own-next-words")
        expect(text, "你好人工", "a tapped candidate")
        press("智能", in: app)
        expect(text, "你好人工智能", "a next word")
        press("，", in: app)
        pause(0.5)
        save("own-after-comma")
        expect(text, "你好人工智能，", "a comma")

        // Between O and P: after "zh" it is an O.
        letters("zh", in: app)
        let o = element("O", in: app).frame, p = element("P", in: app).frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: (o.maxX + p.minX) / 2 + 2, dy: o.midY)).tap()
        letters("ngguo", in: app)
        pause(0.5)
        save("own-between-keys")
        press("空格", in: app)
        expect(text, "你好人工智能，中国", "between two keys")

        // The editing panel.
        press("关闭联想", in: app)
        pause(0.5)
        press("文字编辑", in: app)
        pause(1)
        save("own-edit")
        press("选择", in: app)
        for _ in 0..<3 { press("光标左移", in: app) }
        pause(0.5)
        save("own-select-left")
        XCTAssertTrue(element("已选 3 字：，中国", in: app).exists, "three characters chosen")
        press("剪切", in: app)
        expect(text, "你好人工智能", "cut")
        press("开头", in: app)
        pause(1)
        press("选择", in: app)
        press("光标右移", in: app, for: 0.05)
        press("光标右移", in: app, for: 0.05)
        pause(0.5)
        save("own-select-right")
        XCTAssertTrue(element("已选 2 字：你好", in: app).exists, "two characters chosen")
        press("删除", in: app)
        expect(text, "人工智能", "delete")
        press("末尾", in: app)
        pause(1)
        press("粘贴", in: app)
        pause(1)
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Paste"]
        if allow.exists { allow.tap() }
        expect(text, "人工智能，中国", "paste at the end")
        press("光标左移", in: app, for: 1.6)
        press("返回键盘", in: app)
        pause(0.5)
        letters("wo", in: app)
        press("空格", in: app)
        expect(text, "我人工智能，中国", "a held arrow goes to the start")

        // Pinyin in the text field.
        for (name, field) in [("view", text), ("field", app.textFields["field"])] {
            app.buttons["拼音在输入框"].tap()
            field.tap()
            pause(3)
            let before = name == "view" ? field.value as? String ?? "" : ""
            letters("ceshi", in: app)
            pause(1)
            save("own-inline-\(name)")
            let value = field.value as? String ?? ""
            print("VALUE: inline \(name): [\(value)]")
            XCTAssertTrue(value.contains("ce shi") || value.contains("ce'shi"), "pinyin in the \(name)")
            press("空格", in: app)
            pause(0.6)
            let after = field.value as? String ?? ""
            print("VALUE: inline word \(name): [\(after)]")
            XCTAssertTrue(after.contains("测试") && !after.contains("ce") && after.count == before.count + 2, "word in the \(name)")
            letters("ni", in: app)
            press("删除", in: app)
            press("删除", in: app)
            expect(field, after, "deleted pinyin leaves nothing in the \(name)")
        }
        save("own-end")
    }

    private func type(_ text: String, in app: XCUIApplication) {
        for ch in text {
            let key = app.keys[String(ch).uppercased()].exists ? app.keys[String(ch).uppercased()] : app.keys[String(ch)]
            guard key.exists else { print("NO KEY", ch); return }
            key.tap()
        }
    }
}
