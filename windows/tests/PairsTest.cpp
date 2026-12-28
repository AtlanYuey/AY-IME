// The rules of common/Pairs.h: "text before|text after" + what the engine gave = the new text.
#include "../common/Pairs.h"

#include <cstdio>
#include <string>

using namespace ayime;

namespace {
int g_failed = 0;

std::string Narrow(const std::wstring& text) {   // UTF-8, all of it in the basic plane
    std::string out;
    for (wchar_t c : text) {
        const unsigned u = unsigned(c) & 0xFFFF;
        if (u < 0x80) out += char(u);
        else if (u < 0x800) (out += char(0xC0 | u >> 6)) += char(0x80 | (u & 0x3F));
        else ((out += char(0xE0 | u >> 12)) += char(0x80 | (u >> 6 & 0x3F))) += char(0x80 | (u & 0x3F));
    }
    return out;
}

std::wstring Apply(const std::wstring& at, const std::wstring& commit, bool pair, bool known, const std::wstring& open) {
    const size_t caret = at.find(L'|');
    std::wstring before = at.substr(0, caret), after = at.substr(caret + 1);
    const pairs::Edit edit = pairs::Plan(
        commit, {known ? before : std::wstring(), known ? after : std::wstring(), known, open}, pair);
    std::wstring text = before + edit.text;
    size_t now = size_t(long(text.size()) + edit.caret);
    text += after;
    return text.insert(now, 1, L'|');
}

void Check(const std::wstring& at, const std::wstring& commit, const std::wstring& expected, bool pair = true,
           bool known = true, const std::wstring& open = L"") {
    const std::wstring got = Apply(at, commit, pair, known, open);
    if (got == expected) return;
    ++g_failed;
    std::printf("FAILED: %s + %s = %s, expected %s\n", Narrow(at).c_str(), Narrow(commit).c_str(), Narrow(got).c_str(),
                Narrow(expected).c_str());
}
}  // namespace

int main() {
    // One key, a whole pair.
    Check(L"|", L"《", L"《|》");
    Check(L"我在看|这本书", L"《", L"我在看《|》这本书");
    Check(L"他说|", L"你好（", L"他说你好（|）");
    Check(L"《|》", L"〈", L"《〈|〉》");
    // The closing one is there already.
    Check(L"《红楼梦|》", L"》", L"《红楼梦》|");
    Check(L"《红楼|》", L"梦》", L"《红楼梦》|");
    Check(L"（见《红楼梦|》）", L"》", L"（见《红楼梦》|）");
    Check(L"红楼梦|", L"》", L"红楼梦》|");
    Check(L"|", L"《红楼梦》", L"《红楼梦》|");
    Check(L"《|》", L"《红楼梦》", L"《《红楼梦》|》");
    // Only one half is missing.
    Check(L"|红楼梦》", L"《", L"《|红楼梦》");
    // Quotes: whatever the engine thinks it is time for, the text decides.
    for (const wchar_t* quote : {L"“", L"”"}) {
        Check(L"|", quote, L"“|”");
        Check(L"“|”", quote, L"“”|");
        Check(L"他说：“你好|”", quote, L"他说：“你好”|");
        Check(L"他说：“你好|", quote, L"他说：“你好”|");
        Check(L"“你好”|", quote, L"“你好”“|”");
        Check(L"|你好”", quote, L"“|你好”");
        Check(L"“忘了关\r\n|", quote, L"“忘了关\r\n“|”");
        Check(L"“|", quote, L"“”|", false);
        Check(L"|", quote, L"“|", false);
        Check(L"“你好”|", quote, L"“你好”“|", false);
    }
    Check(L"“|”", L"你好”", L"“你好”|");
    Check(L"“|”", L"‘", L"“‘|’”");
    // Applications that do not say what is around the caret.
    Check(L"|", L"”", L"“|”", true, false);
    Check(L"“|”", L"“", L"“”|", true, false, L"”");
    Check(L"《|》", L"》", L"《》|", true, false, L"》");
    Check(L"《“|”》", L"《", L"《“《|》”》", true, false, L"》”");
    Check(L"|", L"》", L"》|", true, false);
    Check(L"|", L"”", L"”|", false, false);
    // Not a symbol.
    Check(L"|", L"你好", L"你好|");
    if (!pairs::Empty(L"看《", L"》") || pairs::Empty(L"看《", L"）") || pairs::Empty(L"", L"》")) {
        ++g_failed;
        std::printf("FAILED: Empty\n");
    }
    if (!pairs::EndsWithPair(L"看《》", L'》') || pairs::EndsWithPair(L"看《", L'》') || pairs::EndsWithPair(L"》", L'》')) {
        ++g_failed;
        std::printf("FAILED: EndsWithPair\n");
    }
    // ¿ and ?
    const struct { const wchar_t *before; wchar_t mark, expected; bool known; } marks[] = {
        {L"", L'?', L'\x00BF', true},          {L"Hola, ", L'?', L'\x00BF', true},    {L"Hola", L'?', L'?', true},
        {L"\x00BFQu\x00E9 tal", L'?', L'?', true}, {L"\x00BFQu\x00E9 ", L'?', L'?', true}, {L"S\x00ED? ", L'!', L'\x00A1', true},
        {L"uno\r\n", L'!', L'\x00A1', true},   {L"", L'?', L'?', false},              {L"\x00BF", L'!', L'\x00A1', true},
    };
    for (const auto& m : marks) {
        const wchar_t got = pairs::SpanishMark(m.before, m.known, m.mark);
        if (got == m.expected) continue;
        ++g_failed;
        std::printf("FAILED: %s + %s = %s\n", Narrow(m.before).c_str(), Narrow({m.mark}).c_str(), Narrow({got}).c_str());
    }
    std::printf(g_failed ? "%d failed\n" : "OK: paired symbols\n", g_failed);
    return g_failed ? 1 : 0;
}
