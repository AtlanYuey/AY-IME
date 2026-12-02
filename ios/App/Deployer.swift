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
        if state.hotwordsVersion.isEmpty || bundledHot > state.hotwordsVersion {
            try? fm.removeItem(at: userHotwordsURL)
            state.hotwordsVersion = bundledHot
        }
        return true
    }
}

/// Compiles schemes and dictionaries. Runs off the main thread.
enum Deployer {
    struct Outcome: Sendable {
        var ok: Bool
        var message: String?
    }

    static func run(settings: AYSettings, force: Bool) -> Outcome {
        AppGroup.ensureDirectories()
        var state = EngineState.load()
        do {
            let copied = try DataInstaller.installIfNeeded(state: &state)
            let hash = RimeConfigWriter.write(settings)
            let rime = RimeEngine.shared
            rime.setUp(appName: "app")
            rime.deploy(fullCheck: copied || force)
            // Release the user dictionaries so the keyboard can open them.
            rime.shutDown()

            let built = AppGroup.rimeUserDir.appendingPathComponent("build/wanxiang.schema.yaml")
            let ok = FileManager.default.fileExists(atPath: built.path)
            if ok {
                state.deployedConfigHash = hash
                state.deployStamp = Date().timeIntervalSince1970
                state.lastDeployError = nil
            } else {
                state.lastDeployError = "部署没有生成方案文件，请查看日志"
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
