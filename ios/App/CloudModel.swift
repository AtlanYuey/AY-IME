import AuthenticationServices
import CryptoKit
import SwiftUI

/// Connects the cloud storages and shows how they are doing. The words are synced by the keyboard,
/// because it has the dictionary open; everything else by the app as well.
@MainActor
@Observable
final class CloudModel {
    private(set) var data = CloudStore.load()
    private(set) var memories: [String: CloudMemory] = [:]
    /// The kind of storage that is being connected.
    private(set) var working: String?
    private(set) var problem: String?
    /// There are words in it already; the user has to enter their password.
    private(set) var pending: CloudAccount?
    /// Counts what was connected.
    private(set) var connected = 0
    /// The other devices take the accounts over.
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var carrying: Task<Void, Never>?
    @ObservationIgnored private var telling: Task<Void, Never>?
    @ObservationIgnored private var tellAgain = false

    init() { reload() }

    var accounts: [CloudAccount] { data.live }

    /// Of now, not of an earlier password or an earlier life of this device.
    func memory(_ account: CloudAccount) -> CloudMemory {
        guard let memory = memories[account.slot], memory.account == data.id + account.place else { return CloudMemory() }
        return memory
    }

    func reload() {
        let data = CloudStore.load()
        CloudNotes.tidy(data)
        let memories = Dictionary(data.live.map { ($0.slot, CloudNotes($0).load()) }) { a, _ in a }
        if data != self.data { self.data = data }
        if memories != self.memories { self.memories = memories }
    }

    /// Settings, services, storages and devices, without waiting for the keyboard.
    func syncConfig() {
        guard !data.active.isEmpty else { return }
        guard telling == nil else {
            tellAgain = true
            return
        }
        telling = Task {
            repeat {
                tellAgain = false
                await Task.detached { await CloudConfigRound.all() }.value
            } while tellAgain
            telling = nil
        }
    }

    // MARK: connecting

    func connect(_ account: CloudAccount, password: String = "") async -> Bool {
        await run(account.kind) {
            if try await CloudSetup.connect(account, typed: password) == .needsPassword {
                self.pending = account
                return false
            }
            return true
        }
    }

    func signInToGoogle(_ session: WebAuthenticationSession) async -> Bool {
        await run("gdrive") {
            let verifier = Self.random(), state = Self.random()
            let challenge = Self.base64(Data(SHA256.hash(data: Data(verifier.utf8))))
            var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            url.queryItems = [("client_id", GoogleDrive.client), ("redirect_uri", GoogleDrive.scheme + ":/oauth"), ("response_type", "code"),
                              ("scope", GoogleDrive.scope), ("code_challenge", challenge), ("code_challenge_method", "S256"), ("state", state)]
                .map { URLQueryItem(name: $0.0, value: $0.1) }
            let answer: URL
            do {
                answer = try await session.authenticate(using: url.url!, callbackURLScheme: GoogleDrive.scheme)
            } catch ASWebAuthenticationSessionError.canceledLogin {
                return false
            } catch { throw CloudProblem("listen") }
            let items = URLComponents(url: answer, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func item(_ name: String) -> String? { items.first { $0.name == name }?.value }
            guard item("state") == state, let code = item("code") else { throw CloudProblem(item("error") == "access_denied" ? "denied" : "auth") }
            let account = try await GoogleDrive.signedIn(code: code, verifier: verifier)
            if try await CloudSetup.connect(account) == .needsPassword {
                self.pending = account
                return false
            }
            return true
        }
    }

    func enter(password: String) async -> Bool {
        guard let pending else { return false }
        return await connect(pending, password: password)
    }

    func startAgain() async -> Bool {
        guard let pending else { return false }
        return await run(pending.kind) {
            try await CloudSetup.startAgain(pending)
            return true
        }
    }

    func forgetPending() { (pending, problem) = (nil, nil) }
    func forgetProblem() { problem = nil }

    func disconnect(_ slot: String) {
        let rest = CloudSetup.disconnect(slot)
        reload()
        onChange?()
        syncConfig()
        if let rest { Task.detached { await rest() } }
    }

    func setOn(_ on: Bool, _ slot: String) {
        CloudStore.update { if on { $0.off.remove(slot) } else { $0.off.insert(slot) } }
        reload()
        if on { syncConfig() }
    }

    private func run(_ kind: String, _ work: () async throws -> Bool) async -> Bool {
        guard working == nil else { return false }
        (working, problem) = (kind, nil)
        defer { working = nil }
        do {
            guard try await work() else { return false }
            pending = nil
            connected += 1
            reload()
            onChange?()
            syncConfig()
            carry()
            return true
        } catch {
            guard !(error is CancellationError) else { return false }
            problem = CloudProblem.code(of: error)
            return false
        }
    }

    private static func random() -> String { base64(Data((0..<32).map { _ in UInt8.random(in: 0...255) })) }
    private static func base64(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    // MARK: iCloud for the keyboard

    /// If iOS does not let the keyboard into iCloud, the files go through the app.
    func carry() {
        guard carrying == nil, data.active.contains(where: { $0.kind == "icloud" }) else { return }
        carrying = Task {
            await Task.detached { try? await ICloudMirror.sync() }.value
            carrying = nil
        }
    }

    // MARK: texts

    /// What tells two storages of the same kind apart.
    static func detail(_ account: CloudAccount) -> String? {
        switch account.kind {
        case "webdav": "\(AiURL.host(account.url) ?? account.url) · \(account.user)"
        case "gdrive": account.email.isEmpty ? nil : account.email
        default: nil
        }
    }

    static func name(_ kind: String) -> String {
        switch kind {
        case "icloud": "iCloud 云盘"
        case "gdrive": "Google Drive"
        case "webdav": "WebDAV"
        default: "网盘"
        }
    }

    static func symbol(_ kind: String) -> String {
        switch kind {
        case "icloud": "icloud.fill"
        case "gdrive": "externaldrive.fill.badge.icloud"
        default: "externaldrive.connected.to.line.below.fill"
        }
    }

    static func text(of problem: String) -> String {
        switch problem {
        case "auth": "账号或密码不对，或者登录已失效"
        case "denied": "没有完成授权"
        case "scope": "登录时没有勾选「查看、修改、创建和删除您用于此应用的 Google 云端硬盘文件」，请重新登录并勾选"
        case "forbidden": "网盘拒绝了访问"
        case "offline": "连不上网盘，请检查网络或代理"
        case "timeout": "网盘没有回应"
        case "tls": "网盘的安全证书有问题，没有连接"
        case "insecure": "请使用 https 地址（只有家里的设备可以用 http）"
        case "url": "这不是一个有效的地址"
        case "path": "找不到这个位置，请检查地址"
        case "quota": "网盘空间满了"
        case "busy": "网盘暂时忙，稍后会再试"
        case "api": "Google 那边还没有启用 Drive 接口"
        case "icloud": "用不了 iCloud 云盘。请在系统设置里登录 iCloud，并打开「iCloud 云盘」和其中的「月影输入法」"
        case "damaged": "有一个文件还没传完，稍后会再试"
        case "engine": "输入法引擎正忙，稍后会再试"
        case "disk": "这台设备的存储写不进去"
        case "listen": "打不开登录页面"
        case "password": "同步密码不对，网盘里的内容是用另一个密码加密的"
        case "password-typo": "同步密码抄错了，请再核对一遍"
        default: "网盘给出了看不懂的回答"
        }
    }
}
