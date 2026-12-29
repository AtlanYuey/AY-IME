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
std::string Dump(const Value& v);   // one line
std::string Pretty(const Value& v);   // for files that people read

inline Value Str(std::string s) { Value v; v.type = Value::Type::String; v.string = std::move(s); return v; }
inline Value Num(double d) { Value v; v.type = Value::Type::Number; v.number = d; return v; }
inline Value Flag(bool b) { Value v; v.type = Value::Type::Boolean; v.boolean = b; return v; }
inline Value Obj() { Value v; v.type = Value::Type::Object; return v; }
inline Value Arr() { Value v; v.type = Value::Type::Array; return v; }
// Member of an object as text, empty when it is missing or something else.
inline std::string Text(const Value& v, const std::string& key) {
    const Value* m = v.get(key);
    return m ? m->asString("") : std::string();
}

}  // namespace ayime::json
