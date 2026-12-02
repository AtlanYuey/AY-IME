#pragma once

#include <windows.h>

#include <string>
#include <string_view>

namespace ayime {

inline std::wstring Utf8ToWide(std::string_view s) {
    if (s.empty()) return {};
    int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), int(s.size()), nullptr, 0);
    std::wstring out(size_t(n), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.data(), int(s.size()), out.data(), n);
    return out;
}

inline std::string WideToUtf8(std::wstring_view s) {
    if (s.empty()) return {};
    int n = WideCharToMultiByte(CP_UTF8, 0, s.data(), int(s.size()), nullptr, 0, nullptr, nullptr);
    std::string out(size_t(n), '\0');
    WideCharToMultiByte(CP_UTF8, 0, s.data(), int(s.size()), out.data(), n, nullptr, nullptr);
    return out;
}

// Converts a UTF-8 byte offset inside `s` to a UTF-16 offset.
inline size_t Utf8OffsetToWide(std::string_view s, size_t byteOffset) {
    if (byteOffset > s.size()) byteOffset = s.size();
    return Utf8ToWide(s.substr(0, byteOffset)).size();
}

}  // namespace ayime
