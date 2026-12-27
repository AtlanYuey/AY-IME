import CryptoKit
import Foundation
import Network

/// One encrypted connection to the paired computer (docs/SYNC.md).
/// Requests are serialized internally so AES-GCM counters never overlap.
final class SyncConnection: @unchecked Sendable {
    static let maxFrame = 64 * 1024 * 1024 + 16
    private static let readChunkSize = 65_536

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var sendKey: SymmetricKey?
    private var receiveKey: SymmetricKey?
    private var sendCounter: UInt64 = 0
    private var receiveCounter: UInt64 = 0
    private var deadlineToken = 0
    private var isRequestInFlight = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    deinit { connection.cancel() }

    /// Connects to whichever endpoint answers first and runs the handshake.
    static func open(computerID: String, endpoints: [NWEndpoint], deviceID: String, deviceKey: Data,
                     pairing: Bool, timeout: TimeInterval) async throws -> SyncConnection {
        let queue = DispatchQueue(label: "com.atlanyuey.ayime.sync")
        let nw = try await ConnectRace().run(endpoints: endpoints, queue: queue, timeout: timeout)
        let conn = SyncConnection(connection: nw, queue: queue)
        do {
            try await conn.handshake(computerID: computerID, deviceID: deviceID, deviceKey: deviceKey,
                                     pairing: pairing, timeout: timeout)
        } catch {
            conn.close()
            throw error
        }
        return conn
    }

    func close() {
        lock.lock()
        sendKey = nil
        receiveKey = nil
        deadlineToken += 1
        lock.unlock()
        connection.cancel()
    }

    private func acquireTurn() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if !isRequestInFlight {
                isRequestInFlight = true
                lock.unlock()
                cont.resume()
            } else {
                waiters.append(cont)
                lock.unlock()
            }
        }
    }

    private func releaseTurn() {
        lock.lock()
        if let next = waiters.first {
            waiters.removeFirst()
            lock.unlock()
            next.resume()
        } else {
            isRequestInFlight = false
            lock.unlock()
        }
    }

    func request(_ request: SyncRequest, timeout: TimeInterval = 20) async throws -> SyncResponse {
        await acquireTurn()
        defer { releaseTurn() }

        let (sKey, rKey, sCtr, rCtr) = lock.withLock { (sendKey, receiveKey, sendCounter, receiveCounter) }

        guard let sKey, let rKey, sCtr < UInt64.max, rCtr < UInt64.max else { throw SyncError.closed }
        setDeadline(timeout)
        defer { clearDeadline() }

        let plain = try JSONEncoder().encode(request)
        guard plain.count + 16 <= Self.maxFrame else { throw SyncError.protocolError }
        let sealed = try SyncCrypto.seal(plain, key: sKey, counter: sCtr)
        lock.withLock { sendCounter = sCtr + 1 }

        do {
            try await send(sealed)
            let frame = try await readFrame(max: Self.maxFrame)
            let body = try SyncCrypto.open(frame, key: rKey, counter: rCtr)
            lock.withLock { receiveCounter = rCtr + 1 }
            let response = try JSONDecoder().decode(SyncResponse.self, from: body)
            guard let ok = response.ok else {
                close()
                throw SyncError.protocolError
            }
            if !ok {
                if let message = response.message, !message.isEmpty { throw SyncError.message(message) }
                throw SyncError.server(response.error ?? "error")
            }
            return response
        } catch let error as SyncError {
            switch error {
            case .server, .message: break   // a clear answer; the connection is fine
            default: close()
            }
            throw error
        } catch is DecodingError {
            close()
            throw SyncError.protocolError
        } catch {
            close()
            throw SyncError.closed
        }
    }

    // MARK: handshake

    private struct Hello: Encodable {
        var v = 1
        var op = "hello"
        var id: String
        var nonce: String
        var pair: Bool
    }

    private struct HelloReply: Decodable {
        var v: Int?
        var id: String?
        var nonce: String?
        var error: String?
    }

    private func handshake(computerID: String, deviceID: String, deviceKey: Data, pairing: Bool,
                           timeout: TimeInterval) async throws {
        setDeadline(timeout)
        defer { clearDeadline() }
        let clientNonce = SyncCrypto.random(16)
        let hello = Hello(id: deviceID, nonce: clientNonce.base64EncodedString(), pair: pairing)
        let reply: HelloReply
        do {
            try await send(try JSONEncoder().encode(hello))
            reply = try JSONDecoder().decode(HelloReply.self, from: try await readFrame(max: 4096))
        } catch is DecodingError {
            throw SyncError.protocolError
        } catch let error as SyncError {
            throw error
        } catch {
            throw SyncError.unreachable
        }
        if let code = reply.error { throw SyncError.rejected(code) }
        guard reply.v == 1, reply.id == computerID, let text = reply.nonce,
              let serverNonce = Data(base64Encoded: text), serverNonce.count == 16 else { throw SyncError.protocolError }
        let keys = SyncCrypto.sessionKeys(deviceKey: deviceKey, clientNonce: clientNonce, serverNonce: serverNonce)
        lock.withLock {
            sendKey = keys.send
            receiveKey = keys.receive
        }
    }

    // MARK: framing

    private func send(_ data: Data) async throws {
        guard data.count <= Self.maxFrame else { throw SyncError.protocolError }
        let n = UInt32(data.count)
        var frame = Data([UInt8(n >> 24), UInt8((n >> 16) & 0xff), UInt8((n >> 8) & 0xff), UInt8(n & 0xff)])
        frame.append(data)
        let payload = frame
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: payload, completion: .contentProcessed { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            })
        }
    }

    /// Reads exactly `count` bytes in bounded chunks so multi-megabyte dictionary
    /// frames do not exceed NWConnection's single-receive buffer limit.
    private func receive(exactly count: Int) async throws -> Data {
        var buffer = Data()
        buffer.reserveCapacity(min(count, 256 * 1024))
        while buffer.count < count {
            let remaining = count - buffer.count
            let chunkLimit = min(remaining, Self.readChunkSize)
            let chunk: Data = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: chunkLimit) { data, _, isComplete, error in
                    if let error {
                        cont.resume(throwing: error)
                    } else if let data, !data.isEmpty {
                        cont.resume(returning: data)
                    } else if isComplete {
                        cont.resume(throwing: SyncError.closed)
                    } else {
                        cont.resume(throwing: SyncError.closed)
                    }
                }
            }
            buffer.append(chunk)
        }
        return buffer
    }

    private func readFrame(max: Int) async throws -> Data {
        let header = try await receive(exactly: 4)
        let size = header.reduce(0) { ($0 << 8) | Int($1) }
        guard size > 0, size <= max else { throw SyncError.protocolError }
        return try await receive(exactly: size)
    }

    // A pending send/receive fails once the connection is cancelled.
    private func setDeadline(_ seconds: TimeInterval) {
        lock.lock()
        deadlineToken += 1
        let token = deadlineToken
        lock.unlock()
        queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let expired = self.deadlineToken == token
            self.lock.unlock()
            if expired { self.connection.cancel() }
        }
    }

    private func clearDeadline() {
        lock.lock()
        deadlineToken += 1
        lock.unlock()
    }
}

/// Connects to known IPv4 addresses first and staggers Bonjour slightly behind
/// (Happy Eyeballs) so normal reconnects do not flood the server with cancelled sockets.
private final class ConnectRace: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<NWConnection, Error>?
    private var connections: [NWConnection] = []
    private var lost = 0
    private var total = 0
    private var done = false

    func run(endpoints: [NWEndpoint], queue: DispatchQueue, timeout: TimeInterval) async throws -> NWConnection {
        guard !endpoints.isEmpty else { throw SyncError.unreachable }
        let direct = endpoints.filter {
            if case .service = $0 { return false }
            return true
        }
        let bonjour = endpoints.filter {
            if case .service = $0 { return true }
            return false
        }
        let staggerBonjour = !direct.isEmpty && !bonjour.isEmpty

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<NWConnection, Error>) in
                lock.lock()
                continuation = cont
                total = endpoints.count
                lock.unlock()

                if staggerBonjour {
                    startGroup(direct, queue: queue, timeout: timeout)
                    queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                        guard let self else { return }
                        self.lock.lock()
                        let stillRunning = !self.done
                        self.lock.unlock()
                        if stillRunning { self.startGroup(bonjour, queue: queue, timeout: timeout) }
                    }
                } else {
                    startGroup(endpoints, queue: queue, timeout: timeout)
                }
                queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finish(winner: nil) }
            }
        } onCancel: { [weak self] in
            self?.finish(winner: nil)
        }
    }

    private func startGroup(_ list: [NWEndpoint], queue: DispatchQueue, timeout: TimeInterval) {
        var started: [NWConnection] = []
        lock.lock()
        guard !done else { lock.unlock(); return }
        for endpoint in list {
            let parameters = NWParameters.tcp
            parameters.prohibitedInterfaceTypes = [.cellular]
            if let tcp = parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
                tcp.connectionTimeout = max(1, Int(timeout.rounded(.up)))
                tcp.noDelay = true
            }
            let c = NWConnection(to: endpoint, using: parameters)
            connections.append(c)
            started.append(c)
        }
        lock.unlock()

        for c in started {
            c.stateUpdateHandler = { [weak self, weak c] state in
                guard let self, let c else { return }
                switch state {
                case .ready: self.finish(winner: c)
                case .failed, .cancelled: self.connectionLost()
                // Do not cancel on .waiting: iOS holds connections in .waiting while
                // the Local Network permission prompt is on screen.
                default: break
                }
            }
            c.start(queue: queue)
        }
    }

    private func connectionLost() {
        lock.lock()
        lost += 1
        let allLost = lost >= total
        lock.unlock()
        if allLost { finish(winner: nil) }
    }

    private func finish(winner: NWConnection?) {
        lock.lock()
        guard !done, let cont = continuation else {
            lock.unlock()
            return
        }
        done = true
        continuation = nil
        let others = connections.filter { $0 !== winner }
        lock.unlock()
        for c in others {
            c.stateUpdateHandler = nil
            c.cancel()
        }
        if let winner {
            winner.stateUpdateHandler = nil
            cont.resume(returning: winner)
        } else {
            cont.resume(throwing: SyncError.unreachable)
        }
    }
}

extension PairedComputer {
    /// Last known addresses first (fast), then the Bonjour service (survives address changes).
    var endpoints: [NWEndpoint] {
        var list: [NWEndpoint] = []
        if let p = NWEndpoint.Port(rawValue: port) {
            for a in addresses {
                if let ip = IPv4Address(a) { list.append(.hostPort(host: .ipv4(ip), port: p)) }
            }
        }
        if !serviceName.isEmpty {
            list.append(.service(name: serviceName, type: "_ayime._tcp", domain: "local.", interface: nil))
        }
        return list
    }
}

/// High-level operations shared by the app and the keyboard.
enum SyncClient {
    private static var now: Double { Date().timeIntervalSince1970 }

    private static func applyMetadata(_ response: SyncResponse, to computer: inout PairedComputer) {
        if let name = response.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            computer.name = String(name.prefix(40))
        }
        if let addresses = response.addresses {
            let valid = addresses.filter(PairingLink.isIPv4)
            if !valid.isEmpty { computer.addresses = Array(valid.prefix(4)) }
        }
        if let port = response.port, port > 0 {
            computer.port = port
        }
        if let sn = response.serviceName, !sn.isEmpty {
            computer.serviceName = PairingLink.truncateUTF8(sn, maxBytes: 63)
        }
    }

    /// Completes pairing with the computer that showed `link`.
    static func pair(_ link: PairingLink, deviceName: String) async throws -> PairedComputer {
        let state = SyncStore.load()
        let key = SyncCrypto.deviceKey(secret: link.secret, computerID: link.computerID, deviceID: state.deviceID)
        var computer = PairedComputer(id: link.computerID, name: link.name, serviceName: link.serviceName,
                                      addresses: link.addresses, port: link.port, pairedAt: now)
        let conn = try await SyncConnection.open(computerID: link.computerID, endpoints: computer.endpoints,
                                                 deviceID: state.deviceID, deviceKey: key, pairing: true, timeout: 6)
        defer { conn.close() }
        let response = try await conn.request(SyncRequest(op: "pair", name: deviceName))
        applyMetadata(response, to: &computer)
        if let old = state.computer?.id, old != computer.id { SyncKeychain.delete(account: old) }
        SyncStore.saveKey(key, for: computer.id)
        let paired = computer
        SyncStore.update {
            $0.computer = paired
            $0.lastContact = now
            $0.lastClipSeq = 0
            $0.lastDictSync = 0
            $0.lastDictError = nil
        }
        return paired
    }

    /// Opens a session with the paired computer.
    static func connect(timeout: TimeInterval = 4) async throws -> SyncConnection {
        let state = SyncStore.load()
        guard let computer = state.computer, let key = SyncStore.key(for: computer.id) else { throw SyncError.notPaired }
        let conn = try await SyncConnection.open(computerID: computer.id, endpoints: computer.endpoints,
                                                 deviceID: state.deviceID, deviceKey: key, pairing: false, timeout: timeout)
        return conn
    }

    /// Checks the connection and refreshes the computer's metadata (name, addresses, port, serviceName).
    @discardableResult
    static func ping(on conn: SyncConnection) async throws -> SyncResponse {
        let response = try await conn.request(SyncRequest(op: "ping"))
        SyncStore.update { s in
            s.lastContact = now
            if var computer = s.computer {
                applyMetadata(response, to: &computer)
                s.computer = computer
            }
        }
        return response
    }

    static func ping() async throws -> SyncResponse {
        let conn = try await connect()
        defer { conn.close() }
        return try await ping(on: conn)
    }

    static func sendClipboard(_ text: String) async throws {
        guard text.utf8.count <= SyncStore.maxClipboardBytes else { throw SyncError.server("too-large") }
        let conn = try await connect()
        defer { conn.close() }
        _ = try await conn.request(SyncRequest(op: "clip.put", text: text))
        SyncStore.update { $0.lastContact = now }
    }

    static func clipboard(after seq: Double, on conn: SyncConnection) async throws -> (seq: Double, items: [ClipItem]) {
        let response = try await conn.request(SyncRequest(op: "clip.get", after: seq))
        return (response.seq ?? seq, response.items ?? [])
    }

    // MARK: AI translation

    /// Exchanges services and preferences; `info` is the computer's answer to `ping`.
    static func syncAi(on conn: SyncConnection, info: SyncResponse) async throws {
        guard info.ai == true else {   // switched off there, or an older version
            AiStore.update { $0.account = false }
            return
        }
        let mine = AiStore.load()
        let answer = try await conn.request(SyncRequest(op: "ai.sync", services: mine.services, prefs: mine.prefs))
        AiStore.update {
            $0.merge(services: answer.services ?? [], prefs: answer.prefs)
            $0.account = answer.account ?? false
        }
    }

    /// The computer translates: with its ChatGPT account, or with a model that runs on it.
    static func translate(_ text: String, service: String, target: String) async throws -> String {
        let conn = try await connect()
        defer { conn.close() }
        let answer = try await conn.request(SyncRequest(op: "ai.translate", text: text, service: service, target: target),
                                            timeout: 60)
        SyncStore.update { $0.lastContact = now }
        guard let translation = answer.text, !translation.isEmpty else { throw SyncError.message("电脑没有给出译文") }
        return translation
    }
}
