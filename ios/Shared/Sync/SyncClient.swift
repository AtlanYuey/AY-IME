import CryptoKit
import Foundation
import Network

extension Member {
    /// Last known addresses first (fast), then the Bonjour service, which knows where the device is now.
    var endpoints: [NWEndpoint] {
        var list: [NWEndpoint] = []
        if let port = NWEndpoint.Port(rawValue: p), p > 0 {
            for address in a {
                if let ip = IPv4Address(address) { list.append(.hostPort(host: .ipv4(ip), port: port)) }
            }
        }
        if !sn.isEmpty { list.append(.service(name: sn, type: SyncClient.serviceType, domain: "local.", interface: nil)) }
        return list
    }
}

/// What this device asks of another one. Used by the app and the keyboard.
enum SyncClient {
    static let serviceType = "_ayime._tcp"
    private static var now: Double { Date().timeIntervalSince1970 }
    static var nowMs: Double { (now * 1000).rounded(.down) }

    // MARK: connecting

    /// Pairs with the device that shows `link`; its group and ours become one. Keeps trying for `patience`
    /// seconds: the Local Network question may still be open, or the Wi-Fi just being changed.
    static func pair(_ link: PairingLink, patience: TimeInterval = 24) async throws -> Peer {
        guard SyncStore.identity() != nil else { throw SyncError.server("keychain") }
        let state = SyncStore.load()
        guard link.peerID != state.deviceID else { throw SyncError.message("这是这台设备自己的二维码，请用另一台设备来扫。") }
        let key = SyncCrypto.deviceKey(secret: link.secret, computerID: link.peerID, deviceID: state.deviceID)
        var host = Member(id: link.peerID)
        (host.name, host.kind, host.sn, host.a, host.p) = (link.name, link.kind, link.serviceName, link.addresses, link.port)
        let deadline = now + patience
        var opened: SyncConnection?
        while opened == nil {
            do {
                opened = try await SyncConnection.open(.init(me: state.deviceID, peer: host.id, key: key, pairing: true),
                                                       endpoints: host.endpoints, timeout: 5)
            } catch SyncError.rejected(let code) {
                throw SyncError.rejected(code)
            } catch {
                guard now + 1 < deadline else { throw error }
                try await Task.sleep(for: .seconds(1))
            }
        }
        guard let conn = opened else { throw SyncError.unreachable }
        defer { conn.close() }
        var request = SyncRequest(op: "pair", name: state.deviceName)
        request.member = state.group.me
        request.members = state.group.members
        let answer = try await conn.request(request)
        if let member = answer.members?.first(where: { $0.id == host.id }) {
            host = member
        } else {   // an earlier version, on a computer
            apply(answer, to: &host)
        }
        if host.key.isEmpty { SyncStore.savePairKey(key, for: host.id) }
        let paired = host
        let after = SyncStore.update {
            $0.staysOut = false
            $0.group.add(paired, now: nowMs)
            $0.group.hear(answer.members ?? [], from: paired.id)
            $0.keep(answer.intro, from: paired.id)
            if !$0.group.me.isActive { $0.group.me.joined = max(nowMs, $0.group.me.removed + 1) }
            $0.group.change(paired.id) { $0.lastSeen = now }
        }
        return after.group[paired.id] ?? Peer(member: paired)
    }

    /// A computer with an earlier version tells about itself like this.
    private static func apply(_ answer: SyncResponse, to member: inout Member) {
        if let name = answer.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { member.name = String(name.prefix(40)) }
        let addresses = (answer.addresses ?? []).filter(LocalNetwork.isIPv4)
        if !addresses.isEmpty { member.a = Array(addresses.prefix(PairingLink.maxAddresses)) }
        if let port = answer.port, port > 0 { member.p = port }
        if let service = answer.serviceName, !service.isEmpty { member.sn = Member.cut(service, bytes: 63) }
    }

    static func connect(to peer: Peer, timeout: TimeInterval = 4) async throws -> SyncConnection {
        let mine = SyncStore.identity()   // first of all: the other one has to hear the public key, too
        let state = SyncStore.load(), me = state.deviceID
        var links: [SyncConnection.Link] = []
        if !peer.member.key.isEmpty, let mine, let key = SyncCrypto.memberKey(mine, me: me, peer: peer.member) {
            links.append(.init(me: me, peer: peer.id, key: key, isMemberKey: true, member: state.group.me, ticket: state.tickets[peer.id]))
        }
        if let key = SyncStore.pairKey(for: peer.id) { links.append(.init(me: me, peer: peer.id, key: key)) }
        var failure = SyncError.notPaired
        for link in links {
            do {
                let conn = try await SyncConnection.open(link, endpoints: peer.member.endpoints, timeout: timeout)
                if peer.refused || state.tickets[peer.id] != nil {
                    SyncStore.update {
                        $0.tickets[peer.id] = nil
                        $0.group.change(peer.id) { $0.refused = false }
                    }
                }
                return conn
            } catch SyncError.rejected(let code) where code == "unpaired" || code == "removed" {
                failure = .rejected(code)
            }
        }
        let refused = failure == .rejected("removed")
        if refused != peer.refused, failure != .notPaired { SyncStore.update { $0.group.change(peer.id) { $0.refused = refused } } }
        throw failure
    }

    // MARK: exchange

    /// Tells who belongs to the group and hears what the other device knows about it.
    @discardableResult
    static func ping(on conn: SyncConnection, _ id: String) async throws -> SyncResponse {
        var request = SyncRequest(op: "ping")
        let group = SyncStore.load().group
        request.members = group.members
        if group.peers.contains(where: { $0.lastSeen == 0 && $0.id != id }) { request.strange = true }
        let answer = try await conn.request(request)
        SyncStore.update {
            if let members = answer.members {
                $0.group.hear(members, from: id)
                $0.keep(answer.intro, from: id)
            } else {
                $0.group.change(id) { apply(answer, to: &$0.member) }
            }
            $0.group.change(id) { $0.lastSeen = now }
        }
        return answer
    }

    /// Exchanges the settings, the AI services with their preferences, and the cloud storages, as far
    /// as both devices share them; `info` is the answer to `ping`. Returns the version there.
    @discardableResult
    static func syncAi(on conn: SyncConnection, _ id: String, info: SyncResponse, settings: AYSettings.Sync) async throws -> Double? {
        let ai = settings.ai && info.ai == true
        if !ai { setAccount(false, of: id) }
        let all = settings.settings && info.sharesSettings == true
        guard ai || all || (settings.dictionary && info.dictionary == true) else { return nil }
        let mine = ai ? AiStore.load() : nil
        let clouds = settings.dictionary ? CloudStore.load().accounts : nil
        let request = SyncRequest(op: "ai.sync", services: mine?.services, prefs: mine?.prefs, cloud: clouds.flatMap(CloudStore.single),
                                  clouds: clouds, settings: all ? SettingsSync.shared : nil)
        let answer: SyncResponse
        do {
            answer = try await conn.request(request)
        } catch let error as SyncError where !ai {   // an earlier version has nothing to say then
            switch error {
            case .server, .message: return nil
            default: throw error
            }
        }
        if settings.dictionary { CloudStore.merge(answer.clouds, old: answer.cloud) }
        if all { SettingsSync.merge(answer.settings) }
        guard ai else { return answer.av }
        AiStore.update { $0.merge(services: answer.services ?? [], prefs: answer.prefs) }
        setAccount(answer.account ?? false, of: id)
        return answer.av
    }

    private static func setAccount(_ account: Bool, of id: String) {
        let state = SyncStore.update { $0.group.change(id) { $0.account = account } }
        let any = state.group.peers.contains(where: \.account)
        AiStore.update { $0.account = any }
    }

    /// A computer translates: with its ChatGPT account, or with a model that runs on it.
    static func translate(_ text: String, service: String, target: String) async throws -> String {
        let peers = SyncStore.load().group.peers
            .filter { service == AiData.chatGPT ? $0.account : $0.member.isComputer }
            .sorted { $0.lastSeen > $1.lastSeen }
        var failure = SyncError.notPaired
        for peer in peers {
            do {
                let conn = try await connect(to: peer)
                defer { conn.close() }
                let answer = try await conn.request(SyncRequest(op: "ai.translate", text: text, service: service, target: target),
                                                    timeout: 60)
                guard let translation = answer.text, !translation.isEmpty else { throw SyncError.message("电脑没有给出译文") }
                return translation
            } catch let error as SyncError {
                failure = error
            }
        }
        throw failure
    }

    /// This device leaves: whoever can be reached is told, and tells the others.
    static func leaveGroup() async {
        let state = SyncStore.update { $0.group.me.removed = max(nowMs, $0.group.me.joined + 1) }
        await withTaskGroup(of: Void.self) { group in
            for peer in state.group.peers {
                group.addTask {
                    guard let conn = try? await connect(to: peer, timeout: 2) else { return }
                    _ = try? await conn.request(SyncRequest(op: "ping", members: state.group.members), timeout: 3)
                    conn.close()
                }
            }
        }
        SyncStore.leaveGroup()
        AiStore.update { $0.account = false }
    }
}
