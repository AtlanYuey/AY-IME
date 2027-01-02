#include "words.h"

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <map>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

namespace fs = std::filesystem;

namespace {

constexpr std::string_view kHead = "AYW1", kMark = "# ay_main ", kSuffix = ".dict.yaml";

fs::path Utf8(const char *s) {
    const std::string_view text = s ? s : "";
    return fs::path(std::u8string(text.begin(), text.end()));
}

bool Read(const fs::path &file, std::string &out) {
    std::error_code ec;
    const auto size = fs::file_size(file, ec);
    if (ec) return false;
    std::ifstream in(file, std::ios::binary);
    out.resize(size_t(size));
    return in && in.read(out.data(), std::streamsize(size)) && in.gcount() == std::streamsize(size);
}

/// Calls `each(line, line with its end)`.
template <typename Each> void Lines(std::string_view text, Each each) {
    while (!text.empty()) {
        const size_t end = text.find('\n'), whole = end == text.npos ? text.size() : end + 1;
        std::string_view line = text.substr(0, end == text.npos ? whole : end);
        if (line.ends_with('\r')) line.remove_suffix(1);
        each(line, text.substr(0, whole));
        text.remove_prefix(whole);
    }
}

/// "word\tcode" of "word\tcode\tweight".
std::string_view Key(std::string_view line) {
    const size_t first = line.find('\t');
    return first == line.npos ? line : line.substr(0, line.find('\t', first + 1));
}

/// The numbers in "v18.4.10".
std::vector<long> Numbers(std::string_view text) {
    std::vector<long> out;
    bool inside = false;
    for (const char c : text) {
        const bool digit = c >= '0' && c <= '9';
        if (digit && !inside) out.push_back(0);
        if (digit) out.back() = out.back() * 10 + (c - '0');
        inside = digit;
    }
    return out;
}

struct Change {
    std::string_view line;   // empty: the word is taken out
    bool found = false;
};

struct List {
    std::unordered_map<std::string_view, Change> changes;
    std::vector<std::string_view> order;
    uint64_t hash = 14695981039346656037u;
};

/// =name of the list, +word\tcode\tweight, -word\tcode
bool Parse(std::string_view text, std::map<std::string, List> &lists) {
    bool good = text.starts_with(kHead);
    List *list = nullptr;
    size_t number = 0;
    Lines(text, [&](std::string_view line, std::string_view) {
        if (!good || !number++ || line.empty()) return;
        const std::string_view rest = line.substr(1);
        if (line[0] == '=') {
            good = !rest.empty() && rest.find_first_not_of("abcdefghijklmnopqrstuvwxyz0123456789_") == rest.npos;
            list = good ? &lists[std::string(rest)] : nullptr;
            return;
        }
        const std::string_view key = Key(rest);
        good = list && (line[0] == '+' || line[0] == '-') && key.find('\t') != key.npos && key[0] != '#';
        if (!good) return;
        if (list->changes.insert_or_assign(key, Change{line[0] == '+' ? rest : std::string_view()}).second) list->order.push_back(key);
        for (unsigned char c : line) list->hash = (list->hash ^ c) * 1099511628211u;
        list->hash = (list->hash ^ '\n') * 1099511628211u;
    });
    return good;
}

/// The list of the package with its changes, or empty if it has them all.
std::string Changed(std::string_view source, List &list) {
    std::string out;
    out.reserve(source.size() + source.size() / 8);
    bool body = false, differs = false;
    Lines(source, [&](std::string_view line, std::string_view whole) {
        if (!body || line.empty() || line[0] == '#') {
            body = body || line == "...";
            out += whole;
            return;
        }
        const auto it = list.changes.find(Key(line));
        if (it == list.changes.end()) {
            out += whole;
        } else if (Change &change = it->second; change.line.empty() || change.found) {
            differs = true;
        } else {
            change.found = true;
            differs |= change.line != line;
            (out += change.line) += '\n';
        }
    });
    if (!body) return {};
    if (!out.ends_with('\n')) out += '\n';
    for (const std::string_view key : list.order) {
        const Change &change = list.changes.at(key);
        if (change.line.empty() || change.found) continue;
        differs = true;
        (out += change.line) += '\n';
    }
    if (!differs) out.clear();
    return out;
}

/// What a list was made from. It stays as it is as long as this does, and nothing is compiled again.
std::string Mark(const fs::path &source, const List &list) {
    std::error_code ec;
    char text[120];
    std::snprintf(text, sizeof text, "%016llx %llu %lld", (unsigned long long)list.hash, (unsigned long long)fs::file_size(source, ec),
                  (long long)fs::last_write_time(source, ec).time_since_epoch().count());
    return std::string(kMark) + text;
}

std::string FirstLine(const fs::path &file) {
    std::ifstream in(file, std::ios::binary);
    std::string line;
    std::getline(in, line);
    return line;
}

bool Write(const fs::path &file, const std::string &mark, const std::string &text) {
    std::error_code ec;
    fs::create_directories(file.parent_path(), ec);
    fs::path temp = file;
    temp += ".tmp";
    {
        std::ofstream out(temp, std::ios::binary | std::ios::trunc);
        out << mark << '\n' << text;
        out.close();
        if (!out) {
            fs::remove(temp, ec);
            return false;
        }
    }
    fs::rename(temp, file, ec);
    if (!ec) return true;
    fs::remove(temp, ec);
    return false;
}

int Apply(const fs::path &shared, const fs::path &user) {
    std::error_code ec;
    std::string text;
    std::map<std::string, List> lists;
    bool good = true;
    if (Read(user / "ay_main.txt", text) || Read(shared / "ay_main.txt", text)) good = Parse(text, lists);
    // A package can be made on the day of a new 万象, before the changes are: then it is ahead of them.
    std::string_view first = std::string_view(text).substr(0, text.find('\n'));
    first.remove_prefix(std::min(first.size(), kHead.size()));
    const std::vector<long> version = Numbers(first);
    if (!version.empty() && version < Numbers(FirstLine(shared / "version.txt"))) lists.clear();
    if (!good) lists.clear();

    int count = 0;
    std::map<std::string, bool> keep;
    for (auto &[name, list] : lists) {
        const std::string file = name + std::string(kSuffix);
        const fs::path source = shared / "dicts" / file, target = user / "dicts" / file;
        if (list.changes.empty() || !fs::exists(source, ec)) continue;
        const std::string mark = Mark(source, list);
        if (FirstLine(target) != mark) {
            std::string from;
            if (!Read(source, from)) {
                good = false;
                continue;
            }
            const std::string changed = Changed(from, list);
            if (changed.empty()) continue;
            if (!Write(target, mark, changed)) {
                good = false;
                continue;
            }
        }
        keep[file] = true;
        ++count;
    }
    // Lists made for an older package or from older changes. Only what was written here.
    for (const auto &entry : fs::directory_iterator(user / "dicts", ec)) {
        const std::u8string wide = entry.path().filename().u8string();
        const std::string name(wide.begin(), wide.end());
        if (name.ends_with(kSuffix) && !keep.contains(name) && FirstLine(entry.path()).starts_with(kMark)) fs::remove(entry.path(), ec);
    }
    return good ? count : -1;
}

}  // namespace

extern "C" int ay_words_apply(const char *shared, const char *user) {
    try {
        return Apply(Utf8(shared), Utf8(user));
    } catch (...) {
        return -1;   // no memory, an odd name: the package's own lists do
    }
}
