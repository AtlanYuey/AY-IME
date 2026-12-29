#include "CloudDrive.h"

#include <windows.h>

#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <map>
#include <sstream>

#include "../common/Utf.h"
#include "Crypto.h"
#include "Http.h"
#include "Json.h"

namespace fs = std::filesystem;

// Google calls this one a secret but says itself that a desktop program cannot keep it. It is not
// in the source: the release build passes it in. Without it, sign in on the iPhone instead.
#ifndef AYIME_GOOGLE_SECRET
#define AYIME_GOOGLE_SECRET ""
#endif
// A test build points these at a stand-in server.
#ifndef AYIME_GOOGLE_AUTH
#define AYIME_GOOGLE_AUTH "https://accounts.google.com/o/oauth2/v2/auth"
#define AYIME_GOOGLE_TOKEN "https://oauth2.googleapis.com/token"
#define AYIME_GOOGLE_REVOKE "https://oauth2.googleapis.com/revoke"
#define AYIME_GOOGLE_API "https://www.googleapis.com"
#endif

namespace ayime::cloud {

namespace {

constexpr char kFolder[] = "AY-IME";
constexpr size_t kMaxFile = 8u << 20;

std::string Lower(std::string s) {
    for (char& c : s) c = char(std::tolower(static_cast<unsigned char>(c)));
    return s;
}

std::string Problem(const http::Response& r) {
    if (!r.status) return r.error.empty() ? "offline" : r.error == "size" ? "server" : r.error;
    switch (r.status) {
        case 401: return "auth";
        case 403: return "forbidden";
        case 404: case 410: return "gone";
        case 408: case 423: case 429: case 502: case 503: case 504: return "busy";
        case 507: return "quota";
        default: return r.status >= 200 && r.status < 300 ? "" : "server";
    }
}

std::string Trimmed(std::string s) {
    while (!s.empty() && std::isspace(static_cast<unsigned char>(s.back()))) s.pop_back();
    size_t at = 0;
    while (at < s.size() && std::isspace(static_cast<unsigned char>(s[at]))) ++at;
    return s.substr(at);
}

// ---------------------------------------------------------------- WebDAV

class WebDav : public Drive {
public:
    explicit WebDav(const Account& a) : folder_(a.url) {
        while (!folder_.empty() && folder_.back() == '/') folder_.pop_back();
        if (folder_.size() < 7 || Lower(folder_.substr(folder_.size() - 7)) != "/ay-ime") folder_ += std::string("/") + kFolder;
        folder_ += '/';
        const std::string pair = a.user + ":" + a.pass;
        login_ = "Basic " + crypto::Base64(reinterpret_cast<const uint8_t*>(pair.data()), pair.size());
    }

    std::string List(std::vector<Entry>& out) override {
        static const std::string ask =
            "<?xml version=\"1.0\" encoding=\"utf-8\"?><d:propfind xmlns:d=\"DAV:\"><d:prop><d:getetag/>"
            "<d:getlastmodified/><d:getcontentlength/></d:prop></d:propfind>";
        out.clear();
        const http::Response r = Send("PROPFIND", "", ask, {{"Depth", "1"}, {"Content-Type", "application/xml; charset=utf-8"}});
        if (r.status == 207) {
            out = ParsePropfind(r.body);
            std::erase_if(out, [](const Entry& e) { return !IsOurFile(e.name); });
            return "";
        }
        // Some servers say 409 and not 404 when a folder is missing.
        if (r.status != 404 && r.status != 409) {
            const std::string problem = Problem(r);
            return problem.empty() || r.status == 405 || (r.status >= 300 && r.status < 400) ? "path" : problem;
        }
        const http::Response made = Send("MKCOL", "", "");
        if (made.status == 201 || made.status == 405) return "";
        if (made.status == 404 || made.status == 409) return "path";
        const std::string problem = Problem(made);
        return problem.empty() ? "path" : problem;
    }
    std::string Get(const Entry& entry, std::string& data) override {
        http::Response r = Send("GET", entry.name, "");
        data = std::move(r.body);
        return Problem(r);
    }
    std::string Put(const std::string& name, const std::string& data) override {
        const http::Response r = Send("PUT", name, data, {{"Content-Type", "application/octet-stream"}});
        return r.status == 409 ? "gone" : Problem(r);
    }
    std::string Remove(const Entry& entry) override { return Problem(Send("DELETE", entry.name, "")); }

private:
    http::Response Send(const char* method, const std::string& name, const std::string& body,
                        std::vector<std::pair<std::string, std::string>> headers = {}) {
        http::Request r;
        r.method = method;
        r.url = folder_ + name;
        r.headers = std::move(headers);
        r.headers.emplace_back("Authorization", login_);
        r.body = body;
        r.timeoutSeconds = 30;
        return http::Send(r);
    }
    std::string folder_, login_;
};

// ---------------------------------------------------------------- a folder

class Folder : public Drive {
public:
    explicit Folder(const Account& a) : icloud_(a.kind == "icloud") {
        if (!a.folder.empty()) root_ = fs::path(Utf8ToWide(a.folder));
        else if (icloud_) root_ = ICloudFolder();
        if (!icloud_ && !root_.empty() && Lower(WideToUtf8(root_.filename().wstring())) != "ay-ime") root_ /= kFolder;
    }

    std::string List(std::vector<Entry>& out) override {
        out.clear();
        if (icloud_ && root_.empty()) root_ = ICloudFolder();
        if (root_.empty()) return icloud_ ? "waiting" : "path";
        std::error_code ec;
        if (!fs::is_directory(root_, ec)) {
            // Its parent has to be there: a drive that is not connected must not become a local folder.
            if (icloud_ || !fs::is_directory(root_.parent_path(), ec)) return "path";
            if (!fs::create_directory(root_, ec) && !fs::is_directory(root_, ec)) return "forbidden";
        }
        for (fs::directory_iterator it(root_, ec), end; !ec && it != end; it.increment(ec)) {
            const std::string name = WideToUtf8(it->path().filename().wstring());
            if (!IsOurFile(name)) continue;
            std::error_code e;
            const uintmax_t size = it->file_size(e);
            const auto time = it->last_write_time(e);
            if (!e) out.push_back({name, std::to_string(size) + "-" + std::to_string(time.time_since_epoch().count()), ""});
        }
        return ec ? "path" : "";
    }
    std::string Get(const Entry& entry, std::string& data) override {
        std::ifstream in(root_ / Utf8ToWide(entry.name), std::ios::binary);
        std::stringstream s;
        s << in.rdbuf();
        if (!in) return "busy";   // still being downloaded, or being written
        data = s.str();
        return data.size() > kMaxFile ? "server" : "";
    }
    std::string Put(const std::string& name, const std::string& data) override {
        const fs::path target = root_ / Utf8ToWide(name);
        fs::path temp = target;
        temp += L".tmp";
        {
            std::ofstream out(temp, std::ios::binary | std::ios::trunc);
            out.write(data.data(), std::streamsize(data.size()));
            out.flush();
            if (!out) return "forbidden";
        }
        if (MoveFileExW(temp.c_str(), target.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) return "";
        std::error_code ec;
        fs::remove(temp, ec);
        return "busy";
    }
    std::string Remove(const Entry& entry) override {
        std::error_code ec;
        fs::remove(root_ / Utf8ToWide(entry.name), ec);
        return ec ? "busy" : "";
    }

private:
    fs::path root_;
    bool icloud_;
};

// ---------------------------------------------------------------- Google Drive

http::Response PostForm(const std::string& url, const std::vector<std::pair<std::string, std::string>>& fields) {
    http::Request r;
    r.method = "POST";
    r.url = url;
    r.headers = {{"Content-Type", "application/x-www-form-urlencoded"}, {"Accept", "application/json"}};
    for (const auto& [name, value] : fields)
        if (!value.empty()) r.body += (r.body.empty() ? "" : "&") + name + "=" + http::Escape(value);
    return http::Send(r);
}

class GoogleDrive : public Drive {
public:
    explicit GoogleDrive(const Account& a) : client_(a.client), refresh_(a.refresh) {}

    // The app only sees files it made itself, so there is no need to look into the folder.
    std::string List(std::vector<Entry>& out) override {
        out.clear();
        folder_.clear();
        json::Value list;
        std::string page;
        do {
            const std::string problem = Ask("GET", "/drive/v3/files?spaces=drive&pageSize=200&orderBy=createdTime&q=trashed%3Dfalse&fields="
                                            "nextPageToken,files(id,name,mimeType,md5Checksum,modifiedTime)" +
                                            (page.empty() ? "" : "&pageToken=" + http::Escape(page)), "", {}, &list);
            if (!problem.empty()) return problem;
            if (const json::Value* files = list.get("files")) {
                for (const auto& f : files->array) {
                    const std::string name = json::Text(f, "name"), id = json::Text(f, "id");
                    if (json::Text(f, "mimeType") == "application/vnd.google-apps.folder") {
                        if (name == kFolder && folder_.empty()) folder_ = id;   // the oldest one
                    } else if (IsOurFile(name) && std::none_of(out.begin(), out.end(), [&](const Entry& e) { return e.name == name; })) {
                        out.push_back({name, json::Text(f, "md5Checksum") + json::Text(f, "modifiedTime"), id});
                    }
                }
            }
            page = json::Text(list, "nextPageToken");
        } while (!page.empty());
        known_ = out;
        return "";
    }
    std::string Get(const Entry& entry, std::string& data) override {
        return Ask("GET", "/drive/v3/files/" + entry.id + "?alt=media", "", {}, nullptr, &data);
    }
    std::string Put(const std::string& name, const std::string& data) override {
        const auto it = std::find_if(known_.begin(), known_.end(), [&](const Entry& e) { return e.name == name; });
        if (it != known_.end())
            return Ask("PATCH", "/upload/drive/v3/files/" + it->id + "?uploadType=media", data, {{"Content-Type", "application/octet-stream"}});
        json::Value made;
        if (folder_.empty()) {
            const std::string problem = Ask("POST", "/drive/v3/files?fields=id",
                                            std::string("{\"name\":\"") + kFolder + "\",\"mimeType\":\"application/vnd.google-apps.folder\"}",
                                            {{"Content-Type", "application/json"}}, &made);
            if (!problem.empty()) return problem;
            folder_ = json::Text(made, "id");
        }
        const std::string edge = "ayime-" + crypto::Hex(crypto::Random(16));
        const std::string body = "--" + edge + "\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n{\"name\":" + json::Quote(name) +
                                 ",\"parents\":[" + json::Quote(folder_) + "]}\r\n--" + edge +
                                 "\r\nContent-Type: application/octet-stream\r\n\r\n" + data + "\r\n--" + edge + "--\r\n";
        const std::string problem = Ask("POST", "/upload/drive/v3/files?uploadType=multipart&fields=id", body,
                                        {{"Content-Type", "multipart/related; boundary=" + edge}}, &made);
        if (problem.empty()) known_.push_back({name, "", json::Text(made, "id")});
        return problem;
    }
    std::string Remove(const Entry& entry) override { return Ask("DELETE", "/drive/v3/files/" + entry.id, ""); }

    std::string Ask(const char* method, const std::string& path, const std::string& body,
                    std::vector<std::pair<std::string, std::string>> headers = {}, json::Value* answer = nullptr, std::string* raw = nullptr) {
        for (int attempt = 0;; ++attempt) {
            if (access_.empty() || GetTickCount64() > until_) {
                if (const std::string problem = Renew(); !problem.empty()) return problem;
            }
            http::Request r;
            r.method = method;
            r.url = AYIME_GOOGLE_API + path;
            r.headers = headers;
            r.headers.emplace_back("Authorization", "Bearer " + access_);
            r.body = body;
            http::Response got = http::Send(r);
            if (got.status == 401 && !attempt) {
                access_.clear();
                continue;
            }
            if (got.status == 403 || got.status == 429) return Refused(got.body);
            const std::string problem = Problem(got);
            if (!problem.empty()) return problem;
            if (answer && !json::Parse(got.body, *answer)) return "server";
            if (raw) *raw = std::move(got.body);
            return "";
        }
    }

private:
    std::string Renew() {
        const http::Response r = PostForm(AYIME_GOOGLE_TOKEN, {{"client_id", client_},
                                                               {"client_secret", client_ == google::kDesktopClient ? AYIME_GOOGLE_SECRET : ""},
                                                               {"refresh_token", refresh_},
                                                               {"grant_type", "refresh_token"}});
        json::Value v;
        const bool parsed = json::Parse(r.body, v);
        if (r.status == 400 || r.status == 401) return "auth";   // invalid_grant: signed out, or taken back
        const std::string problem = Problem(r);
        if (!problem.empty()) return problem;
        access_ = parsed ? json::Text(v, "access_token") : "";
        const double seconds = v.get("expires_in") ? v.get("expires_in")->asNumber(3600) : 3600;
        until_ = GetTickCount64() + ULONGLONG(std::clamp(seconds - 60, 60.0, 86400.0) * 1000);
        return access_.empty() ? "server" : "";
    }
    static std::string Refused(const std::string& body) {
        if (body.find("storageQuotaExceeded") != std::string::npos) return "quota";
        if (body.find("accessNotConfigured") != std::string::npos || body.find("SERVICE_DISABLED") != std::string::npos) return "api";
        if (body.find("ateLimitExceeded") != std::string::npos || body.find("RESOURCE_EXHAUSTED") != std::string::npos) return "busy";
        if (body.find("insufficientPermissions") != std::string::npos) return "auth";   // the box for Drive was not ticked
        return "forbidden";
    }
    std::string client_, refresh_, access_, folder_;
    ULONGLONG until_ = 0;
    std::vector<Entry> known_;
};

fs::path ICloudDrive() {
    wchar_t home[MAX_PATH];
    const DWORD n = GetEnvironmentVariableW(L"USERPROFILE", home, MAX_PATH);
    return n && n < MAX_PATH ? fs::path(home) / L"iCloudDrive" : fs::path();
}

std::string Decoded(const std::string& s) {   // XML entities
    std::string out;
    for (size_t i = 0; i < s.size(); ++i) {
        static const std::pair<const char*, char> kNames[] = {{"&amp;", '&'}, {"&quot;", '"'}, {"&lt;", '<'}, {"&gt;", '>'}, {"&apos;", '\''}, {"&#34;", '"'}, {"&#x22;", '"'}};
        bool found = false;
        for (const auto& [name, c] : kNames) {
            if (s.compare(i, std::strlen(name), name) == 0) {
                out += c;
                i += std::strlen(name) - 1;
                found = true;
                break;
            }
        }
        if (!found) out += s[i];
    }
    return out;
}

}  // namespace

bool IsOurFile(const std::string& name) {
    if (name.size() != 24 || (name.compare(16, 8, ".all.ayw") != 0 && name.compare(16, 8, ".new.ayw") != 0 && !IsConfigFile(name))) return false;
    return std::all_of(name.begin(), name.begin() + 16, [](char c) { return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'); });
}

bool HasICloudDrive() {
    std::error_code ec;
    return fs::is_directory(ICloudDrive(), ec);
}

fs::path ICloudFolder() {
    std::error_code ec;
    const fs::path app = ICloudDrive() / L"iCloud~com~atlanyuey~ayime";
    if (!fs::is_directory(app, ec)) return {};
    return fs::is_directory(app / L"Documents", ec) ? app / L"Documents" : app;
}

std::vector<Entry> ParsePropfind(const std::string& xml) {
    std::vector<Entry> out;
    Entry entry;
    std::string text, etag, modified, size;
    bool inside = false;
    for (size_t at = 0; at < xml.size();) {
        const size_t open = xml.find('<', at);
        if (open == std::string::npos) break;
        text.append(xml, at, open - at);
        if (xml.compare(open, 9, "<![CDATA[") == 0) {
            const size_t end = xml.find("]]>", open);
            if (end == std::string::npos) break;
            text.append(xml, open + 9, end - open - 9);
            at = end + 3;
            continue;
        }
        const size_t close = xml.find('>', open);
        if (close == std::string::npos) break;
        at = close + 1;
        const bool ends = xml[open + 1] == '/';
        const size_t from = open + (ends ? 2 : 1);
        std::string name = xml.substr(from, xml.find_first_of(" \t\r\n/>", from) - from);
        if (const size_t colon = name.find(':'); colon != std::string::npos) name.erase(0, colon + 1);
        name = Lower(name);
        if (name == "response") {
            if (ends && inside && !entry.name.empty()) {
                entry.tag = etag + "|" + modified + "|" + size;
                out.push_back(entry);
            }
            inside = !ends;
            if (inside) {
                entry = Entry();
                etag.clear();
                modified.clear();
                size.clear();
            }
        } else if (ends && inside) {
            const std::string value = Trimmed(Decoded(text));
            if (name == "href" && entry.name.empty()) {
                std::string path = value.substr(0, value.find_first_of("?#"));
                while (!path.empty() && path.back() == '/') path.pop_back();
                const size_t slash = path.rfind('/');
                std::string last = slash == std::string::npos ? path : path.substr(slash + 1);
                std::replace(last.begin(), last.end(), '+', ' ');   // Unescape() would take it for one
                entry.name = http::Unescape(last);
            } else if (name == "getetag") {
                etag = value;
            } else if (name == "getlastmodified") {
                modified = value;
            } else if (name == "getcontentlength") {
                size = value;
            }
        }
        text.clear();
    }
    return out;
}

std::unique_ptr<Drive> OpenDrive(const Account& a) {
    if (a.kind == "webdav") return std::make_unique<WebDav>(a);
    if (a.kind == "gdrive") return std::make_unique<GoogleDrive>(a);
    if (a.kind == "icloud" || a.kind == "folder") return std::make_unique<Folder>(a);
    return nullptr;
}

namespace google {

const char* const kDesktopClient = "349900787908-i1dnvl00mdgmuvf0aohph8mh7mqbp86n.apps.googleusercontent.com";
const char* const kDesktopSecret = AYIME_GOOGLE_SECRET;

bool CanSignIn() { return AYIME_GOOGLE_SECRET[0] != '\0'; }

std::string AuthorizeUrl(const std::string& redirect, const std::string& state, const std::string& verifier) {
    return std::string(AYIME_GOOGLE_AUTH) + "?response_type=code&access_type=offline&prompt=consent&code_challenge_method=S256&client_id=" +
           http::Escape(kDesktopClient) + "&scope=" + http::Escape("https://www.googleapis.com/auth/drive.file") +
           "&redirect_uri=" + http::Escape(redirect) + "&state=" + http::Escape(state) +
           "&code_challenge=" + crypto::Base64(crypto::Sha256(verifier), true);
}

std::string Exchange(const std::string& code, const std::string& redirect, const std::string& verifier, Account& account) {
    const http::Response r = PostForm(AYIME_GOOGLE_TOKEN, {{"client_id", kDesktopClient},
                                                           {"client_secret", AYIME_GOOGLE_SECRET},
                                                           {"code", code},
                                                           {"code_verifier", verifier},
                                                           {"redirect_uri", redirect},
                                                           {"grant_type", "authorization_code"}});
    json::Value v;
    if (!r.status) return "连不上 Google，请检查网络或代理";
    if (r.status != 200 || !json::Parse(r.body, v) || json::Text(v, "refresh_token").empty()) return "Google 没有接受这次登录，请再试一次";
    if (json::Text(v, "scope").find("drive.file") == std::string::npos) return "请在登录页面勾选允许访问 Google Drive，再试一次";
    account.kind = "gdrive";
    account.client = kDesktopClient;
    account.refresh = json::Text(v, "refresh_token");
    json::Value about;
    GoogleDrive drive(account);
    if (const std::string problem = drive.Ask("GET", "/drive/v3/about?fields=user(emailAddress)", "", {}, &about); problem == "api")
        return "这个 Google 项目还没有启用 Drive 接口";
    if (const json::Value* user = about.get("user")) account.email = json::Text(*user, "emailAddress");
    return "";
}

void Revoke(const std::string& refresh) { PostForm(AYIME_GOOGLE_REVOKE, {{"token", refresh}}); }

}  // namespace google

}  // namespace ayime::cloud
