#pragma once

#include <windows.h>

#include <climits>
#include <string>
#include <string_view>

namespace ayime {

inline std::wstring Utf8ToWide(std::string_view s) {
    if (s.empty() || s.size() > size_t(INT_MAX)) return {};
    int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), int(s.size()), nullptr, 0);
    if (n <= 0) return {};
    std::wstring out(size_t(n), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.data(), int(s.size()), out.data(), n);
    return out;
}

inline std::string WideToUtf8(std::wstring_view s) {
    if (s.empty() || s.size() > size_t(INT_MAX)) return {};
    int n = WideCharToMultiByte(CP_UTF8, 0, s.data(), int(s.size()), nullptr, 0, nullptr, nullptr);
    if (n <= 0) return {};
    std::string out(size_t(n), '\0');
    WideCharToMultiByte(CP_UTF8, 0, s.data(), int(s.size()), out.data(), n, nullptr, nullptr);
    return out;
}

// Converts a UTF-8 byte offset inside `s` to a UTF-16 offset without allocating.
inline size_t Utf8OffsetToWide(std::string_view s, size_t byteOffset) {
    if (byteOffset > s.size()) byteOffset = s.size();
    if (byteOffset == 0 || byteOffset > size_t(INT_MAX)) return 0;
    int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), int(byteOffset), nullptr, 0);
    return n > 0 ? size_t(n) : 0;
}

}  // namespace ayime
