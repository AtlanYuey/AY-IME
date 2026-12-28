#include "Http.h"

#include <windows.h>
#include <winhttp.h>

#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <mutex>
#include <set>

#include "../common/Utf.h"

#ifndef WINHTTP_OPTION_DECOMPRESSION
#define WINHTTP_OPTION_DECOMPRESSION 118
#define WINHTTP_DECOMPRESSION_FLAG_ALL 0x00000003
#endif

namespace ayime::http {
namespace {
constexpr size_t kMaxBody = 8u * 1024 * 1024;

// One session for the whole process: its connections stay open between requests, which
// saves the TLS handshake for every sentence after the first.
HINTERNET Session() {
    static HINTERNET session = [] {
        HINTERNET s = WinHttpOpen(L"AY-IME/0.1", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, WINHTTP_NO_PROXY_NAME,
                                  WINHTTP_NO_PROXY_BYPASS, 0);
        if (s) {
            DWORD all = WINHTTP_DECOMPRESSION_FLAG_ALL;
            WinHttpSetOption(s, WINHTTP_OPTION_DECOMPRESSION, &all, sizeof(all));
        }
        return s;
    }();
    return session;
}

std::string LastError() {
    switch (GetLastError()) {
        case ERROR_WINHTTP_TIMEOUT: return "timeout";
        case ERROR_WINHTTP_SECURE_FAILURE: return "tls";
        default: return "offline";
    }
}

struct Handle {
    HINTERNET h = nullptr;
    ~Handle() { if (h) WinHttpCloseHandle(h); }
    operator HINTERNET() const { return h; }
};
}  // namespace

bool Parse(const std::string& url, Url& out) {
    std::string rest;
    auto starts = [&](const char* scheme) {
        const size_t n = std::char_traits<char>::length(scheme);
        if (url.size() <= n) return false;
        for (size_t i = 0; i < n; ++i)
            if (std::tolower(static_cast<unsigned char>(url[i])) != scheme[i]) return false;
        rest = url.substr(n);
        return true;
    };
    if (starts("https://")) out.secure = true;
    else if (starts("http://")) out.secure = false;
    else return false;
    const size_t slash = rest.find_first_of("/?#");
    std::string authority = rest.substr(0, slash);
    out.path = slash == std::string::npos ? "/" : rest.substr(slash);
    if (out.path.find('#') != std::string::npos) return false;
    if (out.path[0] == '?') out.path.insert(0, "/");
    if (authority.empty() || authority.find('@') != std::string::npos) return false;
    out.port = out.secure ? 443 : 80;
    size_t colon = authority.rfind(':');
    if (authority[0] == '[') {
        const size_t close = authority.find(']');
        if (close == std::string::npos) return false;
        colon = close + 1 < authority.size() && authority[close + 1] == ':' ? close + 1 : std::string::npos;
    }
    if (colon != std::string::npos) {
        const std::string digits = authority.substr(colon + 1);
        if (digits.empty() || digits.size() > 5 || digits.find_first_not_of("0123456789") != std::string::npos) return false;
        const long port = std::strtol(digits.c_str(), nullptr, 10);
        if (port < 1 || port > 65535) return false;
        out.port = static_cast<unsigned short>(port);
        authority.resize(colon);
    }
    if (authority.empty()) return false;
    std::transform(authority.begin(), authority.end(), authority.begin(),
                   [](unsigned char c) { return char(std::tolower(c)); });
    for (const std::string& part : {authority, out.path})
        for (unsigned char c : part)
            if (c <= 0x20 || c == 0x7f) return false;
    out.host = authority;
    return true;
}

bool IsNearby(const std::string& host) {
    if (host == "localhost" || host == "[::1]") return true;
    auto ends = [&](const std::string& tail) {
        return host.size() > tail.size() && host.compare(host.size() - tail.size(), tail.size(), tail) == 0;
    };
    if (ends(".local") || ends(".localhost") || ends(".lan")) return true;
    if (host.rfind("[fd", 0) == 0 || host.rfind("[fc", 0) == 0 || host.rfind("[fe80", 0) == 0) return true;
    int part[4] = {}, count = 0;
    size_t at = 0;
    while (count < 4 && at < host.size()) {
        const size_t dot = std::min(host.find('.', at), host.size());
        const std::string digits = host.substr(at, dot - at);
        if (digits.empty() || digits.size() > 3 || digits.find_first_not_of("0123456789") != std::string::npos) return false;
        part[count++] = std::atoi(digits.c_str());
        at = dot + 1;
    }
    if (count != 4 || at <= host.size()) return false;
    return part[0] == 127 || part[0] == 10 || (part[0] == 192 && part[1] == 168) ||
           (part[0] == 172 && part[1] >= 16 && part[1] <= 31) || (part[0] == 169 && part[1] == 254);
}

std::string Escape(const std::string& text) {
    static const char* hex = "0123456789ABCDEF";
    std::string out;
    for (unsigned char c : text) {
        if (std::isalnum(c) || c == '-' || c == '.' || c == '_' || c == '~') {
            out += char(c);
        } else {
            out += '%';
            out += hex[c >> 4];
            out += hex[c & 15];
        }
    }
    return out;
}

std::string Unescape(const std::string& text) {
    std::string out;
    for (size_t i = 0; i < text.size(); ++i) {
        if (text[i] == '+') {
            out += ' ';
        } else if (text[i] == '%' && i + 2 < text.size() && std::isxdigit(static_cast<unsigned char>(text[i + 1])) &&
                   std::isxdigit(static_cast<unsigned char>(text[i + 2]))) {
            out += char(std::strtol(text.substr(i + 1, 2).c_str(), nullptr, 16));
            i += 2;
        } else {
            out += text[i];
        }
    }
    return out;
}

namespace {
// Requests under way, so that the end of the program need not wait for a slow server.
std::mutex openMutex;
std::set<HINTERNET> openRequests;
bool ended = false;

struct Listed {
    explicit Listed(HINTERNET h) : h_(h) {
        std::lock_guard lock(openMutex);
        if (!ended && h_) openRequests.insert(h_);
        else if (h_) WinHttpCloseHandle(h_), h_ = nullptr;
    }
    ~Listed() {
        std::lock_guard lock(openMutex);
        if (h_ && openRequests.erase(h_)) WinHttpCloseHandle(h_);
    }
    Listed(const Listed&) = delete;
    operator HINTERNET() const { return h_; }

private:
    HINTERNET h_;
};
}  // namespace

void End() {
    std::lock_guard lock(openMutex);
    ended = true;
    for (HINTERNET h : openRequests) WinHttpCloseHandle(h);
    openRequests.clear();
}

Response Send(const Request& request) {
    Response r;
    Url url;
    if (!Parse(request.url, url)) {
        r.error = "url";
        return r;
    }
    if (!url.secure && !IsNearby(url.host)) {
        r.error = "insecure";
        return r;
    }
    if (!Session()) {
        r.error = "offline";
        return r;
    }
    Handle connect{WinHttpConnect(Session(), Utf8ToWide(url.host).c_str(), url.port, 0)};
    Listed h{connect ? WinHttpOpenRequest(connect, Utf8ToWide(request.method).c_str(), Utf8ToWide(url.path).c_str(),
                                          nullptr, WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES,
                                          url.secure ? WINHTTP_FLAG_SECURE : 0)
                     : nullptr};
    if (!h) {
        r.error = "offline";
        return r;
    }
    const int wait = request.timeoutSeconds * 1000;
    WinHttpSetTimeouts(h, std::min(wait, 10000), std::min(wait, 10000), wait, wait);
    DWORD never = WINHTTP_OPTION_REDIRECT_POLICY_NEVER;
    WinHttpSetOption(h, WINHTTP_OPTION_REDIRECT_POLICY, &never, sizeof(never));
    // No cookies, and no Windows sign-in towards a server that asks for one.
    DWORD off = WINHTTP_DISABLE_COOKIES | WINHTTP_DISABLE_AUTHENTICATION;
    WinHttpSetOption(h, WINHTTP_OPTION_DISABLE_FEATURE, &off, sizeof(off));

    std::wstring headers;
    for (const auto& [name, value] : request.headers) {
        if ((name + value).find_first_of("\r\n") != std::string::npos) {
            r.error = "url";
            return r;
        }
        headers += Utf8ToWide(name) + L": " + Utf8ToWide(value) + L"\r\n";
    }
    void* body = request.body.empty() ? nullptr : const_cast<char*>(request.body.data());
    const DWORD size = DWORD(request.body.size());
    if (!WinHttpSendRequest(h, headers.empty() ? WINHTTP_NO_ADDITIONAL_HEADERS : headers.c_str(),
                            headers.empty() ? 0 : DWORD(-1), body, size, size, 0) ||
        !WinHttpReceiveResponse(h, nullptr)) {
        r.error = LastError();
        return r;
    }
    DWORD status = 0, length = sizeof(status);
    WinHttpQueryHeaders(h, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, WINHTTP_HEADER_NAME_BY_INDEX, &status,
                        &length, WINHTTP_NO_HEADER_INDEX);
    DWORD after = 0;
    length = sizeof(after);
    if (WinHttpQueryHeaders(h, WINHTTP_QUERY_RETRY_AFTER | WINHTTP_QUERY_FLAG_NUMBER, WINHTTP_HEADER_NAME_BY_INDEX, &after,
                            &length, WINHTTP_NO_HEADER_INDEX))
        r.retryAfter = after;

    const bool stream = request.onData && status >= 200 && status < 300;
    std::string chunk(16 * 1024, '\0');
    for (;;) {
        DWORD got = 0;
        if (!WinHttpReadData(h, chunk.data(), DWORD(chunk.size()), &got)) {
            r.error = LastError();
            return r;
        }
        if (!got) break;
        if (stream) {
            if (!request.onData(chunk.data(), got)) break;
            continue;
        }
        if (r.body.size() + got > kMaxBody) {
            r.error = "size";
            return r;
        }
        r.body.append(chunk, 0, got);
    }
    r.status = int(status);
    return r;
}

}  // namespace ayime::http
