#include "Hotwords.h"

#include <windows.h>
#include <bcrypt.h>
#include <winhttp.h>

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <mutex>
#include <sstream>
#include <vector>

#include "Json.h"
#include "Settings.h"

namespace ayime {
namespace fs = std::filesystem;

namespace {
constexpr wchar_t kHost[] = L"github.com";
constexpr wchar_t kBasePath[] = L"/AtlanYuey/AY-IME/releases/download/hotwords/";
constexpr size_t kMaxHotwordBytes = 32u * 1024 * 1024;
std::mutex g_stateMutex;

std::wstring QueryHeader(HINTERNET request, DWORD query) {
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

bool HttpGet(const std::wstring& host, INTERNET_PORT port, const std::wstring& path, std::string& body, int depth = 0) {
    if (depth > 5) return false;
    HINTERNET session = WinHttpOpen(L"AY-IME/0.1", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, WINHTTP_NO_PROXY_NAME,
                                    WINHTTP_NO_PROXY_BYPASS, 0);
    if (!session) return false;
    WinHttpSetTimeouts(session, 10000, 10000, 20000, 60000);
    bool ok = false;
    std::wstring redirect;
    HINTERNET connect = WinHttpConnect(session, host.c_str(), port, 0);
    HINTERNET request = connect ? WinHttpOpenRequest(connect, L"GET", path.c_str(), nullptr, WINHTTP_NO_REFERER,
                                                     WINHTTP_DEFAULT_ACCEPT_TYPES, WINHTTP_FLAG_SECURE)
                                : nullptr;
    if (request) {
        // Follow redirects manually so we can switch hosts (GitHub -> object storage).
        DWORD policy = WINHTTP_OPTION_REDIRECT_POLICY_NEVER;
        WinHttpSetOption(request, WINHTTP_OPTION_REDIRECT_POLICY, &policy, sizeof(policy));
        if (WinHttpSendRequest(request, WINHTTP_NO_ADDITIONAL_HEADERS, 0, WINHTTP_NO_REQUEST_DATA, 0, 0, 0) &&
            WinHttpReceiveResponse(request, nullptr)) {
            DWORD status = 0, size = sizeof(status);
            WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, WINHTTP_HEADER_NAME_BY_INDEX,
                                &status, &size, WINHTTP_NO_HEADER_INDEX);
            if (status >= 300 && status < 400) {
                redirect = QueryHeader(request, WINHTTP_QUERY_LOCATION);
            } else if (status == 200) {
                body.clear();
                std::vector<char> chunk(64 * 1024);
                ok = true;
                for (;;) {
                    DWORD read = 0;
                    if (!WinHttpReadData(request, chunk.data(), DWORD(chunk.size()), &read)) {
                        ok = false;
                        break;
                    }
                    if (read == 0) break;
                    if (body.size() + read > kMaxHotwordBytes) {
                        ok = false;
                        break;
                    }
                    body.append(chunk.data(), read);
                }
            }
        }
    }
    if (request) WinHttpCloseHandle(request);
    if (connect) WinHttpCloseHandle(connect);
    WinHttpCloseHandle(session);

    if (!redirect.empty()) {
        URL_COMPONENTS uc{};
        uc.dwStructSize = sizeof(uc);
        wchar_t h[256]{}, p[4096]{}, extra[4096]{};
        uc.lpszHostName = h; uc.dwHostNameLength = ARRAYSIZE(h);
        uc.lpszUrlPath = p; uc.dwUrlPathLength = ARRAYSIZE(p);
        uc.lpszExtraInfo = extra; uc.dwExtraInfoLength = ARRAYSIZE(extra);
        if (!WinHttpCrackUrl(redirect.c_str(), 0, 0, &uc) || uc.nScheme != INTERNET_SCHEME_HTTPS) return false;
        return HttpGet(std::wstring(h, uc.dwHostNameLength), uc.nPort,
                       std::wstring(p, uc.dwUrlPathLength) + std::wstring(extra, uc.dwExtraInfoLength), body, depth + 1);
    }
    return ok;
}

std::string Sha256(const std::string& data) {
    BCRYPT_ALG_HANDLE alg = nullptr;
    BCRYPT_HASH_HANDLE hash = nullptr;
    unsigned char digest[32] = {};
    bool ok = false;
    if (BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, nullptr, 0) == 0) {
        if (BCryptCreateHash(alg, &hash, nullptr, 0, nullptr, 0, 0) == 0) {
            if (BCryptHashData(hash, reinterpret_cast<PUCHAR>(const_cast<char*>(data.data())), ULONG(data.size()), 0) == 0 &&
                BCryptFinishHash(hash, digest, sizeof digest, 0) == 0) {
                ok = true;
            }
            BCryptDestroyHash(hash);
        }
        BCryptCloseAlgorithmProvider(alg, 0);
    }
    if (!ok) return {};
    static const char* hex = "0123456789abcdef";
    std::string out;
    out.reserve(64);
    for (unsigned char c : digest) { out += hex[c >> 4]; out += hex[c & 15]; }
    return out;
}

std::string ToLowerAscii(std::string s) {
    for (char& c : s) {
        if (c >= 'A' && c <= 'Z') c = char(c - 'A' + 'a');
    }
    return s;
}

bool ValidManifestFileName(const std::string& s) {
    if (s.empty() || s.size() > 128 || s[0] == '.' || s.find("..") != std::string::npos) return false;
    return std::all_of(s.begin(), s.end(), [](unsigned char c) {
        return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
               c == '.' || c == '_' || c == '-';
    });
}

double Now() {
    using namespace std::chrono;
    return double(duration_cast<seconds>(system_clock::now().time_since_epoch()).count());
}
}  // namespace

// Numeric dot-separated version comparison (so "2026.12.26.10" > "2026.12.26.9").
int CompareVersions(const std::string& a, const std::string& b) {
    size_t ia = 0, ib = 0;
    while (ia < a.size() || ib < b.size()) {
        uint64_t va = 0, vb = 0;
        while (ia < a.size() && a[ia] != '.') {
            if (a[ia] >= '0' && a[ia] <= '9') va = va * 10 + uint64_t(a[ia] - '0');
            ++ia;
        }
        if (ia < a.size() && a[ia] == '.') ++ia;
        while (ib < b.size() && b[ib] != '.') {
            if (b[ib] >= '0' && b[ib] <= '9') vb = vb * 10 + uint64_t(b[ib] - '0');
            ++ib;
        }
        if (ib < b.size() && b[ib] == '.') ++ib;
        if (va < vb) return -1;
        if (va > vb) return 1;
    }
    return 0;
}

std::string ReadTextFile(const fs::path& p) {
    std::ifstream f(p, std::ios::binary);
    std::stringstream ss;
    ss << f.rdbuf();
    return ss.str();
}

fs::path EngineState::FilePath() { return Settings::Directory() / L"state.json"; }

EngineState EngineState::Load() {
    std::lock_guard lock(g_stateMutex);
    EngineState s;
    json::Value v;
    if (!json::Parse(ReadTextFile(FilePath()), v)) return s;
    if (auto x = v.get("dataVersion")) s.dataVersion = x->asString("");
    if (auto x = v.get("deployedConfigHash")) s.deployedConfigHash = x->asString("");
    if (auto x = v.get("build"); x && x->asString("") == "build-b") s.build = "build-b";
    if (auto x = v.get("deployStamp")) s.deployStamp = x->asNumber(0);
    if (auto x = v.get("hotwordsVersion")) s.hotwordsVersion = x->asString("");
    if (auto x = v.get("hotwordsCheckedAt")) s.hotwordsCheckedAt = x->asNumber(0);
    return s;
}

void EngineState::Save() const {
    std::lock_guard lock(g_stateMutex);
    char numbers[128];
    snprintf(numbers, sizeof numbers, "  \"deployStamp\": %.0f,\n  \"hotwordsCheckedAt\": %.0f,\n", deployStamp,
             hotwordsCheckedAt);
    std::string out = "{\n  \"dataVersion\": " + json::Quote(dataVersion) + ",\n  \"deployedConfigHash\": " +
                      json::Quote(deployedConfigHash) + ",\n  \"build\": " + json::Quote(build) + ",\n" + numbers + "  \"hotwordsVersion\": " +
                      json::Quote(hotwordsVersion) + "\n}\n";
    fs::path target = FilePath();
    fs::path tmp = target;
    tmp += L"." + std::to_wstring(GetCurrentThreadId()) + L".tmp";
    bool ok = false;
    {
        std::ofstream f(tmp, std::ios::binary | std::ios::trunc);
        if (f) {
            f << out;
            f.flush();
            ok = bool(f);
        }
    }
    if (!ok || !MoveFileExW(tmp.c_str(), target.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        std::error_code ec;
        fs::remove(tmp, ec);
    }
}

HotwordResult UpdateHotwords(const fs::path& userDir, const std::string& bundledVersion, std::string& message) {
    EngineState state = EngineState::Load();
    std::string manifestText;
    if (!HttpGet(kHost, INTERNET_DEFAULT_HTTPS_PORT, std::wstring(kBasePath) + L"manifest.json", manifestText)) {
        message = "network";
        return HotwordResult::Failed;
    }
    json::Value m;
    if (!json::Parse(manifestText, m)) { message = "manifest"; return HotwordResult::Failed; }
    std::string version = m.get("version") ? m.get("version")->asString("") : "";
    std::string file = m.get("file") ? m.get("file")->asString("") : "";
    std::string sha = ToLowerAscii(m.get("sha256") ? m.get("sha256")->asString("") : "");
    if (version.empty() || !ValidManifestFileName(file) || sha.size() != 64) {
        message = "manifest";
        return HotwordResult::Failed;
    }
    state.hotwordsCheckedAt = Now();
    const fs::path target = userDir / L"ay_hotwords.dict.yaml";
    const std::string installed = state.hotwordsVersion.empty() ? bundledVersion : state.hotwordsVersion;
    std::error_code ec;
    if (!installed.empty() && CompareVersions(version, installed) <= 0 &&
        (fs::exists(target, ec) || installed == bundledVersion)) {
        state.Save();
        message = installed;
        return HotwordResult::UpToDate;
    }
    std::string dict;
    std::wstring wfile(file.begin(), file.end());
    if (!HttpGet(kHost, INTERNET_DEFAULT_HTTPS_PORT, std::wstring(kBasePath) + wfile, dict)) {
        message = "download";
        return HotwordResult::Failed;
    }
    const std::string gotSha = Sha256(dict);
    if (gotSha.empty() || gotSha != sha) {
        message = "download";
        return HotwordResult::Failed;
    }
    fs::create_directories(userDir, ec);
    fs::path tmp = target;
    tmp += L"." + std::to_wstring(GetCurrentThreadId()) + L".tmp";
    bool writeOk = false;
    {
        std::ofstream f(tmp, std::ios::binary | std::ios::trunc);
        if (f) {
            f.write(dict.data(), std::streamsize(dict.size()));
            f.flush();
            writeOk = bool(f);
        }
    }
    if (!writeOk || !MoveFileExW(tmp.c_str(), target.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        fs::remove(tmp, ec);
        message = "write";
        return HotwordResult::Failed;
    }
    // Reload latest EngineState before saving so concurrent deploy updates are not lost.
    EngineState latest = EngineState::Load();
    latest.hotwordsVersion = version;
    latest.hotwordsCheckedAt = state.hotwordsCheckedAt;
    latest.Save();
    message = version;
    return HotwordResult::Updated;
}

}  // namespace ayime
