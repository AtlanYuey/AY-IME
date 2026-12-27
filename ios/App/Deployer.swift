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
    /// Version of the 万象 release inside the bundle.
    static var wanxiangVersion: String { readText("version.txt") }

    static var bundledHotwordsVersion: String {
        guard let url = bundledDataURL?.appendingPathComponent("ay_hotwords.manifest.json"),
              let data = try? Data(contentsOf: url),
              let m = try? JSONDecoder().decode(HotwordManifest.self, from: data) else { return "" }
        return m.version
    }

    static var userHotwordsURL: URL { AppGroup.rimeUserDir.appendingPathComponent("ay_hotwords.dict.yaml") }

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

        // A newer bundled hot-word list replaces an older downloaded one.
        let bundledHot = bundledHotwordsVersion
        if state.hotwordsVersion.isEmpty
            || AppGroup.compareVersions(bundledHot, state.hotwordsVersion) == .orderedDescending {
            try? fm.removeItem(at: userHotwordsURL)
            state.hotwordsVersion = bundledHot
        }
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
        for file in try files(in: source) {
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

            let current = state.buildDir
            let usable = state.deployStamp > 0 && isUsable(current)
            let target = usable ? state.otherBuildDir : current
            try prepare(target, from: usable && !force ? current : nil)

            let rime = RimeEngine.shared
            rime.setUp(appName: "app")
            rime.compile(into: target)
            AppGroup.pruneLogs()

            let fm = FileManager.default
            let hasHotwordSource = fm.fileExists(atPath: DataInstaller.userHotwordsURL.path)
                || fm.fileExists(atPath: AppGroup.rimeSharedDir.appendingPathComponent("ay_hotwords.dict.yaml").path)
            let hasHotwordBuilt = !hasHotwordSource
                || fm.fileExists(atPath: target.appendingPathComponent("ay_hotwords.prism.bin").path)
                || fm.fileExists(atPath: target.appendingPathComponent("ay_hotwords.table.bin").path)

            let ok = isUsable(target) && hasHotwordBuilt
            if ok {
                state.use(target)
                state.deployedConfigHash = hash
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
