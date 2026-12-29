#include "Json.h"

#include <functional>

#include <charconv>
#include <cmath>
#include <cstdint>
#include <cstdio>

namespace ayime::json {
namespace {

struct Parser {
    const std::string& s;
    size_t i = 0;

    void ws() {
        while (i < s.size() && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r')) ++i;
    }
    bool lit(const char* word) {
        size_t n = std::char_traits<char>::length(word);
        if (s.compare(i, n, word) != 0) return false;
        i += n;
        return true;
    }
    static void utf8(std::string& out, unsigned cp) {
        if (cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) cp = 0xFFFD;
        if (cp < 0x80) out += char(cp);
        else if (cp < 0x800) { out += char(0xC0 | (cp >> 6)); out += char(0x80 | (cp & 0x3F)); }
        else if (cp < 0x10000) {
            out += char(0xE0 | (cp >> 12)); out += char(0x80 | ((cp >> 6) & 0x3F)); out += char(0x80 | (cp & 0x3F));
        } else {
            out += char(0xF0 | (cp >> 18)); out += char(0x80 | ((cp >> 12) & 0x3F));
            out += char(0x80 | ((cp >> 6) & 0x3F)); out += char(0x80 | (cp & 0x3F));
        }
    }
    bool hex4(unsigned& v) {
        if (i + 4 > s.size()) return false;
        v = 0;
        for (int k = 0; k < 4; ++k) {
            char c = s[i++];
            v <<= 4;
            if (c >= '0' && c <= '9') v |= unsigned(c - '0');
            else if (c >= 'a' && c <= 'f') v |= unsigned(c - 'a' + 10);
            else if (c >= 'A' && c <= 'F') v |= unsigned(c - 'A' + 10);
            else return false;
        }
        return true;
    }
    bool str(std::string& out) {
        if (s[i] != '"') return false;
        ++i;
        while (i < s.size()) {
            unsigned char uc = static_cast<unsigned char>(s[i++]);
            if (uc == '"') return true;
            if (uc < 0x20) return false;  // RFC 8259 forbids unescaped control characters
            if (uc != '\\') { out += char(uc); continue; }
            if (i >= s.size()) return false;
            char e = s[i++];
            switch (e) {
                case '"': out += '"'; break;
                case '\\': out += '\\'; break;
                case '/': out += '/'; break;
                case 'b': out += '\b'; break;
                case 'f': out += '\f'; break;
                case 'n': out += '\n'; break;
                case 'r': out += '\r'; break;
                case 't': out += '\t'; break;
                case 'u': {
                    unsigned cp = 0;
                    if (!hex4(cp)) return false;
                    if (cp >= 0xD800 && cp <= 0xDBFF) {
                        if (i + 6 <= s.size() && s[i] == '\\' && s[i + 1] == 'u') {
                            const size_t saved = i;
                            i += 2;
                            unsigned lo = 0;
                            if (!hex4(lo)) return false;
                            if (lo >= 0xDC00 && lo <= 0xDFFF) {
                                cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                            } else {
                                // Lone high surrogate followed by a non-low escape: replace with U+FFFD
                                // and leave the second escape to be parsed normally.
                                i = saved;
                                cp = 0xFFFD;
                            }
                        } else {
                            cp = 0xFFFD;
                        }
                    } else if (cp >= 0xDC00 && cp <= 0xDFFF) {
                        cp = 0xFFFD;
                    }
                    utf8(out, cp);
                    break;
                }
                default: return false;
            }
        }
        return false;
    }
    bool number(double& out) {
        const size_t start = i;
        if (i < s.size() && s[i] == '-') ++i;
        if (i >= s.size()) return false;
        if (s[i] == '0') {
            ++i;
        } else if (s[i] >= '1' && s[i] <= '9') {
            while (i < s.size() && s[i] >= '0' && s[i] <= '9') ++i;
        } else {
            return false;
        }
        if (i < s.size() && s[i] == '.') {
            ++i;
            if (i >= s.size() || s[i] < '0' || s[i] > '9') return false;
            while (i < s.size() && s[i] >= '0' && s[i] <= '9') ++i;
        }
        if (i < s.size() && (s[i] == 'e' || s[i] == 'E')) {
            ++i;
            if (i < s.size() && (s[i] == '+' || s[i] == '-')) ++i;
            if (i >= s.size() || s[i] < '0' || s[i] > '9') return false;
            while (i < s.size() && s[i] >= '0' && s[i] <= '9') ++i;
        }
        double d = 0;
        auto [ptr, ec] = std::from_chars(s.data() + start, s.data() + i, d);
        if (ec != std::errc() || ptr != s.data() + i || !std::isfinite(d)) return false;
        out = d;
        return true;
    }
    bool value(Value& v, int depth) {
        if (depth > 32) return false;
        ws();
        if (i >= s.size()) return false;
        char c = s[i];
        if (c == '{') {
            ++i;
            v.type = Value::Type::Object;
            ws();
            if (i < s.size() && s[i] == '}') { ++i; return true; }
            while (true) {
                ws();
                std::string key;
                if (i >= s.size() || !str(key)) return false;
                ws();
                if (i >= s.size() || s[i] != ':') return false;
                ++i;
                Value child;
                if (!value(child, depth + 1)) return false;
                v.object[key] = std::move(child);
                ws();
                if (i < s.size() && s[i] == ',') { ++i; continue; }
                if (i < s.size() && s[i] == '}') { ++i; return true; }
                return false;
            }
        }
        if (c == '[') {
            ++i;
            v.type = Value::Type::Array;
            ws();
            if (i < s.size() && s[i] == ']') { ++i; return true; }
            while (true) {
                Value child;
                if (!value(child, depth + 1)) return false;
                v.array.push_back(std::move(child));
                ws();
                if (i < s.size() && s[i] == ',') { ++i; continue; }
                if (i < s.size() && s[i] == ']') { ++i; return true; }
                return false;
            }
        }
        if (c == '"') { v.type = Value::Type::String; return str(v.string); }
        if (lit("true")) { v.type = Value::Type::Boolean; v.boolean = true; return true; }
        if (lit("false")) { v.type = Value::Type::Boolean; v.boolean = false; return true; }
        if (lit("null")) { v.type = Value::Type::Null; return true; }
        double d = 0;
        if (!number(d)) return false;
        v.type = Value::Type::Number;
        v.number = d;
        return true;
    }
};

}  // namespace

bool Parse(const std::string& text, Value& out) {
    Parser p{text};
    Value v;
    if (!p.value(v, 0)) { out = Value(); return false; }
    p.ws();
    if (p.i != text.size()) { out = Value(); return false; }
    out = std::move(v);
    return true;
}

std::string Quote(const std::string& s) {
    std::string out = "\"";
    out.reserve(s.size() + 8);
    for (size_t i = 0; i < s.size();) {
        const unsigned char c = static_cast<unsigned char>(s[i]);
        if (c < 0x80) {
            ++i;
            switch (c) {
                case '"': out += "\\\""; break;
                case '\\': out += "\\\\"; break;
                case '\b': out += "\\b"; break;
                case '\f': out += "\\f"; break;
                case '\n': out += "\\n"; break;
                case '\r': out += "\\r"; break;
                case '\t': out += "\\t"; break;
                default:
                    if (c < 0x20) {
                        char buf[8];
                        snprintf(buf, sizeof buf, "\\u%04x", c);
                        out += buf;
                    } else {
                        out += char(c);
                    }
            }
            continue;
        }
        // Validate UTF-8 sequences so malformed bytes never poison strict parsers (e.g. iOS JSONDecoder).
        size_t len = 0;
        uint32_t cp = 0;
        if ((c & 0xE0) == 0xC0 && i + 1 < s.size()) {
            const unsigned char c1 = static_cast<unsigned char>(s[i + 1]);
            if ((c1 & 0xC0) == 0x80) {
                cp = ((c & 0x1Fu) << 6) | (c1 & 0x3Fu);
                if (cp >= 0x80) len = 2;
            }
        } else if ((c & 0xF0) == 0xE0 && i + 2 < s.size()) {
            const unsigned char c1 = static_cast<unsigned char>(s[i + 1]);
            const unsigned char c2 = static_cast<unsigned char>(s[i + 2]);
            if ((c1 & 0xC0) == 0x80 && (c2 & 0xC0) == 0x80) {
                cp = ((c & 0x0Fu) << 12) | ((c1 & 0x3Fu) << 6) | (c2 & 0x3Fu);
                if (cp >= 0x800 && (cp < 0xD800 || cp > 0xDFFF)) len = 3;
            }
        } else if ((c & 0xF8) == 0xF0 && i + 3 < s.size()) {
            const unsigned char c1 = static_cast<unsigned char>(s[i + 1]);
            const unsigned char c2 = static_cast<unsigned char>(s[i + 2]);
            const unsigned char c3 = static_cast<unsigned char>(s[i + 3]);
            if ((c1 & 0xC0) == 0x80 && (c2 & 0xC0) == 0x80 && (c3 & 0xC0) == 0x80) {
                cp = ((c & 0x07u) << 18) | ((c1 & 0x3Fu) << 12) | ((c2 & 0x3Fu) << 6) | (c3 & 0x3Fu);
                if (cp >= 0x10000 && cp <= 0x10FFFF) len = 4;
            }
        }
        if (len > 0) {
            out.append(s, i, len);
            i += len;
        } else {
            out += "\xEF\xBF\xBD";  // U+FFFD replacement character
            ++i;
        }
    }
    return out + "\"";
}

std::string Dump(const Value& v) {
    switch (v.type) {
        case Value::Type::Null: return "null";
        case Value::Type::Boolean: return v.boolean ? "true" : "false";
        case Value::Type::Number: {
            if (!std::isfinite(v.number)) return "0";
            char buf[40];
            if (std::fabs(v.number) < 9007199254740992.0 && v.number == std::floor(v.number))
                snprintf(buf, sizeof buf, "%lld", static_cast<long long>(v.number));
            else
                snprintf(buf, sizeof buf, "%.17g", v.number);
            return buf;
        }
        case Value::Type::String: return Quote(v.string);
        case Value::Type::Array: {
            std::string out = "[";
            for (size_t i = 0; i < v.array.size(); ++i) {
                if (i) out += ",";
                out += Dump(v.array[i]);
            }
            return out + "]";
        }
        case Value::Type::Object: {
            std::string out = "{";
            for (const auto& [key, child] : v.object) {
                if (out.size() > 1) out += ",";
                out += Quote(key) + ":" + Dump(child);
            }
            return out + "}";
        }
    }
    return "null";
}

std::string Pretty(const Value& root) {
    std::string out;
    std::function<void(const Value&, int)> dump = [&](const Value& v, int indent) {
        std::string pad(indent * 2, ' ');
        switch (v.type) {
            case Value::Type::Null: out += "null"; break;
            case Value::Type::Boolean: out += v.boolean ? "true" : "false"; break;
            case Value::Type::Number: {
                char buf[32];
                if (!std::isfinite(v.number)) {
                    out += "0";
                } else if (std::fabs(v.number) < 9007199254740992.0 &&
                           v.number == static_cast<double>(static_cast<long long>(v.number))) {
                    snprintf(buf, sizeof buf, "%lld", static_cast<long long>(v.number));
                    out += buf;
                } else {
                    snprintf(buf, sizeof buf, "%.10g", v.number);
                    out += buf;
                }
                break;
            }
            case Value::Type::String: out += Quote(v.string); break;
            case Value::Type::Array: {
                out += "[";
                for (size_t i = 0; i < v.array.size(); ++i) {
                    if (i) out += ", ";
                    dump(v.array[i], indent + 1);
                }
                out += "]";
                break;
            }
            case Value::Type::Object: {
                out += "{\n";
                size_t i = 0;
                for (auto& [k, child] : v.object) {
                    out += pad + "  " + Quote(k) + ": ";
                    dump(child, indent + 1);
                    out += (++i < v.object.size()) ? ",\n" : "\n";
                }
                out += pad + "}";
                break;
            }
        }
    };
    dump(root, 0);
    return out + "\n";
}

}  // namespace ayime::json
