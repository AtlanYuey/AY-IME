#include "Cloud.h"

#include <windows.h>

#include <algorithm>
#include <chrono>
#include <fstream>
#include <sstream>

#include "../common/Utf.h"
#include "Ai.h"
#include "CloudSeal.h"
#include "Crypto.h"
#include "Http.h"
#include "Log.h"
#include "Loopback.h"
#include "Settings.h"
#include "Sync.h"

namespace fs = std::filesystem;

namespace ayime {

using namespace cloud;

namespace {

constexpr uint64_t kSettled = 10'000;        // after the last key
constexpr uint64_t kAtLeastEvery = 90'000;   // while somebody types on and on
constexpr uint64_t kActive = 5 * 60'000;     // after the last key
constexpr uint64_t kLookActive = 30'000, kLookIdle = 5 * 60'000;
constexpr uint64_t kFirstRetry = 60'000, kLastRetry = 30 * 60'000, kEngineRetry = 20'000;
constexpr wchar_t kSnapshot[] = L"wanxiang.userdb.txt";

std::string ReadAll(const fs::path& file) {
    std::ifstream in(file, std::ios::binary);
    std::stringstream s;
    s << in.rdbuf();
    return in ? s.str() : std::string();
}

bool WriteAll(const fs::path& file, const std::string& data) {
    fs::path temp = file;
    temp += L".tmp";
    {
        std::ofstream out(temp, std::ios::binary | std::ios::trunc);
        out.write(data.data(), std::streamsize(data.size()));
        out.flush();
        if (!out) return false;
    }
    return MoveFileExW(temp.c_str(), file.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != FALSE;
}

std::string Answer(const std::string& error, const char* extra = "") {
    return error.empty() ? std::string("{\"ok\":true") + extra + "}" : "{\"ok\":false,\"error\":" + json::Quote(error) + extra + "}";
}

double NumberOf(const json::Value& v, const char* field) { return v.get(field) ? v.get(field)->asNumber(0) : 0; }

std::string IdOf(const std::string& name) { return name.substr(0, 16); }

// What was left behind by a round that did not come to its end.
void RemoveIncoming(const fs::path& sync) {
    std::error_code ec;
    std::vector<fs::path> found;
    for (fs::directory_iterator it(sync, ec), end; !ec && it != end; it.increment(ec))
        if (it->path().filename().wstring().rfind(L"cloud-", 0) == 0) found.push_back(it->path());
    for (const auto& dir : found) fs::remove_all(dir, ec);
}

}  // namespace

// ---------------------------------------------------------------- account

fs::path Cloud::Folder() const { return Settings::Directory() / L"cloud"; }

json::Value Cloud::ToJson(const Account& a) {
    json::Value v = json::Obj();
    v.object["kind"] = json::Str(a.kind);
    v.object["modified"] = json::Num(a.modified);
    const std::pair<const char*, const std::string*> fields[] = {{"url", &a.url}, {"user", &a.user}, {"pass", &a.pass}, {"client", &a.client},
                                                                 {"refresh", &a.refresh}, {"email", &a.email}, {"password", &a.password}};
    for (const auto& [name, text] : fields)
        if (!text->empty()) v.object[name] = json::Str(*text);
    // Google asks a phone for it as well when that goes on with a sign-in made here.
    if (!a.client.empty() && a.client == google::kDesktopClient && *google::kDesktopSecret) v.object["secret"] = json::Str(google::kDesktopSecret);
    return v;
}

bool Cloud::FromJson(const json::Value& v, Account& a) {
    a.kind = json::Text(v, "kind");
    a.modified = NumberOf(v, "modified");
    a.url = json::Text(v, "url");
    a.user = json::Text(v, "user");
    a.pass = json::Text(v, "pass");
    a.client = json::Text(v, "client");
    a.refresh = json::Text(v, "refresh");
    a.email = json::Text(v, "email");
    a.password = CleanPassword(json::Text(v, "password"));
    for (const std::string* s : {&a.url, &a.user, &a.pass, &a.client, &a.refresh, &a.email})
        if (s->size() > 4096) return false;
    if (a.kind.empty()) return true;
    if (a.password.empty()) return false;
    if (a.kind == "webdav") {
        http::Url url;
        return http::Parse(a.url, url) && (url.secure || http::IsNearby(url.host));
    }
    return a.kind == "icloud" || a.kind == "folder" || (a.kind == "gdrive" && !a.refresh.empty() && !a.client.empty());
}

std::string Cloud::Fingerprint(const Account& a) {
    const std::string place = a.kind + "\n" + a.url + "\n" + a.user + "\n" + a.email + "\n" + a.folder + "\n" + a.password;
    return crypto::Hex(crypto::Sha256(place)).substr(0, 32);
}

void Cloud::SaveAccount() {
    json::Value v = json::Obj();
    v.object["id"] = json::Str(id_);
    v.object["on"] = json::Flag(on_);
    json::Value a = ToJson(account_);
    if (!account_.folder.empty()) a.object["folder"] = json::Str(account_.folder);
    v.object["account"] = a;
    if (!WriteSecret(Settings::Directory() / L"cloud.dat", json::Dump(v))) log::Write("cloud: the account cannot be saved");
}

void Cloud::Take(Account account) {
    account_ = std::move(account);
    pending_ = Account();
    error_.clear();
    signInError_.clear();
    strangers_ = 0;
    lastSync_ = 0;
    devices_.clear();
    SaveAccount();
    kicked_ = true;
    wake_.notify_all();
}

json::Value Cloud::Export() {
    std::lock_guard lock(mutex_);
    // A folder is a matter of this computer.
    return account_.kind == "folder" || !account_.modified ? json::Obj() : ToJson(account_);
}

void Cloud::Merge(const json::Value& remote) {
    Account a;
    if (!remote.get("kind") || !FromJson(remote, a) || a.kind == "folder") return;
    {
        std::lock_guard lock(mutex_);
        if (account_.kind == "folder" || a.modified <= account_.modified || a.modified > NowMs() + 24 * 3600 * 1000) return;
        if (a.kind == account_.kind) a.folder = account_.folder;
        Take(std::move(a));
    }
    log::Write("cloud: account taken over from a paired device");
    if (onAccount) onAccount();   // the others hear of it, too
}

// ---------------------------------------------------------------- settings window

std::string Cloud::State() {
    std::lock_guard lock(mutex_);
    json::Value v = json::Obj();
    v.object["ok"] = json::Flag(true);
    v.object["kind"] = json::Str(account_.kind);
    v.object["url"] = json::Str(account_.url);
    v.object["user"] = json::Str(account_.user);
    v.object["email"] = json::Str(account_.email);
    v.object["folder"] = json::Str(account_.folder);
    v.object["password"] = json::Str(ShownPassword(account_.password));
    v.object["on"] = json::Flag(on_);
    v.object["busy"] = json::Flag(busy_);
    v.object["error"] = json::Str(error_);
    v.object["strangers"] = json::Num(strangers_);
    v.object["lastSync"] = json::Num(lastSync_);
    v.object["words"] = json::Num(double(count_));
    v.object["pending"] = json::Str(pending_.kind);
    v.object["signIn"] = json::Flag(waiting_);
    v.object["signInError"] = json::Str(signInError_);
    v.object["canGoogle"] = json::Flag(google::CanSignIn());
    v.object["hasICloud"] = json::Flag(HasICloudDrive());
    json::Value devices = json::Arr();
    for (const auto& [id, d] : devices_) {
        json::Value one = json::Obj();
        one.object["name"] = json::Str(d.first);
        one.object["time"] = json::Num(d.second);
        devices.array.push_back(one);
    }
    v.object["devices"] = devices;
    return json::Dump(v);
}

// Looks into the storage. An empty one takes the typed password or a new one; when other devices
// are there already it has to be theirs.
std::string Cloud::TryAccount(Account account, const std::string& typed) {
    std::string own, before;
    {
        std::lock_guard lock(mutex_);
        own = id_;
        before = account_.password;
    }
    const std::string wanted = CleanPassword(typed);
    if (!typed.empty() && wanted.empty()) return "password-typo";
    const auto drive = OpenDrive(account);
    if (!drive) return "bad-request";
    std::vector<Entry> files;
    std::string problem = drive->List(files);
    if (problem.empty() && files.empty()) problem = drive->List(files);   // the folder may just have been made
    if (!problem.empty()) return problem;
    std::erase_if(files, [&](const Entry& e) { return IdOf(e.name) == own; });
    std::string password;
    if (files.empty()) {
        password = !wanted.empty() ? wanted : !before.empty() ? before : MakePassword(crypto::Random(kPasswordLength - 1).data());
    } else {
        bool read = false;
        for (const Entry& e : files) {
            std::string data, text;
            problem = drive->Get(e, data);
            if (!problem.empty()) continue;
            read = true;
            for (const std::string& p : {wanted, wanted.empty() ? before : std::string()})
                if (!p.empty() && OpenFile(p, e.name, data, text) == Opened::Yes) password = p;
            if (!password.empty()) break;
        }
        if (!read) return problem;
        if (password.empty()) {
            std::lock_guard lock(mutex_);
            pending_ = account;
            return wanted.empty() ? "need-password" : "password";
        }
    }
    account.password = password;
    account.modified = NowMs();
    {
        std::lock_guard lock(mutex_);
        on_ = true;
        Take(std::move(account));
    }
    log::Write("cloud: connected");
    if (onAccount) onAccount();
    return "";
}

std::string Cloud::Connect(const json::Value& request) {
    Account a;
    {
        std::lock_guard lock(mutex_);
        if (request.get("kind")) {
            a.kind = json::Text(request, "kind");
            a.url = json::Text(request, "url");
            a.user = json::Text(request, "user");
            a.pass = json::Text(request, "pass");
            a.folder = json::Text(request, "folder");
            // The password field is shown empty: untouched, it stays.
            if (a.kind == "webdav" && a.pass.empty() && a.url == account_.url && a.user == account_.user) a.pass = account_.pass;
        } else {
            a = pending_;
        }
    }
    if (a.kind == "webdav") {
        if (a.url.find("://") == std::string::npos) a.url = "https://" + a.url;
        http::Url url;
        if (!http::Parse(a.url, url)) return Answer("url");
        if (!url.secure && !http::IsNearby(url.host)) return Answer("insecure");
        if (a.user.empty() || a.pass.empty()) return Answer("auth");
    } else if (a.kind == "folder" && a.folder.empty()) {
        return Answer("path");
    } else if (a.kind.empty()) {
        return Answer("bad-request");
    }
    return Answer(TryAccount(a, json::Text(request, "password")));
}

std::string Cloud::Disconnect() {
    Account old;
    {
        std::lock_guard lock(mutex_);
        old = account_;
        Account none;
        none.modified = NowMs();
        const bool shared = account_.kind != "folder";
        if (!shared) none.modified = 0;   // the others may be somewhere else
        Take(none);
    }
    if (old.kind == "gdrive") google::Revoke(old.refresh);
    if (onAccount) onAccount();
    return Answer("");
}

std::string Cloud::StartAgain() {
    Account a;
    {
        std::lock_guard lock(mutex_);
        a = pending_.kind.empty() ? account_ : pending_;
    }
    const auto drive = OpenDrive(a);
    if (!drive) return Answer("bad-request");
    {
        std::lock_guard round(roundMutex_);
        std::vector<Entry> files;
        std::string problem = drive->List(files);
        for (const Entry& e : files) {
            if (!problem.empty()) break;
            problem = drive->Remove(e);
            if (problem == "gone") problem.clear();
        }
        if (!problem.empty()) return Answer(problem);
        a.password = MakePassword(crypto::Random(kPasswordLength - 1).data());
        a.modified = NowMs();
        std::lock_guard lock(mutex_);
        on_ = true;
        Take(a);
    }
    if (onAccount) onAccount();
    return Answer("");
}

void Cloud::SwitchOn(bool on) {
    std::lock_guard lock(mutex_);
    on_ = on;
    error_.clear();
    SaveAccount();
    kicked_ = on;
    wake_.notify_all();
}

void Cloud::SyncNow() {
    dirtySince_ = GetTickCount64() | 1;
    std::lock_guard lock(mutex_);
    kicked_ = true;
    wake_.notify_all();
}

// ---------------------------------------------------------------- Google

void Cloud::Stop() {
    std::lock_guard lock(signInMutex_);
    cancel_ = true;
    if (signIn_.joinable()) signIn_.join();
    cancel_ = false;
}

void Cloud::CancelSignIn() {
    Stop();
    std::lock_guard lock(mutex_);
    signInError_.clear();
}

std::string Cloud::SignIn() {
    if (!google::CanSignIn()) return Answer("no-client");
    Stop();
    std::string redirect;
    const uintptr_t listener = loopback::Open(redirect);
    if (listener == loopback::kNone) return Answer("listen");
    const std::string state = loopback::RandomText(24), verifier = loopback::RandomText(48);
    {
        std::lock_guard lock(mutex_);
        signInError_.clear();
    }
    std::lock_guard lock(signInMutex_);
    waiting_ = true;
    signIn_ = std::thread([this, listener, redirect, state, verifier] {
        Account account;
        const std::string problem = loopback::Await(listener, state, cancel_, "已登录 Google Drive", [&](const loopback::Query& query) {
            return google::Exchange(query.at("code"), redirect, verifier, account);
        });
        std::string error = problem;
        if (problem.empty() && !cancel_ && !account.refresh.empty()) {
            error = TryAccount(account, "");
            if (error == "need-password") error.clear();   // the window asks for it
        }
        std::lock_guard done(mutex_);
        signInError_ = error;
        waiting_ = false;
    });
    return "{\"ok\":true,\"url\":" + json::Quote(google::AuthorizeUrl(redirect, state, verifier)) + "}";
}

// ---------------------------------------------------------------- memory

void Cloud::LoadMemory() {
    memory_ = Memory();
    json::Value v;
    if (!json::Parse(ReadAll(Folder() / L"state.json"), v)) return;
    memory_.account = json::Text(v, "account");
    memory_.count = size_t(NumberOf(v, "count"));
    memory_.lastSync = NumberOf(v, "lastSync");
    memory_.uploaded = v.get("uploaded") && v.get("uploaded")->asBool(false);
    if (const json::Value* tags = v.get("tags"))
        for (const auto& [name, tag] : tags->object) memory_.tags[name] = tag.asString("");
    if (const json::Value* devices = v.get("devices"))
        for (const auto& [id, d] : devices->object) memory_.devices[id] = {json::Text(d, "name"), NumberOf(d, "time")};
    // Without these two, everything has to be read and compared again.
    if (!LoadKnown(ReadAll(Folder() / L"known.bin"), memory_.known) || !Read(ReadAll(Folder() / L"mine.txt"), memory_.mine)) {
        const std::string account = memory_.account;
        memory_ = Memory();
        memory_.account = account;
    }
}

void Cloud::SaveMemory(bool words) {
    std::error_code ec;
    fs::create_directories(Folder(), ec);
    json::Value v = json::Obj(), tags = json::Obj(), devices = json::Obj();
    v.object["account"] = json::Str(memory_.account);
    v.object["count"] = json::Num(double(memory_.count));
    v.object["lastSync"] = json::Num(memory_.lastSync);
    v.object["uploaded"] = json::Flag(memory_.uploaded);
    for (const auto& [name, tag] : memory_.tags) tags.object[name] = json::Str(tag);
    for (const auto& [id, d] : memory_.devices) {
        json::Value one = json::Obj();
        one.object["name"] = json::Str(d.first);
        one.object["time"] = json::Num(d.second);
        devices.object[id] = one;
    }
    v.object["tags"] = tags;
    v.object["devices"] = devices;
    // What it knows first: a tag without it would keep words from being read ever again.
    if (words && !(WriteAll(Folder() / L"known.bin", SaveKnown(memory_.known)) && WriteAll(Folder() / L"mine.txt", Write(memory_.mine)))) return;
    WriteAll(Folder() / L"state.json", json::Dump(v));
}

// ---------------------------------------------------------------- one round

// Reads what the others wrote, merges it, writes what is new here. `words`: something was typed here.
std::string Cloud::Round(const Account& account, bool words) {
    std::lock_guard round(roundMutex_);
    const std::string print = Fingerprint(account);
    if (memory_.account != print) {
        memory_ = Memory();
        memory_.account = print;
    }
    std::string id;
    {
        std::lock_guard lock(mutex_);
        id = id_;
    }
    const std::string all = id + ".all.ayw", fresh = id + ".new.ayw";
    if (!drive_ || !(driveFor_ == account)) {   // it keeps the pass Google gives for an hour
        drive_ = OpenDrive(account);
        driveFor_ = account;
    }
    Drive* const drive = drive_.get();
    std::vector<Entry> files;
    if (std::string problem = drive->List(files); !problem.empty()) return problem;

    const auto has = [&](const std::string& name) { return std::any_of(files.begin(), files.end(), [&](const Entry& e) { return e.name == name; }); };
    if (memory_.uploaded && !has(all)) memory_.uploaded = false;   // somebody emptied the folder
    const bool first = !memory_.uploaded;

    struct Incoming {
        Entry entry;
        Words words;
        std::vector<Row> news;
    };
    std::vector<Incoming> incoming;
    std::string later;   // a file that could not be read this time
    for (const Entry& e : files) {
        // The own files matter when this computer has forgotten what is in them.
        const bool own = IdOf(e.name) == id;
        if (own && !memory_.known.empty()) continue;
        if (const auto it = memory_.tags.find(e.name); it != memory_.tags.end() && it->second == e.tag) continue;
        if (const auto it = memory_.strangers.find(e.name); it != memory_.strangers.end() && it->second == e.tag) continue;
        std::string data, payload, text;
        const std::string problem = drive->Get(e, data);
        if (problem == "gone") continue;
        if (!problem.empty()) {
            if (own) return problem;   // it must not be written over before it was read
            later = problem;
            continue;
        }
        const Opened opened = OpenFile(account.password, e.name, data, payload);
        if (opened == Opened::OtherPassword) {
            if (!own) memory_.strangers[e.name] = e.tag;
            continue;
        }
        Incoming in;
        if (opened != Opened::Yes || !Unsqueeze(payload, text) || !Read(text, in.words)) {
            later = "damaged";   // half-written; it is read again next time
            continue;
        }
        memory_.strangers.erase(e.name);
        in.entry = e;
        in.news = News(in.words, memory_.known);
        if (!own) memory_.devices[IdOf(e.name)] = {in.words.name, std::max(in.words.time, memory_.devices[IdOf(e.name)].second)};
        incoming.push_back(std::move(in));
    }
    std::erase_if(memory_.strangers, [&](const auto& s) { return !has(s.first); });
    std::erase_if(memory_.devices, [&](const auto& d) {
        return std::none_of(files.begin(), files.end(), [&](const Entry& e) { return IdOf(e.name) == d.first; });
    });

    const bool news = std::any_of(incoming.begin(), incoming.end(), [](const Incoming& in) { return !in.news.empty(); });
    const fs::path sync = host_.RimeUserDir() / L"sync";
    Words own;
    if (news || words || first) {
        std::error_code ec;
        RemoveIncoming(sync);
        for (const Incoming& in : incoming) {
            if (in.news.empty()) continue;
            Words some;
            some.tick = in.words.tick;
            some.name = in.words.name;
            some.time = in.words.time;
            some.rows = in.news;
            const fs::path dir = sync / Utf8ToWide("cloud-" + in.entry.name.substr(0, 20));
            fs::create_directories(dir, ec);
            if (!WriteAll(dir / kSnapshot, ToSnapshot(some, in.entry.name.substr(0, 16)))) {
                RemoveIncoming(sync);
                return "disk";
            }
        }
        const bool merged = host_.SyncUserData(std::chrono::seconds(150));
        RemoveIncoming(sync);
        if (!merged) return "engine";
        const std::string installation = OwnInstallationId(host_.RimeUserDir());
        if (installation.empty() || !FromSnapshot(ReadAll(sync / Utf8ToWide(installation) / kSnapshot), own)) return "engine";
    }
    for (const Incoming& in : incoming) {
        Remember(memory_.known, in.words.rows);
        memory_.tags[in.entry.name] = in.entry.tag;
    }

    if (news || words || first) {
        // The dictionary here was lost or started anew: the storage has more than there is here.
        if (memory_.count > 200 && own.rows.size() < memory_.count / 2) {
            log::Write("cloud: the dictionary shrank; reading everything again");
            const auto devices = memory_.devices;
            memory_ = Memory();
            memory_.account = print;
            memory_.devices = devices;
            SaveMemory(true);
            return "again";
        }
        own.name = deviceName ? deviceName() : std::string();
        own.time = NowMs();
        const std::vector<Row> changed = Changed(own, memory_.known);
        const auto put = [&](const std::string& name, const Words& what) {
            const std::string data = SealFile(account.password, name, Squeeze(Write(what)));
            return data.empty() ? std::string("engine") : drive->Put(name, data);
        };
        if (first || !changed.empty()) {
            Words mine = memory_.mine;
            mine.name = own.name;
            mine.time = own.time;
            Overlay(mine, changed, own.tick);
            if (first || mine.rows.size() > std::max<size_t>(1000, own.rows.size() / 4)) {
                if (std::string problem = put(all, Full(own, memory_.mine, changed)); !problem.empty()) return problem;
                memory_.uploaded = true;
                mine.rows.clear();
                // The words are in `.all` now, whatever becomes of this one.
                Remember(memory_.known, changed);
                memory_.mine = mine;
                SaveMemory(true);
                if (has(fresh)) {
                    if (std::string problem = put(fresh, mine); !problem.empty()) return problem;
                }
            } else {
                if (std::string problem = put(fresh, mine); !problem.empty()) return problem;
                Remember(memory_.known, changed);
                memory_.mine = mine;
            }
            log::Write("cloud: " + std::to_string(changed.size()) + " words sent");
        }
        memory_.count = own.rows.size();
    }
    if (news) log::Write("cloud: new words from other devices");
    memory_.lastSync = NowMs();
    SaveMemory(news || words || first || !incoming.empty());
    {
        std::lock_guard lock(mutex_);
        if (Fingerprint(account_) == print) {
            strangers_ = int(memory_.strangers.size());
            lastSync_ = memory_.lastSync;
            devices_ = memory_.devices;
            count_ = memory_.count;
        }
    }
    return later;
}

// ---------------------------------------------------------------- when

void Cloud::KeyPressed() {
    const uint64_t now = GetTickCount64(), before = lastKey_.exchange(now);
    if (now - before > kActive) wake_.notify_all();   // somebody is back: look at once
}

void Cloud::WordsChanged() {
    uint64_t none = 0;
    if (dirtySince_.compare_exchange_strong(none, GetTickCount64() | 1)) wake_.notify_all();
}

void Cloud::Start() {
    {
        std::lock_guard lock(mutex_);
        json::Value v;
        if (json::Parse(ReadSecret(Settings::Directory() / L"cloud.dat"), v)) {
            id_ = json::Text(v, "id");
            on_ = !v.get("on") || v.get("on")->asBool(true);
            Account a;
            if (const json::Value* saved = v.get("account"); saved && FromJson(*saved, a)) {
                a.folder = json::Text(*saved, "folder");
                account_ = a;
            }
        }
        if (!IsWordsFile(id_ + ".all.ayw")) id_ = crypto::Hex(crypto::Random(8));   // saved with the account
    }
    LoadMemory();
    if (memory_.account == Fingerprint(account_)) {
        lastSync_ = memory_.lastSync;
        devices_ = memory_.devices;
        count_ = memory_.count;
    }
    lastKey_ = GetTickCount64();
    running_ = true;
    thread_ = std::thread([this] { Run(); });
}

void Cloud::Shutdown() {
    Stop();
    {
        std::lock_guard lock(mutex_);
        running_ = false;
    }
    wake_.notify_all();
    if (thread_.joinable()) thread_.join();
}

void Cloud::Run() {
    // Whatever was typed when it last ran and did not go out any more.
    dirtySince_ = GetTickCount64() | 1;
    uint64_t looked = 0, retry = 0;
    std::unique_lock lock(mutex_);
    while (running_) {
        const bool works = on_ && !account_.kind.empty();
        const uint64_t now = GetTickCount64(), key = lastKey_, dirty = dirtySince_;
        bool due = kicked_;
        uint64_t wait = kLookIdle;
        if (works && !due) {
            uint64_t next = looked + (now - key < kActive ? kLookActive : kLookIdle);
            if (dirty) next = std::min(next, std::max(looked + kSettled, std::min(key + kSettled, dirty + kAtLeastEvery)));
            if (retry) next = looked + retry;
            due = now >= next;
            wait = due ? 0 : next - now;
        }
        if (!works || !due) {
            wake_.wait_for(lock, std::chrono::milliseconds(std::clamp<uint64_t>(wait, 200, 5'000)));
            continue;
        }
        kicked_ = false;
        busy_ = true;
        const Account account = account_;
        lock.unlock();
        // Words are only fetched from the engine when somebody pauses.
        const bool words = dirty != 0;
        dirtySince_ = 0;
        std::string problem = Round(account, words);
        if (problem == "again") problem = Round(account, true);
        if (!problem.empty() && words) {
            uint64_t none = 0;
            dirtySince_.compare_exchange_strong(none, dirty);
        }
        lock.lock();
        busy_ = false;
        looked = GetTickCount64();
        if (!(account == account_)) {
            retry = 0;
            continue;
        }
        if (problem == "engine" && retry < kFirstRetry) {   // still starting, or somebody types on and on
            retry = retry ? kFirstRetry : kEngineRetry;
            continue;
        }
        if (problem != error_ && !problem.empty()) log::Write("cloud: " + problem);
        error_ = problem;
        const bool lasting = problem == "auth" || problem == "forbidden" || problem == "path" || problem == "quota" || problem == "api";
        retry = problem.empty() ? 0 : lasting ? kLastRetry : std::clamp(retry * 2, kFirstRetry, kLastRetry);
    }
}

}  // namespace ayime
