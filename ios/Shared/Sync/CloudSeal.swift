#if canImport(CryptoKit)
import CryptoKit
import Foundation

/// The encryption of a file in the cloud: "AYW1", 4 bytes that tell whether the password is the
/// right one, 12 random bytes, then AES-256-GCM. docs/CLOUD.md
enum CloudSeal {
    enum Opened: Equatable, Sendable { case opened(Data), otherPassword, damaged }

    private static let magic = Data("AYW1".utf8), salt = Data("AY-IME cloud v1".utf8)

    private static func key(_ password: String, _ what: String, _ length: Int) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(password.utf8)), salt: salt, info: Data(what.utf8), outputByteCount: length)
    }
    private static func check(_ password: String) -> Data { key(password, "check", 4).withUnsafeBytes { Data($0) } }

    static func seal(_ payload: Data, password: String, name: String, nonce: Data? = nil) -> Data? {
        guard let nonce = nonce.map({ try? AES.GCM.Nonce(data: $0) }) ?? AES.GCM.Nonce(),
              let box = try? AES.GCM.seal(payload, using: key(password, name, 32), nonce: nonce) else { return nil }
        return magic + check(password) + Data(nonce) + box.ciphertext + box.tag
    }

    static func open(_ file: Data, password: String, name: String) -> Opened {
        let file = Data(file)
        guard file.count >= 36, file.prefix(4) == magic else { return .damaged }
        guard file[4..<8] == check(password) else { return .otherPassword }
        guard let box = try? AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: file[8..<20]), ciphertext: file[20..<(file.count - 16)], tag: file.suffix(16)),
              let plain = try? AES.GCM.open(box, using: key(password, name, 32)) else { return .damaged }
        return .opened(plain)
    }
}
#endif
