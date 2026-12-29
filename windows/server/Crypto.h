// Cryptography for LAN sync (docs/SYNC.md), on top of Windows CNG and DPAPI.
#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <string_view>
#include <vector>

namespace ayime::crypto {

using Bytes = std::vector<uint8_t>;

constexpr size_t kKeySize = 32;
constexpr size_t kNonceSize = 12;
constexpr size_t kTagSize = 16;

// Cryptographically secure random bytes.
Bytes Random(size_t n);

Bytes Sha256(const uint8_t* data, size_t size);
inline Bytes Sha256(std::string_view s) { return Sha256(reinterpret_cast<const uint8_t*>(s.data()), s.size()); }
// RSASSA-PKCS1-v1_5 with SHA-256 (the RS256 of JSON web tokens). Modulus and exponent big-endian.
bool VerifyRs256(const Bytes& modulus, const Bytes& exponent, std::string_view message, const Bytes& signature);

Bytes HmacSha256(const Bytes& key, const uint8_t* data, size_t size);
inline Bytes HmacSha256(const Bytes& key, std::string_view s) { return HmacSha256(key, reinterpret_cast<const uint8_t*>(s.data()), s.size()); }
// RFC 5869 HKDF with SHA-256.
Bytes Hkdf(const Bytes& ikm, const Bytes& salt, std::string_view info, size_t length);

// AES-256-GCM. Seal appends the 16-byte tag; Open returns false when the tag does not verify.
bool Seal(const Bytes& key, const uint8_t (&nonce)[kNonceSize], const uint8_t* plain, size_t size, Bytes& out);
bool Open(const Bytes& key, const uint8_t (&nonce)[kNonceSize], const uint8_t* sealed, size_t size, Bytes& out);

// The P-256 key pair of this device. The public key is 04‖X‖Y (65 bytes); the private one is
// the CNG blob BCRYPT_ECCPRIVATE_BLOB, which also contains the public one.
constexpr size_t kPointSize = 65;
Bytes NewPrivateKey();
Bytes PublicKey(const Bytes& privateKey);
// SHA-256 of the ECDH secret (big-endian X) with another device; empty when its key is no good.
Bytes Agree(const Bytes& privateKey, const Bytes& theirs);

std::string Base64(const uint8_t* data, size_t size, bool url = false);
inline std::string Base64(const Bytes& b, bool url = false) { return Base64(b.data(), b.size(), url); }
// Accepts the standard and URL-safe alphabets, with or without padding.
bool FromBase64(std::string_view text, Bytes& out);

std::string Hex(const Bytes& b);
Bytes BytesOf(std::string_view s);

// DPAPI, bound to the current Windows user.
bool Protect(const Bytes& plain, Bytes& out);
bool Unprotect(const Bytes& blob, Bytes& out);

// Constant-time comparison.
bool Equal(const Bytes& a, const Bytes& b);

}  // namespace ayime::crypto
