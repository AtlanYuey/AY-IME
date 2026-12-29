import CryptoKit
import Foundation

/// Turns AYSettings into Rime patch files (`*.custom.yaml`).
///
/// Upstream scheme files are never edited: every AY change lives in these
/// generated patches, so replacing the 万象 data with a newer release keeps
/// working. Must stay in sync with windows/server/Settings.cpp.
enum RimeConfigWriter {
    static let header = "# 由 AY-IME 根据设置自动生成，手动修改会被覆盖。\n"

    struct Output {
        var files: [String: String]
        var hash: String
    }

    static func render(_ settings: AYSettings) -> Output {
        var files: [String: String] = [:]
        let pageSize = settings.appearance.candidateCount

        files["default.custom.yaml"] = header + """
        patch:
          schema_list:
            - schema: wanxiang
            - schema: wanxiang_t9
          menu/page_size: \(pageSize)

        """

        files["wanxiang.custom.yaml"] = header + "patch:\n"
            + wordsPatch
            + backspacePatch
            + contextPatch
            + modePatch
            + typoPatch(settings.input.fixTypos)
            + symbolPatch(faces: settings.input.faces, modes: true)
            + fuzzyPatch(settings.input.fuzzy)
        files["wanxiang_t9.custom.yaml"] = header + "patch:\n"
            + wordsPatch
            + backspacePatch
            + contextPatch
            + symbolPatch(faces: settings.input.faces, modes: false)

        let joined = files.keys.sorted().map { "\($0)\n\(files[$0]!)" }.joined(separator: "\n")
        let hash = SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }.joined()
        return Output(files: files, hash: hash)
    }

    /// Hot words and the words of games and other topics are parts ("packs") of the main dictionary: they
    /// are found by initials, take part in sentences and are learned like all others (tools/hotwords).
    static let wordsPatch = """
      translator/packs/+:
        - ay_hot
        - ay_topics

    """

    /// 万象 stops a held Backspace once the input is empty, so it never deletes committed
    /// text until the key is released and pressed again. Users read that as Backspace not
    /// working; every other keyboard keeps deleting. Same in windows/server/Settings.cpp.
    static let backspacePatch = "  super_processor/enable_backspace_limit: false\n"

    /// Words are chosen by what they follow on: the language model (*.gram) also looks at the text
    /// in front of the caret, which data/rime/lua/ay_context.lua takes from the keyboard, and
    /// ay_rank.lua lets a word that fits go ahead of one that was once chosen.
    static let contextPatch = """
      engine/processors/@before 0: lua_processor@*ay_context
      engine/filters/@before 0: lua_filter@*ay_rank
      translator/contextual_suggestions: true

    """

    /// v123*456 and umumu, 26 keys only: data/rime/lua/ay_modes.lua.
    static let modePatch = """
      engine/translators/+:
        - lua_translator@*ay_modes*T
      engine/processors/@before 1: lua_processor@*ay_modes*P
      recognizer/patterns/ay_v: "^v([-+(.0-9].*|[a-z]+[(].*|u[+]?[0-9a-f]*[0-9][0-9a-f]*|u[+])$"

    """

    /// nijao → 你好, 26 keys only: data/rime/lua/ay_fix.lua. The words of the corrected letters come from
    /// a translator of its own that learns nothing; what is chosen is learned by the main one.
    static func typoPatch(_ on: Bool) -> String {
        guard on else { return "" }
        return """
          engine/filters/@before 1: lua_filter@*ay_fix*F
          ay_fix:
            dictionary: wanxiang
            packs: [ay_hot, ay_topics]
            prism: wanxiang
            enable_user_dict: false
            contextual_suggestions: true
            max_homophones: 8
            initial_quality: 3

        """
    }

    /// ℃ behind 度 when a number is in front of it, faces behind 哈哈: data/rime/lua/ay_symbols.lua.
    static func symbolPatch(faces: Bool, modes: Bool) -> String {
        """
          engine/filters/+:
            - lua_filter@*ay_symbols\(modes ? "\n    - lua_filter@*ay_modes*F" : "")
          ay_symbols/faces: \(faces)
          ay_symbols/face_at: 4

        """
    }

    static func fuzzyRules(_ f: AYSettings.Fuzzy) -> [String] {
        var rules: [String] = []
        if f.zh_z { rules += ["derive/^zh/z/", "derive/^z([^h])/zh$1/"] }
        if f.ch_c { rules += ["derive/^ch/c/", "derive/^c([^h])/ch$1/"] }
        if f.sh_s { rules += ["derive/^sh/s/", "derive/^s([^h])/sh$1/"] }
        if f.n_l { rules += ["derive/^n/l/", "derive/^l/n/"] }
        if f.f_h { rules += ["derive/^f/h/", "derive/^h/f/"] }
        if f.r_l { rules += ["derive/^r/l/", "derive/^l/r/"] }
        if f.an_ang { rules += ["derive/ang(\\d?)$/an$1/", "derive/an(\\d?)$/ang$1/"] }
        if f.en_eng { rules += ["derive/eng(\\d?)$/en$1/", "derive/en(\\d?)$/eng$1/"] }
        if f.in_ing { rules += ["derive/ing(\\d?)$/in$1/", "derive/in(\\d?)$/ing$1/"] }
        return rules
    }

    static func fuzzyPatch(_ f: AYSettings.Fuzzy) -> String {
        let rules = fuzzyRules(f)
        guard !rules.isEmpty else { return "" }
        return "  speller/algebra/+:\n" + rules.map { "    - \($0)\n" }.joined()
    }

    /// Writes changed files into the Rime user directory. Returns the config hash.
    @discardableResult
    static func write(_ settings: AYSettings, to dir: URL = AppGroup.rimeUserDir) -> String {
        let out = render(settings)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, content) in out.files {
            let url = dir.appendingPathComponent(name)
            if (try? String(contentsOf: url, encoding: .utf8)) != content {
                try? content.write(to: url, atomically: true, encoding: .utf8)
            }
        }
        return out.hash
    }
}
