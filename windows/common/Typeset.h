// Automatic typesetting: what is written gets the form that Chinese text should have, by what is in
// front of it. 我有 3 辆汽车 with spaces, …… for 。。。, no space in front of ，. Only what is being typed
// and the signs right in front of it are touched, never earlier text.
// ios/Shared/Predict/Typeset.swift does the same; shared/typeset/cases.txt holds the examples for both.
// No Windows calls here.
#pragma once

#include <algorithm>
#include <string>
#include <string_view>
#include <vector>

namespace ayime::typeset {

// Both are noncharacters of Unicode: no text of the user can hold one.
inline constexpr wchar_t kSpace = L'\xFDD0';   // a space that was added
inline constexpr wchar_t kBack = L'\xFDD1';    // at the beginning: the character in front of the caret is taken back

enum class Kind {
    Key,    // the character of one key while typing Chinese
    Word,   // from the engine, or letters that are taken as they are
    Raw,    // the character of one key while typing another language: only spaces for it
};

namespace detail {
inline bool IsDigit(wchar_t c) { return c >= L'0' && c <= L'9'; }
inline bool IsLetter(wchar_t c) {
    return (c >= L'A' && c <= L'Z') || (c >= L'a' && c <= L'z') || (c >= 0xC0 && c <= 0x24F && c != 0xD7 && c != 0xF7);
}
inline bool IsLatin(wchar_t c) { return IsDigit(c) || IsLetter(c); }
inline bool IsHigh(wchar_t c) { return c >= 0xD800 && c <= 0xDBFF; }
inline bool IsLow(wchar_t c) { return c >= 0xDC00 && c <= 0xDFFF; }

// One character of the text, a pair of surrogates as one.
inline bool IsChineseCode(unsigned long u) {
    return (u >= 0x4E00 && u <= 0x9FFF) || (u >= 0x3400 && u <= 0x4DBF) || u == 0x3007 || (u >= 0xF900 && u <= 0xFAFF) ||
           (u >= 0x20000 && u <= 0x3FFFF);
}
inline bool ChineseAt(std::wstring_view s, size_t i) {
    if (i >= s.size()) return false;
    if (IsHigh(s[i]) && i + 1 < s.size() && IsLow(s[i + 1]))
        return IsChineseCode(0x10000 + ((unsigned long)(s[i] & 0x3FF) << 10) + (s[i + 1] & 0x3FF));
    return IsChineseCode((unsigned long)s[i]);
}
inline bool EndsChinese(std::wstring_view s) {
    if (s.empty()) return false;
    return ChineseAt(s, s.size() >= 2 && IsLow(s.back()) && IsHigh(s[s.size() - 2]) ? s.size() - 2 : s.size() - 1);
}
inline bool Ends(std::wstring_view s, std::wstring_view with) {
    return s.size() >= with.size() && s.substr(s.size() - with.size()) == with;
}
inline bool OneOf(wchar_t c, std::wstring_view set) { return set.find(c) != std::wstring_view::npos; }
inline std::wstring_view Cut(std::wstring_view s, size_t n) { return s.substr(0, s.size() - std::min(n, s.size())); }

inline constexpr std::wstring_view kClosing = L"，。！？；：、";

// The ellipsis has six dots and the dash is two characters long. False: nothing special.
inline bool Sign(wchar_t c, std::wstring_view line, std::wstring& out) {
    const std::wstring twoBack(2, kBack);
    switch (c) {
        case L'。':
            if (Ends(line, L"……。。")) return out = twoBack, true;   // more of the same dots
            if (Ends(line, L"。。") && !Ends(line, L"。。。")) return out = twoBack + L"……", true;
            return false;
        case L'.': {
            if (!Ends(line, L"..")) return false;
            const std::wstring_view front = Cut(line, 2);
            if (front.empty() || !(EndsChinese(front) || OneOf(front.back(), kClosing))) return false;
            return out = twoBack + L"……", true;
        }
        case L'…':
            if (Ends(line, L"……")) return out.clear(), true;
            if (Ends(line, L"…")) return false;
            return out = L"……", true;
        case L'—':
            if (Ends(line, L"——")) return out.clear(), true;
            if (!line.empty() && (IsDigit(line.back()) || line.back() == L'—')) return false;
            return out = L"——", true;
        case L'-':
            if (!Ends(line, L"-") || !EndsChinese(Cut(line, 1))) return false;
            return out = std::wstring(1, kBack) + L"——", true;
        default:
            return false;
    }
}

// The line ends with a letter or a digit, or with a sign that belongs to them: 50%, 30℃, C++.
inline bool EndsLatin(std::wstring_view line) {
    while (!line.empty() && OneOf(line.back(), L"%‰°℃℉㎡+#")) line.remove_suffix(1);
    return !line.empty() && IsLatin(line.back());
}

// The digits at the end are a number and not part of a name such as iPhone15.
inline bool IsNumber(std::wstring_view line) {
    while (!line.empty() && (IsDigit(line.back()) || line.back() == L'.' || line.back() == L',')) line.remove_suffix(1);
    return line.empty() || !IsLatin(line.back());
}

// A股, T恤: one word, also when both halves were typed one after the other.
inline bool OneWord(wchar_t letter, wchar_t next) {
    static constexpr std::wstring_view kWords[] = {
        L"A股", L"B股", L"H股", L"N股", L"K歌", L"K线", L"T恤", L"T台", L"U盘", L"X光", L"B超", L"Q群", L"Q币", L"Q弹", L"Q版",
        L"P图", L"V领", L"C位", L"D盘", L"C盘", L"E盘", L"F盘"};
    if (next == L'型') return true;
    if (letter >= L'a' && letter <= L'z') letter = wchar_t(letter - L'a' + L'A');
    for (std::wstring_view w : kWords)
        if (w[0] == letter && w[1] == next) return true;
    return false;
}

// Between a number and its unit stands a space as well, but not before ° ℃ %.
inline bool IsUnit(std::wstring_view text) {
    static constexpr std::wstring_view kUnits[] = {
        L"kg", L"g", L"mg", L"km", L"m", L"cm", L"mm", L"nm", L"L", L"mL", L"ml", L"km/h", L"m/s", L"mAh", L"mA", L"A", L"V",
        L"W", L"kW", L"kWh", L"KB", L"MB", L"GB", L"TB", L"Hz", L"kHz", L"MHz", L"GHz", L"Mbps", L"Gbps", L"dB"};
    return std::find(std::begin(kUnits), std::end(kUnits), text) != std::end(kUnits);
}

// 月影Atlan is a name.
inline bool IsName(std::wstring_view line, std::wstring_view text) {
    if (!Ends(line, L"月影")) return false;
    std::wstring typed(text.substr(0, 5));
    for (wchar_t& c : typed)
        if (c >= L'A' && c <= L'Z') c = wchar_t(c - L'A' + L'a');
    return (text.size() == 1 && typed == L"a") || typed == L"atlan";
}

inline bool NeedsGap(std::wstring_view line, std::wstring_view text, Kind kind) {
    if (line.empty() || text.empty()) return false;
    if (EndsChinese(line)) {
        if (!IsLatin(text[0]) || IsName(line, text)) return false;
        return !(IsLetter(text[0]) && ChineseAt(text, 1));   // T恤: the letter is part of a Chinese word
    }
    if (ChineseAt(text, 0)) {
        if (!EndsLatin(line)) return false;
        if (IsLetter(line.back()) && (line.size() < 2 || !IsLatin(line[line.size() - 2]))) return !OneWord(line.back(), text[0]);
        return true;
    }
    return kind == Kind::Word && IsDigit(line.back()) && IsUnit(text) && IsNumber(line);
}

// 2026年12月31日 in one piece gets the spaces it would have if it were typed.
inline std::wstring Date(std::wstring_view text) {
    bool any = false;
    for (size_t i = 0; i + 1 < text.size(); ++i) any = any || (IsDigit(text[i]) && OneOf(text[i + 1], L"年月日号时点分秒"));
    if (!any) return std::wstring(text);
    std::wstring out;
    for (size_t i = 0; i < text.size(); ++i) {
        if (i > 0 && ((IsDigit(text[i - 1]) && ChineseAt(text, i)) || (EndsChinese(text.substr(0, i)) && IsDigit(text[i]))))
            out += kSpace;
        out += text[i];
    }
    return out;
}

inline std::wstring_view LastLine(std::wstring_view text) {
    const size_t at = text.find_last_of(L"\r\n\v\x2029");
    if (at != std::wstring_view::npos) text.remove_prefix(at + 1);
    return text.size() > 60 ? text.substr(text.size() - 60) : text;
}
}  // namespace detail

// `text` as it should be written behind `before`. `gap`: false where the user has taken the space
// away. `canTakeBack`: the program lets us delete what is in front of the caret.
inline std::wstring Fit(std::wstring_view text, std::wstring_view before, Kind kind, bool gap = true, bool canTakeBack = true) {
    using namespace detail;
    if (text.empty()) return {};
    const std::wstring_view line = LastLine(before);
    if (kind != Kind::Raw) {
        std::wstring out;
        if (text.size() == 1 && Sign(text[0], line, out)) {
            if (!canTakeBack && !out.empty() && out[0] == kBack) return std::wstring(text);
            return out;
        }
        if (canTakeBack && OneOf(text[0], kClosing) && Ends(line, L" ")) {
            const std::wstring_view front = Cut(line, 1);
            if (!front.empty() && (IsLatin(front.back()) || EndsChinese(front))) return std::wstring(1, kBack) + std::wstring(text);
        }
        // 买了3,然后: behind a number the engine keeps , and : narrow for 1,000 and 12:30. Chinese
        // follows, so it was a comma of the sentence.
        if (kind == Kind::Word && (text[0] == L',' || text[0] == L':') && ChineseAt(text, 1) && !line.empty() && IsDigit(line.back())) {
            bool chinese = false;
            for (size_t i = 0; i < line.size(); ++i) chinese = chinese || ChineseAt(line, i);
            if (chinese) return std::wstring(1, text[0] == L',' ? L'，' : L'：') + std::wstring(text.substr(1));
        }
    }
    std::wstring inner = kind == Kind::Word ? Date(text) : std::wstring(text);
    return gap && NeedsGap(line, text, kind) ? kSpace + inner : inner;
}

// The text without marks, as it stands in the document.
inline std::wstring Plain(std::wstring text) {
    text.erase(std::remove(text.begin(), text.end(), kBack), text.end());
    std::replace(text.begin(), text.end(), kSpace, L' ');
    return text;
}

// How many characters are taken back first.
inline size_t Backs(std::wstring_view text) {
    size_t n = 0;
    while (n < text.size() && text[n] == kBack) ++n;
    return n;
}

// Writes `text` behind `front`.
inline void Write(std::wstring& front, std::wstring_view text) {
    front.resize(front.size() - std::min(front.size(), Backs(text)));
    front += Plain(std::wstring(text));
}

// Places where the user deleted the space: none is added there again.
class Places {
public:
    // `front`: the text in front of the place; its last line counts.
    void Add(std::wstring_view front) {
        const std::wstring place = Place(front);
        if (std::find(places_.begin(), places_.end(), place) != places_.end()) return;
        places_.push_back(place);
        if (places_.size() > 16) places_.erase(places_.begin());
    }
    bool Has(std::wstring_view front) {
        const std::wstring place = Place(front);
        if (place.empty()) places_.clear();   // a new text
        return std::find(places_.begin(), places_.end(), place) != places_.end();
    }

private:
    static std::wstring Place(std::wstring_view front) {
        const std::wstring_view line = detail::LastLine(front);
        return std::wstring(line.size() > 12 ? line.substr(line.size() - 12) : line);
    }
    std::vector<std::wstring> places_;
};

// Follows what is typed into one text field: what to write for each word or key, by what is in
// front of the caret, and what Backspace takes.
class Typist {
public:
    // Behind `front`. `kind` as in Fit.
    std::wstring Write(std::wstring_view text, const std::wstring& front, Kind kind, bool canTakeBack) {
        std::wstring out = Fit(text, front, kind, !unwanted_.Has(front), canTakeBack);
        if (out.size() > 1 && out[0] == kSpace) added_.Add(front + L" ");
        return out;
    }
    // How many characters Backspace deletes: an added space goes with the only character behind it.
    // The space itself, once deleted, does not come back.
    size_t Backspace(const std::wstring& front) {
        if (front.empty()) return 1;
        if (front.back() == L' ') {
            unwanted_.Add(std::wstring_view(front).substr(0, front.size() - 1));
            return 1;
        }
        const size_t last = front.size() > 1 && detail::IsLow(front.back()) && detail::IsHigh(front[front.size() - 2]) ? 2 : 1;
        if (front.size() <= last + 1 || front[front.size() - last - 1] != L' ') return last;
        return added_.Has(std::wstring_view(front).substr(0, front.size() - last)) ? last + 1 : last;
    }
    // Delete with a space behind the caret.
    void DeleteSpace(const std::wstring& front) { unwanted_.Add(front); }

private:
    Places added_, unwanted_;
};

}  // namespace ayime::typeset
