// Minimal JSON reader/writer for settings.json (objects, arrays, strings,
// numbers, booleans, null). Enough for our own files; not a general library.
#pragma once

#include <map>
#include <memory>
#include <string>
#include <vector>

namespace ayime::json {

struct Value {
    enum class Type { Null, Boolean, Number, String, Array, Object } type = Type::Null;
    bool boolean = false;
    double number = 0;
    std::string string;
    std::vector<Value> array;
    std::map<std::string, Value> object;

    const Value* get(const std::string& key) const {
        if (type != Type::Object) return nullptr;
        auto it = object.find(key);
        return it == object.end() ? nullptr : &it->second;
    }
    bool asBool(bool fallback) const { return type == Type::Boolean ? boolean : fallback; }
    double asNumber(double fallback) const { return type == Type::Number ? number : fallback; }
    std::string asString(const std::string& fallback) const { return type == Type::String ? string : fallback; }
};

// Returns false on malformed input; `out` is then left as Null.
bool Parse(const std::string& text, Value& out);
std::string Quote(const std::string& s);

}  // namespace ayime::json
