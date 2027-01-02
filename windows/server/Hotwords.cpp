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
constexpr const char* kFiles[] = {"ay_hot.dict.yaml", "ay_topics.dict.yaml", "ay_topics.bin", "ay_main.txt"};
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
    s.deployedWords = json::Text(v, "deployedWords");
    if (auto x = v.get("build"); x && x->asString("") == "build-b") s.build = "build-b";
    if (auto x = v.get("deployStamp")) s.deployStamp = x->asNumber(0);
    if (auto x = v.get("wordsVersion")) s.hotwordsVersion = x->asString("");
    if (auto x = v.get("hotwordsCheckedAt")) s.hotwordsCheckedAt = x->asNumber(0);
    return s;
}

void EngineState::Save() const {
    std::lock_guard lock(g_stateMutex);
    char numbers[128];
    snprintf(numbers, sizeof numbers, "  \"deployStamp\": %.0f,\n  \"hotwordsCheckedAt\": %.0f,\n", deployStamp,
             hotwordsCheckedAt);
    std::string out = "{\n  \"dataVersion\": " + json::Quote(dataVersion) + ",\n  \"deployedConfigHash\": " +
                      json::Quote(deployedConfigHash) + ",\n  \"deployedWords\": " + json::Quote(deployedWords) +
                      ",\n  \"build\": " + json::Quote(build) + ",\n" + numbers + "  \"wordsVersion\": " +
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

void ForgetHotwords(const fs::path& userDir, bool downloaded) {
    std::error_code ec;
    // Up to 0.1.70 the hot words were a dictionary of their own.
    for (const wchar_t* name : {L"ay_hotwords.dict.yaml", L"ay_hotwords.schema.yaml"}) fs::remove(userDir / name, ec);
    if (!downloaded) return;
    for (const char* name : kFiles) fs::remove(userDir / name, ec);
}

HotwordResult UpdateHotwords(const fs::path& sharedDir, const fs::path& userDir, const std::string& bundledVersion,
                             std::string& message) {
    std::string text;
    json::Value m;
    if (!HttpGet(kHost, INTERNET_DEFAULT_HTTPS_PORT, std::wstring(kBasePath) + L"words.json", text)) {
        message = "network";
        return HotwordResult::Failed;
    }
    message = "manifest";
    if (!json::Parse(text, m)) return HotwordResult::Failed;
    const std::string version = json::Text(m, "version");
    const json::Value* files = m.get("files");
    if (version.empty() || !files || files->type != json::Value::Type::Array) return HotwordResult::Failed;

    EngineState state = EngineState::Load();
    state.hotwordsCheckedAt = Now();
    const std::string installed =
        CompareVersions(state.hotwordsVersion, bundledVersion) >= 0 ? state.hotwordsVersion : bundledVersion;
    if (!installed.empty() && CompareVersions(version, installed) <= 0) {
        state.Save();
        message = installed;
        return HotwordResult::UpToDate;
    }
    // Only what differs from the file in use: hot words change every day, the rest hardly ever.
    std::error_code ec;
    fs::create_directories(userDir, ec);
    std::vector<std::pair<fs::path, fs::path>> fresh;   // temporary file → its place
    auto drop = [&] { for (auto& [from, to] : fresh) fs::remove(from, ec); };
    int known = 0;
    for (const json::Value& item : files->array) {
        const std::string name = json::Text(item, "file"), sha = ToLowerAscii(json::Text(item, "sha256"));
        if (std::find(std::begin(kFiles), std::end(kFiles), name) == std::end(kFiles)) continue;   // for later versions
        ++known;
        const fs::path own = userDir / name;
        if (Sha256(ReadTextFile(fs::exists(own, ec) ? own : sharedDir / name)) == sha) continue;
        std::string data;
        message = "download";
        if (!HttpGet(kHost, INTERNET_DEFAULT_HTTPS_PORT, std::wstring(kBasePath) + std::wstring(name.begin(), name.end()), data) ||
            sha.size() != 64 || Sha256(data) != sha) {
            drop();
            return HotwordResult::Failed;
        }
        fs::path tmp = own;
        tmp += L"." + std::to_wstring(GetCurrentThreadId()) + L".tmp";
        fresh.emplace_back(tmp, own);
        std::ofstream f(tmp, std::ios::binary | std::ios::trunc);
        f.write(data.data(), std::streamsize(data.size()));
        f.close();
        if (!f) {
            drop();
            message = "write";
            return HotwordResult::Failed;
        }
    }
    if (known != int(std::size(kFiles))) {
        drop();
        message = "manifest";
        return HotwordResult::Failed;
    }
    for (auto& [from, to] : fresh) {
        if (MoveFileExW(from.c_str(), to.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) continue;
        drop();
        message = "write";
        return HotwordResult::Failed;
    }
    // Reload latest EngineState before saving so concurrent deploy updates are not lost.
    EngineState latest = EngineState::Load();
    latest.hotwordsVersion = version;
    latest.hotwordsCheckedAt = state.hotwordsCheckedAt;
    latest.Save();
    message = version;
    return fresh.empty() ? HotwordResult::UpToDate : HotwordResult::Updated;
}

}  // namespace ayime
