// The settings that devices share: every single one with the time when somebody changed it, so
// that the last change counts and two devices can change different ones at the same time
// (docs/SYNC.md). No Windows calls here: tests/GroupTest.cpp covers the rules, which
// ios/Shared/Sync/SettingsLog.swift follows too.
#pragma once

#include <algorithm>
#include <cmath>
#include <map>
#include <set>
#include <string>
#include <vector>

#include "Json.h"

namespace ayime::prefs {

using Values = std::map<std::string, json::Value>;   // by path or by key
using Type = json::Value::Type;

constexpr size_t kMaxEntries = 400;

inline bool Same(const json::Value& a, const json::Value& b) {
    if (a.type != b.type) return false;
    switch (a.type) {
        case Type::Boolean: return a.boolean == b.boolean;
        case Type::Number: return std::fabs(a.number - b.number) < 1e-6;   // written differently by the platforms
        case Type::String: return a.string == b.string;
        case Type::Array:
            return a.array.size() == b.array.size() && std::equal(a.array.begin(), a.array.end(), b.array.begin(), Same);
        default: return false;
    }
}

inline bool Reasonable(const json::Value& v) {
    switch (v.type) {
        case Type::Boolean: return true;
        case Type::Number: return std::isfinite(v.number);
        case Type::String: return v.string.size() <= 256;
        case Type::Array:
            return v.array.size() <= 16 && std::all_of(v.array.begin(), v.array.end(), [](const json::Value& i) {
                return i.type == Type::String && i.string.size() <= 64;
            });
        default: return false;
    }
}

// "input.fuzzy.zh_z" -> false
inline void Leaves(const json::Value& tree, const std::string& path, Values& out) {
    if (tree.type == Type::Object) {
        for (const auto& [name, member] : tree.object) Leaves(member, path.empty() ? name : path + "." + name, out);
    } else if (!path.empty() && Reasonable(tree)) {
        out[path] = tree;
    }
}

inline void Set(json::Value& tree, const std::string& path, const json::Value& value) {
    if (tree.type != Type::Object) tree = json::Obj();
    const size_t dot = path.find('.');
    if (dot == std::string::npos) tree.object[path] = value;
    else Set(tree.object[path.substr(0, dot)], path.substr(dot + 1), value);
}

// The name of a setting among all devices; empty: it is a matter of this device. Fonts are not
// the same on a computer and a phone, and a tablet has more room than a phone.
inline std::string Key(const std::string& path, const std::string& kind) {
    const std::string section = path.substr(0, path.find('.'));
    if (section != "appearance" && section != "input" && section != "keyboard" && section != "hotwords" && section != "windows") return {};
    if (path == "appearance.fontFamily" || path == "appearance.fontWeight") return (kind == "pc" ? "pc:" : "ios:") + path;
    return path == "keyboard.heightScale" || path == "input.defaultLayout" ? kind + ":" + path : path;
}

inline std::string Path(const std::string& key, const std::string& kind) {
    const size_t colon = key.find(':');
    const std::string path = colon == std::string::npos ? key : key.substr(colon + 1);
    return Key(path, kind) == key ? path : std::string();
}

inline bool IsKey(const std::string& key) {
    return !key.empty() && key.size() <= 64 && std::all_of(key.begin(), key.end(), [](char c) {
        return (c >= '0' && c <= ':') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '.' || c == '_';
    });
}

// The settings by key.
inline Values ByKey(const json::Value& settings, const std::string& kind) {
    Values paths, out;
    Leaves(settings, "", paths);
    for (auto& [path, value] : paths)
        if (const std::string key = Key(path, kind); !key.empty()) out[key] = std::move(value);
    return out;
}

class Log {
public:
    struct Entry {
        json::Value value;
        double time = 0;     // ms; 0: nobody ever touched it
        bool here = false;   // it is in the settings of this device as well; the others are only passed on
    };
    const std::map<std::string, Entry>& entries() const { return entries_; }

    // Looks at the settings of this device. What is not as it was has been changed by somebody,
    // at the time `when`. Returns whether there was something.
    bool Note(const Values& now, const Values& defaults, double when) {
        bool changed = false;
        for (const auto& [key, value] : now) {
            const auto it = entries_.find(key);
            if (it == entries_.end()) {
                const auto d = defaults.find(key);
                entries_[key] = Entry{value, d != defaults.end() && Same(d->second, value) ? 0 : when, true};
                changed = true;
            } else if (it->second.here && !Same(it->second.value, value)) {
                it->second.value = value;
                it->second.time = std::max(when, it->second.time + 1);
                changed = true;
            }
        }
        return changed;
    }

    // Takes over what somebody changed later than what is known here.
    bool Merge(const json::Value& remote, double now) {
        bool changed = false;
        for (const auto& [key, heard] : remote.object) {
            const json::Value* value = heard.get("v");
            const json::Value* t = heard.get("t");
            const double time = t ? t->asNumber(0) : 0;
            if (!IsKey(key) || !value || !Reasonable(*value) || !(time > 0) || time >= now + 24 * 3600 * 1000.0) continue;
            const auto it = entries_.find(key);
            if (it == entries_.end()) {
                if (entries_.size() >= kMaxEntries) continue;
                entries_[key] = Entry{*value, time, false};
            } else {
                if (time <= it->second.time) continue;
                if (!Same(it->second.value, *value)) it->second.here = false;
                it->second.value = *value;
                it->second.time = time;
            }
            changed = true;
        }
        return changed;
    }

    // What has to be written into the settings of this device; `known`: the ones it has.
    Values Due(const Values& known) const {
        Values out;
        for (const auto& [key, e] : entries_)
            if (const auto it = known.find(key); !e.here && e.time > 0 && it != known.end() && it->second.type == e.value.type) out[key] = e.value;
        return out;
    }

    // They were written; `now` is what the settings made of them (a size may be out of range).
    void Written(const Values& due, const Values& now) {
        for (const auto& [key, value] : due) {
            Entry& e = entries_[key];
            if (const auto it = now.find(key); it != now.end()) e.value = it->second;
            e.here = true;
        }
    }

    // What the others are told.
    json::Value Shared() const {
        json::Value out = json::Obj();
        for (const auto& [key, e] : entries_) {
            if (!(e.time > 0)) continue;
            json::Value one = json::Obj();
            one.object["v"] = e.value;
            one.object["t"] = json::Num(e.time);
            out.object[key] = std::move(one);
        }
        return out;
    }

    json::Value ToJson() const {
        json::Value out = json::Obj();
        for (const auto& [key, e] : entries_) {
            json::Value one = json::Obj();
            one.object["v"] = e.value;
            one.object["t"] = json::Num(e.time);
            one.object["here"] = json::Flag(e.here);
            out.object[key] = std::move(one);
        }
        return out;
    }
    static Log FromJson(const json::Value& v) {
        Log log;
        for (const auto& [key, one] : v.object)
            if (one.get("v") && one.get("t")) log.entries_[key] = Entry{*one.get("v"), one.get("t")->asNumber(0), one.get("here") && one.get("here")->asBool(false)};
        return log;
    }

private:
    std::map<std::string, Entry> entries_;
};

}  // namespace ayime::prefs
