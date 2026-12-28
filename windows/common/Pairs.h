// Paired symbols: typing 《 gives 《》 with the caret in between, typing 》 in front of a 》 steps
// over it, and the quote key looks at the text around it instead of remembering what it gave
// last. No Windows calls here: tests/PairsTest.cpp covers the rules.
#pragma once

#include <string>
#include <string_view>

namespace ayime::pairs {

struct Pair {
    wchar_t open, close;
};
inline constexpr Pair kPairs[] = {
    {L'\x201C', L'\x201D'},   // “ ”
    {L'\x2018', L'\x2019'},   // ‘ ’
    {L'\x300A', L'\x300B'},   // 《 》
    {L'\x3008', L'\x3009'},   // 〈 〉
    {L'\xFF08', L'\xFF09'},   // （ ）
    {L'\x3010', L'\x3011'},   // 【 】
    {L'\x300C', L'\x300D'},   // 「 」
    {L'\x300E', L'\x300F'},   // 『 』
    {L'\x3014', L'\x3015'},   // 〔 〕
    {L'\x3016', L'\x3017'},   // 〖 〗
    {L'\xFF3B', L'\xFF3D'},   // ［ ］
    {L'\xFF5B', L'\xFF5D'},   // ｛ ｝
};

inline const Pair* Find(wchar_t c) {
    for (const Pair& p : kPairs)
        if (c == p.open || c == p.close) return &p;
    return nullptr;
}
// One key gives both, so which one is meant has to come from the text.
inline bool IsQuote(const Pair& p) { return p.open == L'\x201C' || p.open == L'\x2018'; }

inline bool EndsWithSymbol(std::wstring_view text) { return !text.empty() && Find(text.back()) != nullptr; }

struct Edit {
    std::wstring text;      // to insert
    int caret = 0;          // from the end of `text`: -1 inside the pair, +1 past the next character
    wchar_t opened = 0;     // the closing symbol that was put behind the caret
    bool stepped = false;   // an existing closing symbol was used instead of a new one
};

struct Context {
    std::wstring_view before, after;   // the text around the insertion point
    bool known = true;                 // false: the application does not tell
    std::wstring_view open;            // what we closed ourselves and is still ahead, innermost last
};

namespace detail {
// The rest of the paragraph only: a forgotten quote must not turn all later ones around.
inline std::wstring_view LastLine(std::wstring_view text) {
    const size_t at = text.find_last_of(L"\r\n\v\x2029");
    return at == std::wstring_view::npos ? text : text.substr(at + 1);
}
inline std::wstring_view FirstLine(std::wstring_view text) { return text.substr(0, text.find_first_of(L"\r\n\v\x2029")); }

// How many `p` are open at the end of `text`.
inline int Depth(std::wstring_view text, const Pair& p) {
    int depth = 0;
    for (wchar_t c : text) {
        if (c == p.open) depth = IsQuote(p) ? 1 : depth + 1;   // the same quotes do not nest
        else if (c == p.close && depth > 0) --depth;
    }
    return depth;
}

// How many `p` that were opened before `text` it closes.
inline int Closes(std::wstring_view text, const Pair& p) {
    int depth = 0, closes = 0;
    for (wchar_t c : text) {
        if (c == p.open) ++depth;
        else if (c == p.close) depth > 0 ? --depth : ++closes;
    }
    return closes;
}
}  // namespace detail

// What to do with `commit`, whose last character is a symbol. `pair` = also type its partner.
inline Edit Plan(const std::wstring& commit, const Context& context, bool pair) {
    using namespace detail;
    Edit edit;
    edit.text = commit;
    const Pair* p = commit.empty() ? nullptr : Find(commit.back());
    if (!p) return edit;
    // Nothing to go by: keep what the engine alternates to.
    if (IsQuote(*p) && !context.known && !pair && context.open.empty()) return edit;
    const std::wstring_view head = std::wstring_view(commit).substr(0, commit.size() - 1);
    const std::wstring_view headLine = LastLine(head);
    const bool sameLine = headLine.size() == head.size();
    const std::wstring_view after = FirstLine(context.after);

    const int own = Depth(headLine, *p);   // opened by the text of this very commit
    int depth = own, closes = 0;
    bool ahead = false;                    // the closing symbol is right behind the caret
    if (context.known) {
        if (sameLine) depth = Depth(std::wstring(LastLine(context.before)) + std::wstring(headLine), *p);
        closes = Closes(after, *p);
        ahead = !after.empty() && after.front() == p->close;
    } else if (sameLine && !context.open.empty() && context.open.back() == p->close) {
        ++depth;
        closes = 1;
        ahead = true;
    }

    bool opening = commit.back() == p->open;
    if (IsQuote(*p)) opening = depth == 0 || (closes >= depth && !ahead);
    if (!opening) {
        edit.text.back() = p->close;
        if (ahead && own == 0 && depth > 0 && pair) {
            edit.text.pop_back();
            edit.caret = 1;
            edit.stepped = true;
        }
        return edit;
    }
    edit.text.back() = p->open;
    if (pair && closes <= depth) {   // more closed than opened: only the opening one is missing
        edit.text.push_back(p->close);
        edit.caret = -1;
        edit.opened = p->close;
    }
    return edit;
}

// Spanish: ? and ! at the beginning of a word open the question, ¿ ¡; behind one, or when it is
// open already, they close it.
inline wchar_t SpanishMark(std::wstring_view before, bool known, wchar_t mark) {
    if (!known || (mark != L'?' && mark != L'!')) return mark;
    const wchar_t open = mark == L'?' ? L'\x00BF' : L'\x00A1';
    const std::wstring_view line = detail::LastLine(before);
    if (!line.empty() && std::wstring_view(L" \x00A0(\"'\x00AB\x201C\x00BF\x00A1").find(line.back()) == std::wstring_view::npos)
        return mark;
    bool isOpen = false;
    for (wchar_t c : line) {
        if (c == open) isOpen = true;
        else if (c == mark) isOpen = false;
    }
    return isOpen ? mark : open;
}

// The caret is between the two halves of an empty pair.
inline bool Empty(std::wstring_view before, std::wstring_view after) {
    if (before.empty() || after.empty()) return false;
    const Pair* p = Find(before.back());
    return p && before.back() == p->open && after.front() == p->close;
}

// The caret is right behind both halves.
inline bool EndsWithPair(std::wstring_view before, wchar_t close) {
    const Pair* p = Find(close);
    return p && before.size() >= 2 && before.back() == p->close && before[before.size() - 2] == p->open;
}

}  // namespace ayime::pairs
