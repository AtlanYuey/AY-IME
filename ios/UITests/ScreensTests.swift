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
        // The workflow switches the simulator to dark and runs this once more.
        let look = ProcessInfo.processInfo.environment["LOOK"] ?? "light"
        save("about-\(look)")
        XCUIDevice.shared.press(.home)
        pause(2)
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let icon = home.icons["月影输入法"].firstMatch
        for _ in 0..<3 where !icon.isHittable {
            home.swipeLeft()
            pause(1)
        }
        pause(2)
        save("icon-\(look)")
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
        addKeyboard()   // iOS does not always take the list that the workflow writes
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
        bringOurs(app, "keyboard")
        pause(3)   // until iOS 18 has forgotten the keys of the other one
        type("nihao", in: app)
        pause(1)
        save("typed-nihao")

        shownKey("空格", in: app).tap()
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
        shownKey("空格", in: app).tap()
        pause(1)
        print("VALUE:", String(describing: field.value))

        // iOS 27 may put an empty strip above a keyboard that was open while its app was away.
        let before = place(app)
        XCUIDevice.shared.press(.home)
        pause(2)
        app.activate()
        pause(3)
        if !oursIsShown(app) {
            field.tap()
            pause(3)
        }
        save("keyboard-back")
        print("VALUE: back again: \(before) -> \(place(app))")
        type("women", in: app)
        pause(1)
        save("typed-back")
        shownKey("空格", in: app).tap()
        pause(1)
        let typed = field.value as? String ?? ""   // the letters as they are without full access
        XCTAssertTrue(typed.contains("我们") || typed.contains("women"), "typing after coming back: \(typed)")
    }

    // MARK: switching to another keyboard

    /// The globe of our keyboard: a tap goes to the next keyboard, holding it shows the list. Here the
    /// keyboard is the extension that it is on a real device, added in Settings the way a person does it.
    func testGlobe() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "an iPhone draws the globe itself")
        continueAfterFailure = true
        let hardware = ProcessInfo.processInfo.environment["HARDWARE"] != nil   // … keyboard, see ios.yml
        let name = hardware ? "hardware" : "globe"
        if !hardware { addKeyboard() }

        let app = XCUIApplication()
        app.launch()
        let deploying = app.staticTexts["正在准备词库…"]
        pause(2)
        let limit = Date().addingTimeInterval(240)
        while deploying.exists, Date() < limit { pause(2) }
        let field = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
        for _ in 0..<3 where !field.isHittable { app.swipeUp() }
        field.tap()
        pause(3)
        closeTip(app)
        save(name + "-field")
        tree(app, name)

        guard chooseOurs(app, name) else { return XCTFail("our keyboard does not come up") }
        save(name + "-ours")
        press(Self.globe, in: app, for: 1.5)
        pause(0.5)
        save(name + "-held")
        tree(app, name + "-held")
        let english = element("English (US)", in: app)
        print("VALUE: \(name): the list after holding: \(english.exists)")
        XCTAssertTrue(english.exists, "holding the globe shows no list")
        if english.exists {
            english.tap()
            pause(2)
            closeTip(app)
            save(name + "-chosen")
            print("VALUE: \(name): ours after choosing English: \(isOurs(app))")
            XCTAssertFalse(isOurs(app), "the list does not switch")
        }

        guard isOurs(app) || chooseOurs(app, name + "-again") else { return XCTFail("our keyboard does not come back") }
        press(Self.globe, in: app)
        pause(2)
        closeTip(app)
        save(name + "-tapped")
        print("VALUE: \(name): ours after a tap: \(isOurs(app))")
        XCTAssertFalse(isOurs(app), "a tap on the globe does not switch")
    }

    /// Away to the Home Screen and back, sooner or later: iOS takes pictures of the app in light and dark
    /// meanwhile. The keyboard has to type afterwards and has to have its own colours (see the pictures).
    /// Once as the system is, once in a dark app, once with a field that wants a dark keyboard.
    func testBack() throws {
        continueAfterFailure = true
        let system = ProcessInfo.processInfo.environment["LOOK"] ?? "light"
        if system == "light" { addKeyboard() }
        let app = XCUIApplication()
        func open(_ arguments: [String]) -> XCUIElement {
            app.launchArguments = arguments
            app.launch()
            pause(2)
            let limit = Date().addingTimeInterval(240)
            while app.staticTexts["正在准备词库…"].exists, Date() < limit { pause(2) }
            // A slow machine shows the page late, and the field is far down on it.
            let shown = app.descendants(matching: .any).matching(NSPredicate(format: "label == '设置' OR elementType == %d",
                                                                             XCUIElement.ElementType.textField.rawValue)).firstMatch
            _ = shown.waitForExistence(timeout: 30)
            app.swipeUp()
            for _ in 0..<5 where !app.textFields.firstMatch.exists && !app.textViews.firstMatch.exists {
                pause(2)
                app.swipeUp()
            }
            let field = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
            for _ in 0..<3 where !field.isHittable { app.swipeUp() }
            field.tap()
            pause(3)
            closeTip(app)
            return field
        }
        func leave(_ seconds: TimeInterval) {
            XCUIDevice.shared.press(.home)
            pause(seconds)
            app.activate()
            pause(3)
        }
        for (look, arguments) in [("system", []), ("app", ["-lookDark"]), ("field", ["-fieldDark"])] as [(String, [String])] {
            let name = "back-\(system)-\(look)", field = open(arguments)
            bringOurs(app, name)
            let key = shownKey("W", in: app)
            guard key.exists else { XCTFail("\(name): no key W"); continue }
            let place = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: key.frame.midX, dy: key.frame.midY))
            func types(_ when: String) {   // by place: the test may not see the keys
                let before = field.value as? String ?? "", keys = app.keys.count
                save("\(name)-\(when)")
                place.tap()
                pause(1.5)
                let after = field.value as? String ?? ""
                print("VALUE: \(name) \(when): \(keys) keys, ours \(isOurs(app)), [\(before)] -> [\(after)]")
                XCTAssertNotEqual(before, after, "\(name) \(when): the key does nothing")
            }
            types("before")
            for seconds in look == "system" ? [2.0, 8.0] : [2.0] {
                leave(seconds)
                types("after-\(Int(seconds))")
                pause(5)
                types("after-\(Int(seconds))-later")
            }
            app.terminate()
        }
    }

    /// From the system's keyboard to ours.
    private func bringOurs(_ app: XCUIApplication, _ name: String) {
        if UIDevice.current.userInterfaceIdiom == .pad {   // its globe is elsewhere: pick from the list
            _ = chooseOurs(app, name)
            return
        }
        for _ in 0..<6 where !(isOurs(app) && oursIsShown(app)) {   // the system's pinyin has a 空格 too
            closeTip(app)
            let globe = app.buttons["Next keyboard"].firstMatch
            // Newer versions draw the globe below the keyboard, where it cannot be asked for by name.
            if globe.exists { globe.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.105, dy: 0.954)).tap() }
            pause(3)
            save(name + "-switched")
            closeTip(app)   // it lies over the keyboard
        }
    }

    /// iOS gives its own key the same name in Chinese; the language key only we have.
    private static let globe = "下一个键盘"
    /// The first page of the app shows a picture of the keyboard with the same keys, further up.
    private func isOurs(_ app: XCUIApplication) -> Bool {
        let keys = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "切换语言，上滑选择"))
        return keys.allElementsBoundByIndex.contains { $0.exists && $0.frame.minY > app.frame.midY }
    }

    /// Settings starts at its first page and goes on from there, in the simulator after many seconds.
    private func waitForPage(of settings: XCUIApplication) {
        let start = Date()
        func bars() -> [String] { settings.navigationBars.allElementsBoundByIndex.map(\.identifier) }
        while Date().timeIntervalSince(start) < 25, !bars().contains(where: { !["Settings", "Apps", ""].contains($0) }) { pause(1) }
        print("VALUE: Settings after \(Int(Date().timeIntervalSince(start))) s: \(bars())")
        pause(2)
    }

    /// Which link leads to 从其他 App 粘贴 itself.
    func testPasteLinks() throws {
        continueAfterFailure = true
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences"), id = "com.atlanyuey.ayime"
        func bars() -> [String] { settings.navigationBars.allElementsBoundByIndex.map(\.identifier) }
        // By hand first: what is there, and what it is called.
        settings.launch()
        pause(3)
        if openRow("Apps", in: settings) {
            pause(3)
            let row = settings.buttons.matching(NSPredicate(format: "label == '月影输入法'")).firstMatch
            for _ in 0..<8 where !row.exists || !row.isHittable { settings.swipeUp() }
            save("page-apps")
            print("VALUE: in the list of apps: \(row.exists)")
            if row.exists {
                row.tap()
                pause(4)
                save("page-app")
                tree(settings, "page-app")
                print("VALUE: the page of the app: \(bars()), \(settings.buttons.allElementsBoundByIndex.map { "\($0.identifier)|\($0.label)" })")
                if openRow("Paste from Other Apps", in: settings) {
                    pause(2)
                    save("page-paste")
                    tree(settings, "page-paste")
                    print("VALUE: the page of pasting: \(bars())")
                }
            }
        }
        for warm in [true, false] {
            for (n, link) in ["app-settings:", "App-prefs:\(id)", "App-prefs:\(id)&path=PASTE_BETWEEN_APPS", "App-prefs:\(id)&path=PASTEBOARD"].enumerated() {
                if warm {
                    settings.terminate()
                    settings.launch()
                    pause(4)
                    XCUIDevice.shared.press(.home)
                    pause(1)
                } else { settings.terminate() }
                XCUIDevice.shared.system.open(URL(string: "ayime://try?" + link.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)!)
                let came = settings.wait(for: .runningForeground, timeout: 8)
                let start = Date()
                while Date().timeIntervalSince(start) < 9, !bars().contains(where: { !["Settings", "Apps", ""].contains($0) }) { pause(1) }
                pause(1)
                save("link-\(warm ? "warm" : "cold")-\(n)")
                tree(settings, "link-\(warm ? "warm" : "cold")-\(n)")
                let words = ["Paste from Other Apps", "Ask", "Deny", "Allow"].filter { came && element($0, in: settings).exists }
                print("VALUE: \(warm ? "warm" : "cold") \(link): opened \(came), \(bars()), \(words)")
            }
        }
    }

    /// From the app and from the keyboard to the page of Settings where 从其他 App 粘贴 is.
    func testPasteAccess() throws {
        continueAfterFailure = true
        guard allowFullAccess() else { return XCTFail("no Full Access") }
        UIPasteboard.general.string = "别处复制的一句话"
        let app = XCUIApplication(), settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.terminate()
        app.launch()
        pause(2)
        let limit = Date().addingTimeInterval(240)
        while app.staticTexts["正在准备词库…"].exists, Date() < limit { pause(2) }
        func showKeyboard() {
            var field: XCUIElement { app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch }
            for _ in 0..<5 where !field.exists || !field.isHittable { app.swipeUp() }   // not in the list before that
            save("paste-field")
            guard field.exists else { return XCTFail("no text field") }
            field.tap()
            pause(4)
            for _ in 0..<6 where !isOurs(app) {
                if let allow = question("Allow Paste", "允许粘贴") { allow.tap() } else {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.105, dy: 0.954)).tap()
                    pause(3)
                    if question("Allow Paste", "允许粘贴") == nil { closeTip(app) }
                }
            }
            for _ in 0..<10 where question("Allow Paste", "允许粘贴") == nil { pause(1) }
            question("Allow Paste", "允许粘贴")?.tap()   // Settings has the entry only after the first question
            pause(2)
        }
        func check(_ name: String) {
            XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 15), "\(name): Settings does not open")
            waitForPage(of: settings)
            save(name)
            tree(settings, name)
            print("VALUE: \(name): the entry: \(element("Paste from Other Apps", in: settings).exists)")
        }

        showKeyboard()
        press("剪贴板", in: app)
        pause(2)
        save("paste-panel")
        press("设置粘贴权限", in: app)
        check("paste-from-keyboard")
        settings.terminate()

        // Once more with the app not running: it starts and goes on to Settings.
        app.terminate()
        XCUIDevice.shared.system.open(URL(string: "ayime://paste")!)
        check("paste-cold")
        settings.terminate()

        app.launch()
        pause(3)
        let row = element("粘贴权限", in: app)
        for _ in 0..<4 where !row.exists || !row.isHittable { app.swipeUp() }
        save("paste-home")
        row.tap()
        check("paste-from-app")
    }

    /// The user wants a dark keyboard in a light system (and in the dark pass of the workflow a light one
    /// in a dark system): iOS draws the ground in the system's colour, ours has to cover it.
    func testOwnLook() throws {
        continueAfterFailure = true
        let system = ProcessInfo.processInfo.environment["LOOK"] ?? "light", wanted = system == "light" ? "dark" : "light"
        // The keyboard reads the settings of the app only with Full Access.
        if system == "light" { guard allowFullAccess() else { return XCTFail("no Full Access") } }
        let app = XCUIApplication()
        guard openTestPage(app) != nil else { return XCTFail("no keyboard") }
        defer {
            app.launchArguments = ["-keyboardTest"]
            app.launch()
            app.buttons["随系统"].tap()
            pause(2)
        }
        app.buttons[wanted == "dark" ? "深色" : "浅色"].tap()
        pause(2)
        app.terminate()

        app.launchArguments = []
        app.launch()
        pause(2)
        app.swipeUp()
        for _ in 0..<5 where !app.textFields.firstMatch.exists && !app.textViews.firstMatch.exists {
            pause(2)
            app.swipeUp()
        }
        let field = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
        for _ in 0..<3 where !field.isHittable { app.swipeUp() }
        field.tap()
        pause(3)
        let name = "look-\(wanted)-in-\(system)"
        for _ in 0..<2 {   // the question for the clipboard lies over everything until it is answered
            bringOurs(app, name)
            question("Allow Paste", "允许粘贴")?.tap()
            pause(2)
        }
        print("VALUE: \(name): ours \(isOurs(app))")
        XCTAssertTrue(isOurs(app), "not our keyboard")
        save(name + "-keys")
        press("剪贴板", in: app)
        pause(1)
        save(name + "-clipboard")
        press("收起剪贴板", in: app)
        pause(1)
        type("nihao", in: app)
        pause(1)
        save(name + "-typing")
        press("展开候选", in: app)
        pause(1)
        save(name + "-candidates")
        press("收起候选", in: app)
        pause(1)
        app.keys["空格"].firstMatch.tap()
        pause(1)
        XCUIDevice.shared.press(.home)
        pause(3)
        app.activate()
        pause(4)
        save(name + "-back")
    }

    /// Settings > General > Keyboard > Keyboards > Add New Keyboard.
    private func addKeyboard() {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        pause(3)
        for row in ["General", "Keyboard", "Keyboards", "Add New Keyboard", "月影输入法"] where !openRow(row, in: settings) {
            save("globe-settings-stuck")
            return tree(settings, "globe-settings")
        }
        save("globe-added")
    }

    /// Picks our keyboard from the list of the system keyboard.
    private func chooseOurs(_ app: XCUIApplication, _ name: String) -> Bool {
        for round in 0..<3 where !isOurs(app) {
            let globe = [Self.globe, "Next keyboard"].map { app.buttons[$0].firstMatch }.first { $0.exists }
            guard let globe else { break }
            globe.press(forDuration: 1.5)
            pause(0.5)
            save("\(name)-list-\(round)")
            let row = app.descendants(matching: .cell).matching(NSPredicate(format: "label BEGINSWITH %@", "月影输入法, ")).firstMatch
            if row.exists { row.tap() }
            pause(3)
            closeTip(app)
        }
        if !isOurs(app) {
            save(name + "-missing")
            tree(app, name + "-missing")
        }
        return isOurs(app)
    }

    /// iOS explains the globe the first time somebody uses it.
    private func closeTip(_ app: XCUIApplication) {
        for word in ["Continue", "继续"] where app.buttons[word].exists {
            app.buttons[word].tap()
            pause(1)
        }
    }

    /// The same key while the keyboard is part of the test page.
    func testGlobeInApp() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        guard openTestPage(app) != nil else { return XCTFail("the keyboard is not there") }
        let globe = element(Self.globe, in: app)
        print("VALUE: globe in the app: \(globe.exists) \(globe.exists ? "\(globe.frame)" : "")")
        guard globe.exists else { return }
        let key = globe.frame
        var finger = Fingers()
        finger.tap(CGPoint(x: key.midX, y: key.midY), at: 0, for: 2.5)
        XCTAssertNil(finger.begin())
        pause(1.5)
        save("globe-in-app-holding")
        pause(2)
        save("globe-in-app-held")
        tree(app, "globe-in-app")
    }

    /// Taps the row of a list in Settings, also one further down.
    private func openRow(_ name: String, in app: XCUIApplication) -> Bool {
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@",
                                                                       name, name + ",", name + "…"))
        for _ in 0..<5 {
            let all = rows.allElementsBoundByIndex
            let end = app.frame.maxY * 0.92   // below it lies the search field of iOS 27, over the rows
            if let row = all.last(where: { $0.isHittable && $0.frame.midY < end && $0.elementType != .navigationBar && $0.elementType != .other }) {
                print("VALUE: settings: \(name): \(row.elementType.rawValue) \(row.frame)")
                row.tap()
                pause(1.5)
                return true
            }
            // The right half: on an iPad that is the page, on an iPhone it makes no difference.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.35)))
            pause(1)
        }
        print("VALUE: settings: no row \(name)")
        return false
    }

    private func tree(_ app: XCUIApplication, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] else { return }
        try? app.debugDescription.write(toFile: dir + "/tree-\(name).txt", atomically: true, encoding: .utf8)
    }

    // MARK: Full Access

    /// The keyboard as the extension it is, with Full Access. When something was copied in another app,
    /// iOS asks whether the keyboard may read it: behind the question the keyboard has to be whole, and
    /// after the answer it has to type. It only reads for other devices: runs after testDevices.
    func testWithFullAccess() throws {
        continueAfterFailure = true
        guard allowFullAccess() else { return XCTFail("no Full Access") }
        UIPasteboard.general.string = "别处复制的一句话"

        let app = XCUIApplication()
        app.launchArguments = []
        app.launch()
        pause(2)
        let limit = Date().addingTimeInterval(240)
        while app.staticTexts["正在准备词库…"].exists, Date() < limit { pause(2) }
        app.swipeUp()   // the field is not in the list before that
        let field = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
        for _ in 0..<3 where !field.isHittable { app.swipeUp() }
        field.tap()
        pause(4)
        save("access-field")
        func waitForQuestion(_ seconds: TimeInterval, orOurs: Bool) {   // all of it takes seconds in a slow simulator
            let start = Date()
            while question("Allow Paste", "允许粘贴") == nil, !(orOurs && isOurs(app)), Date().timeIntervalSince(start) < seconds { pause(1) }
            print("VALUE: waited \(Int(Date().timeIntervalSince(start))) s for the question: \(question("Allow Paste", "允许粘贴") != nil)")
        }
        waitForQuestion(12, orOurs: true)
        // The question first: a keyboard that waits for the answer does not answer the test either.
        for _ in 0..<6 where question("Allow Paste", "允许粘贴") == nil && !isOurs(app) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.105, dy: 0.954)).tap()
            pause(3)
            save("access-switched")
            if question("Allow Paste", "允许粘贴") == nil { closeTip(app) }
        }
        waitForQuestion(15, orOurs: false)
        // The simulator of iOS 27.3 cannot ask: its own clipboard service lacks the right to show a
        // question (see "CFUserNotification authorization failure: pasted" in log.txt). No app gets a text.
        let asks = question("Allow Paste", "允许粘贴")
        if asks == nil {
            if #available(iOS 27, *) { print("VALUE: this simulator cannot ask") } else { XCTFail("iOS does not ask") }
        }
        save("access-asked")
        checkWhole(app, "behind the question")
        asks?.tap()
        pause(4)
        save("access-answered")
        checkWhole(app, "after the answer")
        type("nihao", in: app)
        pause(1)
        save("access-typing")
        // Only here it is the system that draws around our views: everything has to be sharp.
        press("展开候选", in: app)
        pause(1)
        save("access-candidates")
        press("收起候选", in: app)
        pause(1)
        app.keys["空格"].firstMatch.tap()
        expect(field, "你好", "the extension types")

        // Once more while the keyboard stands, and now the answer is no.
        UIPasteboard.general.string = "还有一句"
        pause(4)
        save("access-asked-again")
        let deny = question("Don’t Allow Paste", "不允许粘贴")
        print("VALUE: asked again: \(deny != nil)")
        checkWhole(app, "behind the second question")
        deny?.tap()
        pause(5)
        save("access-denied")
        let again = question("Allow Paste", "允许粘贴")
        print("VALUE: asked once more after a no: \(again != nil)")
        XCTAssertNil(again, "a no is not taken for an answer")
        again?.tap()
        type("shijie", in: app)
        pause(1)
        app.keys["空格"].firstMatch.tap()
        expect(field, "你好世界", "types after a no")
        press("关闭联想", in: app)
        pause(1)
        press("剪贴板", in: app)
        pause(2)
        save("access-list")
        print("VALUE: in the list: \(element("别处复制的一句话", in: app).exists), refused: \(element("还有一句", in: app).exists)")
        if asks != nil {
            XCTAssertTrue(element("别处复制的一句话", in: app).exists, "what was allowed is not in the list")
        }

        // Away and back, with the keyboard up: nothing was copied, there is nothing to ask.
        XCUIDevice.shared.press(.home)
        pause(2)
        app.activate()
        pause(2)
        if !isOurs(app) { field.tap() }
        pause(5)
        save("access-back")
        let last = question("Allow Paste", "允许粘贴")
        print("VALUE: asked after coming back: \(last != nil)")
        XCTAssertNil(last, "asks again though nothing was copied")
    }

    private func question(_ answers: String...) -> XCUIElement? {
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        return answers.map { system.buttons[$0].firstMatch }.first { $0.exists }
    }

    /// All rows of keys are there, one below the other, and on the screen.
    private func checkWhole(_ app: XCUIApplication, _ when: String) {
        let frames = ["Q", "A", "Z", "空格"].map { element($0, in: app) }.map { $0.exists ? $0.frame : .null }
        print("VALUE: \(when): \(frames.map { $0.isNull ? "-" : "\(Int($0.minY))+\(Int($0.height))" })")
        XCTAssertFalse(frames.contains { $0.isNull || $0.height > 90 || $0.maxY > app.frame.maxY }, "not whole \(when)")
        XCTAssertTrue(zip(frames, frames.dropFirst()).allSatisfy { $0.minY < $1.minY }, "rows out of place \(when)")
    }

    /// Settings > General > Keyboard > Keyboards > 月影输入法 > Allow Full Access.
    private func allowFullAccess() -> Bool {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        pause(3)
        for row in ["General", "Keyboard", "Keyboards"] where !openRow(row, in: settings) { return false }
        if !openRow("月影输入法", in: settings) {
            guard openRow("Add New Keyboard", in: settings), openRow("月影输入法", in: settings),
                  openRow("月影输入法", in: settings) else { return false }
        }
        save("access-settings")
        tree(settings, "access-settings")
        let toggle = settings.switches.firstMatch
        guard toggle.waitForExistence(timeout: 5) else { return false }
        for round in 0..<3 where toggle.value as? String != "1" {   // the first tap does not always arrive
            let knob = toggle.switches.firstMatch
            pause(1)
            if knob.exists, round < 2 { knob.tap() } else { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
            pause(1.5)
            save("access-warning")
            let allow = settings.alerts.buttons["Allow"].firstMatch
            if allow.waitForExistence(timeout: 5) { allow.tap() } else { question("Allow")?.tap() }
            pause(1.5)
        }
        save("access-on")
        print("VALUE: full access: \(String(describing: toggle.value))")
        return toggle.value as? String == "1"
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
        let pair = app.buttons["加入"].firstMatch
        XCTAssertTrue(pair.waitForExistence(timeout: 8), "no pairing sheet")
        save("pairing")
        pair.tap()
        XCTAssertTrue(app.staticTexts["已进组"].waitForExistence(timeout: 20), "not paired")
        save("paired")
        app.buttons["完成"].firstMatch.tap()
        pause(1)
        let row = app.staticTexts["设备互联"].firstMatch
        for _ in 0..<3 where !row.isHittable { app.swipeUp() }
        row.tap()
        XCTAssertTrue(app.staticTexts["书房电脑"].waitForExistence(timeout: 5), "no device")
        // It belongs to the group, but nobody has told it of this phone: 书房电脑 vouches for the phone.
        let other = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH '客厅电脑' AND label CONTAINS '已连接'")).firstMatch
        let isIn = other.waitForExistence(timeout: 25)
        print("VALUE: the computer that this phone never paired with: \(isIn)")
        XCTAssertTrue(isIn, "paired once and not connected with the whole group")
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
        let code = app.images["配对二维码"]
        app.buttons["完成"].firstMatch.tap()
        if !code.waitForNonExistence(timeout: 5) {   // a slow machine loses a tap now and then
            print("VALUE: 完成 needed a second tap")
            app.buttons["完成"].firstMatch.tap()
            XCTAssertTrue(code.waitForNonExistence(timeout: 5), "the sheet with the code does not close")
        }
        app.navigationBars.buttons.firstMatch.tap()
        pause(2)
        // The configuration in it may already have told of the second one.
        let storage = app.staticTexts.matching(NSPredicate(format: "label == 'WebDAV' OR label ENDSWITH '个网盘'")).firstMatch
        for _ in 0..<5 where !(storage.exists && storage.isHittable) {
            app.swipeUp()
            pause(1)
        }
        XCTAssertTrue(storage.waitForExistence(timeout: 5), "the storage of the computer was not taken over")
        save("cloud-taken-over")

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

    // MARK: cloud storage

    /// Connects to the WebDAV server that the workflow runs next to the simulator (cloud.py). A word
    /// of the other device has to come up here, and what is typed here has to arrive there.
    func testCloud() async throws {
        let parts = (ProcessInfo.processInfo.environment["CLOUD"] ?? "").split(separator: " ").map(String.init)
        guard parts.count == 2, let server = URL(string: parts[0])?.deletingLastPathComponent() else { throw XCTSkip("no server") }
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launch()
        pause(1)
        let row = app.staticTexts["网盘同步"].firstMatch
        for _ in 0..<3 where !row.isHittable { app.swipeUp() }
        row.tap()
        pause(1)
        save("cloud-choices")
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'WebDAV'")).firstMatch.tap()
        func fill(_ id: String, _ text: String) {
            let field = app.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5), "no field \(id)")
            field.tap()
            pause(0.5)
            field.typeText(text)
        }
        fill("cloudUrl", parts[0])
        fill("cloudUser", "ayu")
        fill("cloudPass", "wrong")
        pause(0.5)
        save("cloud-webdav")
        app.buttons["连接"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["账号或密码不对，或者登录已失效"].waitForExistence(timeout: 10), "a wrong password goes unnoticed")
        save("cloud-refused")
        let pass = app.descendants(matching: .any)["cloudPass"].firstMatch
        pass.tap()
        pass.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "gutes pass")
        app.buttons["连接"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["输入同步密码"].waitForExistence(timeout: 10), "the password of the words is not asked for")
        // iOS offers to save the password of the storage, in front of everything. The offer belongs to
        // a process that cannot be asked by name, so its "Not Now" is tapped where it is.
        pause(2)
        let covered = app.descendants(matching: .any)["cloudPassword"].firstMatch
        // Newer versions say that what lies behind the offer can be tapped: the first tap is always made.
        for (n, y) in [0.626, 0.60, 0.65].enumerated() where n == 0 || !covered.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.315, dy: y)).tap()
            pause(1.5)
        }
        print("VALUE: the offer to save the password is gone: \(covered.isHittable)")
        pause(1)
        fill("cloudPassword", parts[1].lowercased())
        pause(0.5)
        save("cloud-password")
        app.buttons["继续"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["已连接"].waitForExistence(timeout: 10), "not connected")
        save("cloud-connected")
        // The other device uses a second storage, and has set up a few more things.
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1 · ayu'"))
        for _ in 0..<20 where rows.count < 2 { pause(1) }
        print("VALUE: storages: \(rows.count)")
        XCTAssertEqual(rows.count, 2, "the second storage was not taken over")
        save("cloud-two")
        app.navigationBars.buttons.firstMatch.tap()
        pause(1)
        save("cloud-home")
        XCTAssertTrue(app.staticTexts["书房的服务"].exists, "the AI service was not taken over")
        XCTAssertTrue(app.staticTexts["客厅 iPad"].exists, "not in the group of the other device")
        for _ in 0..<3 where !app.staticTexts["输入"].firstMatch.isHittable { app.swipeDown() }
        app.staticTexts["输入"].firstMatch.tap()
        let faces = app.switches["推荐表情和颜表情"].firstMatch
        for _ in 0..<3 where !faces.exists { app.swipeUp() }
        print("VALUE: the setting of the other device: \(faces.value as? String ?? "none")")
        XCTAssertEqual(faces.value as? String, "0", "the settings were not taken over")
        faces.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        var config = ""
        for _ in 0..<20 where !settingIsOn(config, "input.faces") {
            pause(1)
            config = await words(server, "config")
        }
        print("VALUE: changed here, told there: \(settingIsOn(config, "input.faces"))")
        XCTAssertTrue(settingIsOn(config, "input.faces"), "a change here did not arrive in the storage")
        let second = await words(server, "config?in=/dav2")
        XCTAssertTrue(settingIsOn(second, "input.faces"), "nor in the second one")

        guard let text = openTestPage(app) else { return XCTFail("no keyboard") }
        pause(12)   // the keyboard takes the words of the other device over in the first pause
        letters("yueyingdieyi", in: app)
        pause(1)
        save("cloud-word")
        print("VALUE: from the other device: \(element("月颖蝶漪", in: app).exists)")
        XCTAssertTrue(element("月颖蝶漪", in: app).exists, "the word did not arrive")
        press("空格", in: app)
        expect(text, "月颖蝶漪", "and is typed")
        press("关闭联想", in: app)
        letters("mingtian", in: app)
        press("空格", in: app)
        let started = Date()
        var there = ""
        while Date().timeIntervalSince(started) < 60, !there.contains("明天") {
            pause(2)
            there = await words(server, "words")
        }
        print("VALUE: told after \(Int(Date().timeIntervalSince(started))) s: \(there.split(separator: "\n").filter { $0.contains("明天") || $0.contains("月颖蝶漪") })")
        XCTAssertTrue(there.contains("明天"), "what was typed did not arrive there")
        var both = ""
        for _ in 0..<20 where !both.contains("明天") {
            pause(1)
            both = await words(server, "words?in=/dav2")
        }
        print("VALUE: in the second storage: \(both.contains("明天")), with the word of the first: \(both.contains("月颖蝶漪"))")
        XCTAssertTrue(both.contains("明天"), "nor in the second storage")
        _ = await words(server, "say?code=" + "yuè yǐng chá shì ".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
                        + "&word=" + "月颖茶侍".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
        pause(45)
        press("关闭联想", in: app)
        letters("yueyingchashi", in: app)
        pause(1)
        print("VALUE: a new word of the other device: \(element("月颖茶侍", in: app).exists)")
        XCTAssertTrue(element("月颖茶侍", in: app).exists, "the second word did not arrive")
        save("cloud-second-word")
        press("空格", in: app)
        pause(20)
        app.launchArguments = []
        app.launch()
        pause(1)
        for _ in 0..<3 where !row.isHittable { app.swipeUp() }
        row.tap()
        pause(2)
        save("cloud-status")
        // Both storages; the last word goes to the other devices.
        for n in 0..<2 {
            let count = rows.count
            rows.firstMatch.tap()
            pause(1.5)
            save("cloud-detail-\(n)")
            for _ in 0..<3 where !app.buttons["断开网盘"].firstMatch.isHittable { app.swipeUp() }
            app.buttons["断开网盘"].firstMatch.tap()
            pause(1)
            if n == 0 { save("cloud-disconnect") }
            app.buttons["断开"].firstMatch.tap()
            pause(2)
            print("VALUE: storages left: \(rows.count)")
            XCTAssertEqual(rows.count, count - 1, "still connected")
        }
        XCTAssertTrue(app.staticTexts["选择网盘"].waitForExistence(timeout: 5), "still connected")
        let last = await words(server, "config")
        XCTAssertTrue(last.contains("\"deleted\":true"), "the others do not hear of it")
    }

    private func settingIsOn(_ config: String, _ key: String) -> Bool {
        guard let all = try? JSONSerialization.jsonObject(with: Data(config.utf8)) as? [String: Any],
              let one = (all["settings"] as? [String: Any])?[key] as? [String: Any] else { return false }
        return one["v"] as? Bool == true
    }

    private func words(_ server: URL, _ path: String) async -> String {
        guard let url = URL(string: path, relativeTo: server), let (data, _) = try? await URLSession.shared.data(from: url) else { return "" }
        return String(decoding: data, as: UTF8.self)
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

    /// Words are chosen by what they follow on. Without the language model these come out wrong.
    func testContext() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        guard let text = openTestPage(app) else { return XCTFail("the keyboard is not there") }
        /// True if the first is offered before the second.
        func offered(_ first: String, before second: String) -> Bool {
            let (a, b) = (element(first, in: app).frame, element(second, in: app).frame)
            print("VALUE: \(first) at \(Int(a.minX)), \(second) at \(Int(b.minX))")
            return !a.isEmpty && (b.isEmpty || a.minX < b.minX)
        }
        letters("shi", in: app)
        pause(1)
        XCTAssertTrue(offered("是", before: "事"), "nothing in front")
        for _ in 0..<3 { press("删除", in: app) }
        letters("yijian", in: app)
        press("一件", in: app)
        letters("shi", in: app)
        pause(1)
        save("context")
        XCTAssertTrue(offered("事", before: "是"), "behind 一件")
        press("空格", in: app)
        expect(text, "一件事", "a word by what is in front of it")
        press("，", in: app)
        var whole = "一件事，"
        for (pinyin, sentence) in [("kuaididaoleniqunayixia", "快递到了你去拿一下"), ("nideyisishiyaowolaifuzema", "你的意思是要我来负责吗"),
                                   ("xiangmujindubijihuamanleyizhou", "项目进度比计划慢了一周")] {
            letters(pinyin, in: app)
            press("空格", in: app)
            whole += sentence
            expect(text, whole, "a sentence")
            press("，", in: app)
            whole = (text.value as? String ?? "")
        }
    }

    /// The small model reads the whole text: without it the last word of the first two is 与 and 他.
    func testSense() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        for (words, last, right) in [(["women", "zai", "haibian", "diaole", "henduo"], "yu", "我们在海边钓了很多鱼"),
                                     (["wo", "jiejie", "zuotian", "huilai", "le"], "ta", "我姐姐昨天回来了，她")] {
            // An empty page for each: a sentence without an end in front would be read as well.
            guard let text = openTestPage(app) else { return XCTFail("the keyboard is not there") }
            pause(3)
            for word in words {
                letters(word, in: app)
                press("空格", in: app)
            }
            if right.contains("，") { press("，", in: app) }
            pause(1)
            save("sense-\(last)-next")   // what may come next, by the whole text
            letters(last, in: app)
            pause(1)
            save("sense-\(last)")
            press("空格", in: app)
            expect(text, right, "the last word by the whole text")
        }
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

    // MARK: typing fast

    /// Somebody who types fast holds two fingers down at once, slips, and lands a little above a key.
    /// Pinyin in the text field and above the candidates; the text view and the text field.
    func testFastTyping() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        guard let text = openTestPage(app) else { return XCTFail("the keyboard is not there") }
        var keys: [Character: CGRect] = [:]
        for c in "qwertyuiopasdfghjklzxcvbnm" { keys[c] = element(String(c).uppercased(), in: app).frame }
        let space = element("空格", in: app).frame
        func middle(_ c: Character) -> CGPoint { CGPoint(x: keys[c]!.midX, y: keys[c]!.midY) }
        var way: Fingers.Way?

        for (mode, field) in [("拼音在候选栏", text), ("拼音在输入框", text), ("拼音在输入框", app.textFields["field"])] {
            let name = mode + (field == text ? "" : "，单行")
            app.buttons[mode].tap()
            field.tap()
            pause(2)
            letters("nihao", in: app)
            pause(0.8)
            let first = element("你好", in: app).frame
            print("VALUE: \(name): first candidate \(first), Q \(keys["q"]!)")
            guard !first.isEmpty else { XCTFail("no candidate"); continue }
            let word = CGPoint(x: first.midX, y: first.midY)
            press("你好", in: app)
            pause(0.6)
            print("VALUE: \(name): start [\(field.value as? String ?? "")]")

            func nihao(_ f: inout Fingers, last: Double = 0.09) {
                for (i, c) in "nihao".enumerated() {
                    f.tap(middle(c), at: Double(i) * 0.07, for: way == .test ? 0.05 : i == 4 ? last : 0.09)
                }
            }
            if name == "拼音在候选栏" {   // do the fingers arrive as they were meant?
                for next in Fingers.Way.allCases {
                    var right = true
                    for (how, length) in [("apart", 0.05), ("over each other", 0.09)] {
                        var f = Fingers()
                        for (i, c) in "nihao".enumerated() { f.tap(middle(c), at: Double(i) * 0.07, for: length) }
                        f.tap(CGPoint(x: space.midX, y: space.midY), at: 0.45, for: 0.05)
                        let wrong = f.play(next)
                        pause(1)
                        print("VALUE: fingers of the \(next), \(how): \(wrong ?? "right") [\(field.value as? String ?? "")]")
                        if how == "apart" || next == .app, wrong != nil { right = false }
                    }
                    if right { way = next; break }
                }
                guard way != nil else { return XCTFail("cannot play touches") }
            }

            /// Several times; what counts is only a round whose fingers arrived as they were meant.
            func round(_ what: String, _ add: String, overlap: Bool = false, times: Int = 6, _ touches: (inout Fingers) -> Void) {
                guard let way, !overlap || way == .app else { return print("VALUE: \(name)：\(what): not played") }
                var good = 0, played = 0, tries = 0
                while played < times, tries < times * 2 {
                    tries += 1
                    let before = field.value as? String ?? ""
                    // 自动排版: behind the 2 of the last round.
                    let latin = before.last.map { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? false
                    let add = (latin && add.first?.isASCII == false ? " " : "") + add
                    var fingers = Fingers()
                    touches(&fingers)
                    let wrong = fingers.play(way)
                    pause(0.7)
                    let after = field.value as? String ?? ""
                    if let wrong {
                        print("VALUE: \(name)：\(what): does not count, \(wrong)")
                        continue
                    }
                    played += 1
                    if after == before + add {
                        good += 1
                    } else {
                        let rest = after.hasPrefix(before) ? String(after.dropFirst(before.count)) : "…" + after.suffix(20)
                        print("VALUE: \(name)：\(what): [\(rest)] for [\(add)] \(fingers.arrived)")
                        if played - good == 1 { save("wrong") }
                        press("空格", in: app)   // nothing unfinished for the next one
                        pause(0.5)
                    }
                }
                print("VALUE: \(name)：\(what): \(good) of \(played) right")
                XCTAssertEqual(good, times, "\(name)：\(what)")
            }
            round("the word while the last letter is still held", "你好", overlap: true) { f in
                nihao(&f, last: 0.13)
                f.tap(word, at: 0.28 + 0.08, for: 0.1)
            }
            round("a tap that slips", "你好") { f in
                nihao(&f)
                f.tap(word, at: 0.6, for: 0.08, slip: CGVector(dx: 17, dy: 4))
            }
            round("a tap high above the word", "你好") { f in
                nihao(&f)
                f.tap(CGPoint(x: 5, y: first.minY + (mode == "拼音在候选栏" ? -8 : 3)), at: 0.6, for: 0.08)
            }
            round("the next letter before the word is let go", "你好我", overlap: true) { f in
                nihao(&f)
                f.tap(word, at: 0.6, for: 0.14)
                f.tap(middle("w"), at: 0.68, for: 0.14)
                f.tap(middle("o"), at: 0.76, for: 0.09)
                f.tap(CGPoint(x: space.midX, y: space.midY), at: 1.1, for: 0.08)
            }
            round("a space that slips", "你好") { f in
                nihao(&f)
                f.tap(CGPoint(x: space.midX, y: space.midY), at: 0.5, for: 0.09, slip: CGVector(dx: 14, dy: 14))
            }
            round("letters hit a little too high", "我") { f in
                f.tap(CGPoint(x: middle("w").x, y: keys["w"]!.minY - 8), at: 0, for: 0.07)
                f.tap(CGPoint(x: middle("o").x, y: keys["o"]!.minY - 8), at: 0.12, for: 0.07)
                f.tap(CGPoint(x: space.midX, y: space.midY), at: 0.6, for: 0.08)
            }
            round("a number behind the word being typed", "你好 2") { f in
                nihao(&f)
                f.tap(middle("w"), at: 0.8, for: 0.16, slip: CGVector(dx: 0, dy: -60))
            }
            round("a number right behind a word", "你好 2") { f in
                nihao(&f)
                f.tap(CGPoint(x: space.midX, y: space.midY), at: 0.45, for: 0.07)
                f.tap(middle("w"), at: 0.56, for: 0.2, slip: CGVector(dx: 0, dy: -60))
            }
            // Two thumbs in a hurry: each letter goes down while the one before is held, and slips a bit.
            round("a sentence in a hurry", "今天天气很好", overlap: true) { f in
                let slips: [CGFloat] = [3, -5, 7, 0, -8, 4, 9, -2]
                for (i, c) in "jintiantianqihenhao".enumerated() {
                    f.tap(middle(c), at: Double(i) * 0.08, for: 0.11,
                          slip: CGVector(dx: slips[i % 8], dy: slips[(i + 3) % 8]))
                }
                f.tap(word, at: 19 * 0.08 + 0.05, for: 0.08, slip: CGVector(dx: 6, dy: 2))
            }
            save("fast-\(name)")
        }

        // A chat: numbers alone can be sent, and nothing at all cannot.
        let chat = app.textFields["send"]
        chat.tap()
        pause(2)
        let send = element("发送", in: app)
        print("VALUE: 发送 without text: \(send.isEnabled)")
        XCTAssertFalse(send.isEnabled, "nothing to send")
        for (i, c) in "tie".enumerated() {   // 5 8 3
            var f = Fingers()
            f.tap(middle(c), at: 0, for: 0.16, slip: CGVector(dx: 0, dy: -60))
            if i == 0 { save("chat-empty") }
            if let wrong = f.play(way ?? .test) { print("VALUE: 发送: \(wrong)") }
            pause(0.5)
        }
        pause(0.5)
        save("chat-numbers")
        print("VALUE: 发送 with \(chat.value as? String ?? "nil"): \(send.isEnabled)")
        XCTAssertTrue(send.isEnabled, "numbers can be sent")
        press("发送", in: app)
        pause(1)
        print("VALUE: chat: [\(chat.placeholderValue ?? "nil")] 发送 \(send.isEnabled)")
        XCTAssertEqual(chat.placeholderValue, "已发送 583")
        XCTAssertFalse(send.isEnabled, "sent, so nothing is left")
    }

    /// The balloon above a key that is held down: whole, also above the first row.
    func testBalloon() throws {
        let app = XCUIApplication()
        guard openTestPage(app) != nil else { return XCTFail("the keyboard is not there") }
        for c in ["Q", "U", "P", "G"] {
            let key = element(c, in: app).frame
            var finger = Fingers()
            finger.tap(CGPoint(x: key.midX, y: key.midY), at: 0, for: 2.5)
            XCTAssertNil(finger.begin())
            pause(0.8)
            save("balloon-\(c)")
            pause(2.5)
            press("删除", in: app)
        }
    }

    /// Pushes a key: `slip` is where the finger goes, slowly enough to be no slip.
    private func push(_ label: String, _ slip: CGVector, for seconds: TimeInterval = 0.35, in app: XCUIApplication, shot: String? = nil) {
        let key = element(label, in: app).frame
        XCTAssertFalse(key.isEmpty, "no key \(label)")
        var finger = Fingers()
        finger.tap(CGPoint(x: key.midX, y: key.midY), at: 0, for: seconds, slip: slip)
        XCTAssertNil(finger.begin())
        if let shot {
            pause(seconds * 0.8 + 0.25)
            save(shot)
        }
        pause(seconds + 0.4)
    }

    /// Latin letters: the keys show what they write.
    private func latin(_ text: String, in app: XCUIApplication) {
        for c in text { press(element(String(c), in: app).exists ? String(c) : String(c).uppercased(), in: app) }
    }

    /// The language key, the Spanish keyboard and its words.
    func testSpanish() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        guard let text = openTestPage(app) else { return XCTFail("the keyboard is not there") }
        let key = "切换语言，上滑选择"
        func uses(_ mark: String, _ what: String) {
            pause(0.4)
            XCTAssertEqual(element(key, in: app).value as? String, mark, what)
        }
        press(key, in: app)
        uses("英", "a tap: English")
        press(key, in: app)
        uses("中", "and back to Chinese")
        push(key, CGVector(dx: -84, dy: -55), for: 2, in: app, shot: "language-english")
        uses("英", "up and left: English")
        push(key, CGVector(dx: 0, dy: 70), in: app)
        uses("英", "down: nothing")
        push(key, CGVector(dx: 0, dy: -45), for: 2, in: app, shot: "language-spanish")
        uses("西", "up: Spanish")
        expect(text, "", "and nothing was typed")
        save("spanish-empty")

        latin("tambien", in: app)
        pause(0.5)
        save("spanish-typing")
        press("空格", in: app)
        expect(text, "También ", "the accent was missing")
        latin("me", in: app)
        press("空格", in: app)
        press("gusta", in: app)
        pause(0.5)
        save("spanish-next-words")
        expect(text, "También me gusta ", "a word that follows")
        press(",", in: app)
        expect(text, "También me gusta,", "no space in front of a comma")
        press("空格", in: app)
        latin("ano", in: app)
        press("空格", in: app)
        expect(text, "También me gusta, año ", "ñ")
        press("删除", in: app)
        expect(text, "También me gusta, ano", "taken back")
        press("空格", in: app)
        expect(text, "También me gusta, ano ", "and it stays")
        push("e", CGVector(dx: 0, dy: 60), in: app)
        push("n", .zero, for: 1.5, in: app, shot: "spanish-hold")
        press("ñ", in: app)
        expect(text, "También me gusta, ano éññ", "accents by hand")
        push("e", CGVector(dx: 0, dy: -60), in: app)
        expect(text, "También me gusta, ano éññ3", "a number")
        app.buttons["深色"].tap()
        pause(1)
        latin("ho", in: app)
        pause(0.5)
        save("spanish-dark")
        press(key, in: app)
        uses("中", "back to Chinese")
    }

    /// The pad and the list behind 文字编辑.
    func testEditPanel() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        guard let text = openTestPage(app) else { return XCTFail("the keyboard is not there") }
        letters("nihao", in: app)
        press("空格", in: app)
        pause(0.5)
        press("关闭联想", in: app)   // the words that may follow hide the toolbar
        press("文字编辑", in: app)
        pause(1)
        save("edit-light")
        press("光标左移", in: app, for: 0.05)
        press("删除", in: app, for: 0.05)
        expect(text, "好", "left, then deleted")
        press("行尾", in: app)
        press("选择", in: app)
        press("光标左移", in: app, for: 0.05)
        pause(0.5)
        save("edit-light-selecting")
        press("剪切", in: app)
        expect(text, "", "cut")
        press("粘贴", in: app)
        expect(text, "好", "and back")
        app.buttons["深色"].tap()
        pause(1)
        save("edit-dark")
        press("返回键盘", in: app)
        XCTAssertTrue(element("空格", in: app).waitForExistence(timeout: 2), "the keys are back")
    }

    /// Signs behind numbers and faces behind words.
    func testSigns() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        guard let text = openTestPage(app) else { return XCTFail("the keyboard is not there") }
        func places(_ words: [String]) -> [CGFloat] { words.map { element($0, in: app).exists ? element($0, in: app).frame.minX : .infinity } }
        letters("qiwen", in: app)
        press("气温", in: app)
        push("E", CGVector(dx: 0, dy: -60), in: app)
        push("P", CGVector(dx: 0, dy: -60), in: app)
        save("signs-after-number")
        XCTAssertTrue(element("℃", in: app).exists, "offered without typing")
        letters("du", in: app)
        pause(0.8)
        save("signs-du")
        let row = places(["度", "℃", "读"])
        print("VALUE: 度 ℃ 读 at \(row)")
        XCTAssertTrue(row[0] < row[1] && row[1] < row[2], "℃ comes second")
        press("℃", in: app)
        expect(text, "气温 30℃", "the sign")
        press("，", in: app)
        letters("zhege", in: app)
        press("空格", in: app)
        letters("jiujing", in: app)
        press("酒精", in: app)
        letters("shi", in: app)
        press("空格", in: app)
        push("E", CGVector(dx: 0, dy: -60), in: app)
        push("P", CGVector(dx: 0, dy: -60), in: app)
        letters("du", in: app)
        pause(0.8)
        save("signs-alcohol")
        press("°", in: app)
        expect(text, "气温 30℃，这个酒精是 30°", "° for alcohol")
        press("，", in: app)
        letters("haha", in: app)
        pause(0.8)
        save("faces-typing")
        XCTAssertTrue(element("😂", in: app).exists, "a face while typing")
        press("空格", in: app)
        pause(0.8)
        save("faces-after")
        press("😂", in: app)
        expect(text, "气温 30℃，这个酒精是 30°，哈哈😂", "a face behind the word")
        press("123", in: app)
        pause(0.5)
        save("signs-number-page")
    }

    /// 自动排版: the spaces come by themselves, go with the character behind them, and stay away where
    /// the user deleted one.
    func testTypesetting() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        guard let text = openTestPage(app) else { return XCTFail("the keyboard is not there") }
        func digit(_ key: String) { push(key, CGVector(dx: 0, dy: -60), in: app) }
        letters("wo", in: app)
        press("空格", in: app)
        letters("you", in: app)
        press("有", in: app)
        digit("E")
        expect(text, "我有 3", "a space in front of the number")
        letters("liang", in: app)
        press("辆", in: app)
        letters("qiche", in: app)
        press("空格", in: app)
        expect(text, "我有 3 辆汽车", "and behind it")
        save("typesetting")
        for _ in 0..<3 { press("删除", in: app) }
        expect(text, "我有 3", "the space goes with the last character behind it")
        press("删除", in: app)
        expect(text, "我有", "the one before as well")
        digit("T")
        expect(text, "我有 5", "typed again")

        // The caret behind the space, one deletion: it is gone and stays away.
        func panel(_ keys: [String]) {
            if element("关闭联想", in: app).exists { press("关闭联想", in: app) }
            pause(0.5)
            press("文字编辑", in: app)
            pause(1)
            for key in keys {
                press(key, in: app, for: 0.05)
                pause(1)
            }
            press("返回键盘", in: app)
            pause(1)
        }
        func clear() {
            panel(["末尾"])
            push("删除", CGVector(dx: 0, dy: -60), in: app)
            pause(1)
        }
        panel(["光标左移"])
        press("删除", in: app)
        expect(text, "我有5", "the space is deleted")
        digit("E")
        expect(text, "我有35", "and does not come back")
        clear()
        letters("women", in: app)
        press("我们", in: app)
        digit("E")
        expect(text, "我们 3", "in a new text")
        panel(["光标左移", "删除"])
        expect(text, "我们3", "deleted with the editing panel")
        digit("T")
        expect(text, "我们53", "does not come back either")
        clear()

        letters("yueying", in: app)
        press("空格", in: app)
        press("Shift", in: app)
        letters("a", in: app)
        expect(text, "月影A", "the name of this keyboard")
        press("删除", in: app)
        letters("hao", in: app)
        press("好", in: app)
        press("Shift", in: app)
        letters("a", in: app)
        expect(text, "月影好 A", "any other word")

        // The other signs.
        press("，", in: app)
        press("123", in: app)
        press("符号", in: app)
        pause(0.8)
        save("typesetting-signs")
        press("…", in: app)
        expect(text, "月影好 A，……", "the ellipsis has six dots")
    }

    /// v and a calculation from the number page and by swipes, u and the parts of a character.
    func testModes() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        guard let text = openTestPage(app) else { return XCTFail("the keyboard is not there") }
        letters("v", in: app)
        press("123", in: app)
        pause(0.5)
        for key in ["1", "2", "3", "*", "4", "5", "6"] { press(key, in: app) }
        pause(0.8)
        save("mode-v")
        press("56088", in: app)
        expect(text, "56088", "the result")
        press("返回", in: app)
        pause(0.5)
        letters("v", in: app)
        for key in ["Q", "W", "E"] { push(key, CGVector(dx: 0, dy: -60), in: app) }
        pause(0.8)
        save("mode-v-number")
        press("壹佰贰拾叁", in: app)
        expect(text, "56088 壹佰贰拾叁", "a number in words")
        letters("umumu", in: app)
        pause(0.8)
        save("mode-u")
        press("空格", in: app)
        expect(text, "56088 壹佰贰拾叁林", "two trees")
        letters("nijao", in: app)
        pause(0.8)
        save("typo")
        press("空格", in: app)
        expect(text, "56088 壹佰贰拾叁林你好", "a key beside the right one")
        letters("i", in: app)
        pause(0.8)
        save("mode-i")
        letters("rq", in: app)
        pause(0.8)
        save("mode-i-date")
        press("空格", in: app)
        let today = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        expect(text, "56088 壹佰贰拾叁林你好 \(today.year!) 年 \(today.month!) 月 \(today.day!) 日", "the date")
    }

    /// A key of the keyboard at the bottom. iOS 18 also lists the keys of a keyboard that is not on the
    /// screen, and an iPad has room for the preview in the app at the same time.
    private func shownKey(_ name: String, in app: XCUIApplication) -> XCUIElement {
        let keys = app.keys.matching(NSPredicate(format: "label == %@", name))
        guard keys.count > 0 else { return keys.firstMatch }
        let shown = keys.allElementsBoundByIndex.filter(\.isHittable), middle = app.frame.midY
        return shown.first { $0.frame.midY > middle } ?? shown.first ?? keys.firstMatch
    }

    private func place(_ app: XCUIApplication) -> String {
        let board = app.keyboards.firstMatch, space = shownKey("空格", in: app)   // iOS 26 has no such element for ours
        return "keyboard \(board.exists ? "\(board.frame)" : "-"), space \(space.exists ? "\(space.frame)" : "-")"
    }

    private func oursIsShown(_ app: XCUIApplication) -> Bool {
        ["空格", "分词"].contains {
            let key = shownKey($0, in: app)
            return key.exists && key.isHittable && key.frame.midY > app.frame.midY
        }
    }

    private func type(_ text: String, in app: XCUIApplication) {
        for ch in text {
            let keys = [String(ch).uppercased(), String(ch)].map { shownKey($0, in: app) }
            guard let key = keys.first(where: \.exists) else { print("NO KEY", ch); return }
            key.tap()
        }
    }
}

/// Several fingers at once, each at its own time.
private struct Fingers {
    /// Who plays them: the test page itself (KeyboardTestView.swift), or XCTest, which offers no public
    /// call for it and swaps two fingers when the first of them lifts.
    enum Way: CaseIterable { case app, test }
    private struct Point { var t: TimeInterval, p: CGPoint }
    private var fingers: [[Point]] = []
    private static let plan = "/tmp/ayime-touches.txt", record = "/tmp/ayime-touched.txt"

    mutating func tap(_ p: CGPoint, at start: TimeInterval, for length: TimeInterval, slip: CGVector = .zero) {
        var points = [Point(t: start, p: p)]
        if slip != .zero {
            for step in 1...4 {
                let part = CGFloat(step) / 4
                points.append(Point(t: start + length * 0.8 * Double(part), p: CGPoint(x: p.x + slip.dx * part, y: p.y + slip.dy * part)))
            }
        }
        points.append(Point(t: start + length, p: points.last!.p))
        fingers.append(points)
    }

    /// What the keyboard got, in the words of the test page.
    var arrived: String { (try? String(contentsOfFile: Self.record, encoding: .utf8)) ?? "nothing arrived" }

    /// Hands the plan to the test page and does not wait; nil or what went wrong.
    func begin() -> String? {
        let text = fingers.map { $0.map { "\($0.t),\($0.p.x),\($0.p.y)" }.joined(separator: " ") }.joined(separator: "\n")
        do { try text.write(toFile: Self.plan, atomically: true, encoding: .utf8) } catch { return "\(error)" }
        return nil
    }

    /// Nil if the fingers arrived as they were meant, else what is wrong.
    func play(_ way: Way) -> String? {
        try? FileManager.default.removeItem(atPath: Self.record)
        let end = fingers.map { $0.last!.t }.max() ?? 0
        switch way {
        case .app:
            if let error = begin() { return error }
            RunLoop.current.run(until: Date().addingTimeInterval(end + 0.3))
        case .test:
            guard synthesize(end) else { return "XCTest cannot play them" }
        }
        // The record is complete once every finger is up; it may be written several times.
        let limit = Date().addingTimeInterval(4)
        var wrong = check(way)
        while wrong != nil, Date() < limit {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            wrong = check(way)
        }
        return wrong
    }

    /// XCTest leaves out part of the time between two fingers, so there only the places count.
    private func check(_ way: Way) -> String? {
        struct Seen { var down: Point, up: Point? = nil }
        var seen: [Int: Seen] = [:]
        for word in arrived.split(separator: " ") {
            let n = word.dropFirst().split(whereSeparator: { "(),@".contains($0) }).compactMap { Double($0) }
            guard n.count == 4 else { return arrived }
            let point = Point(t: n[3] / 1000, p: CGPoint(x: n[1], y: n[2]))
            switch word.first {
            case "B": seen[Int(n[0])] = Seen(down: point)
            case "E": seen[Int(n[0])]?.up = point
            case "C": return "cancelled: " + arrived
            default: break
            }
        }
        let meant = fingers.sorted { $0[0].t < $1[0].t }
        guard seen.count == meant.count, let one = seen[1]?.down, let first = meant.first?.first else { return arrived }
        func fits(_ a: Point, _ b: Point) -> Bool {
            abs((a.p.x - one.p.x) - (b.p.x - first.p.x)) < 3 && abs((a.p.y - one.p.y) - (b.p.y - first.p.y)) < 3
                && (way == .test || abs((a.t - one.t) - (b.t - first.t)) < 0.05)
        }
        for (i, finger) in meant.enumerated() {
            guard let got = seen[i + 1], let up = got.up, fits(got.down, finger[0]), fits(up, finger.last!) else {
                return "finger \(i + 1): " + arrived
            }
        }
        return nil
    }

    private func synthesize(_ end: TimeInterval) -> Bool {
        typealias Begin = @convention(c) (NSObject, Selector, CGPoint, TimeInterval) -> NSObject
        typealias Move = @convention(c) (NSObject, Selector, CGPoint, TimeInterval) -> Void
        typealias Lift = @convention(c) (NSObject, Selector, TimeInterval) -> Void
        typealias Make = @convention(c) (NSObject, Selector, NSString, Int) -> NSObject
        typealias Send = @convention(c) (NSObject, Selector, NSObject, @escaping @convention(block) (NSError?) -> Void) -> Void
        guard !fingers.isEmpty, let made = objc_lookUpClass("XCSynthesizedEventRecord")?.alloc() as? NSObject,
              let sessions = NSClassFromString("XCTRunnerDaemonSession") as? NSObject.Type,
              let session = sessions.perform(NSSelectorFromString("sharedSession"))?.takeUnretainedValue() as? NSObject,
              let daemon = session.perform(NSSelectorFromString("daemonProxy"))?.takeUnretainedValue() as? NSObject else { return false }
        let make = NSSelectorFromString("initWithName:interfaceOrientation:")
        let record = unsafeBitCast(made.method(for: make), to: Make.self)(made, make, "Multi-Finger Touch Action", UIInterfaceOrientation.portrait.rawValue)
        let begin = NSSelectorFromString("initForTouchAtPoint:offset:")
        let move = NSSelectorFromString("moveToPoint:atOffset:")
        let lift = NSSelectorFromString("liftUpAtOffset:")
        for finger in fingers {
            guard let new = objc_lookUpClass("XCPointerEventPath")?.alloc() as? NSObject else { return false }
            let path = unsafeBitCast(new.method(for: begin), to: Begin.self)(new, begin, finger[0].p, finger[0].t)
            for point in finger.dropFirst().dropLast() {
                unsafeBitCast(path.method(for: move), to: Move.self)(path, move, point.p, point.t)
            }
            unsafeBitCast(path.method(for: lift), to: Lift.self)(path, lift, finger.last!.t)
            _ = record.perform(NSSelectorFromString("addPointerEventPath:"), with: path)
        }
        let send = NSSelectorFromString("_XCT_synthesizeEvent:completion:")
        let done = XCTestExpectation(description: "touches")
        unsafeBitCast(daemon.method(for: send), to: Send.self)(daemon, send, record) { error in
            if let error { print("VALUE: touches: \(error)") }
            done.fulfill()
        }
        return XCTWaiter().wait(for: [done], timeout: end + 20) == .completed
    }
}
