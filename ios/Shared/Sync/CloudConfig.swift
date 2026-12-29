import CryptoKit
import Foundation

/// Everything that is set up, apart from the words: the settings, the AI services, the storages and
/// the devices of the group. Every device writes its own `<id>.cfg.ayw`; of each item the last change
/// counts, as between devices in the same network (docs/CLOUD.md).
struct CloudConfig: Codable, Sendable {
    var v = 1
    var name = ""
    var time: Double?
    var settings: SharedSettings?
    var services: [AiService]?
    var prefs: AiPrefs?
    var clouds: [CloudAccount]?
    var members: [Member]?

    /// What this device has to say, as far as it shares it.
    static func here() -> CloudConfig {
        let sync = AYSettings.load().sync
        var out = CloudConfig()
        if sync.settings { out.settings = SettingsSync.shared }
        if sync.ai {
            let ai = AiStore.load()
            (out.services, out.prefs) = (ai.services, ai.prefs)
        }
        out.clouds = CloudStore.load().accounts
        if sync.enabled, SyncStore.identity() != nil { out.members = SyncStore.cloudMembers() }
        out.name = SyncStore.load().deviceName
        return out
    }

    func take() {
        let sync = AYSettings.load().sync
        if sync.settings { SettingsSync.merge(settings) }
        if sync.ai { AiStore.update { $0.merge(services: services ?? [], prefs: prefs) } }
        CloudStore.merge(clouds)
        if sync.enabled, let members { SyncStore.hearFromCloud(members) }
    }

    /// Changes with the content.
    fileprivate var mark: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var same = self
        same.time = nil
        return SHA256.hash(data: (try? encoder.encode(same)) ?? Data()).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

/// The keyboard does this in every round; the app when it is opened and something was changed in it.
struct CloudConfigRound: Sendable {
    let id: String
    let account: CloudAccount
    let drive: any CloudDrive

    /// `files`: what there is, if somebody has just looked.
    func run(_ listed: [CloudEntry]? = nil) async throws {
        let notes = CloudNotes(account), place = id + account.place, own = id + ".cfg.ayw"
        var files = listed ?? []
        if listed == nil { files = try await drive.list() }
        files = files.filter(\.isConfig)
        var memory = notes.config()
        if memory.account != place { memory = .init(account: place) }
        let before = memory
        for entry in files where entry.name != own && memory.tags[entry.name] != entry.tag {
            // One that cannot be read now is read next time.
            guard let sealed = try? await drive.get(entry) else { continue }
            switch CloudSeal.open(sealed, password: account.password, name: entry.name) {
            case .damaged: continue
            case .otherPassword: break
            case .opened(let payload):
                guard let text = CloudPack.unsqueeze(payload) else { continue }
                (try? JSONDecoder().decode(CloudConfig.self, from: text))?.take()
            }
            memory.tags[entry.name] = entry.tag
        }
        memory.tags = memory.tags.filter { tag in files.contains { $0.name == tag.key } }

        // Another device may just have said that this storage is no longer used.
        guard CloudStore.load().active.contains(where: { $0.slot == account.slot }) else { return }
        let config = CloudConfig.here(), mark = config.mark
        if memory.told != mark || !files.contains(where: { $0.name == own }) {
            try await tell(config)
            memory.told = mark
        }
        if memory != before { notes.save(memory) }
    }

    private func tell(_ config: CloudConfig) async throws {
        var config = config
        config.time = SyncClient.nowMs
        let own = id + ".cfg.ayw"
        guard let text = try? JSONEncoder().encode(config),
              let sealed = CloudSeal.seal(CloudPack.squeeze(text), password: account.password, name: own) else { throw CloudProblem("engine") }
        try await drive.put(own, sealed)
    }

    /// The last word: this storage was disconnected.
    func farewell() async {
        guard (try? await drive.list()) != nil else { return }   // Google has to know its files first
        try? await tell(CloudConfig.here())
    }

    /// For the app: all storages, one after the other. Whatever goes wrong, the keyboard will tell.
    static func all() async {
        let data = CloudStore.load()
        for account in data.active {
            guard let drive = account.open() else { continue }
            try? await CloudConfigRound(id: data.id, account: account, drive: drive).run()
        }
    }
}
