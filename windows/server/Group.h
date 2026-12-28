// The devices that belong together, and the texts copied on them (docs/SYNC.md). Every device
// keeps both lists and merges what it hears from the others; the order in which it hears them
// does not matter. No Windows calls here: tests/GroupTest.cpp covers the rules, which
// ios/Shared/Sync/Group.swift follows too.
#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <deque>
#include <map>
#include <string>
#include <vector>

#include "Json.h"

namespace ayime::group {

constexpr size_t kMaxMembers = 64;
constexpr size_t kMaxShared = 20;   // copied texts that devices exchange

inline bool ValidId(const std::string& s) {
    return !s.empty() && s.size() <= 64 && std::all_of(s.begin(), s.end(), [](char c) {
        return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_';
    });
}

// All times are milliseconds since 1970.
struct Member {
    std::string id;
    std::string name;
    std::string kind;                     // pc | phone | pad
    std::string key;                      // P-256 public key: base64 of 04‖X‖Y
    std::vector<std::string> addresses;   // where it listens; phones only listen while somebody uses them
    uint16_t port = 0;
    std::string service;                  // DNS-SD instance name
    double joined = 0;
    double removed = 0;
    double updated = 0;                   // when it last changed name, kind or address
    bool Active() const { return joined > removed; }
};

inline double Time(const json::Value& v, const char* field) {
    const json::Value* t = v.get(field);
    const double value = t ? t->asNumber(0) : 0;
    return std::isfinite(value) && value > 0 && value < 1e15 ? std::floor(value) : 0;
}

inline json::Value ToJson(const Member& m) {
    json::Value v = json::Obj();
    v.object["id"] = json::Str(m.id);
    v.object["name"] = json::Str(m.name);
    v.object["kind"] = json::Str(m.kind);
    v.object["key"] = json::Str(m.key);
    json::Value addresses = json::Arr();
    for (const auto& a : m.addresses) addresses.array.push_back(json::Str(a));
    v.object["a"] = std::move(addresses);
    v.object["p"] = json::Num(m.port);
    v.object["sn"] = json::Str(m.service);
    v.object["joined"] = json::Num(m.joined);
    v.object["removed"] = json::Num(m.removed);
    v.object["updated"] = json::Num(m.updated);
    return v;
}

inline bool FromJson(const json::Value& v, Member& m) {
    m = Member();
    m.id = json::Text(v, "id");
    m.name = json::Text(v, "name").substr(0, 160);
    m.kind = json::Text(v, "kind");
    if (m.kind != "phone" && m.kind != "pad") m.kind = "pc";
    m.key = json::Text(v, "key");
    if (m.key.size() != 88 || m.key.back() != '=') m.key.clear();   // 65 bytes
    if (const json::Value* list = v.get("a"))
        for (const auto& a : list->array)
            if (m.addresses.size() < 8 && !a.asString("").empty() && a.string.size() < 16) m.addresses.push_back(a.string);
    const double port = v.get("p") ? v.get("p")->asNumber(0) : 0;
    m.port = port > 0 && port < 65536 ? uint16_t(port) : 0;
    m.service = json::Text(v, "sn").substr(0, 63);
    m.joined = Time(v, "joined");
    m.removed = Time(v, "removed");
    m.updated = Time(v, "updated");
    return ValidId(m.id);
}

// What `sender` says about a device. A removed device stays out until somebody pairs with it
// again: it cannot do that itself, so its word on when it joined does not count.
inline bool Merge(Member& known, const Member& heard, bool fromItself) {
    const bool rejoined = heard.joined > known.joined && !(fromItself && known.joined > 0);
    bool changed = false;
    if (rejoined) {
        known.joined = heard.joined;
        if (!heard.key.empty()) known.key = heard.key;
        changed = true;
    } else if (known.key.empty() && !heard.key.empty()) {
        known.key = heard.key;
        changed = true;
    }
    if (heard.removed > known.removed) {
        known.removed = heard.removed;
        changed = true;
    }
    if (heard.updated > known.updated) {
        known.name = heard.name;
        known.kind = heard.kind;
        known.addresses = heard.addresses;
        known.port = heard.port;
        known.service = heard.service;
        known.updated = heard.updated;
        changed = true;
    }
    return changed;
}

struct Clip {
    std::string id;         // from the text, so the same text is the same item everywhere
    std::string text;
    std::string from;       // device it was copied on
    double time = 0;
    uint64_t seq = 0;       // order of arrival, for devices with protocol 1
};

using Have = std::map<std::string, double>;   // id -> time

class ClipLog {
public:
    const std::deque<Clip>& items() const { return items_; }   // newest first
    double Newest() const { return items_.empty() ? 0 : items_.front().time; }
    uint64_t seq() const { return seq_; }
    void Clear() { items_.clear(); }

    // A time for something copied now: later than everything known, also when a clock is wrong.
    double Next(double now) const { return std::max(std::floor(now), Newest() + 1); }

    // Returns whether it was news.
    bool Put(Clip clip) {
        auto same = std::find_if(items_.begin(), items_.end(), [&](const Clip& c) { return c.id == clip.id; });
        if (same != items_.end()) {
            if (same->time >= clip.time) return false;
            items_.erase(same);
        } else if (items_.size() >= kMaxShared && clip.time <= items_.back().time) {
            return false;
        }
        clip.seq = ++seq_;
        auto at = std::find_if(items_.begin(), items_.end(), [&](const Clip& c) { return c.time < clip.time; });
        items_.insert(at, std::move(clip));
        if (items_.size() > kMaxShared) items_.pop_back();
        return true;
    }

    // What a device that has `have` lacks.
    std::vector<const Clip*> News(const Have& have) const {
        double oldest = 0;
        if (have.size() >= kMaxShared) {
            oldest = have.begin()->second;
            for (const auto& [id, time] : have) oldest = std::min(oldest, time);
        }
        std::vector<const Clip*> out;
        for (const auto& c : items_) {
            auto it = have.find(c.id);
            if (it == have.end() ? c.time > oldest : c.time > it->second) out.push_back(&c);
        }
        return out;
    }

    // And what it has that is missing here.
    std::vector<std::string> Wanted(const Have& have) const {
        const double oldest = items_.size() >= kMaxShared ? items_.back().time : 0;
        std::vector<std::string> out;
        for (const auto& [id, time] : have) {
            auto it = std::find_if(items_.begin(), items_.end(), [&](const Clip& c) { return c.id == id; });
            if (it == items_.end() ? time > oldest : time > it->time) out.push_back(id);
        }
        return out;
    }

private:
    std::deque<Clip> items_;
    uint64_t seq_ = 0;
};

}  // namespace ayime::group
