#include "Latin.h"

#include <algorithm>
#include <fstream>
#include <iterator>
#include <set>

#include "../common/Protocol.h"

namespace ayime {
namespace {
namespace key = proto::key;

constexpr int kClearly = 22;     // this much more common than the word as it was typed: "año", not "ano"
constexpr size_t kLimit = 9;

// Without capitals, á é í ó ú ü as vowels, ñ as n; 0 for anything else.
char Plain(uint32_t c) {
    if (c >= 'a' && c <= 'z') return char(c);
    if (c >= 'A' && c <= 'Z') return char(c + 32);
    switch (c) {
        case 0xe1: case 0xc1: return 'a';
        case 0xe9: case 0xc9: return 'e';
        case 0xed: case 0xcd: return 'i';
        case 0xf3: case 0xd3: return 'o';
        case 0xfa: case 0xda: case 0xfc: case 0xdc: return 'u';
        case 0xf1: case 0xd1: return 'n';
        default: return 0;
    }
}

uint32_t Lower(uint32_t c) { return (c >= 'A' && c <= 'Z') || (c >= 0xc0 && c <= 0xde) ? c + 32 : c; }
uint32_t Upper(uint32_t c) { return (c >= 'a' && c <= 'z') || (c >= 0xe0 && c <= 0xfe && c != 0xf7) ? c - 32 : c; }

std::wstring Map(std::wstring text, uint32_t (*change)(uint32_t)) {
    for (wchar_t& c : text) c = wchar_t(change(uint32_t(c)));
    return text;
}

std::wstring Capital(std::wstring word) {
    if (!word.empty()) word[0] = wchar_t(Upper(uint32_t(word[0])));
    return word;
}

// Everything in the tables is below U+0100: one or two bytes.
struct Letter {
    uint32_t value;
    size_t size;
};
Letter At(const std::string& b, size_t i) {
    const auto c = uint8_t(b[i]);
    if (c < 0x80) return {c, 1};
    return {uint32_t(c & 0x1f) << 6 | (uint8_t(b[i + 1]) & 0x3f), 2};
}

std::wstring Wide(const std::string& b, size_t from, size_t to) {
    std::wstring out;
    while (from < to) {
        const Letter l = At(b, from);
        out += wchar_t(l.value);
        from += l.size;
    }
    return out;
}

std::string Narrow(const std::wstring& text) {
    std::string out;
    for (wchar_t w : text) {
        const auto c = uint32_t(w);
        if (c < 0x80) out += char(c);
        else (out += char(0xc0 | (c >> 6 & 0x1f))) += char(0x80 | (c & 0x3f));
    }
    return out;
}

// The word of the line at `at` against `key`: negative if it comes before.
int Compare(const std::string& b, size_t at, const std::string& key) {
    size_t i = 0;
    while (b[at] != '\t') {
        if (i >= key.size()) return 1;
        const Letter l = At(b, at);
        const char c = Plain(l.value);
        if (c != key[i]) return uint8_t(c ? c : 0xff) < uint8_t(key[i]) ? -1 : 1;
        at += l.size;
        ++i;
    }
    return i < key.size() ? -1 : 0;
}

// Capitals as in `typed`; names keep their own.
std::wstring Shape(const std::wstring& word, const std::wstring& typed) {
    if (typed.empty() || Lower(uint32_t(typed[0])) == uint32_t(typed[0])) return word;
    if (typed.size() > 1 && typed == Map(typed, Upper)) return Map(word, Upper);
    return Capital(word);
}

bool Contains(const std::vector<std::wstring>& list, const std::wstring& word) {
    return std::find(list.begin(), list.end(), word) != list.end();
}

// The last two words of the sentence at the end of `line`, fewer at its beginning; nothing if what
// comes before cannot be followed.
std::optional<std::vector<std::wstring>> Sentence(const std::wstring& line) {
    std::vector<std::wstring> words;
    std::wstring word;
    auto done = [&] {
        words.insert(words.begin(), Map(std::wstring(word.rbegin(), word.rend()), Lower));
        word.clear();
    };
    for (size_t i = line.size(); i-- > 0;) {
        const wchar_t c = line[i];
        if (LatinWords::IsLetter(c)) {
            word += c;
            continue;
        }
        if (!word.empty()) {
            done();
            if (words.size() == 2) return words;
        }
        if (c == L' ' || c == L'\xa0') continue;
        if (std::wstring_view(L".!?\xbf\xa1\n\x2026").find(c) != std::wstring_view::npos) return words;
        if (words.empty()) return std::nullopt;
        return words;
    }
    if (!word.empty()) done();
    return words;
}
}  // namespace

// ---------------------------------------------------------------- words

bool LatinWords::IsLetter(wchar_t c) { return Plain(uint32_t(c)) != 0; }

bool LatinWords::Load(const std::filesystem::path& folder) {
    auto read = [&](const char* name) {
        std::ifstream in(folder / name, std::ios::binary);
        std::string text{std::istreambuf_iterator<char>(in), {}};
        if (text.empty() || text.back() != '\n') text.clear();
        return text;
    };
    words_ = read("es_words.tsv");
    next_ = read("es_next.tsv");
    return Loaded();
}

LatinWords::Offer LatinWords::For(const std::wstring& typed, const std::wstring& line) const {
    Offer offer;
    std::string key;
    for (wchar_t c : typed) key += Plain(uint32_t(c));
    if (key.empty() || key.find('\0') != std::string::npos) return offer;
    const auto sentence = Sentence(line);
    const auto expected = sentence ? Continuations(*sentence) : std::vector<std::wstring>();
    const std::wstring low = Map(typed, Lower);
    auto found = Beginning(key, low, expected);
    std::optional<int> own;
    for (const Found& f : found)
        if (f.whole && f.word == low && !own) own = f.score;
    std::erase_if(found, [&](const Found& f) { return f.word == low || f.score == 0; });

    std::vector<std::wstring> items;
    if (!found.empty() && found[0].whole && (!own || found[0].score - *own >= kClearly)) {
        offer.replaces = true;
        items.push_back(found[0].word);
        found.erase(found.begin());
    }
    items.push_back(typed);
    if (!own && !offer.replaces && key.size() > 2) {
        auto more = Corrections(key);
        more.resize(std::min<size_t>(more.size(), found.empty() ? 5 : 2));
        items.insert(items.end(), more.begin(), more.end());
    }
    for (const Found& f : found)
        if (!Contains(items, f.word)) items.push_back(f.word);
    for (const std::wstring& item : items) {
        if (offer.items.size() >= kLimit) break;
        const std::wstring shown = item == typed ? typed : Shape(item, typed);
        if (!Contains(offer.items, shown)) offer.items.push_back(shown);
    }
    if (offer.replaces && offer.items.front() == typed) offer.replaces = false;
    return offer;
}

std::vector<std::wstring> LatinWords::Follow(const std::wstring& line) const {
    const auto sentence = Sentence(line);
    if (!sentence || (!line.empty() && IsLetter(line.back()))) return {};
    auto found = Continuations(*sentence);
    found.resize(std::min(found.size(), kLimit));
    if (sentence->empty())
        for (auto& word : found) word = Capital(word);
    return found;
}

std::vector<std::wstring> LatinWords::Continuations(const std::vector<std::wstring>& words) const {
    std::vector<std::string> keys;
    if (words.empty()) keys = {"^"};
    else if (words.size() == 1) keys = {"^ " + Narrow(words[0]), Narrow(words[0])};
    else keys = {Narrow(words[0]) + " " + Narrow(words[1]), Narrow(words[1])};
    std::vector<std::wstring> found;
    for (const auto& key : keys)
        for (auto& word : Lookup(key))
            if (!Contains(found, word)) found.push_back(word);
    return found;
}

std::vector<std::wstring> LatinWords::Lookup(const std::string& key) const {
    size_t low = 0, high = next_.size();
    while (low < high) {
        size_t line = (low + high) / 2;
        while (line > low && next_[line - 1] != '\n') --line;
        const size_t end = next_.find('\n', line), tab = next_.find('\t', line);
        // Bytes as unsigned numbers, as they were sorted.
        const int order = std::string_view(next_).substr(line, tab - line).compare(key);
        if (order == 0) {
            std::vector<std::wstring> out;
            for (size_t at = tab + 1; at < end;) {
                const size_t to = std::min(next_.find(' ', at), end);
                if (to > at) out.push_back(Wide(next_, at, to));
                at = to + 1;
            }
            return out;
        }
        if (order < 0) low = end + 1;
        else high = line;
    }
    return {};
}

size_t LatinWords::LowerBound(const std::string& key) const {
    size_t low = 0, high = words_.size();
    while (low < high) {
        size_t line = (low + high) / 2;
        while (line > low && words_[line - 1] != '\n') --line;
        if (Compare(words_, line, key) < 0) low = words_.find('\n', line) + 1;
        else high = line;
    }
    return low;
}

// All words that begin with `key`, best first. Accents that were typed have to be there.
std::vector<LatinWords::Found> LatinWords::Beginning(const std::string& key, const std::wstring& typed,
                                                     const std::vector<std::wstring>& expected) const {
    struct Row {
        size_t line, end;
        int score;
        bool whole;
    };
    constexpr size_t kKeep = 24;
    std::vector<Row> best;
    const std::string& b = words_;
    for (size_t at = LowerBound(key); at < b.size();) {
        size_t end = at, letters = 0;
        bool fits = true;
        while (b[end] != '\t') {
            const Letter l = At(b, end);
            if (letters < key.size()) {
                if (Plain(l.value) != key[letters]) break;
                // á was typed: not a. An accent that is in the word only may have been left out.
                if (uint32_t(typed[letters]) > 0x7f && uint32_t(typed[letters]) != Lower(l.value)) fits = false;
            }
            ++letters;
            end += l.size;
        }
        if (letters < key.size()) break;   // past the last one
        const bool whole = letters == key.size();
        int score = int(uint8_t(b[end + 1])) - 33 + (whole ? 40 : 0);
        if (fits && (score > 0 || whole)) {
            if (!expected.empty()) {
                const auto it = std::find(expected.begin(), expected.end(), Wide(b, at, end));
                if (it != expected.end()) score += std::max(4, 30 - int(it - expected.begin()) * 3);
            }
            if (best.size() < kKeep || score > best.back().score) {
                const auto place = std::find_if(best.begin(), best.end(), [&](const Row& r) { return r.score < score; });
                best.insert(place, {at, end, score, whole});
                if (best.size() > kKeep) best.pop_back();
            }
        }
        at = end + 3;
    }
    std::vector<Found> out;
    for (const Row& r : best)   // words that are never offered still count as words
        out.push_back({Wide(b, r.line, r.end), b[r.end + 1] == '!' ? 0 : r.score, r.whole});
    return out;
}

// Words one slip away from `key`: a letter too many, missing, wrong or two of them swapped.
std::vector<std::wstring> LatinWords::Corrections(const std::string& key) const {
    static const char* const kNear[] = {"qwsz", "vghn", "xdfv", "serfcx", "wsdr", "drtgvc", "ftyhbv", "gyujnb", "ujko",
                                        "huikmn", "jiolm", "kop", "njk", "bhjm", "iklp", "ol", "wa", "edft", "awedxz",
                                        "rfgy", "yhji", "cfgb", "qase", "zsdc", "tghu", "asx"};
    std::set<std::string> tried{key};
    std::vector<std::pair<std::wstring, int>> found;
    auto attempt = [&](const std::string& other, int bonus) {
        if (!tried.insert(other).second) return;
        int best = 0;
        size_t from = 0, to = 0;
        for (size_t at = LowerBound(other); at < words_.size() && Compare(words_, at, other) == 0;) {
            const size_t tab = words_.find('\t', at);
            const int score = int(uint8_t(words_[tab + 1])) - 33;
            if (score > best) best = score, from = at, to = tab;
            at = tab + 3;
        }
        if (best > 14) found.emplace_back(Wide(words_, from, to), best + bonus);
    };
    for (size_t i = 0; i < key.size(); ++i) {
        if (i + 1 < key.size()) {   // fingers in the wrong order
            std::string swapped = key;
            std::swap(swapped[i], swapped[i + 1]);
            attempt(swapped, 8);
        }
        for (const char* near = kNear[key[i] - 'a']; *near; ++near) {
            std::string other = key;
            other[i] = *near;
            attempt(other, 6);
        }
        std::string less = key;
        less.erase(i, 1);
        attempt(less, i > 0 && key[i] == key[i - 1] ? 8 : 0);
        for (char c = 'a'; c <= 'z'; ++c) {
            std::string more = key;
            more.insert(i + 1, 1, c);
            attempt(more, c == key[i] ? 6 : 2);
        }
    }
    std::stable_sort(found.begin(), found.end(), [](const auto& a, const auto& b) { return a.second > b.second; });
    std::vector<std::wstring> out;
    for (auto& f : found) out.push_back(std::move(f.first));
    return out;
}

// ---------------------------------------------------------------- typing

std::wstring LatinInput::Write(std::wstring text) {
    line_ += text;
    if (line_.size() > 160) line_.erase(0, line_.size() - 160);
    word_.clear();
    items_.clear();
    highlighted_ = 0;
    space_ = false;
    return text;
}

std::wstring LatinInput::Finish() { return Write(word_); }

LatinInput::Answer LatinInput::Choose(size_t index) {
    if (word_.empty() || index >= items_.size()) return {};
    Answer a{true, Write(items_[index])};
    space_ = true;
    return a;
}

void LatinInput::Refresh(const LatinWords& words) {
    highlighted_ = 0;
    items_.clear();
    if (word_.empty()) return;
    const auto offer = words.For(word_, line_);
    items_ = offer.items;
    if (items_.empty()) items_.push_back(word_);
    // Two words at once where the second is likely: "buenos días".
    std::vector<std::wstring> longer;
    for (const auto& next : words.Follow(line_ + items_[0] + L" ")) {
        longer.push_back(items_[0] + L" " + next);
        if (longer.size() == 3) break;
    }
    const size_t place = std::min<size_t>(items_.size(), offer.replaces ? 2 : 1);
    items_.insert(items_.begin() + long(place), longer.begin(), longer.end());
    // Words are longer than Chinese ones: no more than fit in a row of a reasonable length.
    size_t count = 0, letters = 0;
    for (const auto& item : items_) {
        letters += item.size() + 3;
        if (count == kLimit || (count >= 4 && letters > 72)) break;
        ++count;
    }
    items_.resize(count);
}

LatinInput::Answer LatinInput::Key(const LatinWords& words, uint32_t keysym, uint32_t mask) {
    Answer a;
    if ((mask & key::ReleaseMask) || (keysym >= 0xffe1 && keysym <= 0xffee)) return a;
    const bool typing = !word_.empty();
    if (mask & (key::ControlMask | key::AltMask | key::SuperMask)) {   // a shortcut of the application
        if (!typing) Forget();
        return a;
    }
    const wchar_t c = keysym >= 0x20 && keysym < 0x100 && keysym != 0x7f ? wchar_t(keysym)
                      : keysym >= key::KP_0 && keysym <= key::KP_0 + 9   ? wchar_t(L'0' + keysym - key::KP_0)
                                                                         : 0;
    if (c && LatinWords::IsLetter(c)) {
        a.eaten = true;
        if (!typing && space_) a.commit = Write(L" ");
        word_ += c;
        Refresh(words);
        return a;
    }
    if (!typing) {
        if (keysym == key::BackSpace) {
            if (!line_.empty()) line_.pop_back();
        } else if (keysym == key::Return || keysym == key::KP_Enter) {
            line_ = L"\n";
        } else if (c) {
            line_ += c;
            if (c == L'?' || c == L'!') {   // ¿ or ? : the text service sees what is around it
                a.eaten = true;
                a.commit = std::wstring(1, c);
            }
        } else if (keysym < key::F1 || keysym > key::F1 + 23) {
            Forget();
        }
        space_ = false;
        return a;
    }

    a.eaten = true;
    const int count = int(items_.size());
    switch (keysym) {
        case key::BackSpace:
            word_.pop_back();
            Refresh(words);
            return a;
        case key::Return:
        case key::KP_Enter:
        case key::Escape:
            a.commit = Finish();
            return a;
        case key::Tab:
            highlighted_ = (highlighted_ + (mask & key::ShiftMask ? count - 1 : 1)) % count;
            return a;
        case key::Right:
        case key::Down:
            highlighted_ = std::min(highlighted_ + 1, count - 1);
            return a;
        case key::Left:
        case key::Up:
            highlighted_ = std::max(highlighted_ - 1, 0);
            return a;
        default: break;
    }
    if (!c) return a;   // nothing may leave the word half typed
    if (c >= L'1' && c <= L'9' && int(c - L'1') < count) return Choose(size_t(c - L'1'));
    // On a keyboard without them: a' gives á, n~ gives ñ, u" gives ü; once more takes it back.
    const auto last = uint32_t(word_.back());
    static constexpr struct { wchar_t mark; const wchar_t *plain, *written; } kAccents[] = {
        {L'\'', L"aeiouAEIOU", L"\xe1\xe9\xed\xf3\xfa\xc1\xc9\xcd\xd3\xda"},
        {L'~', L"nN", L"\xf1\xd1"},
        {L'"', L"uU", L"\xfc\xdc"},
    };
    for (const auto& accent : kAccents) {
        if (c != accent.mark) continue;
        for (int i = 0; accent.plain[i]; ++i) {
            if (last != uint32_t(accent.plain[i]) && last != uint32_t(accent.written[i])) continue;
            word_.back() = last == uint32_t(accent.plain[i]) ? accent.written[i] : accent.plain[i];
            Refresh(words);
            return a;
        }
    }
    a.commit = Write(items_[size_t(highlighted_)] + c);
    return a;
}

}  // namespace ayime
