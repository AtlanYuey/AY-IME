import CryptoKit
import Foundation

/// Turns AYSettings into Rime patch files (`*.custom.yaml`).
///
/// Upstream scheme files are never edited: every AY change lives in these
/// generated patches, so replacing the 万象 data with a newer release keeps
/// working. Must stay in sync with windows/server/src/ConfigWriter.cpp.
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
            + hotwordPatch(prism: "ay_hotwords")
            + fuzzyPatch(settings.input.fuzzy)
        files["wanxiang_t9.custom.yaml"] = header + "patch:\n"
            + hotwordPatch(prism: "ay_hotwords_t9")

        let joined = files.keys.sorted().map { "\($0)\n\(files[$0]!)" }.joined(separator: "\n")
        let hash = SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }.joined()
        return Output(files: files, hash: hash)
    }

    static func hotwordPatch(prism: String) -> String {
        """
          engine/translators/+:
            - script_translator@ay_hotwords
          ay_hotwords:
            dictionary: ay_hotwords
            prism: \(prism)
            enable_user_dict: false
            enable_sentence: false
            enable_completion: false
            initial_quality: 2.6
            comment_format:
              - xform/.*//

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
