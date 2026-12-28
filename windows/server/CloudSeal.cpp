#include "CloudSeal.h"

#include <cstring>

namespace ayime::cloud {

namespace {
constexpr std::string_view kMagic = "AYW1";
constexpr size_t kCheck = 4, kNonce = crypto::kNonceSize;

crypto::Bytes Key(const std::string& password, std::string_view what, size_t length) {
    return crypto::Hkdf(crypto::BytesOf(password), crypto::BytesOf("AY-IME cloud v1"), what, length);
}
}  // namespace

std::string SealFile(const std::string& password, const std::string& name, std::string_view payload, const crypto::Bytes& nonce) {
    uint8_t n[kNonce];
    crypto::Bytes sealed;
    if (nonce.size() != kNonce) return {};
    std::memcpy(n, nonce.data(), kNonce);
    if (!crypto::Seal(Key(password, name, crypto::kKeySize), n, reinterpret_cast<const uint8_t*>(payload.data()), payload.size(), sealed)) return {};
    const crypto::Bytes check = Key(password, "check", kCheck);
    std::string out(kMagic);
    out.append(check.begin(), check.end()).append(nonce.begin(), nonce.end()).append(sealed.begin(), sealed.end());
    return out;
}

Opened OpenFile(const std::string& password, const std::string& name, std::string_view file, std::string& payload) {
    if (file.size() < kMagic.size() + kCheck + kNonce || file.substr(0, kMagic.size()) != kMagic) return Opened::Damaged;
    file.remove_prefix(kMagic.size());
    const crypto::Bytes check = Key(password, "check", kCheck);
    if (check.size() != kCheck || std::memcmp(file.data(), check.data(), kCheck) != 0) return Opened::OtherPassword;
    file.remove_prefix(kCheck);
    uint8_t n[kNonce];
    std::memcpy(n, file.data(), kNonce);
    file.remove_prefix(kNonce);
    crypto::Bytes plain;
    if (!crypto::Open(Key(password, name, crypto::kKeySize), n, reinterpret_cast<const uint8_t*>(file.data()), file.size(), plain)) return Opened::Damaged;
    payload.assign(plain.begin(), plain.end());
    return Opened::Yes;
}

}  // namespace ayime::cloud
