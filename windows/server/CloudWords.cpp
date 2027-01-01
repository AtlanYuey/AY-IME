#include "CloudWords.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>

#include "Json.h"

namespace ayime::cloud {

namespace {

constexpr size_t kMaxText = 64u << 20;
constexpr double kFade = 200;   // librime's formula_d

uint64_t Hash(std::string_view key) {
    uint64_t h = 14695981039346656037ull;
    for (const char c : key) h = (h ^ static_cast<unsigned char>(c)) * 1099511628211ull;
    return h;
}

// librime (since 1.19) no longer offers a word whose recent use has faded below 1e-200, however often
// it was used. 0 is that as well, and Write leaves small weights out.
constexpr double kLeast = 1e-9;
double Faded(double weight, double from, double to) { return from < to ? weight * std::exp((from - to) / kFade) : weight; }

bool ValidKey(std::string_view key) {
    const size_t tab = key.find('\t');
    return tab != std::string_view::npos && tab > 0 && tab + 1 < key.size() && key.size() <= 512 &&
           key.find('\t', tab + 1) == std::string_view::npos &&
           std::none_of(key.begin(), key.end(), [](char c) { return static_cast<unsigned char>(c) < 0x20 && c != '\t'; });
}

// Calls `line` with every line, without its end.
template <typename F>
void EachLine(std::string_view text, F&& line) {
    while (!text.empty()) {
        const size_t end = text.find('\n');
        std::string_view l = text.substr(0, end);
        if (!l.empty() && l.back() == '\r') l.remove_suffix(1);
        line(l);
        if (end == std::string_view::npos) break;
        text.remove_prefix(end + 1);
    }
}

double Number(std::string_view text) { return std::strtod(std::string(text.substr(0, 40)).c_str(), nullptr); }

// Which of two records of a word counts, the same on every device: the one with more uses, and
// between equal ones the deletion. Using a deleted word again adds one use, so that wins.
bool Says(int commits, int known) {
    return std::abs(commits) > std::abs(known) || (std::abs(commits) == std::abs(known) && commits < 0 && known > 0);
}

}  // namespace

bool FromSnapshot(std::string_view text, Words& out) {
    out = Words();
    if (text.size() > kMaxText || text.find("#@/db_type\tuserdb") == std::string_view::npos) return false;
    EachLine(text, [&](std::string_view l) {
        if (l.rfind("#@/tick\t", 0) == 0) out.tick = Number(l.substr(8));
    });
    EachLine(text, [&](std::string_view l) {
        if (l.empty() || l[0] == '#') return;
        const size_t tab = l.rfind('\t');
        if (tab == std::string_view::npos || !ValidKey(l.substr(0, tab))) return;
        Row row;
        double tick = 0;
        std::string_view value = l.substr(tab + 1);
        while (!value.empty()) {
            const size_t space = value.find(' ');
            const std::string_view part = value.substr(0, space);
            if (part.rfind("c=", 0) == 0) row.commits = int(std::clamp(Number(part.substr(2)), -1e9, 1e9));
            else if (part.rfind("d=", 0) == 0) row.weight = Number(part.substr(2));
            else if (part.rfind("t=", 0) == 0) tick = Number(part.substr(2));
            if (space == std::string_view::npos) break;
            value.remove_prefix(space + 1);
        }
        if (!row.commits) return;
        row.key = std::string(l.substr(0, tab));
        row.weight = Faded(row.weight, tick, out.tick);
        out.rows.push_back(std::move(row));
    });
    return true;
}

std::string ToSnapshot(const Words& words, const std::string& from) {
    char number[80];
    std::snprintf(number, sizeof number, "%.0f", words.tick);
    const std::string tick = number;
    std::string out = "# Rime user dictionary\n#@/db_name\twanxiang\n#@/db_type\tuserdb\n#@/rime_version\t1.0\n#@/tick\t" + tick +
                      "\n#@/user_id\t" + from + "\n";
    for (const Row& row : words.rows) {
        const double weight = row.commits > 0 ? std::max(row.weight, kLeast) : row.weight;
        std::snprintf(number, sizeof number, "\tc=%d d=%.6g t=", row.commits, weight);
        out += row.key + number + tick + "\n";
    }
    return out;
}

std::string Woken(std::string_view exported) {
    Words words;
    if (!FromSnapshot(exported, words)) return {};
    std::erase_if(words.rows, [](const Row& row) { return row.commits < 0 || row.weight > 1e-100; });
    return words.rows.empty() ? std::string() : ToSnapshot(words, "woken");
}

std::string Write(const Words& words) {
    char number[80];
    std::snprintf(number, sizeof number, "{\"v\":1,\"tick\":%.0f,\"time\":%.0f,\"name\":", words.tick, words.time);
    std::string out = number + json::Quote(words.name) + "}\n";
    for (const Row& row : words.rows) {
        out += row.key;
        if (row.weight >= 0.001) std::snprintf(number, sizeof number, "\t%d\t%.3g\n", row.commits, row.weight);
        else std::snprintf(number, sizeof number, "\t%d\n", row.commits);
        out += number;
    }
    return out;
}

bool Read(std::string_view text, Words& out) {
    out = Words();
    json::Value head;
    const size_t end = text.find('\n');
    if (text.size() > kMaxText || end == std::string_view::npos || !json::Parse(std::string(text.substr(0, end)), head)) return false;
    if (!head.get("v") || head.get("v")->asNumber(0) != 1) return false;
    out.tick = head.get("tick") ? head.get("tick")->asNumber(0) : 0;
    out.time = head.get("time") ? head.get("time")->asNumber(0) : 0;
    out.name = json::Text(head, "name");
    if (!(out.tick >= 0 && out.tick < 4e9)) return false;
    EachLine(text.substr(end + 1), [&](std::string_view l) {
        const size_t code = l.find('\t');
        const size_t word = code == std::string_view::npos ? code : l.find('\t', code + 1);
        if (word == std::string_view::npos || !ValidKey(l.substr(0, word))) return;
        const std::string_view rest = l.substr(word + 1);
        const size_t tab = rest.find('\t');
        Row row;
        row.commits = int(std::clamp(Number(rest.substr(0, tab)), -1e9, 1e9));
        if (tab != std::string_view::npos) row.weight = Number(rest.substr(tab + 1));
        if (!row.commits || !(row.weight >= 0 && row.weight < 1e9)) return;
        row.key = std::string(l.substr(0, word));
        out.rows.push_back(std::move(row));
    });
    return true;
}

std::vector<Row> Changed(const Words& own, const Known& known) {
    std::vector<Row> out;
    for (const Row& row : own.rows) {
        const auto it = known.find(Hash(row.key));
        // Used here while it was deleted elsewhere: the word stays, and the others hear of it.
        const bool both = it != known.end() && row.commits > 0 && it->second == -row.commits;
        // It is one use behind here since; deleting it still has to count.
        const bool behind = it != known.end() && row.commits < 0 && it->second == 1 - row.commits;
        if (it == known.end() || both || behind || Says(row.commits, it->second)) out.push_back(row);
        if (both) ++out.back().commits;
        if (behind) --out.back().commits;
    }
    return out;
}

std::vector<Row> News(const Words& theirs, const Known& known) {
    std::vector<Row> out;
    for (const Row& row : theirs.rows) {
        const auto it = known.find(Hash(row.key));
        if (it != known.end() && !Says(row.commits, it->second)) continue;
        out.push_back(row);
        // librime only takes over a larger number: a word deleted elsewhere needs one more than it
        // has here. Not again once the deletion is known, or two devices would go on for ever.
        if (row.commits < 0 && (it == known.end() || it->second > 0)) --out.back().commits;
    }
    return out;
}

void Remember(Known& known, const std::vector<Row>& rows) {
    for (const Row& row : rows) {
        const auto [it, added] = known.try_emplace(Hash(row.key), row.commits);
        if (!added && Says(row.commits, it->second)) it->second = row.commits;
    }
}

void Overlay(Words& mine, const std::vector<Row>& rows, double tick) {
    std::unordered_map<std::string_view, const Row*> newer;
    for (const Row& row : rows) newer[row.key] = &row;
    std::erase_if(mine.rows, [&](const Row& row) { return newer.count(row.key) > 0; });
    for (Row& row : mine.rows) row.weight = Faded(row.weight, mine.tick, tick);
    mine.rows.insert(mine.rows.end(), rows.begin(), rows.end());
    std::sort(mine.rows.begin(), mine.rows.end(), [](const Row& a, const Row& b) { return a.key < b.key; });
    mine.tick = tick;
}

Words Full(Words own, const Words& mine, const std::vector<Row>& changed) {
    std::unordered_map<std::string_view, int> uses;
    for (const Row& row : own.rows) uses[row.key] = row.commits;
    std::vector<Row> beyond;
    for (const Row& row : mine.rows) {
        const auto it = uses.find(row.key);
        if (it == uses.end() || Says(row.commits, it->second)) beyond.push_back(row);
    }
    const double tick = own.tick;
    Overlay(own, beyond, tick);
    Overlay(own, changed, tick);
    return own;
}

std::string SaveKnown(const Known& known) {
    std::string out = "AYK1";
    out.reserve(4 + known.size() * 12);
    for (const auto& [hash, commits] : known) {
        for (int i = 0; i < 8; ++i) out += char(hash >> (8 * i));
        for (int i = 0; i < 4; ++i) out += char(uint32_t(commits) >> (8 * i));
    }
    return out;
}

bool LoadKnown(std::string_view data, Known& out) {
    out.clear();
    if (data.size() < 4 || data.substr(0, 4) != "AYK1" || (data.size() - 4) % 12) return false;
    out.reserve((data.size() - 4) / 12);
    for (size_t at = 4; at < data.size(); at += 12) {
        uint64_t hash = 0;
        uint32_t commits = 0;
        for (int i = 0; i < 8; ++i) hash |= uint64_t(static_cast<unsigned char>(data[at + i])) << (8 * i);
        for (int i = 0; i < 4; ++i) commits |= uint32_t(static_cast<unsigned char>(data[at + 8 + i])) << (8 * i);
        out[hash] = int(commits);
    }
    return true;
}

// ---------------------------------------------------------------- DEFLATE

namespace {

constexpr int kLengthBase[29] = {3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258};
constexpr int kLengthBits[29] = {0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0};
constexpr int kFarBase[30] = {1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577};
constexpr int kFarBits[30] = {0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13};

class Out {
public:
    void Bits(uint32_t value, int count) {   // least significant first
        hold_ |= uint64_t(value) << used_;
        used_ += count;
        while (used_ >= 8) {
            bytes += char(hold_);
            hold_ >>= 8;
            used_ -= 8;
        }
    }
    void Code(uint32_t code, int count) {   // Huffman codes: most significant first
        uint32_t turned = 0;
        for (int i = 0; i < count; ++i) turned |= ((code >> i) & 1u) << (count - 1 - i);
        Bits(turned, count);
    }
    void Symbol(int s) {   // the fixed code
        if (s < 144) Code(uint32_t(0x30 + s), 8);
        else if (s < 256) Code(uint32_t(0x190 + s - 144), 9);
        else if (s < 280) Code(uint32_t(s - 256), 7);
        else Code(uint32_t(0xC0 + s - 280), 8);
    }
    void Finish() {
        if (used_) bytes += char(hold_);
        hold_ = 0;
        used_ = 0;
    }
    std::string bytes;

private:
    uint64_t hold_ = 0;
    int used_ = 0;
};

class In {
public:
    explicit In(std::string_view data) : data_(data) {}
    int Bit() { return Bits(1); }
    int Bits(int count) {
        while (used_ < count) {
            if (at_ >= data_.size()) {
                bad = true;
                return 0;
            }
            hold_ |= uint32_t(static_cast<unsigned char>(data_[at_++])) << used_;
            used_ += 8;
        }
        const int value = int(hold_ & ((1u << count) - 1));
        hold_ >>= count;
        used_ -= count;
        return value;
    }
    bool Stored(std::string& out, size_t limit) {
        hold_ = 0;
        used_ = 0;
        if (at_ + 4 > data_.size()) return false;
        const auto byte = [&](size_t i) { return size_t(static_cast<unsigned char>(data_[at_ + i])); };
        const size_t size = byte(0) | byte(1) << 8;
        if ((size ^ 0xFFFF) != (byte(2) | byte(3) << 8) || at_ + 4 + size > data_.size() || out.size() + size > limit) return false;
        out.append(data_.substr(at_ + 4, size));
        at_ += 4 + size;
        return true;
    }
    bool bad = false;

private:
    std::string_view data_;
    size_t at_ = 0;
    uint32_t hold_ = 0;
    int used_ = 0;
};

struct Huffman {
    int count[16] = {};
    int symbol[288] = {};

    Huffman(const unsigned char* lengths, int n) {
        for (int i = 0; i < n; ++i) ++count[lengths[i]];
        count[0] = 0;
        int start[16] = {};
        for (int i = 1; i < 15; ++i) start[i + 1] = start[i] + count[i];
        for (int i = 0; i < n; ++i)
            if (lengths[i]) symbol[start[lengths[i]]++] = i;
    }
    bool Fits() const {   // no more codes than there is room for
        int left = 1;
        for (int i = 1; i < 16; ++i) {
            left = left * 2 - count[i];
            if (left < 0) return false;
        }
        return true;
    }
    int Next(In& in) const {
        int code = 0, first = 0, index = 0;
        for (int i = 1; i < 16; ++i) {
            code |= in.Bit();
            if (in.bad) return -1;
            if (code - count[i] < first) return symbol[index + code - first];
            index += count[i];
            first = (first + count[i]) << 1;
            code <<= 1;
        }
        return -1;
    }
};

bool Blocks(In& in, const Huffman& letters, const Huffman& distances, std::string& out, size_t limit) {
    for (;;) {
        const int s = letters.Next(in);
        if (s < 0 || in.bad) return false;
        if (s == 256) return true;
        if (s < 256) {
            if (out.size() >= limit) return false;
            out += char(s);
            continue;
        }
        if (s > 285) return false;
        const int length = kLengthBase[s - 257] + in.Bits(kLengthBits[s - 257]);
        const int d = distances.Next(in);
        if (d < 0 || d > 29) return false;
        const size_t back = size_t(kFarBase[d] + in.Bits(kFarBits[d]));
        if (in.bad || back > out.size() || out.size() + size_t(length) > limit) return false;
        for (int i = 0; i < length; ++i) out += out[out.size() - back];
    }
}

}  // namespace

std::string Deflate(std::string_view data) {
    constexpr size_t kWindow = 32768, kSlots = 1u << 15;
    constexpr int kTries = 48;
    Out out;
    out.Bits(1, 1);   // the only block
    out.Bits(1, 2);   // fixed codes
    std::vector<int64_t> head(kSlots, -1), previous(kWindow, -1);
    const auto slot = [&](size_t i) {
        const uint32_t v = uint32_t(static_cast<unsigned char>(data[i])) | uint32_t(static_cast<unsigned char>(data[i + 1])) << 8 |
                           uint32_t(static_cast<unsigned char>(data[i + 2])) << 16;
        return size_t((v * 2654435761u) >> 17);
    };
    for (size_t i = 0; i < data.size();) {
        size_t length = 0, back = 0;
        if (i + 3 <= data.size()) {
            const size_t most = std::min<size_t>(258, data.size() - i);
            int tries = kTries;
            for (int64_t at = head[slot(i)]; at >= 0 && i - size_t(at) <= kWindow - 1 && tries--; at = previous[size_t(at) % kWindow]) {
                size_t n = 0;
                while (n < most && data[size_t(at) + n] == data[i + n]) ++n;
                if (n > length) {
                    length = n;
                    back = i - size_t(at);
                    if (n == most) break;
                }
            }
        }
        const size_t step = length >= 3 ? length : 1;
        if (length >= 3) {
            const int l = int(std::upper_bound(kLengthBase, kLengthBase + 29, int(length)) - kLengthBase) - 1;
            out.Symbol(257 + l);
            out.Bits(uint32_t(length - size_t(kLengthBase[l])), kLengthBits[l]);
            const int d = int(std::upper_bound(kFarBase, kFarBase + 30, int(back)) - kFarBase) - 1;
            out.Code(uint32_t(d), 5);
            out.Bits(uint32_t(back - size_t(kFarBase[d])), kFarBits[d]);
        } else {
            out.Symbol(static_cast<unsigned char>(data[i]));
        }
        for (size_t end = i + step; i < end; ++i) {
            if (i + 3 > data.size()) continue;
            previous[i % kWindow] = head[slot(i)];
            head[slot(i)] = int64_t(i);
        }
    }
    out.Symbol(256);
    out.Finish();
    return std::move(out.bytes);
}

bool Inflate(std::string_view data, size_t size, std::string& out) {
    out.clear();
    if (size > kMaxText) return false;
    out.reserve(size);
    In in(data);
    for (bool last = false; !last;) {
        last = in.Bit() != 0;
        const int kind = in.Bits(2);
        if (in.bad) return false;
        if (kind == 0) {
            if (!in.Stored(out, size)) return false;
            continue;
        }
        unsigned char lengths[320] = {};
        int letters = 288, distances = 30;
        if (kind == 1) {
            std::memset(lengths, 8, 144);
            std::memset(lengths + 144, 9, 112);
            std::memset(lengths + 256, 7, 24);
            std::memset(lengths + 280, 8, 8);
            std::memset(lengths + 288, 5, 30);
        } else if (kind == 2) {
            static constexpr int kOrder[19] = {16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15};
            letters = in.Bits(5) + 257;
            distances = in.Bits(5) + 1;
            const int codes = in.Bits(4) + 4;
            if (in.bad || letters > 286 || distances > 30) return false;
            unsigned char sizes[19] = {};
            for (int i = 0; i < codes; ++i) sizes[kOrder[i]] = static_cast<unsigned char>(in.Bits(3));
            const Huffman first(sizes, 19);
            if (in.bad || !first.Fits()) return false;
            for (int i = 0; i < letters + distances;) {
                const int s = first.Next(in);
                if (s < 0) return false;
                if (s < 16) {
                    lengths[i++] = static_cast<unsigned char>(s);
                    continue;
                }
                if (s == 16 && !i) return false;
                const unsigned char value = s == 16 ? lengths[i - 1] : 0;
                int repeat = s == 16 ? 3 + in.Bits(2) : s == 17 ? 3 + in.Bits(3) : 11 + in.Bits(7);
                if (in.bad || i + repeat > letters + distances) return false;
                while (repeat--) lengths[i++] = value;
            }
        } else {
            return false;
        }
        const Huffman a(lengths, letters), b(lengths + letters, distances);
        if (!a.Fits() || !b.Fits() || !Blocks(in, a, b, out, size)) return false;
    }
    return out.size() == size;
}

std::string Squeeze(std::string_view text) {
    const std::string sizes = Deflate(text);
    const bool use = sizes.size() < text.size();
    std::string out(1, use ? '\1' : '\0');
    for (int i = 0; i < 4; ++i) out += char(uint32_t(text.size()) >> (8 * i));
    return out.append(use ? std::string_view(sizes) : text);
}

bool Unsqueeze(std::string_view payload, std::string& text) {
    if (payload.size() < 5) return false;
    size_t size = 0;
    for (int i = 0; i < 4; ++i) size |= size_t(static_cast<unsigned char>(payload[1 + i])) << (8 * i);
    const std::string_view data = payload.substr(5);
    if (payload[0] == 1) return Inflate(data, size, text);
    if (payload[0] != 0 || data.size() != size) return false;
    text = std::string(data);
    return true;
}

namespace {
constexpr std::string_view kLetters = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ";   // no 0 1 I O

char CheckLetter(std::string_view text) {
    size_t sum = 0;
    for (size_t i = 0; i < kPasswordLength - 1; ++i) sum += (2 * i + 1) * kLetters.find(text[i]);
    return kLetters[sum % kLetters.size()];
}
}  // namespace

std::string MakePassword(const uint8_t random[kPasswordLength - 1]) {
    std::string out;
    for (size_t i = 0; i < kPasswordLength - 1; ++i) out += kLetters[random[i] % kLetters.size()];
    return out + CheckLetter(out);
}

std::string CleanPassword(std::string_view typed) {
    std::string out;
    for (char c : typed) {
        if (c == '-' || c == ' ' || c == '\t' || c == '\r' || c == '\n') continue;
        if (c >= 'a' && c <= 'z') c = char(c - 'a' + 'A');
        if (kLetters.find(c) == std::string_view::npos) return {};
        out += c;
    }
    return out.size() == kPasswordLength && out.back() == CheckLetter(out) ? out : std::string();
}

std::string ShownPassword(const std::string& clean) {
    std::string out;
    for (size_t i = 0; i < clean.size(); ++i) {
        if (i && i % 5 == 0) out += '-';
        out += clean[i];
    }
    return out;
}

}  // namespace ayime::cloud
