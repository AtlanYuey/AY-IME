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
