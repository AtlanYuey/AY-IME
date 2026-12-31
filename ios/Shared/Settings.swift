import Foundation

/// User settings. The JSON layout matches the Windows edition (docs/SETTINGS.md): devices give
/// each other the parts that they have in common (`SettingsLog`).
struct AYSettings: Codable, Equatable, Sendable {
    var version = 1
    var appearance = Appearance()
    var input = Input()
    var keyboard = Keyboard()
    var hotwords = Hotwords()
    var sync = Sync()

    struct Appearance: Codable, Equatable, Sendable {
        var theme: Theme = .system
        /// A `BuiltInFont` ("system" = AtlanYuey Sans, "rounded"), "os" for the iOS font,
        /// or the family name of an imported font.
        var fontFamily: String = "system"
        var fontSize: Double = 20          // candidate text size (pt)
        var fontWeight: Int = 400          // 100…900
        var candidateCount: Int = 6        // page size used by the engine
        var showPinyin: Bool = true        // the pinyin being typed: true above the candidates, false in the text field
        var accent: String = "system"      // "system" or #RRGGBB
    }

    struct Input: Codable, Equatable, Sendable {
        var fuzzy = Fuzzy()
        var defaultLayout: Layout = .qwerty
        var spaceSelectsFirst = true
        var traditional = false            // 繁体输出 (toolbar 繁 button)
        var nextWords = true               // 联想: after a word, the words that often follow it
        var pairSymbols = true             // 《 gives 《》 with the caret in between
        var typeset = true                 // 自动排版: 我有 3 辆汽车 (`Typeset`)
        var faces = true                   // 哈哈 also offers 😂 and (≧▽≦)
        var fixTypos = true                // nijao also offers 你好
        var sense = true                   // 理解前文: a small model reads the text in front of the caret

        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            fuzzy = (try? c.decode(Fuzzy.self, forKey: .fuzzy)) ?? Fuzzy()
            defaultLayout = (try? c.decode(Layout.self, forKey: .defaultLayout)) ?? .qwerty
            spaceSelectsFirst = (try? c.decode(Bool.self, forKey: .spaceSelectsFirst)) ?? true
            traditional = (try? c.decode(Bool.self, forKey: .traditional)) ?? false
            nextWords = (try? c.decode(Bool.self, forKey: .nextWords)) ?? true
            pairSymbols = (try? c.decode(Bool.self, forKey: .pairSymbols)) ?? true
            typeset = (try? c.decode(Bool.self, forKey: .typeset)) ?? true
            faces = (try? c.decode(Bool.self, forKey: .faces)) ?? true
            fixTypos = (try? c.decode(Bool.self, forKey: .fixTypos)) ?? true
            sense = (try? c.decode(Bool.self, forKey: .sense)) ?? true
        }
    }

    struct Fuzzy: Codable, Equatable, Sendable {
        var zh_z = false
        var ch_c = false
        var sh_s = false
        var n_l = false
        var f_h = false
        var r_l = false
        var an_ang = false
        var en_eng = false
        var in_ing = false

        var anyEnabled: Bool { self != Fuzzy() }
    }

    struct Keyboard: Codable, Equatable, Sendable {
        var heightScale: Double = 1.0      // 0.85…1.25
        var haptics = true
        var hapticStrength: HapticStrength = .light
        var sound = true
        var keyPopup = true
        /// Likely letters reach further, unlikely ones less (`KeyTargets`).
        var smartKeys = true
        /// Where the round toolbar buttons sit between the mark and the hide button.
        var toolbarAlignment: ToolbarAlignment = .center
        /// What is at the left of the row with the space bar (`KeyboardLayouts`).
        var bottomRow: BottomRow = .numbers

        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = Keyboard()
            heightScale = (try? c.decode(Double.self, forKey: .heightScale)) ?? d.heightScale
            haptics = (try? c.decode(Bool.self, forKey: .haptics)) ?? d.haptics
            hapticStrength = (try? c.decode(HapticStrength.self, forKey: .hapticStrength)) ?? d.hapticStrength
            sound = (try? c.decode(Bool.self, forKey: .sound)) ?? d.sound
            keyPopup = (try? c.decode(Bool.self, forKey: .keyPopup)) ?? d.keyPopup
            smartKeys = (try? c.decode(Bool.self, forKey: .smartKeys)) ?? d.smartKeys
            toolbarAlignment = (try? c.decode(ToolbarAlignment.self, forKey: .toolbarAlignment)) ?? d.toolbarAlignment
            bottomRow = (try? c.decode(BottomRow.self, forKey: .bottomRow)) ?? d.bottomRow
        }
    }

    struct Hotwords: Codable, Equatable, Sendable {
        var autoUpdate = true
    }

    /// LAN sync with the computer (docs/SYNC.md); only used once paired.
    struct Sync: Codable, Equatable, Sendable {
        var enabled = true
        var clipboard = true
        var dictionary = true
        var sendCopies = true              // texts copied here go to the other devices by themselves
        var ai = true                      // AI translation: services, keys and target language
        var settings = true                // everything in this file but this part, also through the cloud

        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
            clipboard = (try? c.decode(Bool.self, forKey: .clipboard)) ?? true
            dictionary = (try? c.decode(Bool.self, forKey: .dictionary)) ?? true
            sendCopies = (try? c.decode(Bool.self, forKey: .sendCopies)) ?? true
            ai = (try? c.decode(Bool.self, forKey: .ai)) ?? true
            settings = (try? c.decode(Bool.self, forKey: .settings)) ?? true
        }
    }

    enum Theme: String, Codable, CaseIterable, Sendable { case system, light, dark }
    enum Layout: String, Codable, CaseIterable, Sendable { case qwerty, t9 }
    enum HapticStrength: String, Codable, CaseIterable, Sendable { case light, medium, rigid }
    enum ToolbarAlignment: String, Codable, CaseIterable, Sendable { case leading, center, trailing }
    enum BottomRow: String, Codable, CaseIterable, Sendable { case numbers, symbols }

    // Tolerate missing keys so older files keep working after updates.
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decode(Int.self, forKey: .version)) ?? 1
        appearance = (try? c.decode(Appearance.self, forKey: .appearance)) ?? Appearance()
        input = (try? c.decode(Input.self, forKey: .input)) ?? Input()
        keyboard = (try? c.decode(Keyboard.self, forKey: .keyboard)) ?? Keyboard()
        hotwords = (try? c.decode(Hotwords.self, forKey: .hotwords)) ?? Hotwords()
        sync = (try? c.decode(Sync.self, forKey: .sync)) ?? Sync()
    }

    static func load() -> AYSettings {
        guard let data = try? Data(contentsOf: AppGroup.settingsURL),
              let s = try? JSONDecoder().decode(AYSettings.self, from: data) else { return AYSettings() }
        return s.sanitized()
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(sanitized()) {
            try? data.write(to: AppGroup.settingsURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            SettingsSync.note()
            CrossProcessNotification.settingsChanged.post()
        }
    }

    func sanitized() -> AYSettings {
        var s = self
        s.appearance.fontSize = min(max(s.appearance.fontSize, 14), 30)
        s.appearance.fontWeight = min(max(s.appearance.fontWeight, 100), 900)
        s.appearance.candidateCount = min(max(s.appearance.candidateCount, 3), 9)
        s.keyboard.heightScale = min(max(s.keyboard.heightScale, 0.85), 1.25)
        return s
    }
}
