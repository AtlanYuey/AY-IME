import CryptoKit
import Foundation
import Network

/// This device in its group: connected to every other one that can be reached, for as long as the
/// keyboard is visible or the app is open. iOS allows no more than that.
@MainActor
final class SyncNode {
    enum Status: Equatable, Sendable {
        case connecting, online, offline(String)
    }

    /// Everybody is told what this device does; there is no other place to ask.
    private(set) var status: [String: Status] = [:]
    private(set) var isRunning = false
    var onChange: (() -> Void)?
    /// Lets librime merge what the others sent and export the own words. Only the keyboard can.
    var mergeDictionary: (@MainActor () async -> Bool)?

    private var settings = AYSettings.Sync()
    private var links: [String: Task<Void, Never>] = [:]
    private var guests: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var listener: NWListener?
    private var listenerPort: UInt16 = 0
    private var offer: (secret: Data, until: Double)?
    private var dictTried: [String: Double] = [:]
    private var dictBusy = false
    /// Grows with every change that another device may be waiting for.
    private var revision = 0

    private static let wait: Double = 25
    private static let dictionaryInterval: Double = 30 * 60
    private static let dictionaryRetry: Double = 5 * 60
    private var now: Double { Date().timeIntervalSince1970 }

    // MARK: lifetime

    func start(_ settings: AYSettings.Sync) {
        let changed = settings != self.settings
        self.settings = settings
        guard settings.enabled else { stop(); return }
        if changed || !isRunning { stopLinks() }
        isRunning = true
        // What is on the clipboard now is newer than anything the others copied before.
        if settings.clipboard { _ = ClipStore.look(read: false, share: false, exact: true) }
        connect()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        offer = nil
        stopLinks()
        for guest in guests.values { guest.cancel() }
        guests = [:]
        updateListener()
        status = [:]
        revision += 1
    }

    private func stopLinks() {
        for link in links.values { link.cancel() }
        links = [:]
    }

    /// Devices came or went, or the user wants to know now.
    func connect(again: Bool = false) {
        guard isRunning else { return }
        let peers = SyncStore.load().group.peers
        if again {
            for (id, state) in status { if case .offline = state { links.removeValue(forKey: id)?.cancel() } }
        }
        for id in links.keys where !peers.contains(where: { $0.id == id }) {
            links.removeValue(forKey: id)?.cancel()
            status[id] = nil
        }
        for peer in peers where links[peer.id] == nil {
            status[peer.id] = .connecting
            links[peer.id] = Task { [weak self] in await self?.link(to: peer.id) }
        }
        updateListener()
        revision += 1
        onChange?()
    }

    /// Something was copied or changed here: the others hear of it at once.
    @discardableResult
    func push(clips: Bool = false, ai: Bool = false, members: Bool = false, except: String? = nil) -> [Task<Void, Never>] {
        revision += 1
        guard isRunning else { return [] }
        let peers = SyncStore.load().group.peers.filter {
            if case .offline = status[$0.id] { return false }   // it is told when it is back
            return $0.id != except
        }
        return peers.map { peer in
            Task { [weak self] in
                guard let conn = try? await SyncClient.connect(to: peer) else { return }
                defer { conn.close() }
                if members { _ = try? await SyncClient.ping(on: conn, peer.id) }
                if clips { try? await self?.give(on: conn, to: peer) }
                if ai { _ = try? await SyncClient.syncAi(on: conn, peer.id, info: SyncResponse(ai: true, sharesSettings: true, dictionary: true), settings: self?.settings ?? .init()) }
            }
        }
    }

    private func give(on conn: SyncConnection, to peer: Peer) async throws {
        guard peer.member.key.isEmpty else {
            _ = try await exchange(on: conn, newest: true)
            return
        }
        guard let first = ClipStore.load().items.first, first.shared else { return }
        _ = try await conn.request(SyncRequest(op: "clip.put", text: first.text))
    }

    private func set(_ state: Status, _ id: String) {
        guard isRunning, links[id] != nil, status[id] != state else { return }
        status[id] = state
        onChange?()
    }

    // MARK: towards the others

    private func link(to id: String) async {
        var failures = 0
        while !Task.isCancelled {
            guard let peer = SyncStore.load().group[id], peer.member.isActive else { break }
            do {
                let conn = try await SyncClient.connect(to: peer)
                failures = 0
                defer { conn.close() }
                try await withTaskCancellationHandler {
                    try await talk(on: conn, to: id)
                } onCancel: {
                    conn.close()
                }
            } catch SyncError.rejected("unpaired") where peer.lastSeen == 0 && failures < 8 {
                failures += 1   // introduced by another device; this one has not heard of it yet
                try? await Task.sleep(for: .seconds(1))
                continue
            } catch {
                guard !Task.isCancelled else { return }
                failures += 1
                // A connection may end at any time; only when there is no new one, something is wrong.
                if failures > 1 || status[id] != .online { set(.offline(error.localizedDescription), id) }
            }
            try? await Task.sleep(for: .seconds(failures == 0 ? 1 : Double(min(2 << failures, 60))))
        }
    }

    private func talk(on conn: SyncConnection, to id: String) async throws {
        var info = SyncResponse()
        var toldMembers: [Member]?
        var toldAi: Double?
        var (theirMembers, theirAi) = (0.0, 0.0)
        var lastSeq = 0.0
        while !Task.isCancelled {
            let group = SyncStore.load().group
            guard group[id]?.member.isActive == true else { return }
            if toldMembers != group.members {
                info = try await SyncClient.ping(on: conn, id)
                toldMembers = SyncStore.load().group.members
                if toldMembers != group.members { push(members: true, except: id) }
                theirMembers = info.mv ?? 0
                set(.online, id)
                connect()   // it may know others
            }
            if settings.sharesSetup, toldAi != Setup.version {
                let before = Setup.version
                theirAi = try await SyncClient.syncAi(on: conn, id, info: info, settings: settings) ?? 0
                let after = Setup.version
                toldAi = after
                if after != before { revision += 1 }
                onChange?()
            }
            if settings.dictionary, info.dictionary != false { try await syncDictionary(on: conn, id) }
            guard settings.clipboard, info.clipboard != false else {
                try await Task.sleep(for: .seconds(20))
                toldMembers = nil
                continue
            }
            guard info.members != nil else {   // a computer with an earlier version
                let answer = try await conn.request(SyncRequest(op: "clip.get", after: 0))
                if answer.seq != lastSeq { take(earlier: answer.items ?? [], from: id) }
                lastSeq = answer.seq ?? 0
                try await Task.sleep(for: .seconds(4))
                continue
            }
            let started = now
            let answer = try await exchange(on: conn, wait: Self.wait, mv: theirMembers, av: theirAi)
            if let mv = answer.mv, mv != theirMembers { toldMembers = nil }
            if let av = answer.av, theirAi > 0, av != theirAi { toldAi = nil }
            if now - started < 1, (answer.items ?? []).isEmpty, (answer.want ?? []).isEmpty {
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Both sides tell what they have; each gives what the other lacks.
    private func exchange(on conn: SyncConnection, newest: Bool = false, wait: Double = 0,
                          mv: Double? = nil, av: Double? = nil) async throws -> SyncResponse {
        let time = SyncClient.nowMs
        let log = ClipStore.load()
        var request = SyncRequest(op: "clip.sync", wait: wait, mv: mv, av: av)
        request.have = log.have(now: time)
        request.seen = log.seen(now: time)
        if newest, let first = log.items.first {
            request.items = ClipStore.update { $0.give([first.id], now: time) }.map(\.item)
        }
        let answer = try await conn.request(request, timeout: wait + 15)
        take(answer.items ?? [])
        if let want = answer.want, !want.isEmpty {
            let items = ClipStore.update { $0.give(want, now: time) }.map(\.item)
            guard !items.isEmpty else { return answer }
            let after = ClipStore.load()
            let second = try await conn.request(SyncRequest(op: "clip.sync", have: after.have(now: time), seen: after.seen(now: time),
                                                            items: items), timeout: 30)
            take(second.items ?? [])
        }
        return answer
    }

    private func take(_ items: [ClipItem]) {
        let before = ClipStore.load().items
        ClipStore.take(items)
        guard ClipStore.load().items != before else { return }
        revision += 1
        onChange?()
    }

    /// Protocol 1: seconds, and the computer's own texts have no sender.
    private func take(earlier items: [ClipItem], from id: String) {
        let me = SyncStore.load().deviceID
        take(items.filter { $0.from != me }.map { ClipItem(text: $0.text, time: $0.time * 1000, from: $0.from.isEmpty ? id : $0.from) })
    }

    // MARK: words

    private func syncDictionary(on conn: SyncConnection, _ id: String) async throws {
        let state = SyncStore.load()
        let last = state.dictSyncRequested ? 0 : state.group[id]?.lastDict ?? 0
        guard let mergeDictionary, !dictBusy, now - last > Self.dictionaryInterval,
              now - (dictTried[id] ?? 0) > (state.dictSyncRequested ? 20 : Self.dictionaryRetry) else { return }
        dictBusy = true
        dictTried[id] = now
        defer { dictBusy = false }
        do {
            // 1. The other side merges what we sent last time and gives its words.
            let response = try await conn.request(SyncRequest(op: "dict.get"), timeout: 100)
            guard let installation = response.installation else { throw SyncError.protocolError }
            let incoming = response.files ?? []
            let theirs = try await Task.detached(priority: .utility) {
                try RimeSyncFiles.store(incoming, installation: installation)
                return incoming.reduce(0) { $0 + $1.wordCount }
            }.value
            // 2. Merge them here; librime exports our own words, too.
            guard await mergeDictionary() else { throw SyncError.server("merge") }
            // 3. Send ours back.
            let (mine, files, words) = await Task.detached(priority: .utility) {
                let files = RimeSyncFiles.ownSnapshots()
                return (RimeSyncFiles.installationID(), files, files.reduce(0) { $0 + $1.wordCount })
            }.value
            guard let mine else { throw SyncError.server("engine") }
            if !files.isEmpty { _ = try await conn.request(SyncRequest(op: "dict.put", installation: mine, files: files), timeout: 60) }
            SyncStore.update {
                $0.lastDictError = nil
                $0.ownWords = words
                $0.dictSyncRequested = false
                $0.group.change(id) { $0.lastDict = Date().timeIntervalSince1970; $0.words = theirs }
            }
            onChange?()
        } catch let error as SyncError {
            guard !Task.isCancelled else { return }
            SyncStore.update { $0.lastDictError = error.localizedDescription }
            switch error {
            case .server, .message: break      // a clear answer; everything else goes on
            default: throw error
            }
        }
    }

    // MARK: for the others

    /// A computer waits for phones all the time. Phones and tablets only have to find each other.
    private func updateListener() {
        let wanted = isRunning && (offer != nil || SyncStore.load().group.peers.contains { !$0.member.isComputer })
        guard wanted != (listener != nil) else { return }
        guard wanted else {
            listener?.cancel()
            listener = nil
            listenerPort = 0
            return
        }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.prohibitedInterfaceTypes = [.cellular]
        guard let new = try? NWListener(using: parameters) else { return }
        new.service = NWListener.Service(name: SyncStore.load().deviceID, type: SyncClient.serviceType)
        new.stateUpdateHandler = { [weak self, weak new] state in
            let port = new?.port?.rawValue ?? 0
            Task { @MainActor [weak self, weak new] in
                guard let self, let new, self.listener === new else { return }
                switch state {
                case .ready:
                    self.listenerPort = port
                    self.onChange?()
                case .failed:
                    self.listener = nil
                    self.listenerPort = 0
                    try? await Task.sleep(for: .seconds(5))
                    self.updateListener()
                default: break
                }
            }
        }
        new.newConnectionHandler = { [weak self] connection in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, self.guests.count < 16 else { connection.cancel(); return }
                let id = ObjectIdentifier(connection)
                self.guests[id] = Task { [weak self] in
                    await self?.serve(connection)
                    self?.guests[id] = nil
                }
            }
        }
        listener = new
        new.start(queue: .global(qos: .userInitiated))
    }

    private func serve(_ connection: NWConnection) async {
        let me = SyncStore.load().deviceID
        guard let (conn, hello) = try? await SyncConnection.accept(connection, me: me, choose: { [weak self] hello in
            await self?.key(for: hello) ?? .failure(.closed)
        }) else { return }
        defer { conn.close() }
        await withTaskCancellationHandler {
            while !Task.isCancelled, let request = try? await conn.nextRequest() {
                guard let answer = await answer(request, from: hello), (try? await conn.answer(answer)) != nil else { break }
            }
        } onCancel: {
            conn.close()
        }
    }

    private func key(for hello: SyncConnection.Hello) -> Result<Data, SyncError> {
        let state = SyncStore.load()
        if hello.pair {
            guard let offer, offer.until > now else { return .failure(.rejected("no-pairing")) }
            return .success(SyncCrypto.deviceKey(secret: offer.secret, computerID: state.deviceID, deviceID: hello.id))
        }
        guard hello.m == 1, let mine = SyncStore.identity() else { return .failure(.rejected("unpaired")) }
        var peer = state.group[hello.id]?.member
        if peer?.isActive != true, let member = hello.member, member.id == hello.id, !member.key.isEmpty, let ticket = hello.intro,
           let voucher = state.group[ticket.by]?.member, voucher.isActive, !voucher.key.isEmpty,
           let shared = SyncCrypto.memberKey(mine, me: state.deviceID, peer: voucher),
           SyncCrypto.isIntroduction(ticket.mac, of: member, joined: ticket.joined, key: shared) {
            peer = SyncStore.update { $0.group.admit(member, joined: ticket.joined) }.group[hello.id]?.member
            if peer?.isActive == true {
                connect()
                push(members: true, except: hello.id)
            }
        }
        guard let peer, peer.isActive, !peer.key.isEmpty, let key = SyncCrypto.memberKey(mine, me: state.deviceID, peer: peer)
        else { return .failure(.rejected(peer?.isActive == false ? "removed" : "unpaired")) }
        return .success(key)
    }

    /// For a new device: what it can show to the members that have never heard of it.
    private func introductions(of id: String) -> Introductions? {
        let state = SyncStore.load()
        guard let newcomer = state.group[id]?.member, newcomer.isActive, !newcomer.key.isEmpty, let mine = SyncStore.identity() else { return nil }
        var macs: [String: Data] = [:]
        for peer in state.group.peers.map(\.member) where peer.id != id && !peer.key.isEmpty {
            guard let key = SyncCrypto.memberKey(mine, me: state.deviceID, peer: peer) else { continue }
            macs[peer.id] = SyncCrypto.introduction(of: newcomer, joined: newcomer.joined, key: key)
        }
        return macs.isEmpty ? nil : Introductions(joined: newcomer.joined, macs: macs)
    }

    private func answer(_ request: SyncRequest, from hello: SyncConnection.Hello) async -> SyncResponse? {
        if hello.pair { return request.op == "pair" ? pair(request, hello.id) : nil }
        guard let peer = SyncStore.load().group[hello.id], peer.member.isActive else { return nil }   // removed while connected
        switch request.op {
        case "ping":
            let before = SyncStore.load().group.members
            let group = SyncStore.update {
                if let members = request.members { $0.group.hear(members, from: hello.id) }
                $0.group.change(hello.id) { $0.lastSeen = now }
            }.group
            connect()
            if group.members != before { push(members: true, except: hello.id) }
            return SyncResponse(ok: true, ai: settings.ai, sharesSettings: settings.settings,
                                intro: request.strange == true ? introductions(of: hello.id) : nil,
                                name: SyncStore.load().deviceName, clipboard: settings.clipboard,
                                dictionary: settings.dictionary, members: group.members, mv: group.version)
        case "clip.sync":
            return settings.clipboard ? await clips(request) : .error("disabled")
        case "dict.get":
            guard settings.dictionary else { return .error("disabled") }
            guard let id = RimeSyncFiles.installationID() else { return .error("engine") }
            let files = await Task.detached(priority: .utility) { RimeSyncFiles.ownSnapshots() }.value
            return SyncResponse(ok: true, installation: id, files: files)
        case "dict.put":
            guard settings.dictionary else { return .error("disabled") }
            guard let id = request.installation, let files = request.files,
                  (try? RimeSyncFiles.store(files, installation: id)) != nil else { return .error("bad-request") }
            SyncStore.update { $0.group.change(hello.id) { $0.words = files.reduce(0) { $0 + $1.wordCount } } }
            onChange?()
            return SyncResponse(ok: true)   // merged with the next exchange of our own
        case "ai.sync":
            guard settings.sharesSetup else { return .error("disabled") }
            let before = Setup.version
            let data = settings.ai ? AiStore.update { $0.merge(services: request.services ?? [], prefs: request.prefs) } : nil
            if settings.dictionary { CloudStore.merge(request.clouds, old: request.cloud) }
            if settings.settings { SettingsSync.merge(request.settings) }
            let after = Setup.version
            if after != before { revision += 1; onChange?() }
            let clouds = settings.dictionary ? CloudStore.load().accounts : nil
            return SyncResponse(ok: true, services: data?.services, prefs: data?.prefs, cloud: clouds.flatMap(CloudStore.single), clouds: clouds,
                                settings: settings.settings ? SettingsSync.shared : nil, account: false, av: after)
        default:
            return .error("unknown-op")
        }
    }

    private func clips(_ request: SyncRequest) async -> SyncResponse {
        take(request.items ?? [])
        let have = request.have ?? [:]
        let known = have.merging(request.seen ?? [:]) { a, _ in a }
        let until = now + min(max(request.wait ?? 0, 0), 60)
        var answer = SyncResponse(ok: true)
        var seen = -1
        repeat {
            if seen != revision {
                seen = revision
                let log = ClipStore.load()
                answer.items = log.news(for: known, now: SyncClient.nowMs).map(\.item)
                answer.want = log.wanted(from: have)
                answer.mv = SyncStore.load().group.version
                answer.av = Setup.version
                if answer.items?.isEmpty == false || answer.want?.isEmpty == false { break }
                if let mv = request.mv, mv > 0, mv != answer.mv { break }
                if let av = request.av, av > 0, av != answer.av { break }
            }
            guard now < until, isRunning, settings.clipboard else { break }
            try? await Task.sleep(for: .milliseconds(200))
        } while !Task.isCancelled
        return answer
    }

    // MARK: a QR code on this device

    /// Waits for a device that scans the code; after that there is a new one for the next device.
    /// nil until the listener stands (`onChange` tells).
    func offerPairing(for seconds: Double = 300) -> URL? {
        guard isRunning, SyncStore.identity() != nil else { return nil }
        if offer.map({ $0.until < now + 1 }) ?? true {
            offer = (SyncCrypto.random(32), now + seconds)
        }
        updateListener()
        guard let offer, listenerPort > 0 else { return nil }
        let state = SyncStore.load()
        let addresses = LocalNetwork.addresses().filter(\.isLocal).map(\.text)
        return PairingLink.url(id: state.deviceID, name: state.deviceName, kind: DeviceModel.kind, addresses: Array(addresses.prefix(8)),
                               port: listenerPort, secret: offer.secret)
    }

    var offerEnds: Date? { offer.map { Date(timeIntervalSince1970: $0.until) } }

    func endPairing() {
        offer = nil
        joined = []
        updateListener()
    }

    /// The devices that came in with the codes shown here.
    private(set) var joined: [String] = []

    private func pair(_ request: SyncRequest, _ id: String) -> SyncResponse {
        guard let offer, offer.until > now else { return .error("no-pairing") }
        guard var member = request.member, member.id == id, !member.key.isEmpty else {
            return SyncResponse(ok: false, error: "old", message: "请先把那台设备上的月影输入法更新到最新版本。")
        }
        self.offer = nil
        if member.name.isEmpty { member.name = request.name ?? "" }
        member.joined = 0
        let time = SyncClient.nowMs
        let new = member
        let state = SyncStore.update {
            $0.staysOut = false
            $0.group.add(new, now: time)
            $0.group.hear(request.members ?? [], from: id)
            if !$0.group.me.isActive { $0.group.me.joined = max(time, $0.group.me.removed + 1) }
            $0.group.change(id) { $0.lastSeen = Date().timeIntervalSince1970 }
        }
        joined.removeAll { $0 == id }
        joined.append(id)
        connect()
        push(members: true, except: id)
        return SyncResponse(ok: true, intro: introductions(of: id), name: state.deviceName, port: listenerPort, serviceName: state.deviceID,
                            members: state.group.members)
    }
}

// MARK: - versions

/// Short numbers that change with the content, for a device that asks whether there is something new.
private func fingerprint(_ value: some Encodable) -> Double {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    guard let data = try? encoder.encode(value) else { return 1 }
    let hash = SHA256.hash(data: data).prefix(6).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    return Double(hash | 1)
}

extension DeviceGroup {
    var version: Double { fingerprint(members) }
}

extension AYSettings.Sync {
    var sharesSetup: Bool { ai || dictionary || settings }
}

/// What `ai.sync` exchanges, as one number that changes with it.
private enum Setup {
    private struct All: Encodable {
        var services: [AiService]
        var prefs: AiPrefs
        var clouds: [Double]
        var settings: SharedSettings
    }
    static var version: Double {
        let ai = AiStore.load()
        return fingerprint(All(services: ai.services, prefs: ai.prefs, clouds: CloudStore.load().accounts.map(\.modified), settings: SettingsSync.shared))
    }
}
