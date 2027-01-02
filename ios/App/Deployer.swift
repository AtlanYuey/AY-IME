import Foundation

/// Copies the scheme data shipped in the app bundle into the App Group.
enum DataInstaller {
    static var bundledDataURL: URL? {
        Bundle.main.url(forResource: "RimeShared", withExtension: nil)
    }

    private static func readText(_ name: String) -> String {
        guard let url = bundledDataURL?.appendingPathComponent(name),
              let s = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Version of the whole bundled data set (written by ios/scripts/prepare-data.sh).
    static var bundledVersion: String { readText("ay_data_version.txt") }
    /// The version of 万象 in use: the one inside the bundle, or a later one whose changes were downloaded.
    static var wanxiangVersion: String {
        let bundled = readText("version.txt")
        guard let file = try? FileHandle(forReadingFrom: AppGroup.rimeUserDir.appendingPathComponent("ay_main.txt")),
              let head = try? file.read(upToCount: 64), let line = String(decoding: head, as: UTF8.self).split(separator: "\n").first,
              line.hasPrefix("AYW1 v") else { return bundled }
        let changes = String(line.dropFirst(6))
        return AppGroup.compareVersions(changes, bundled) == .orderedDescending ? changes : bundled
    }

    /// Hot words, the words of games and other topics, which topic a word belongs to, and what 万象 has changed since the package.
    static let wordFiles = ["ay_hot.dict.yaml", "ay_topics.dict.yaml", "ay_topics.bin", "ay_main.txt"]

    static var bundledWordsVersion: String {
        guard let url = bundledDataURL?.appendingPathComponent("ay_words.json"),
              let data = try? Data(contentsOf: url),
              let m = try? JSONDecoder().decode(WordsManifest.self, from: data) else { return "" }
        return m.version
    }

    /// Returns true when data was (re)copied, which calls for a full deployment.
    static func installIfNeeded(state: inout EngineState) throws -> Bool {
        guard let source = bundledDataURL else {
            throw NSError(domain: "AYIME", code: 10, userInfo: [NSLocalizedDescriptionKey: "安装包里缺少词库数据"])
        }
        let fm = FileManager.default
        let target = AppGroup.rimeSharedDir
        let version = bundledVersion
        let present = fm.fileExists(atPath: target.appendingPathComponent("wanxiang.schema.yaml").path)
        if present && state.dataVersion == version { return false }

        let temp = AppGroup.root.appendingPathComponent("RimeShared.incoming", isDirectory: true)
        try? fm.removeItem(at: temp)
        try fm.copyItem(at: source, to: temp)
        try? fm.removeItem(at: target)
        try fm.moveItem(at: temp, to: target)
        state.dataVersion = version

        // Newer bundled words replace older downloaded ones. Up to b20 the hot words were a dictionary of their own.
        var stale = ["ay_hotwords.dict.yaml", "ay_hotwords.schema.yaml", "ay_hotwords_t9.schema.yaml"]
        let bundledWords = bundledWordsVersion
        if state.wordsVersion.isEmpty || AppGroup.compareVersions(bundledWords, state.wordsVersion) == .orderedDescending {
            stale += wordFiles
            state.wordsVersion = bundledWords
        }
        for name in stale { try? fm.removeItem(at: AppGroup.rimeUserDir.appendingPathComponent(name)) }
        return true
    }
}

/// Compiles schemes and dictionaries. Runs off the main thread.
///
/// There are two folders with compiled data. The keyboard uses one of them; the app compiles
/// into the other, then writes its name into `EngineState`. The keyboard switches over between
/// two words, so typing never waits for a compilation.
enum Deployer {
    private static let deployLock = NSLock()

    struct Outcome: Sendable {
        var ok: Bool
        var message: String?
    }

    /// Whether `dir` holds a build the keyboard can open.
    static func isUsable(_ dir: URL) -> Bool {
        ["wanxiang.schema.yaml", "wanxiang_t9.schema.yaml", "wanxiang.table.bin"].allSatisfy {
            FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path)
        }
    }

    /// Makes `target` a copy of `source` (or empty), so that only what changed gets compiled.
    /// Files are replaced, never overwritten: a keyboard that is still on them keeps the old ones.
    private static func prepare(_ target: URL, from source: URL?) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let keys: [URLResourceKey] = [.isRegularFileKey]
        func files(in dir: URL) throws -> [URL] {
            try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)
                .filter { (try? $0.resourceValues(forKeys: Set(keys)))?.isRegularFile == true }
        }
        for file in try files(in: target) { try fm.removeItem(at: file) }
        guard let source else { return }
        for file in try files(in: source) where !file.lastPathComponent.hasPrefix("ay_hotwords") {   // not used since b21
            try fm.copyItem(at: file, to: target.appendingPathComponent(file.lastPathComponent))
        }
    }

    static func run(settings: AYSettings, force: Bool) -> Outcome {
        deployLock.lock()
        defer { deployLock.unlock() }

        AppGroup.ensureDirectories()
        var state = EngineState.load()
        do {
            _ = try DataInstaller.installIfNeeded(state: &state)
            let hash = RimeConfigWriter.write(settings)
            ay_words_apply(AppGroup.rimeSharedDir.path, AppGroup.rimeUserDir.path)

            let current = state.buildDir
            let usable = state.deployStamp > 0 && isUsable(current)
            let target = usable ? state.otherBuildDir : current
            try prepare(target, from: usable && !force ? current : nil)

            let rime = RimeEngine.shared
            rime.setUp(appName: "app")
            rime.compile(into: target)
            AppGroup.pruneLogs()

            // The keyboard can do without the hot words and the topics; everyday words are in the main dictionary.
            let ok = isUsable(target)
            if ok {
                state.use(target)
                state.deployedConfigHash = hash
                state.deployedWords = state.wordsVersion
                state.deployStamp = Date().timeIntervalSince1970
                state.lastDeployError = nil
            } else {
                state.lastDeployError = "词库没有编译完整，键盘继续使用原来的词库。请查看日志"
            }
            state.save()
            if ok { CrossProcessNotification.deployed.post() }
            return Outcome(ok: ok, message: state.lastDeployError)
        } catch {
            state.lastDeployError = error.localizedDescription
            state.save()
            return Outcome(ok: false, message: error.localizedDescription)
        }
    }
}
