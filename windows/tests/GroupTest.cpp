// The rules by which devices agree on who belongs to the group, what was copied last, and which
// change of a setting counts. Usage: GroupTest <tools/cloud/cases.txt>
#include <cstdio>
#include <fstream>
#include <map>

#include "../server/Group.h"
#include "../server/SettingsLog.h"

using namespace ayime;
using namespace ayime::group;

static int g_failed = 0;
static void Check(const char* name, bool ok) {
    if (!ok) ++g_failed;
    std::printf("%s %s\n", ok ? "ok    " : "FAILED", name);
}

static Clip C(const char* text, double time, const char* from) { return Clip{text, text, from, time, 0}; }
static Have All(const ClipLog& log) {
    Have have;
    for (const auto& c : log.items()) have[c.id] = c.time;
    return have;
}
static void Exchange(ClipLog& a, ClipLog& b) {
    const Have ha = All(a);
    std::vector<Clip> toA, toB;
    for (const Clip* c : b.News(ha)) toA.push_back(*c);
    for (const std::string& id : b.Wanted(ha))
        for (const auto& c : a.items())
            if (c.id == id) toB.push_back(c);
    for (auto& c : toA) a.Put(c);
    for (auto& c : toB) b.Put(c);
}

static bool Equal(const json::Value& a, const json::Value& b) { return json::Dump(a) == json::Dump(b); }
static json::Value Object(const prefs::Values& values) {
    json::Value v = json::Obj();
    for (const auto& [key, value] : values) v.object[key] = value;
    return v;
}

static void Settings(const char* file) {
    std::map<std::string, json::Value> cases;
    std::ifstream in(file, std::ios::binary);
    std::string name;
    for (std::string line; std::getline(in, line);) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (line.rfind("== ", 0) == 0) name = line.substr(3);
        else if (name.rfind("settings ", 0) == 0 && !json::Parse(line, cases[name])) Check(name.c_str(), false);
    }
    const prefs::Values defaults = prefs::ByKey(cases["settings defaults"], "phone"), here = prefs::ByKey(cases["settings here"], "phone");
    prefs::Log log;
    Check("settings: told", log.Note(here, defaults, 1000) && Equal(log.Shared(), cases["settings told"]) && !log.Note(here, defaults, 1001));
    Check("settings: heard", log.Merge(cases["settings heard"], 100000) && !log.Merge(cases["settings heard"], 100000));
    const prefs::Values due = log.Due(here);
    Check("settings: due", Equal(Object(due), cases["settings due"]));
    log.Note(here, defaults, 5000);
    Check("settings: what is due is no change of this device", log.Due(here).size() == due.size() && Equal(log.Shared(), cases["settings told then"]));
    json::Value tree = cases["settings here"];
    for (const auto& [key, value] : due) prefs::Set(tree, prefs::Path(key, "phone"), value);
    prefs::Values now = prefs::ByKey(tree, "phone");
    Check("settings: written", !now["input.fuzzy.zh_z"].asBool(true) && now["appearance.accent"].asString("") == "#112233" && now.size() == here.size());
    log.Written(due, now);
    Check("settings: then nothing is due", !log.Note(now, defaults, 6000) && log.Due(now).empty() && Equal(log.Shared(), cases["settings told then"]));
    now["input.fuzzy.zh_z"] = json::Flag(true);
    log.Note(now, defaults, 1500);
    Check("settings: a change counts, also with a slow clock", log.entries().at("input.fuzzy.zh_z").time == 2001);
    Check("settings: kept", Equal(prefs::Log::FromJson(log.ToJson()).ToJson(), log.ToJson()));
    Check("settings: names", prefs::Path("pc:appearance.fontFamily", "phone").empty() && prefs::Path("sync.enabled", "pc").empty() &&
                                 prefs::Path("pad:keyboard.heightScale", "pad") == "keyboard.heightScale");
}

int main(int argc, char** argv) {
    if (argc > 1) Settings(argv[1]);
    // members
    Member phone{"phone", "iPhone", "phone", "K1", {}, 0, "", 100, 0, 100};
    Member heard = phone;
    heard.name = "My iPhone";
    heard.updated = 200;
    Check("a device renames itself", Merge(phone, heard, true) && phone.name == "My iPhone" && !Merge(phone, heard, true));
    heard.removed = 300;
    Check("removed", Merge(phone, heard, false) && !phone.Active());
    heard.joined = 400;
    heard.removed = 0;
    Check("cannot bring itself back", !Merge(phone, heard, true) && !phone.Active());
    heard.key = "K2";
    Check("paired again, with a new key", Merge(phone, heard, false) && phone.Active() && phone.key == "K2");
    heard.joined = 100;
    heard.key = "K1";
    Check("nobody replaces a key", !Merge(phone, heard, false) && phone.key == "K2");
    Member old{"old", "PC", "pc", "", {}, 0, "", 1, 0, 0};
    heard = Member{"old", "PC", "pc", "K9", {"10.0.0.2"}, 47321, "AY-IME PC", 500, 0, 500};
    Check("a device paired earlier brings its key", Merge(old, heard, true) && old.key == "K9" && old.joined == 1);
    Member a1{"a1", "iPhone 17 Pro", "phone", "K", {}, 0, "", 100, 0, 100}, a2 = a1, a3 = a1;
    a2.id = "a2", a2.joined = 200, a3.id = "a3", a3.joined = 300;
    auto labels = Labels({&a3, &a2, &a1});
    Check("same names are numbered", labels["a1"] == "iPhone 17 Pro" && labels["a2"] == "iPhone 17 Pro 2" && labels["a3"] == "iPhone 17 Pro 3");
    heard = a1;
    heard.given = "工作手机", heard.named = 500;
    Check("a name given on another device", Merge(a1, heard, false) && a1.Shown() == "工作手机" && !Merge(a1, heard, false));
    heard.given = "", heard.named = 0, heard.updated = 900;
    Check("the device itself does not undo it", Merge(a1, heard, true) && a1.Shown() == "工作手机");
    heard.named = 600;
    Check("its own name again", Merge(a1, heard, false) && a1.Shown() == "iPhone 17 Pro");
    a1.given = "iPhone 17 Pro 2", a1.named = 700;
    a3.joined = 150;
    labels = Labels({&a1, &a2, &a3});
    Check("no number twice", labels["a1"] == "iPhone 17 Pro 2" && labels["a3"] == "iPhone 17 Pro" && labels["a2"] == "iPhone 17 Pro 3");
    heard = Member{"old", "PC", "pc", "K9", {"10.0.0.2"}, 47321, "AY-IME PC", 500, 0, 500, "书房", 510};
    json::Value v = ToJson(heard);
    Member back;
    v.object["key"] = json::Str(std::string(87, 'A') + "=");
    Check("as JSON", FromJson(v, back) && back.port == 47321 && back.addresses.size() == 1 && back.key.size() == 88 &&
                         back.given == "书房" && back.named == 510);
    v.object["id"] = json::Str("..\\x");
    Check("bad id", !FromJson(v, back));

    // copied texts
    ClipLog pc, a, b;
    pc.Put(C("one", 1000, "pc"));
    a.Put(C("two", 2000, "a"));
    Exchange(a, pc);
    Exchange(b, pc);
    Check("copied on a phone, seen on the other", b.items().size() == 2 && b.items().front().text == "two" && b.items().front().from == "a");
    Exchange(a, pc);
    Check("nothing left to say", a.News(All(b)).empty() && a.Wanted(All(b)).empty() && b.News(All(a)).empty());
    pc.Put(C("one", pc.Next(1500), "pc"));
    Exchange(a, pc);
    Check("copied again: first again, once", a.items().size() == 2 && a.items().front().text == "one" && a.Newest() == 2001);
    for (int i = 0; i < 30; ++i) {
        pc.Put(C(("p" + std::to_string(i)).c_str(), 3000 + i * 2, "pc"));
        b.Put(C(("b" + std::to_string(i)).c_str(), 3001 + i * 2, "b"));
    }
    Exchange(b, pc);
    Check("full lists settle", b.items().size() == kMaxShared && All(b) == All(pc) && pc.News(All(b)).empty() && pc.Wanted(All(b)).empty());
    Exchange(a, pc);
    Exchange(a, pc);
    Check("a short list too", All(a) == All(pc) && pc.Wanted(All(a)).empty() && pc.News(All(a)).empty());
    std::printf(g_failed ? "%d failed\n" : "OK: group\n", g_failed);
    return g_failed ? 1 : 0;
}
