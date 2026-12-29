import CryptoKit
import Foundation
import Network

/// One encrypted connection to another device (docs/SYNC.md).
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

    /// Who connects to whom, and with which key.
    struct Link: Sendable {
        var me: String
        var peer: String
        var key: Data
        var isMemberKey = false     // from the keys of both devices, not from a QR code
        var pairing = false
        /// For a member that may never have heard of this device: who it is, and who vouches for it.
        var member: Member?
        var ticket: Ticket?
    }

    /// Tries every endpoint at once. The first one that completes the handshake wins: a computer may be
    /// on several networks, and another machine can have one of its addresses on ours.
    static func open(_ link: Link, endpoints: [NWEndpoint], timeout: TimeInterval) async throws -> SyncConnection {
        var attempts: [(endpoint: NWEndpoint, wifiOnly: Bool, delay: TimeInterval)] = []
        for endpoint in endpoints {
            var delay = 0.0
            if case .service = endpoint, endpoints.count > 1 { delay = 0.25 }
            // Bound to Wi-Fi the connection does not go through a VPN or proxy app; without that it can
            // use the personal hotspot or a cable.
            attempts.append((endpoint, true, delay))
            attempts.append((endpoint, false, delay + 0.3))
        }
        return try await withThrowingTaskGroup(of: Result<SyncConnection, SyncError>?.self) { group in
            for (endpoint, wifiOnly, delay) in attempts {
                group.addTask {
                    if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                    do {
                        return .success(try await attempt(link, endpoint, wifiOnly: wifiOnly, timeout: timeout))
                    } catch let error as SyncError {
                        return .failure(error)
                    } catch {
                        return .failure(.unreachable)
                    }
                }
            }
            var left = attempts.count
            var failure = SyncError.unreachable
            while left > 0, let result = try await group.next() {
                switch result {
                case .success(let connection):
                    group.cancelAll()
                    return connection
                case .failure(let error):
                    left -= 1
                    // A clear answer from the device; another address can still do better, but soon.
                    if case .rejected = error {
                        if case .rejected = failure {} else {
                            group.addTask { try await Task.sleep(for: .seconds(1)); return nil }
                        }
                        failure = error
                    } else if error == .permission, failure == .unreachable {
                        failure = error
                    }
                case nil:
                    left = 0
                }
            }
            group.cancelAll()
            throw failure
        }
    }

    private static func attempt(_ link: Link, _ endpoint: NWEndpoint, wifiOnly: Bool,
                                timeout: TimeInterval) async throws -> SyncConnection {
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = max(1, Int(timeout.rounded(.up)))
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.prohibitedInterfaceTypes = [.cellular]
        parameters.preferNoProxies = true
        if wifiOnly { parameters.requiredInterfaceType = .wifi }
        let queue = DispatchQueue(label: "com.atlanyuey.ayime.sync")
        let conn = SyncConnection(connection: NWConnection(to: endpoint, using: parameters), queue: queue)
        return try await withTaskCancellationHandler {
            do {
                try await conn.start(timeout: timeout)
                try await conn.handshake(link, timeout: timeout)
                try Task.checkCancellation()
                return conn
            } catch {
                conn.close()
                throw error
            }
        } onCancel: {
            conn.close()
        }
    }

    /// Waits until the TCP connection stands.
    private func start(timeout: TimeInterval) async throws {
        let once = Once()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { [connection] state in
                switch state {
                case .ready:
                    once.run { cont.resume() }
                case .waiting:
                    // Not the end: iOS keeps connections waiting while its Local Network question is on screen.
                    if connection.currentPath?.unsatisfiedReason == .localNetworkDenied { once.denied = true }
                case .failed, .cancelled:
                    once.run { cont.resume(throwing: once.denied ? SyncError.permission : SyncError.unreachable) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { [connection] in
                guard !once.isDone else { return }
                connection.cancel()
            }
        }
        connection.stateUpdateHandler = nil
    }

    /// Only touched on the queue of one connection.
    private final class Once: @unchecked Sendable {
        private(set) var isDone = false
        var denied = false

        func run(_ body: () -> Void) {
            guard !isDone else { return }
            isDone = true
            body()
        }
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

        setDeadline(timeout)
        defer { clearDeadline() }
        do {
            try await write(JSONEncoder().encode(request))
            let response = try JSONDecoder().decode(SyncResponse.self, from: await read())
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

    private func write(_ plain: Data) async throws {
        let (key, counter) = lock.withLock { (sendKey, sendCounter) }
        guard let key, counter < UInt64.max else { throw SyncError.closed }
        guard plain.count + 16 <= Self.maxFrame else { throw SyncError.protocolError }
        let sealed = try SyncCrypto.seal(plain, key: key, counter: counter)
        lock.withLock { sendCounter = counter + 1 }
        try await send(sealed)
    }

    private func read() async throws -> Data {
        let (key, counter) = lock.withLock { (receiveKey, receiveCounter) }
        guard let key, counter < UInt64.max else { throw SyncError.closed }
        let plain = try SyncCrypto.open(try await readFrame(max: Self.maxFrame), key: key, counter: counter)
        lock.withLock { receiveCounter = counter + 1 }
        return plain
    }

    // MARK: the other side

    /// Another device connected to this one. `choose` tells the key for it, or why there is none.
    static func accept(_ connection: NWConnection, me: String,
                       choose: @Sendable (Hello) async -> Result<Data, SyncError>) async throws -> (SyncConnection, Hello) {
        let conn = SyncConnection(connection: connection, queue: DispatchQueue(label: "com.atlanyuey.ayime.sync"))
        do {
            try await conn.start(timeout: 5)
            conn.setDeadline(5)
            defer { conn.clearDeadline() }
            let hello = try JSONDecoder().decode(Hello.self, from: try await conn.readFrame(max: 4096))
            guard hello.v == 1, hello.op == "hello", Member.isValidID(hello.id),
                  let clientNonce = Data(base64Encoded: hello.nonce), clientNonce.count == 16 else { throw SyncError.protocolError }
            let key: Data
            switch await choose(hello) {
            case .success(let value): key = value
            case .failure(let error):
                if case .rejected(let code) = error {   // earlier versions know no other word than "unpaired"
                    try await conn.send(try JSONEncoder().encode(code == "removed" ? HelloReply(error: "unpaired", removed: true) : HelloReply(error: code)))
                }
                throw error
            }
            let nonce = SyncCrypto.random(16)
            try await conn.send(try JSONEncoder().encode(HelloReply(v: 1, id: me, nonce: nonce.base64EncodedString())))
            let keys = SyncCrypto.sessionKeys(deviceKey: key, clientNonce: clientNonce, serverNonce: nonce)
            conn.lock.withLock { (conn.sendKey, conn.receiveKey) = (keys.receive, keys.send) }
            return (conn, hello)
        } catch {
            conn.close()
            throw error
        }
    }

    func nextRequest(timeout: TimeInterval = 120) async throws -> SyncRequest {
        setDeadline(timeout)
        defer { clearDeadline() }
        return try JSONDecoder().decode(SyncRequest.self, from: await read())
    }

    func answer(_ response: SyncResponse) async throws {
        setDeadline(60)
        defer { clearDeadline() }
        try await write(JSONEncoder().encode(response))
    }

    // MARK: handshake

    struct Hello: Codable, Sendable {
        var v = 1
        var op = "hello"
        var id: String
        var nonce: String
        var pair: Bool
        var m: Int?
        var member: Member?
        var intro: Ticket?
    }

    private struct HelloReply: Codable {
        var v: Int?
        var id: String?
        var nonce: String?
        var error: String?
        var removed: Bool?
    }

    private func handshake(_ link: Link, timeout: TimeInterval) async throws {
        setDeadline(timeout)
        defer { clearDeadline() }
        let clientNonce = SyncCrypto.random(16)
        let hello = Hello(id: link.me, nonce: clientNonce.base64EncodedString(), pair: link.pairing, m: link.isMemberKey ? 1 : nil,
                          member: link.ticket == nil ? nil : link.member, intro: link.ticket)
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
        if let code = reply.error { throw SyncError.rejected(reply.removed == true ? "removed" : code) }
        guard reply.v == 1, reply.id == link.peer, let text = reply.nonce,
              let serverNonce = Data(base64Encoded: text), serverNonce.count == 16 else { throw SyncError.protocolError }
        let keys = SyncCrypto.sessionKeys(deviceKey: link.key, clientNonce: clientNonce, serverNonce: serverNonce)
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
