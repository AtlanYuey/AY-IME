// Pipe name shared by the text service and the server: one pipe per user.
#pragma once

#include <windows.h>
#include <sddl.h>

#include <string>
#include <vector>

#include "Protocol.h"

namespace ayime {

inline std::wstring CurrentUserSid() {
    HANDLE token = nullptr;
    std::wstring result;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return result;
    DWORD size = 0;
    GetTokenInformation(token, TokenUser, nullptr, 0, &size);
    std::vector<BYTE> buffer(size);
    if (size && GetTokenInformation(token, TokenUser, buffer.data(), size, &size)) {
        auto user = reinterpret_cast<TOKEN_USER*>(buffer.data());
        LPWSTR text = nullptr;
        if (ConvertSidToStringSidW(user->User.Sid, &text)) {
            result = text;
            LocalFree(text);
        }
    }
    CloseHandle(token);
    return result;
}

inline std::wstring PipeName() { return std::wstring(proto::kPipePrefix) + CurrentUserSid(); }
inline std::wstring ControlPipeName() { return PipeName() + proto::kControlSuffix; }

}  // namespace ayime
