#include "Grammar.h"

#include <windows.h>
#include <winhttp.h>

#include <chrono>
#include <cstdio>
#include <fstream>
#include <vector>

#include "Settings.h"

namespace ayime::grammar {
namespace fs = std::filesystem;

namespace {

constexpr wchar_t kUrl[] = L"https://github.com/amzxyz/RIME-LMDG/releases/download/LTS/wanxiang-lts-zh-hans.gram";
// Anything smaller is an error page or a truncated file, not the model.
constexpr uint64_t kMinSize = 16ull << 20;

std::string Escape(const std::string& s) {
    std::string out;
    for (char c : s) {
        if (c == '"' || c == '\\') out += '\\';
        if (static_cast<unsigned char>(c) >= 0x20) out += c;
    }
    return out;
}

std::wstring Header(HINTERNET request, DWORD query) {
    DWORD size = 0;
    WinHttpQueryHeaders(request, query, WINHTTP_HEADER_NAME_BY_INDEX, WINHTTP_NO_OUTPUT_BUFFER, &size,
                        WINHTTP_NO_HEADER_INDEX);
    if (GetLastError() != ERROR_INSUFFICIENT_BUFFER || !size) return {};
    std::wstring value(size / sizeof(wchar_t) + 1, L'\0');
    if (!WinHttpQueryHeaders(request, query, WINHTTP_HEADER_NAME_BY_INDEX, value.data(), &size,
                             WINHTTP_NO_HEADER_INDEX))
        return {};
    value.resize(size / sizeof(wchar_t));
    return value;
}

fs::path PartPath(const fs::path& userDir) {
    fs::path part = userDir / kFileName;
    part += L".part";
    return part;
}

}  // namespace

bool Installed(const fs::path& userDir) {
    std::error_code ec;
    const fs::path p = userDir / kFileName;
    return fs::is_regular_file(p, ec) && fs::file_size(p, ec) >= kMinSize && !ec;
}

void Remove(const fs::path& userDir) {
    std::error_code ec;
    fs::remove(userDir / kFileName, ec);
    fs::remove(PartPath(userDir), ec);
}

void WriteStatus(const std::string& state, uint64_t done, uint64_t total, const std::string& error) {
    char numbers[96];
    snprintf(numbers, sizeof(numbers), ",\"done\":%llu,\"total\":%llu", static_cast<unsigned long long>(done),
             static_cast<unsigned long long>(total));
    const std::string json =
        "{\"state\":\"" + Escape(state) + "\"" + numbers + ",\"error\":\"" + Escape(error) + "\"}";
    const fs::path dir = Settings::Directory();
    std::error_code ec;
    fs::create_directories(dir, ec);
    const fs::path tmp = dir / L"grammar.json.tmp";
    {
        std::ofstream f(tmp, std::ios::binary | std::ios::trunc);
        f << json;
    }
    MoveFileExW(tmp.c_str(), (dir / L"grammar.json").c_str(), MOVEFILE_REPLACE_EXISTING);
}

bool Download(const fs::path& userDir, const std::atomic<bool>& cancel, std::string& error) {
    const fs::path target = userDir / kFileName;
    const fs::path part = PartPath(userDir);
    std::error_code ec;
    fs::create_directories(userDir, ec);
    uint64_t have = 0;
    if (fs::is_regular_file(part, ec)) {
        have = fs::file_size(part, ec);
        if (ec) have = 0;
    }
    uint64_t total = 0;

    HINTERNET session = WinHttpOpen(L"AY-IME/0.1", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, WINHTTP_NO_PROXY_NAME,
                                    WINHTTP_NO_PROXY_BYPASS, 0);
    if (!session) {
        error = "WinHttpOpen " + std::to_string(GetLastError());
        return false;
    }
    WinHttpSetTimeouts(session, 15000, 15000, 30000, 60000);

    bool ok = false;
    std::wstring url = kUrl;
    for (int hop = 0; hop < 8 && !cancel; ++hop) {
        // GitHub answers with a redirect to signed object storage; follow it by hand so the
        // Range header goes along.
        URL_COMPONENTS uc{};
        uc.dwStructSize = sizeof(uc);
        wchar_t host[256]{}, path[4096]{}, extra[4096]{};
        uc.lpszHostName = host;
        uc.dwHostNameLength = ARRAYSIZE(host);
        uc.lpszUrlPath = path;
        uc.dwUrlPathLength = ARRAYSIZE(path);
        uc.lpszExtraInfo = extra;
        uc.dwExtraInfoLength = ARRAYSIZE(extra);
        if (!WinHttpCrackUrl(url.c_str(), 0, 0, &uc) || uc.nScheme != INTERNET_SCHEME_HTTPS) {
            error = "unexpected redirect";
            break;
        }
        const std::wstring object =
            std::wstring(path, uc.dwUrlPathLength) + std::wstring(extra, uc.dwExtraInfoLength);
        HINTERNET connect = WinHttpConnect(session, std::wstring(host, uc.dwHostNameLength).c_str(), uc.nPort, 0);
        HINTERNET request = connect ? WinHttpOpenRequest(connect, L"GET", object.c_str(), nullptr, WINHTTP_NO_REFERER,
                                                         WINHTTP_DEFAULT_ACCEPT_TYPES, WINHTTP_FLAG_SECURE)
                                    : nullptr;
        auto close = [&] {
            if (request) WinHttpCloseHandle(request);
            if (connect) WinHttpCloseHandle(connect);
            request = connect = nullptr;
        };
        if (!request) {
            error = "connect " + std::to_string(GetLastError());
            close();
            break;
        }
        DWORD policy = WINHTTP_OPTION_REDIRECT_POLICY_NEVER;
        WinHttpSetOption(request, WINHTTP_OPTION_REDIRECT_POLICY, &policy, sizeof(policy));
        const std::wstring range = have ? L"Range: bytes=" + std::to_wstring(have) + L"-\r\n" : std::wstring();
        if (!WinHttpSendRequest(request, range.empty() ? WINHTTP_NO_ADDITIONAL_HEADERS : range.c_str(),
                                range.empty() ? 0 : static_cast<DWORD>(-1L), WINHTTP_NO_REQUEST_DATA, 0, 0, 0) ||
            !WinHttpReceiveResponse(request, nullptr)) {
            error = "network " + std::to_string(GetLastError());
            close();
            break;
        }
        DWORD status = 0, size = sizeof(status);
        WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, WINHTTP_HEADER_NAME_BY_INDEX,
                            &status, &size, WINHTTP_NO_HEADER_INDEX);
        if (status >= 300 && status < 400) {
            url = Header(request, WINHTTP_QUERY_LOCATION);
            close();
            if (url.empty()) {
                error = "redirect without a location";
                break;
            }
            continue;
        }
        if (status == 416 && have) {
            // The partial file is not a prefix of what is published now: start over.
            close();
            fs::remove(part, ec);
            have = 0;
            url = kUrl;
            continue;
        }
        if (status == 206) {
            const std::wstring contentRange = Header(request, WINHTTP_QUERY_CONTENT_RANGE);   // bytes a-b/total
            const size_t slash = contentRange.rfind(L'/');
            if (slash != std::wstring::npos) total = _wcstoui64(contentRange.c_str() + slash + 1, nullptr, 10);
        } else if (status == 200) {
            have = 0;   // no range support: the whole file comes again
            total = _wcstoui64(Header(request, WINHTTP_QUERY_CONTENT_LENGTH).c_str(), nullptr, 10);
        } else {
            error = "HTTP " + std::to_string(status);
            close();
            break;
        }

        HANDLE file = CreateFileW(part.c_str(), GENERIC_WRITE, FILE_SHARE_READ, nullptr, OPEN_ALWAYS,
                                  FILE_ATTRIBUTE_NORMAL, nullptr);
        if (file == INVALID_HANDLE_VALUE) {
            error = "open " + std::to_string(GetLastError());
            close();
            break;
        }
        LARGE_INTEGER position{};
        position.QuadPart = static_cast<LONGLONG>(have);
        SetFilePointerEx(file, position, nullptr, FILE_BEGIN);
        SetEndOfFile(file);

        std::vector<char> buffer(256 * 1024);
        auto lastReport = std::chrono::steady_clock::now() - std::chrono::seconds(10);
        bool streamOk = true;
        while (!cancel) {
            DWORD read = 0;
            if (!WinHttpReadData(request, buffer.data(), static_cast<DWORD>(buffer.size()), &read)) {
                error = "interrupted " + std::to_string(GetLastError());
                streamOk = false;
                break;
            }
            if (!read) break;
            DWORD written = 0;
            if (!WriteFile(file, buffer.data(), read, &written, nullptr) || written != read) {
                error = "disk " + std::to_string(GetLastError());
                streamOk = false;
                break;
            }
            have += read;
            const auto now = std::chrono::steady_clock::now();
            if (now - lastReport >= std::chrono::seconds(1)) {
                WriteStatus("downloading", have, total);
                lastReport = now;
            }
        }
        CloseHandle(file);
        close();
        if (cancel || !streamOk) break;
        if (total && have != total) {
            error = "incomplete";
            break;
        }
        if (have < kMinSize) {
            error = "unexpected content";
            fs::remove(part, ec);
            break;
        }
        if (!MoveFileExW(part.c_str(), target.c_str(), MOVEFILE_REPLACE_EXISTING)) {
            error = "rename " + std::to_string(GetLastError());
            break;
        }
        ok = true;
        break;
    }
    WinHttpCloseHandle(session);
    if (!ok && !cancel) {
        if (error.empty()) error = "too many redirects";
        WriteStatus("failed", have, total, error);
    }
    return ok;
}

}  // namespace ayime::grammar
