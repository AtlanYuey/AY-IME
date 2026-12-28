#include "Crypto.h"

#include <windows.h>
#include <bcrypt.h>
#include <dpapi.h>

#include <cstring>

namespace ayime::crypto {
namespace {

constexpr NTSTATUS kSuccess = 0;

// Algorithm providers are opened once and shared; they are safe to use from several threads.
struct Providers {
    BCRYPT_ALG_HANDLE hmac = nullptr;
    BCRYPT_ALG_HANDLE aes = nullptr;

    Providers() {
        if (BCryptOpenAlgorithmProvider(&hmac, BCRYPT_SHA256_ALGORITHM, nullptr, BCRYPT_ALG_HANDLE_HMAC_FLAG) != kSuccess)
            hmac = nullptr;
        if (BCryptOpenAlgorithmProvider(&aes, BCRYPT_AES_ALGORITHM, nullptr, 0) == kSuccess) {
            if (BCryptSetProperty(aes, BCRYPT_CHAINING_MODE, reinterpret_cast<PUCHAR>(const_cast<wchar_t*>(BCRYPT_CHAIN_MODE_GCM)),
                                  sizeof(BCRYPT_CHAIN_MODE_GCM), 0) != kSuccess) {
                BCryptCloseAlgorithmProvider(aes, 0);
                aes = nullptr;
            }
        } else {
            aes = nullptr;
        }
    }
};

const Providers& Algorithms() {
    static const Providers p;
    return p;
}

// AES-GCM in either direction. `in` holds plaintext (encrypt) or ciphertext without tag (decrypt).
bool Gcm(bool encrypt, const Bytes& key, const uint8_t (&nonce)[kNonceSize], const uint8_t* in, size_t size,
         uint8_t* tag, Bytes& out) {
    if (key.size() != kKeySize || !Algorithms().aes || size > 0x7fffffff) return false;
    BCRYPT_KEY_HANDLE handle = nullptr;
    if (BCryptGenerateSymmetricKey(Algorithms().aes, &handle, nullptr, 0, const_cast<PUCHAR>(key.data()),
                                   ULONG(key.size()), 0) != kSuccess)
        return false;

    uint8_t nonceCopy[kNonceSize];
    std::memcpy(nonceCopy, nonce, kNonceSize);
    BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO info;
    BCRYPT_INIT_AUTH_MODE_INFO(info);
    info.pbNonce = nonceCopy;
    info.cbNonce = kNonceSize;
    info.pbTag = tag;
    info.cbTag = kTagSize;

    out.assign(size, 0);
    uint8_t empty = 0;
    PUCHAR input = size ? const_cast<PUCHAR>(in) : &empty;
    PUCHAR output = size ? out.data() : &empty;
    ULONG done = 0;
    NTSTATUS status = encrypt
        ? BCryptEncrypt(handle, input, ULONG(size), &info, nullptr, 0, output, ULONG(size), &done, 0)
        : BCryptDecrypt(handle, input, ULONG(size), &info, nullptr, 0, output, ULONG(size), &done, 0);
    BCryptDestroyKey(handle);
    if (status != kSuccess || done != size) {
        SecureZeroMemory(out.data(), out.size());
        out.clear();
        return false;
    }
    return true;
}

constexpr char kAlphabet[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
constexpr char kUrlAlphabet[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

int DecodeChar(char c) {
    if (c >= 'A' && c <= 'Z') return c - 'A';
    if (c >= 'a' && c <= 'z') return c - 'a' + 26;
    if (c >= '0' && c <= '9') return c - '0' + 52;
    if (c == '+' || c == '-') return 62;
    if (c == '/' || c == '_') return 63;
    return -1;
}

}  // namespace

Bytes Random(size_t n) {
    Bytes b(n);
    if (n && BCryptGenRandom(nullptr, b.data(), ULONG(n), BCRYPT_USE_SYSTEM_PREFERRED_RNG) != kSuccess) {
        // Never continue with predictable bytes.
        RaiseFailFastException(nullptr, nullptr, 0);
    }
    return b;
}

Bytes Sha256(const uint8_t* data, size_t size) {
    BCRYPT_ALG_HANDLE algorithm = nullptr;
    if (BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, nullptr, 0) != kSuccess) return {};
    Bytes digest(32);
    BCRYPT_HASH_HANDLE hash = nullptr;
    bool ok = BCryptCreateHash(algorithm, &hash, nullptr, 0, nullptr, 0, 0) == kSuccess;
    ok = ok && (size == 0 || BCryptHashData(hash, const_cast<PUCHAR>(data), ULONG(size), 0) == kSuccess) &&
         BCryptFinishHash(hash, digest.data(), ULONG(digest.size()), 0) == kSuccess;
    if (hash) BCryptDestroyHash(hash);
    BCryptCloseAlgorithmProvider(algorithm, 0);
    return ok ? digest : Bytes();
}

bool VerifyRs256(const Bytes& modulus, const Bytes& exponent, std::string_view message, const Bytes& signature) {
    Bytes n = modulus;
    while (!n.empty() && n[0] == 0) n.erase(n.begin());
    if (n.size() < 256 || n.size() > 1024 || exponent.empty() || exponent.size() > 8) return false;
    Bytes digest = Sha256(message);
    if (digest.empty()) return false;
    BCRYPT_RSAKEY_BLOB header{};
    header.Magic = BCRYPT_RSAPUBLIC_MAGIC;
    header.BitLength = ULONG(n.size() * 8);
    header.cbPublicExp = ULONG(exponent.size());
    header.cbModulus = ULONG(n.size());
    Bytes blob(sizeof(header));
    std::memcpy(blob.data(), &header, sizeof(header));
    blob.insert(blob.end(), exponent.begin(), exponent.end());
    blob.insert(blob.end(), n.begin(), n.end());

    BCRYPT_ALG_HANDLE algorithm = nullptr;
    if (BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_RSA_ALGORITHM, nullptr, 0) != kSuccess) return false;
    BCRYPT_KEY_HANDLE key = nullptr;
    bool ok = BCryptImportKeyPair(algorithm, nullptr, BCRYPT_RSAPUBLIC_BLOB, &key, blob.data(), ULONG(blob.size()), 0) == kSuccess;
    if (ok) {
        BCRYPT_PKCS1_PADDING_INFO padding{BCRYPT_SHA256_ALGORITHM};
        ok = BCryptVerifySignature(key, &padding, digest.data(), ULONG(digest.size()), const_cast<PUCHAR>(signature.data()),
                                   ULONG(signature.size()), BCRYPT_PAD_PKCS1) == kSuccess;
        BCryptDestroyKey(key);
    }
    BCryptCloseAlgorithmProvider(algorithm, 0);
    return ok;
}

Bytes HmacSha256(const Bytes& key, const uint8_t* data, size_t size) {
    Bytes mac(32);
    BCRYPT_HASH_HANDLE hash = nullptr;
    uint8_t empty = 0;
    if (!Algorithms().hmac ||
        BCryptCreateHash(Algorithms().hmac, &hash, nullptr, 0, key.empty() ? &empty : const_cast<PUCHAR>(key.data()),
                         ULONG(key.size()), 0) != kSuccess)
        return {};
    bool ok = (size == 0 || BCryptHashData(hash, const_cast<PUCHAR>(data), ULONG(size), 0) == kSuccess) &&
              BCryptFinishHash(hash, mac.data(), ULONG(mac.size()), 0) == kSuccess;
    BCryptDestroyHash(hash);
    return ok ? mac : Bytes();
}

Bytes Hkdf(const Bytes& ikm, const Bytes& salt, std::string_view info, size_t length) {
    // Extract
    Bytes prk = HmacSha256(salt.empty() ? Bytes(32, 0) : salt, ikm.data(), ikm.size());
    if (prk.empty() || length > 255 * 32) {
        if (!prk.empty()) SecureZeroMemory(prk.data(), prk.size());
        return {};
    }
    // Expand
    Bytes okm, t;
    uint8_t counter = 1;
    while (okm.size() < length) {
        Bytes block = t;
        block.insert(block.end(), info.begin(), info.end());
        block.push_back(counter++);
        Bytes next = HmacSha256(prk, block.data(), block.size());
        if (!block.empty()) SecureZeroMemory(block.data(), block.size());
        if (!t.empty()) SecureZeroMemory(t.data(), t.size());
        t = std::move(next);
        if (t.empty()) {
            SecureZeroMemory(prk.data(), prk.size());
            if (!okm.empty()) SecureZeroMemory(okm.data(), okm.size());
            return {};
        }
        okm.insert(okm.end(), t.begin(), t.end());
    }
    SecureZeroMemory(prk.data(), prk.size());
    if (!t.empty()) SecureZeroMemory(t.data(), t.size());
    okm.resize(length);
    return okm;
}

bool Seal(const Bytes& key, const uint8_t (&nonce)[kNonceSize], const uint8_t* plain, size_t size, Bytes& out) {
    uint8_t tag[kTagSize];
    if (!Gcm(true, key, nonce, plain, size, tag, out)) return false;
    out.insert(out.end(), tag, tag + kTagSize);
    return true;
}

bool Open(const Bytes& key, const uint8_t (&nonce)[kNonceSize], const uint8_t* sealed, size_t size, Bytes& out) {
    if (size < kTagSize) return false;
    uint8_t tag[kTagSize];
    std::memcpy(tag, sealed + size - kTagSize, kTagSize);
    return Gcm(false, key, nonce, sealed, size - kTagSize, tag, out);
}

namespace {
constexpr size_t kCoordinate = 32;

struct Ecdh {
    BCRYPT_ALG_HANDLE algorithm = nullptr;
    Ecdh() {
        if (BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_ECDH_P256_ALGORITHM, nullptr, 0) != kSuccess) algorithm = nullptr;
    }
    ~Ecdh() {
        if (algorithm) BCryptCloseAlgorithmProvider(algorithm, 0);
    }
};
}  // namespace

Bytes NewPrivateKey() {
    Ecdh ecdh;
    BCRYPT_KEY_HANDLE key = nullptr;
    if (!ecdh.algorithm || BCryptGenerateKeyPair(ecdh.algorithm, &key, 256, 0) != kSuccess) return {};
    Bytes blob(sizeof(BCRYPT_ECCKEY_BLOB) + 3 * kCoordinate);
    ULONG size = 0;
    const bool ok = BCryptFinalizeKeyPair(key, 0) == kSuccess &&
                    BCryptExportKey(key, nullptr, BCRYPT_ECCPRIVATE_BLOB, blob.data(), ULONG(blob.size()), &size, 0) == kSuccess &&
                    size == blob.size();
    BCryptDestroyKey(key);
    if (!ok) blob.clear();
    return blob;
}

Bytes PublicKey(const Bytes& privateKey) {
    if (privateKey.size() != sizeof(BCRYPT_ECCKEY_BLOB) + 3 * kCoordinate) return {};
    Bytes point{0x04};
    point.insert(point.end(), privateKey.begin() + sizeof(BCRYPT_ECCKEY_BLOB),
                 privateKey.begin() + sizeof(BCRYPT_ECCKEY_BLOB) + 2 * kCoordinate);
    return point;
}

Bytes Agree(const Bytes& privateKey, const Bytes& theirs) {
    if (theirs.size() != kPointSize || theirs[0] != 0x04 || PublicKey(privateKey).empty()) return {};
    BCRYPT_ECCKEY_BLOB header{BCRYPT_ECDH_PUBLIC_P256_MAGIC, ULONG(kCoordinate)};
    Bytes blob(sizeof(header));
    std::memcpy(blob.data(), &header, sizeof(header));
    blob.insert(blob.end(), theirs.begin() + 1, theirs.end());

    Ecdh ecdh;
    if (!ecdh.algorithm) return {};
    BCRYPT_KEY_HANDLE mine = nullptr, other = nullptr;
    BCRYPT_SECRET_HANDLE secret = nullptr;
    Bytes out(32);
    ULONG size = 0;
    BCryptBuffer hash{ULONG(sizeof(BCRYPT_SHA256_ALGORITHM)), KDF_HASH_ALGORITHM, const_cast<wchar_t*>(BCRYPT_SHA256_ALGORITHM)};
    BCryptBufferDesc parameters{BCRYPTBUFFER_VERSION, 1, &hash};
    // Importing checks that the point is on the curve.
    const bool ok = BCryptImportKeyPair(ecdh.algorithm, nullptr, BCRYPT_ECCPRIVATE_BLOB, &mine,
                                        const_cast<PUCHAR>(privateKey.data()), ULONG(privateKey.size()), 0) == kSuccess &&
                    BCryptImportKeyPair(ecdh.algorithm, nullptr, BCRYPT_ECCPUBLIC_BLOB, &other, blob.data(), ULONG(blob.size()),
                                        0) == kSuccess &&
                    BCryptSecretAgreement(mine, other, &secret, 0) == kSuccess &&
                    BCryptDeriveKey(secret, BCRYPT_KDF_HASH, &parameters, out.data(), ULONG(out.size()), &size, 0) == kSuccess &&
                    size == out.size();
    if (secret) BCryptDestroySecret(secret);
    if (other) BCryptDestroyKey(other);
    if (mine) BCryptDestroyKey(mine);
    if (!ok) out.clear();
    return out;
}

std::string Base64(const uint8_t* data, size_t size, bool url) {
    const char* alphabet = url ? kUrlAlphabet : kAlphabet;
    std::string out;
    out.reserve((size + 2) / 3 * 4);
    size_t i = 0;
    for (; i + 2 < size; i += 3) {
        const uint32_t v = (uint32_t(data[i]) << 16) | (uint32_t(data[i + 1]) << 8) | data[i + 2];
        out += alphabet[(v >> 18) & 63];
        out += alphabet[(v >> 12) & 63];
        out += alphabet[(v >> 6) & 63];
        out += alphabet[v & 63];
    }
    if (i < size) {
        uint32_t v = uint32_t(data[i]) << 16;
        if (i + 1 < size) v |= uint32_t(data[i + 1]) << 8;
        out += alphabet[(v >> 18) & 63];
        out += alphabet[(v >> 12) & 63];
        if (i + 1 < size) out += alphabet[(v >> 6) & 63];
        else if (!url) out += '=';
        if (!url) out += '=';
    }
    return out;
}

bool FromBase64(std::string_view text, Bytes& out) {
    out.clear();
    if (text.empty()) return true;
    out.reserve(text.size() / 4 * 3 + 3);
    uint32_t buffer = 0;
    int bits = 0;
    size_t dataChars = 0;
    size_t padding = 0;
    for (char c : text) {
        if (c == '=') {
            ++padding;
            continue;
        }
        if (padding) return false;   // data after padding
        const int v = DecodeChar(c);
        if (v < 0) return false;
        ++dataChars;
        buffer = (buffer << 6) | uint32_t(v);
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            out.push_back(uint8_t((buffer >> bits) & 0xff));
        }
    }
    const size_t rem = dataChars % 4;
    if (rem == 1) return false;
    if (padding > 0 && (dataChars + padding) % 4 != 0) return false;
    if (padding > 2) return false;
    if (bits > 0 && (buffer & ((1u << bits) - 1u)) != 0) return false;  // non-zero trailing pad bits
    return true;
}

std::string Hex(const Bytes& b) {
    static const char digits[] = "0123456789abcdef";
    std::string s;
    s.reserve(b.size() * 2);
    for (uint8_t v : b) {
        s += digits[v >> 4];
        s += digits[v & 15];
    }
    return s;
}

Bytes BytesOf(std::string_view s) { return Bytes(s.begin(), s.end()); }

namespace {
// Extra entropy so other programs running as the same user cannot simply call
// CryptUnprotectData on our file without knowing it.
DATA_BLOB Entropy() {
    static const char kEntropy[] = "AY-IME sync device keys";
    return DATA_BLOB{DWORD(sizeof(kEntropy) - 1), reinterpret_cast<BYTE*>(const_cast<char*>(kEntropy))};
}
}  // namespace

bool Protect(const Bytes& plain, Bytes& out) {
    DATA_BLOB in{DWORD(plain.size()), const_cast<BYTE*>(plain.data())};
    DATA_BLOB entropy = Entropy();
    DATA_BLOB result{};
    if (!CryptProtectData(&in, L"AY-IME", &entropy, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &result)) return false;
    out.assign(result.pbData, result.pbData + result.cbData);
    LocalFree(result.pbData);
    return true;
}

bool Unprotect(const Bytes& blob, Bytes& out) {
    DATA_BLOB in{DWORD(blob.size()), const_cast<BYTE*>(blob.data())};
    DATA_BLOB entropy = Entropy();
    DATA_BLOB result{};
    if (!CryptUnprotectData(&in, nullptr, &entropy, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &result)) return false;
    out.assign(result.pbData, result.pbData + result.cbData);
    SecureZeroMemory(result.pbData, result.cbData);
    LocalFree(result.pbData);
    return true;
}

bool Equal(const Bytes& a, const Bytes& b) {
    if (a.size() != b.size()) return false;
    volatile uint8_t diff = 0;
    for (size_t i = 0; i < a.size(); ++i) diff = uint8_t(diff | uint8_t(a[i] ^ b[i]));
    return diff == 0;
}

}  // namespace ayime::crypto
