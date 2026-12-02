#include "Hotwords.h"

#include <windows.h>
#include <bcrypt.h>
#include <winhttp.h>

#include <chrono>
#include <cstdio>
#include <fstream>
#include <sstream>
#include <vector>

#include "Json.h"
#include "Settings.h"

namespace ayime {
namespace fs = std::filesystem;

namespace {
constexpr wchar_t kHost[] = L"github.com";
constexpr wchar_t kBasePath[] = L"/AtlanYuey/AY-IME/releases/download/hotwords/";

bool HttpGet(const std::wstring& host, const std::wstring& path, std::string& body, int depth = 0) {
    if (depth > 5) return false;
    HINTERNET session = WinHttpOpen(L"AY-IME/0.1", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, WINHTTP_NO_PROXY_NAME,
                                    WINHTTP_NO_PROXY_BYPASS, 0);
    if (!session) return false;
    WinHttpSetTimeouts(session, 10000, 10000, 20000, 60000);
    bool ok = false;
    std::wstring redirect;
    HINTERNET connect = WinHttpConnect(session, host.c_str(), INTERNET_DEFAULT_HTTPS_PORT, 0);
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
                wchar_t location[2048];
                DWORD len = sizeof(location);
                if (WinHttpQueryHeaders(request, WINHTTP_QUERY_LOCATION, WINHTTP_HEADER_NAME_BY_INDEX, location, &len,
                                        WINHTTP_NO_HEADER_INDEX))
                    redirect = location;
            } else if (status == 200) {
                body.clear();
                DWORD available = 0;
                ok = true;
                while (WinHttpQueryDataAvailable(request, &available) && available) {
                    std::vector<char> chunk(available);
                    DWORD read = 0;
                    if (!WinHttpReadData(request, chunk.data(), available, &read)) { ok = false; break; }
                    body.append(chunk.data(), read);
                    if (body.size() > 32u * 1024 * 1024) { ok = false; break; }
                }
            }
        }
    }
    if (request) WinHttpCloseHandle(request);
    if (connect) WinHttpCloseHandle(connect);
    WinHttpCloseHandle(session);

    if (!redirect.empty()) {
        URL_COMPONENTS uc{sizeof(uc)};
        wchar_t h[256], p[2048];
        uc.lpszHostName = h; uc.dwHostNameLength = 256;
        uc.lpszUrlPath = p; uc.dwUrlPathLength = 2048;
        wchar_t extra[2048];
        uc.lpszExtraInfo = extra; uc.dwExtraInfoLength = 2048;
        if (!WinHttpCrackUrl(redirect.c_str(), 0, 0, &uc) || uc.nScheme != INTERNET_SCHEME_HTTPS) return false;
        return HttpGet(std::wstring(h, uc.dwHostNameLength),
                       std::wstring(p, uc.dwUrlPathLength) + std::wstring(extra, uc.dwExtraInfoLength), body, depth + 1);
    }
    return ok;
}

std::string Sha256(const std::string& data) {
    BCRYPT_ALG_HANDLE alg = nullptr;
    BCRYPT_HASH_HANDLE hash = nullptr;
    unsigned char digest[32] = {};
    if (BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, nullptr, 0) == 0) {
        if (BCryptCreateHash(alg, &hash, nullptr, 0, nullptr, 0, 0) == 0) {
            BCryptHashData(hash, (PUCHAR)data.data(), (ULONG)data.size(), 0);
            BCryptFinishHash(hash, digest, sizeof digest, 0);
            BCryptDestroyHash(hash);
        }
        BCryptCloseAlgorithmProvider(alg, 0);
    }
    static const char* hex = "0123456789abcdef";
    std::string out;
    for (unsigned char c : digest) { out += hex[c >> 4]; out += hex[c & 15]; }
    return out;
}

double Now() {
    using namespace std::chrono;
    return double(duration_cast<seconds>(system_clock::now().time_since_epoch()).count());
}
}  // namespace

std::string ReadTextFile(const fs::path& p) {
    std::ifstream f(p, std::ios::binary);
    std::stringstream ss;
    ss << f.rdbuf();
    return ss.str();
}

fs::path EngineState::FilePath() { return Settings::Directory() / L"state.json"; }

EngineState EngineState::Load() {
    EngineState s;
    json::Value v;
    if (!json::Parse(ReadTextFile(FilePath()), v)) return s;
    if (auto x = v.get("dataVersion")) s.dataVersion = x->asString("");
    if (auto x = v.get("deployedConfigHash")) s.deployedConfigHash = x->asString("");
    if (auto x = v.get("deployStamp")) s.deployStamp = x->asNumber(0);
    if (auto x = v.get("hotwordsVersion")) s.hotwordsVersion = x->asString("");
    if (auto x = v.get("hotwordsCheckedAt")) s.hotwordsCheckedAt = x->asNumber(0);
    return s;
}

void EngineState::Save() const {
    char numbers[128];
    snprintf(numbers, sizeof numbers, "  \"deployStamp\": %.0f,\n  \"hotwordsCheckedAt\": %.0f,\n", deployStamp,
             hotwordsCheckedAt);
    std::string out = "{\n  \"dataVersion\": " + json::Quote(dataVersion) + ",\n  \"deployedConfigHash\": " +
                      json::Quote(deployedConfigHash) + ",\n" + numbers + "  \"hotwordsVersion\": " +
                      json::Quote(hotwordsVersion) + "\n}\n";
    fs::path tmp = FilePath();
    tmp += L".tmp";
    { std::ofstream f(tmp, std::ios::binary | std::ios::trunc); f << out; }
    MoveFileExW(tmp.c_str(), FilePath().c_str(), MOVEFILE_REPLACE_EXISTING);
}

HotwordResult UpdateHotwords(const fs::path& userDir, const std::string& bundledVersion, std::string& message) {
    EngineState state = EngineState::Load();
    std::string manifestText;
    if (!HttpGet(kHost, std::wstring(kBasePath) + L"manifest.json", manifestText)) {
        message = "network";
        return HotwordResult::Failed;
    }
    json::Value m;
    if (!json::Parse(manifestText, m)) { message = "manifest"; return HotwordResult::Failed; }
    std::string version = m.get("version") ? m.get("version")->asString("") : "";
    std::string file = m.get("file") ? m.get("file")->asString("") : "";
    std::string sha = m.get("sha256") ? m.get("sha256")->asString("") : "";
    if (version.empty() || file.empty() || sha.empty() || file.find_first_of("/\\") != std::string::npos) {
        message = "manifest";
        return HotwordResult::Failed;
    }
    state.hotwordsCheckedAt = Now();
    const fs::path target = userDir / L"ay_hotwords.dict.yaml";
    const std::string installed = state.hotwordsVersion.empty() ? bundledVersion : state.hotwordsVersion;
    if (!installed.empty() && version <= installed && (fs::exists(target) || installed == bundledVersion)) {
        state.Save();
        message = installed;
        return HotwordResult::UpToDate;
    }
    std::string dict;
    std::wstring wfile(file.begin(), file.end());
    if (!HttpGet(kHost, std::wstring(kBasePath) + wfile, dict) || Sha256(dict) != sha) {
        message = "download";
        return HotwordResult::Failed;
    }
    std::error_code ec;
    fs::create_directories(userDir, ec);
    fs::path tmp = target;
    tmp += L".tmp";
    { std::ofstream f(tmp, std::ios::binary | std::ios::trunc); f << dict; }
    if (!MoveFileExW(tmp.c_str(), target.c_str(), MOVEFILE_REPLACE_EXISTING)) {
        message = "write";
        return HotwordResult::Failed;
    }
    state.hotwordsVersion = version;
    state.Save();
    message = version;
    return HotwordResult::Updated;
}

}  // namespace ayime
