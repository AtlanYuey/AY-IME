// The encryption of a file in the cloud: "AYW1", 4 bytes that tell whether the password is the
// right one, 12 random bytes, then AES-256-GCM. docs/CLOUD.md
#pragma once

#include <string>
#include <string_view>

#include "Crypto.h"

namespace ayime::cloud {

enum class Opened { Yes, OtherPassword, Damaged };

std::string SealFile(const std::string& password, const std::string& name, std::string_view payload,
                     const crypto::Bytes& nonce = crypto::Random(12));
Opened OpenFile(const std::string& password, const std::string& name, std::string_view file, std::string& payload);

}  // namespace ayime::cloud
