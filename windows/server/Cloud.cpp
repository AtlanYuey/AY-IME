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
#include "Snapshots.h"
#include "Loopback.h"
#include "Settings.h"
#include "Sync.h"

namespace fs = std::filesystem;

namespace ayime {

using namespace cloud;

namespace {

constexpr size_t kMaxPlaces = 16;
constexpr uint64_t kSettled = 15'000;        // after the last key
constexpr uint64_t kConfigSettled = 2'000;   // after a change of the settings
constexpr uint64_t kAtLeastEvery = 600'000;  // while somebody types on and on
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

fs::path Cloud::Folder() { return Settings::Directory() / L"cloud"; }

json::Value Cloud::ToJson(const Account& a) {
    json::Value v = json::Obj();
    v.object["kind"] = json::Str(a.kind);
    v.object["modified"] = json::Num(a.modified);
    const std::pair<const char*, const std::string*> fields[] = {{"url", &a.url}, {"user", &a.user}, {"pass", &a.pass}, {"client", &a.client},
                                                                 {"refresh", &a.refresh}, {"email", &a.email}, {"password", &a.password}};
    for (const auto& [name, text] : fields)
        if (!text->empty()) v.object[name] = json::Str(*text);
    if (a.deleted) v.object["deleted"] = json::Flag(true);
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
    a.deleted = v.get("deleted") && v.get("deleted")->asBool(false);
    for (const std::string* s : {&a.url, &a.user, &a.pass, &a.client, &a.refresh, &a.email})
        if (s->size() > 4096) return false;
    if (a.deleted) return a.kind == "webdav" || a.kind == "gdrive" || a.kind == "icloud";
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

std::string Cloud::Slot(const Account& a) {
    const auto lower = [](std::string s) {
        for (char& c : s) if (c >= 'A' && c <= 'Z') c += 'a' - 'A';
        return s;
    };
    std::string url = lower(a.url);
    while (!url.empty() && url.back() == '/') url.pop_back();
    std::string text = a.kind + "\n" + url + "\n" + a.user + "\n" + lower(a.email);
    if (a.kind == "folder") text += "\n" + a.folder;
    return crypto::Hex(crypto::Sha256(text)).substr(0, 16);
}

void Cloud::SaveAccounts() {
    json::Value v = json::Obj(), accounts = json::Arr(), off = json::Arr();
    for (const auto& [slot, p] : places_) {
        json::Value a = ToJson(p.account);
        if (!p.account.folder.empty()) a.object["folder"] = json::Str(p.account.folder);
        accounts.array.push_back(std::move(a));
        if (!p.on) off.array.push_back(json::Str(slot));
    }
    v.object["id"] = json::Str(id_);
    v.object["accounts"] = std::move(accounts);
    v.object["off"] = std::move(off);
    if (!WriteSecret(Settings::Directory() / L"cloud.dat", json::Dump(v))) log::Write("cloud: the accounts cannot be saved");
}

void Cloud::Take(Account account) {
    const std::string slot = Slot(account);
    Place p;   // how it was doing with another password says nothing
    p.on = !places_.count(slot) || places_[slot].on;
    if (account.kind == "icloud" && account.folder.empty() && places_.count(slot)) account.folder = places_[slot].account.folder;
    p.account = std::move(account);
    if (p.account.deleted) untidy_ = true;
    places_[slot] = std::move(p);
    for (auto& [_, other] : places_) other.config = true;   // the others hear of it there, too
    SaveAccounts();
    wake_.notify_all();
}

void Cloud::Export(json::Value& into) {
    std::lock_guard lock(mutex_);
    json::Value all = json::Arr();
    const Account* last = nullptr;
    for (const auto& [_, p] : places_) {
        if (p.account.kind == "folder") continue;   // a matter of this computer
        all.array.push_back(ToJson(p.account));
        if (!p.account.deleted && (!last || p.account.modified > last->modified)) last = &p.account;
    }
    if (last) into.object["cloud"] = ToJson(*last);
    into.object["clouds"] = std::move(all);
}

void Cloud::Merge(const json::Value& remote) {
    json::Value heard = remote.get("clouds") ? *remote.get("clouds") : json::Arr();
    if (!remote.get("clouds") && remote.get("cloud")) heard.array.push_back(*remote.get("cloud"));
    bool changed = false;
    {
        std::lock_guard lock(mutex_);
        for (const json::Value& one : heard.array) {
            Account a;
            if (!FromJson(one, a) || a.kind == "folder" || a.modified <= 0 || a.modified > NowMs() + 24 * 3600 * 1000) continue;
            const auto known = places_.find(Slot(a));
            if (known == places_.end() ? places_.size() >= kMaxPlaces : a.modified <= known->second.account.modified) continue;
            Take(std::move(a));
            changed = true;
        }
    }
    if (!changed) return;
    log::Write("cloud: accounts taken over from another device");
    if (onAccount) onAccount();   // the others hear of it, too
}

// ---------------------------------------------------------------- settings window

std::string Cloud::State() {
    std::lock_guard lock(mutex_);
    json::Value v = json::Obj(), accounts = json::Arr();
    v.object["ok"] = json::Flag(true);
    v.object["pending"] = json::Str(pending_.kind);
    v.object["signIn"] = json::Flag(waiting_);
    v.object["signInError"] = json::Str(signInError_);
    v.object["canGoogle"] = json::Flag(google::CanSignIn());
    v.object["hasICloud"] = json::Flag(HasICloudDrive());
    for (const auto& [slot, p] : places_) {
        if (p.account.deleted) continue;
        json::Value a = json::Obj(), devices = json::Arr();
        a.object["id"] = json::Str(slot);
        a.object["kind"] = json::Str(p.account.kind);
        a.object["url"] = json::Str(p.account.url);
        a.object["user"] = json::Str(p.account.user);
        a.object["email"] = json::Str(p.account.email);
        a.object["folder"] = json::Str(p.account.folder);
        a.object["password"] = json::Str(ShownPassword(p.account.password));
        a.object["on"] = json::Flag(p.on);
        a.object["busy"] = json::Flag(p.busy);
        a.object["error"] = json::Str(p.error);
        a.object["strangers"] = json::Num(p.strangers);
        a.object["lastSync"] = json::Num(p.lastSync);
        a.object["words"] = json::Num(double(p.count));
        for (const auto& [id, d] : p.devices) {
            json::Value one = json::Obj();
            one.object["name"] = json::Str(d.first);
            one.object["time"] = json::Num(d.second);
            devices.array.push_back(std::move(one));
        }
        a.object["devices"] = std::move(devices);
        accounts.array.push_back(std::move(a));
    }
    v.object["accounts"] = std::move(accounts);
    return json::Dump(v);
}

// Looks into the storage. An empty one takes the typed password, that of the other storages or a
// new one; when other devices are there already it has to be theirs.
std::string Cloud::TryAccount(Account account, const std::string& typed) {
    std::string own;
    std::vector<std::string> known;   // the one it had, then the newest first
    {
        std::lock_guard lock(mutex_);
        own = id_;
        std::vector<const Account*> all;
        const std::string slot = Slot(account);
        for (const auto& [_, p] : places_)
            if (!p.account.deleted) all.push_back(&p.account);
        std::sort(all.begin(), all.end(), [](const Account* a, const Account* b) { return a->modified > b->modified; });
        std::stable_partition(all.begin(), all.end(), [&](const Account* a) { return Slot(*a) == slot; });
        for (const Account* a : all) known.push_back(a->password);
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
        password = !wanted.empty() ? wanted : !known.empty() ? known.front() : MakePassword(crypto::Random(kPasswordLength - 1).data());
    } else {
        bool read = false;
        for (const Entry& e : files) {
            std::string data, text;
            problem = drive->Get(e, data);
            if (!problem.empty()) continue;
            read = true;
            for (const std::string& p : wanted.empty() ? known : std::vector<std::string>{wanted})
                if (OpenFile(p, e.name, data, text) == Opened::Yes) password = p;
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
    Keep(std::move(account));
    log::Write("cloud: connected");
    return "";
}

// Somebody connected it here.
void Cloud::Keep(Account account) {
    {
        std::lock_guard lock(mutex_);
        const std::string slot = Slot(account);
        if (const auto p = places_.find(slot); p != places_.end()) account.modified = std::max(account.modified, p->second.account.modified + 1);
        pending_ = Account();
        signInError_.clear();
        Take(std::move(account));
        places_[slot].on = true;
        SaveAccounts();
    }
    if (onAccount) onAccount();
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
            if (const auto p = places_.find(Slot(a)); a.kind == "webdav" && a.pass.empty() && p != places_.end()) a.pass = p->second.account.pass;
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

std::string Cloud::Disconnect(const std::string& slot) {
    {
        std::lock_guard lock(mutex_);
        const auto it = places_.find(slot);
        if (it == places_.end() || it->second.account.deleted) return Answer("bad-request");
        const Account old = it->second.account;
        const bool shared = !it->second.devices.empty();
        if (old.kind == "folder") {   // the others may be somewhere else
            places_.erase(it);
            untidy_ = true;
            SaveAccounts();
        } else {
            Account marker;
            marker.kind = old.kind;
            marker.url = old.url;
            marker.user = old.user;
            marker.email = old.email;
            marker.modified = std::max(NowMs(), old.modified + 1);
            marker.deleted = true;
            Take(std::move(marker));
            leaving_.emplace_back(old, shared);
        }
        wake_.notify_all();
    }
    if (onAccount) onAccount();
    return Answer("");
}

std::string Cloud::StartAgain(const std::string& slot) {
    Account a;
    {
        std::lock_guard lock(mutex_);
        const auto it = places_.find(slot);
        a = slot.empty() ? pending_ : it != places_.end() ? it->second.account : Account();
    }
    const auto drive = OpenDrive(a);
    if (!drive || a.deleted) return Answer("bad-request");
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
    }
    Keep(std::move(a));
    return Answer("");
}

void Cloud::SwitchOn(const std::string& slot, bool on) {
    std::lock_guard lock(mutex_);
    const auto it = places_.find(slot);
    if (it == places_.end()) return;
    it->second.on = on;
    it->second.error.clear();
    it->second.retry = 0;
    it->second.kicked = on;
    SaveAccounts();
    wake_.notify_all();
}

void Cloud::SyncNow() {
    exported_ = false;
    std::lock_guard lock(mutex_);
    for (auto& [_, p] : places_) p.words = p.kicked = true;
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

Cloud::Memory Cloud::LoadMemory(const std::string& slot) const {
    const fs::path folder = Folder() / Utf8ToWide(slot);
    Memory m;
    json::Value v;
    if (!json::Parse(ReadAll(folder / L"state.json"), v)) return m;
    m.account = json::Text(v, "account");
    m.count = size_t(NumberOf(v, "count"));
    m.lastSync = NumberOf(v, "lastSync");
    m.uploaded = v.get("uploaded") && v.get("uploaded")->asBool(false);
    m.told = json::Text(v, "told");
    if (const json::Value* tags = v.get("tags"))
        for (const auto& [name, tag] : tags->object) m.tags[name] = tag.asString("");
    if (const json::Value* devices = v.get("devices"))
        for (const auto& [id, d] : devices->object) m.devices[id] = {json::Text(d, "name"), NumberOf(d, "time")};
    // Without these two, everything has to be read and compared again.
    if (!LoadKnown(ReadAll(folder / L"known.bin"), m.known) || !Read(ReadAll(folder / L"mine.txt"), m.mine)) {
        Memory empty;
        empty.account = m.account;
        return empty;
    }
    return m;
}

void Cloud::SaveMemory(const std::string& slot, const Memory& m, bool words) const {
    const fs::path folder = Folder() / Utf8ToWide(slot);
    std::error_code ec;
    fs::create_directories(folder, ec);
    json::Value v = json::Obj(), tags = json::Obj(), devices = json::Obj();
    v.object["account"] = json::Str(m.account);
    v.object["count"] = json::Num(double(m.count));
    v.object["lastSync"] = json::Num(m.lastSync);
    v.object["uploaded"] = json::Flag(m.uploaded);
    v.object["told"] = json::Str(m.told);
    for (const auto& [name, tag] : m.tags) tags.object[name] = json::Str(tag);
    for (const auto& [id, d] : m.devices) {
        json::Value one = json::Obj();
        one.object["name"] = json::Str(d.first);
        one.object["time"] = json::Num(d.second);
        devices.object[id] = one;
    }
    v.object["tags"] = tags;
    v.object["devices"] = devices;
    // What it knows first: a tag without it would keep words from being read ever again.
    if (words && !(WriteAll(folder / L"known.bin", SaveKnown(m.known)) && WriteAll(folder / L"mine.txt", Write(m.mine)))) return;
    WriteAll(folder / L"state.json", json::Dump(v));
}

// Notes on a storage that is gone go too. Those of earlier versions, with a single storage, lay in
// the folder itself.
void Cloud::Tidy() {
    std::error_code ec;
    std::vector<std::string> wanted;
    {
        std::lock_guard lock(mutex_);
        for (const auto& [slot, p] : places_)
            if (!p.account.deleted) wanted.push_back(slot);
    }
    if (json::Value v; json::Parse(ReadAll(Folder() / L"state.json"), v)) {
        std::string slot;
        {
            std::lock_guard lock(mutex_);
            for (const auto& [name, p] : places_)
                if (!p.account.deleted && Fingerprint(p.account) == json::Text(v, "account")) slot = name;
        }
        const fs::path to = Folder() / Utf8ToWide(slot);
        const bool moves = !slot.empty() && !fs::exists(to, ec);
        if (moves) fs::create_directories(to, ec);
        for (const wchar_t* name : {L"known.bin", L"mine.txt", L"state.json"}) {
            if (moves) MoveFileExW((Folder() / name).c_str(), (to / name).c_str(), MOVEFILE_REPLACE_EXISTING);
            fs::remove(Folder() / name, ec);
        }
    }
    std::vector<fs::path> gone;
    for (fs::directory_iterator it(Folder(), ec), end; !ec && it != end; it.increment(ec)) {
        const std::string name = WideToUtf8(it->path().filename().wstring());
        if (IsOurFile(name + ".all.ayw") && std::find(wanted.begin(), wanted.end(), name) == wanted.end()) gone.push_back(it->path());
    }
    for (const auto& dir : gone) fs::remove_all(dir, ec);
    std::lock_guard round(roundMutex_);
    std::erase_if(memories_, [&](const auto& m) { return std::find(wanted.begin(), wanted.end(), m.first) == wanted.end(); });
    std::erase_if(drives_, [&](const auto& d) { return std::find(wanted.begin(), wanted.end(), d.first) == wanted.end(); });
}

// ---------------------------------------------------------------- the configuration

// Everything that is set up, apart from the words. Of each item the last change counts, as between
// devices in the same network.
json::Value Cloud::OwnConfig() {
    json::Value v = config ? config() : json::Obj();
    Export(v);
    v.object.erase("cloud");
    v.object["v"] = json::Num(1);
    v.object["name"] = json::Str(deviceName ? deviceName() : std::string());
    return v;
}

std::string Cloud::TellConfig(const Account& account, Drive& drive, const json::Value& what) {
    std::string own;
    {
        std::lock_guard lock(mutex_);
        own = id_ + ".cfg.ayw";
    }
    json::Value v = what;
    v.object["time"] = json::Num(NowMs());
    const std::string data = SealFile(account.password, own, Squeeze(json::Dump(v)));
    return data.empty() ? std::string("engine") : drive.Put(own, data);
}

std::string Cloud::ConfigRound(const std::string& slot, const Account& account, Drive& drive, const std::vector<Entry>& files, Memory& memory) {
    std::string own;
    {
        std::lock_guard lock(mutex_);
        own = id_ + ".cfg.ayw";
    }
    bool isThere = false;
    for (const Entry& e : files) {
        if (!IsConfigFile(e.name)) continue;
        if (e.name == own) {
            isThere = true;
            continue;
        }
        if (const auto it = memory.tags.find(e.name); it != memory.tags.end() && it->second == e.tag) continue;
        std::string data, payload, text;
        if (!drive.Get(e, data).empty()) continue;   // read next time
        const Opened opened = OpenFile(account.password, e.name, data, payload);
        if (opened != Opened::Yes && opened != Opened::OtherPassword) continue;
        json::Value v;
        if (opened == Opened::Yes) {
            if (!Unsqueeze(payload, text) || !json::Parse(text, v)) continue;
            if (onConfig) onConfig(v);
            Merge(v);
        }
        memory.tags[e.name] = e.tag;
    }
    {   // another device may just have said that this storage is no longer used
        std::lock_guard lock(mutex_);
        const auto it = places_.find(slot);
        if (it == places_.end() || !it->second.Works() || !(it->second.account == account)) return "stale";
        it->second.config = false;
    }
    const json::Value mine = OwnConfig();
    const std::string mark = crypto::Hex(crypto::Sha256(json::Dump(mine))).substr(0, 24);
    if (isThere && memory.told == mark) return "";
    const std::string problem = TellConfig(account, drive, mine);
    if (problem.empty()) memory.told = mark;
    return problem;
}

// ---------------------------------------------------------------- one round

Drive* Cloud::DriveFor(const std::string& slot, const Account& account) {
    auto& [whose, drive] = drives_[slot];
    if (!drive || !(whose == account)) {
        drive = OpenDrive(account);
        whose = account;
    }
    return drive.get();
}

// Reads what the others wrote, merges it, writes what is new here. `words`: something was typed
// here; `news`: words came from there, and the other storages have to hear of them.
std::string Cloud::Round(const std::string& slot, const Account& account, bool words, bool& news) {
    std::lock_guard round(roundMutex_);
    const std::string print = Fingerprint(account);
    if (!memories_.count(slot)) memories_[slot] = LoadMemory(slot);
    Memory& memory = memories_[slot];
    if (memory.account != print) {
        memory = Memory();
        memory.account = print;
    }
    std::string id;
    {
        std::lock_guard lock(mutex_);
        id = id_;
    }
    const std::string all = id + ".all.ayw", fresh = id + ".new.ayw";
    Drive* const drive = DriveFor(slot, account);
    if (!drive) return "server";
    std::vector<Entry> files;
    if (std::string problem = drive->List(files); !problem.empty()) return problem;
    // Before the words, which wait until nobody types.
    if (std::string problem = ConfigRound(slot, account, *drive, files, memory); !problem.empty()) return problem;
    std::erase_if(memory.tags, [&](const auto& t) {
        return IsConfigFile(t.first) && std::none_of(files.begin(), files.end(), [&](const Entry& e) { return e.name == t.first; });
    });
    std::erase_if(files, [](const Entry& e) { return IsConfigFile(e.name); });

    const auto has = [&](const std::string& name) { return std::any_of(files.begin(), files.end(), [&](const Entry& e) { return e.name == name; }); };
    if (memory.uploaded && !has(all)) memory.uploaded = false;   // somebody emptied the folder
    const bool first = !memory.uploaded;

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
        if (own && !memory.known.empty()) continue;
        if (const auto it = memory.tags.find(e.name); it != memory.tags.end() && it->second == e.tag) continue;
        if (const auto it = memory.strangers.find(e.name); it != memory.strangers.end() && it->second == e.tag) continue;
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
            if (!own) memory.strangers[e.name] = e.tag;
            continue;
        }
        Incoming in;
        if (opened != Opened::Yes || !Unsqueeze(payload, text) || !Read(text, in.words)) {
            later = "damaged";   // half-written; it is read again next time
            continue;
        }
        memory.strangers.erase(e.name);
        in.entry = e;
        in.news = News(in.words, memory.known);
        if (!own) memory.devices[IdOf(e.name)] = {in.words.name, std::max(in.words.time, memory.devices[IdOf(e.name)].second)};
        incoming.push_back(std::move(in));
    }
    std::erase_if(memory.strangers, [&](const auto& s) { return !has(s.first); });
    std::erase_if(memory.devices, [&](const auto& d) {
        return std::none_of(files.begin(), files.end(), [&](const Entry& e) { return IdOf(e.name) == d.first; });
    });

    news = std::any_of(incoming.begin(), incoming.end(), [](const Incoming& in) { return !in.news.empty(); });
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
        // Another storage may just have needed the same export.
        if (news || !exported_) {
            exported_ = true;   // what is typed from now on is missing in it
            const bool merged = host_.SyncUserData(std::chrono::seconds(150));
            RemoveIncoming(sync);
            if (!merged) {
                exported_ = false;
                return "engine";
            }
        }
        const std::string installation = OwnInstallationId(host_.RimeUserDir());
        if (installation.empty() || !FromSnapshot(ReadAll(snapshots::Exported(host_.RimeUserDir()) / kSnapshot), own)) return "engine";
    }
    for (const Incoming& in : incoming) {
        Remember(memory.known, in.words.rows);
        memory.tags[in.entry.name] = in.entry.tag;
    }

    if (news || words || first) {
        // The dictionary here was lost or started anew: the storage has more than there is here.
        if (memory.count > 200 && own.rows.size() < memory.count / 2) {
            log::Write("cloud: the dictionary shrank; reading everything again");
            Memory empty;
            empty.account = print;
            empty.devices = memory.devices;
            memory = std::move(empty);
            SaveMemory(slot, memory, true);
            return "again";
        }
        own.name = deviceName ? deviceName() : std::string();
        own.time = NowMs();
        const std::vector<Row> changed = Changed(own, memory.known);
        const auto put = [&](const std::string& name, const Words& what) {
            const std::string data = SealFile(account.password, name, Squeeze(Write(what)));
            return data.empty() ? std::string("engine") : drive->Put(name, data);
        };
        if (first || !changed.empty()) {
            Words mine = memory.mine;
            mine.name = own.name;
            mine.time = own.time;
            Overlay(mine, changed, own.tick);
            if (first || mine.rows.size() > std::max<size_t>(1000, own.rows.size() / 4)) {
                if (std::string problem = put(all, Full(own, memory.mine, changed)); !problem.empty()) return problem;
                memory.uploaded = true;
                mine.rows.clear();
                // The words are in `.all` now, whatever becomes of this one.
                Remember(memory.known, changed);
                memory.mine = mine;
                SaveMemory(slot, memory, true);
                if (has(fresh)) {
                    if (std::string problem = put(fresh, mine); !problem.empty()) return problem;
                }
            } else {
                if (std::string problem = put(fresh, mine); !problem.empty()) return problem;
                Remember(memory.known, changed);
                memory.mine = mine;
            }
            log::Write("cloud: " + std::to_string(changed.size()) + " words sent");
        }
        memory.count = own.rows.size();
    }
    if (news) log::Write("cloud: new words from other devices");
    memory.lastSync = NowMs();
    SaveMemory(slot, memory, news || words || first || !incoming.empty());
    {
        std::lock_guard lock(mutex_);
        if (const auto it = places_.find(slot); it != places_.end() && Fingerprint(it->second.account) == print) {
            it->second.strangers = int(memory.strangers.size());
            it->second.lastSync = memory.lastSync;
            it->second.devices = memory.devices;
            it->second.count = memory.count;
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
    exported_ = false;
    uint64_t none = 0;
    if (dirtySince_.compare_exchange_strong(none, GetTickCount64() | 1)) wake_.notify_all();
}

void Cloud::ConfigChanged() {
    const uint64_t soon = GetTickCount64() + kConfigSettled;
    std::lock_guard lock(mutex_);
    for (auto& [_, p] : places_) p.config = true;
    configAt_ = soon;
    wake_.notify_all();
}

void Cloud::Start() {
    {
        std::lock_guard lock(mutex_);
        json::Value v;
        if (json::Parse(ReadSecret(Settings::Directory() / L"cloud.dat"), v)) {
            id_ = json::Text(v, "id");
            json::Value saved = v.get("accounts") ? *v.get("accounts") : json::Arr();
            const bool earlier = !v.get("accounts") && v.get("account");   // with a single storage
            if (earlier) saved.array.push_back(*v.get("account"));
            for (const json::Value& one : saved.array) {
                Place p;
                if (!FromJson(one, p.account)) continue;
                p.account.folder = json::Text(one, "folder");
                const std::string slot = Slot(p.account);
                if (earlier) p.on = !v.get("on") || v.get("on")->asBool(true);
                else if (const json::Value* off = v.get("off"))
                    p.on = std::none_of(off->array.begin(), off->array.end(), [&](const json::Value& o) { return o.string == slot; });
                places_[slot] = std::move(p);
            }
        }
        if (!IsOurFile(id_ + ".all.ayw")) id_ = crypto::Hex(crypto::Random(8));   // saved with the accounts
    }
    Tidy();
    for (auto& [slot, p] : places_) {
        if (p.account.deleted) continue;
        const Memory& m = memories_[slot] = LoadMemory(slot);
        if (m.account != Fingerprint(p.account)) continue;
        p.lastSync = m.lastSync;
        p.devices = m.devices;
        p.count = m.count;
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

// When this storage is looked at next.
uint64_t Cloud::Next(const Place& p, uint64_t now) const {
    if (p.kicked) return now;
    if (p.retry) return p.looked + p.retry;
    if (p.words) return now;
    const uint64_t look = p.looked + (now - lastKey_ < kActive ? kLookActive : kLookIdle);
    return p.config ? std::min(look, std::max(now, configAt_)) : look;
}

void Cloud::Run() {
    // Whatever was typed when it last ran and did not go out any more: `words` is set at first.
    std::unique_lock lock(mutex_);
    while (running_) {
        if (!leaving_.empty()) {
            const auto [account, shared] = leaving_.back();
            leaving_.pop_back();
            lock.unlock();
            if (shared) {   // the last word there: the others hear of it, too
                std::vector<Entry> files;   // Google has to know its files first
                if (const auto drive = OpenDrive(account); drive && drive->List(files).empty()) TellConfig(account, *drive, OwnConfig());
            } else if (account.kind == "gdrive") {
                google::Revoke(account.refresh);   // with the same sign-in the others would read it
            }
            lock.lock();
            continue;
        }
        if (untidy_) {
            untidy_ = false;
            lock.unlock();
            Tidy();
            lock.lock();
            continue;
        }
        const uint64_t now = GetTickCount64(), key = lastKey_, dirty = dirtySince_;
        uint64_t next = now + 5'000;
        if (dirty) {
            // Words are only fetched from the engine when somebody pauses.
            const uint64_t settled = std::min(key + kSettled, dirty + kAtLeastEvery);
            if (now >= settled) {
                dirtySince_ = 0;
                for (auto& [_, p] : places_) p.words = true;
            } else {
                next = std::min(next, settled);
            }
        }
        std::string slot;   // the one that has waited the longest
        uint64_t since = 0;
        for (const auto& [name, p] : places_) {
            if (!p.Works()) continue;
            const uint64_t at = Next(p, now);
            next = std::min(next, at);
            if (at <= now && (slot.empty() || p.looked < since)) {
                slot = name;
                since = p.looked;
            }
        }
        if (slot.empty()) {
            wake_.wait_for(lock, std::chrono::milliseconds(next > now ? std::max<uint64_t>(next - now, 100) : 100));
            continue;
        }
        const Account account = places_[slot].account;
        const bool words = places_[slot].words;
        places_[slot].kicked = places_[slot].words = false;
        places_[slot].busy = true;
        lock.unlock();
        bool news = false, more = false;
        std::string problem = Round(slot, account, words, news);
        if (problem == "again") problem = Round(slot, account, true, more);
        lock.lock();
        if (news || more)
            for (auto& [name, other] : places_)
                if (name != slot) other.words = true;
        const auto it = places_.find(slot);
        if (it == places_.end()) continue;
        Place& p = it->second;
        p.busy = false;
        p.looked = GetTickCount64();
        if (!problem.empty() && words) p.words = true;
        if (!(account == p.account) || problem == "stale") continue;
        if (problem == "engine" && p.retry < kFirstRetry) {   // still starting, or somebody types on and on
            p.retry = p.retry ? kFirstRetry : kEngineRetry;
            continue;
        }
        if (problem != p.error && !problem.empty()) log::Write("cloud (" + account.kind + "): " + problem);
        p.error = problem;
        const bool lasting = problem == "auth" || problem == "forbidden" || problem == "path" || problem == "quota" || problem == "api";
        p.retry = problem.empty() ? 0 : lasting ? kLastRetry : std::clamp(p.retry * 2, kFirstRetry, kLastRetry);
    }
}

}  // namespace ayime
