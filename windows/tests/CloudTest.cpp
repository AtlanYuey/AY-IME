// The personal words in cloud storage: the format, and that devices end up with the same words
// whatever they do at the same time. Usage: CloudTest <tools/cloud/cases.txt> [folder for files]
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <map>
#include <random>
#include <sstream>

#include "../server/CloudWords.h"
#ifdef _WIN32
#include "../server/CloudSeal.h"
#endif

using namespace ayime::cloud;

static int g_failed = 0;
static void Check(const char* name, bool ok) {
    if (!ok) ++g_failed;
    std::printf("%s %s\n", ok ? "ok    " : "FAILED", name);
}

static std::string File(const std::string& path) {
    std::ifstream in(path, std::ios::binary);
    std::stringstream s;
    s << in.rdbuf();
    return s.str();
}

static std::string Uses(const std::vector<Row>& rows) {
    std::string out;
    for (const Row& r : rows) out += r.key + "\t" + std::to_string(r.commits) + "\n";
    return out;
}

// One device: librime's dictionary (merging as UserDbMerger does) and what it knows of the storage.
struct Device {
    std::map<std::string, Row> words;
    double tick = 0;
    Known known;
    Words mine;
    bool hasBase = false;
    std::map<std::string, int> have;

    void Type(const std::string& key) {
        Row& r = words[key];
        r.key = key;
        r.commits = std::abs(r.commits) + 1;
        ++tick;
    }
    void Delete(const std::string& key) {
        if (auto it = words.find(key); it != words.end()) it->second.commits = std::min(-1, -std::abs(it->second.commits));
    }
    Words Own() const {
        Words w;
        w.tick = tick;
        for (const auto& [key, r] : words) w.rows.push_back(r);
        return w;
    }
    void Merge(const Words& theirs) {
        for (const Row& v : theirs.rows) {
            Row& o = words[v.key];
            o.key = v.key;
            if (std::abs(o.commits) < std::abs(v.commits)) o.commits = v.commits;
        }
        tick = std::max(tick, theirs.tick);
    }
};
using Storage = std::map<std::string, std::pair<int, std::string>>;   // name -> version, content

static size_t g_sent = 0;
static void Round(Device& d, const std::string& id, Storage& storage, bool upload) {
    for (const auto& [name, file] : storage) {
        if (name.rfind(id + ".", 0) == 0 || d.have[name] == file.first) continue;
        Words theirs;
        std::string text;
        if (!Unsqueeze(file.second, text) || !Read(text, theirs)) { Check("a file can be read", false); continue; }
        const std::vector<Row> all = theirs.rows;
        theirs.rows = News(theirs, d.known);
        Words again;   // through librime's own format
        if (!FromSnapshot(ToSnapshot(theirs, "x"), again) || again.rows.size() != theirs.rows.size()) Check("snapshot round trip", false);
        d.Merge(again);
        Remember(d.known, all);
        d.have[name] = file.first;
    }
    if (!upload) return;
    const auto put = [&](const char* kind, const Words& w) {
        auto& file = storage[id + kind];
        ++file.first;
        file.second = Squeeze(Write(w));
        g_sent += file.second.size();
    };
    const Words own = d.Own();
    const std::vector<Row> changed = Changed(own, d.known);
    if (!d.hasBase || d.mine.rows.size() > 40) {
        put(".all", Full(own, d.mine, changed));
        d.mine = Words{own.tick, "", 0, {}};
        put(".new", d.mine);
        d.hasBase = true;
    } else if (!changed.empty()) {
        Overlay(d.mine, changed, own.tick);
        put(".new", d.mine);
    }
    Remember(d.known, changed);
}

int main(int argc, char** argv) {
    // DEFLATE
    std::mt19937 random(7);
    bool same = true;
    for (size_t size : {0u, 1u, 2u, 3u, 100u, 5000u, 70000u, 300000u}) {
        for (int kind = 0; kind < 3; ++kind) {
            std::string data(size, 'a');
            for (size_t i = 0; kind && i < size; ++i) data[i] = char(kind == 1 ? random() : "nǐhǎo"[random() % 7]);
            std::string back;
            const std::string small = Deflate(data);
            same = same && Inflate(small, size, back) && back == data;
            if (size) same = same && !Inflate(small, size - 1, back) && !Inflate(small.substr(0, small.size() / 2), size, back);
        }
    }
    Check("deflate and inflate", same);
    for (int i = 0; i < 20000; ++i) {   // whatever arrives, it only says no
        std::string junk(random() % 60, '\0'), back;
        for (char& c : junk) c = char(random());
        Inflate(junk, 1000, back);
    }
    Check("inflate survives junk", true);

    // The shared cases
    std::map<std::string, std::string> cases;
    if (argc > 1) {
        std::istringstream in(File(argv[1]));
        std::string line, name;
        while (std::getline(in, line)) {
            if (!line.empty() && line.back() == '\r') line.pop_back();
            if (line.rfind("== ", 0) == 0) name = line.substr(3);
            else if (!name.empty()) cases[name] += line + "\n";
        }
    }
    Words own;
    Check("snapshot", FromSnapshot(cases["snapshot"], own) && own.rows.size() == 5 && own.tick == 1000);
    Check("woken", Woken(cases["snapshot"]) == cases["woken"]);
    Check("then awake", Woken(cases["woken"]).empty() && Woken(ToSnapshot(own, "x")).empty());
    own.name = "书房的\"电脑\"";
    own.time = 1767000000000.0;
    Check("written", Write(own) == cases["written"]);
    Words read;
    Check("read", Read(cases["written"], read) && read.name == own.name && read.time == own.time && Uses(read.rows) == Uses(own.rows));
    Known known, loaded;
    {
        std::istringstream in(cases["known"]);
        for (std::string line; std::getline(in, line);)
            Remember(known, {Row{line.substr(0, line.rfind('\t')), std::atoi(line.substr(line.rfind('\t') + 1).c_str()), 0}});
    }
    Check("known is kept", LoadKnown(SaveKnown(known), loaded) && loaded == known && known.size() == 5);
    Check("changed", Uses(Changed(own, known)) == cases["changed"]);
    Check("news", Uses(News(read, known)) == cases["news"]);
    const auto lines = [&](const char* name) {
        std::vector<std::string> out;
        std::istringstream in(cases[name]);
        for (std::string line; std::getline(in, line);) out.push_back(line);
        return out;
    };
    std::string password;
    bool passwords = lines("password").size() == 2 && lines("no password").size() == 4;
    for (const std::string& line : lines("password")) {
        password = CleanPassword(line);
        passwords = passwords && ShownPassword(password) == lines("password")[0];
    }
    for (const std::string& line : lines("no password")) passwords = passwords && CleanPassword(line).empty();
    const uint8_t some[kPasswordLength - 1] = {0, 255, 31, 32, 7, 9};
    Check("sync password", passwords && CleanPassword(MakePassword(some)) == MakePassword(some));
#ifdef _WIN32
    if (const auto s = lines("sealed"); s.size() == 4) {
        const auto bytes = [](const std::string& hex) {
            std::string out;
            for (size_t i = 0; i + 1 < hex.size(); i += 2) out += char(std::stoi(hex.substr(i, 2), nullptr, 16));
            return out;
        };
        const std::string file = bytes(s[3]);
        std::string payload, bad = file;
        bad.back() ^= 1;
        Check("sealed", SealFile(password, s[0], bytes(s[2]), ayime::crypto::BytesOf(bytes(s[1]))) == file);
        Check("opened", OpenFile(password, s[0], file, payload) == Opened::Yes && payload == bytes(s[2]));
        Check("not opened", OpenFile(password, s[0], bad, payload) == Opened::Damaged && OpenFile(password, "x" + s[0], file, payload) == Opened::Damaged &&
                                OpenFile(MakePassword(some), s[0], file, payload) == Opened::OtherPassword);
    } else {
        Check("sealed", false);
    }
#endif
    if (argc > 2) {   // for the other platform's implementation and for zlib
        std::ofstream(std::string(argv[2]) + "/written.bin", std::ios::binary) << Squeeze(Write(own));
        std::string text;
        if (const std::string theirs = File(std::string(argv[2]) + "/zlib.bin"); !theirs.empty())
            Check("inflates what zlib made", Unsqueeze(theirs, text) && text == File(std::string(argv[2]) + "/zlib.txt"));
    }

    // Three devices, typing and deleting at the same time, often without the storage.
    bool agree = true, counts = true;
    for (int run = 0; run < 60; ++run) {
        Device devices[3];
        Storage storage;
        const std::string ids[3] = {"a", "b", "c"};
        std::map<std::string, int> most;
        for (int step = 0; step < 400; ++step) {
            const int who = int(random() % 3);
            Device& d = devices[who];
            const std::string key = "code" + std::to_string(random() % 90) + " \tw";
            const int what = int(random() % 20);
            if (what < 13) { d.Type(key); most[key] = std::max(most[key], d.words[key].commits); }
            else if (what == 13) d.Delete(key);
            else Round(d, ids[who], storage, what < 19);
        }
        for (int i = 0; i < 12; ++i) Round(devices[i % 3], ids[i % 3], storage, true);
        const size_t sent = g_sent;
        for (int i = 0; i < 6; ++i) Round(devices[i % 3], ids[i % 3], storage, true);
        agree = agree && g_sent == sent;   // nothing left to say
        for (int i = 1; i < 3; ++i) {
            agree = agree && devices[i].words.size() == devices[0].words.size();
            for (const auto& [key, r] : devices[0].words) {
                const int other = devices[i].words[key].commits;
                if ((other < 0) != (r.commits < 0)) agree = false;
            }
        }
        for (const auto& [key, n] : most) {   // where it was both used and deleted, one device may be one behind
            int best = 0;
            for (Device& d : devices) best = std::max(best, std::abs(d.words[key].commits));
            counts = counts && best >= n && std::abs(devices[0].words[key].commits) >= best - 1;
        }
    }
    Check("three devices agree, then stay quiet", agree);
    Check("no use of a word is lost", counts);
    std::printf(g_failed ? "%d failed\n" : "all passed\n", g_failed);
    return g_failed ? 1 : 0;
}
