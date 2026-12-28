// Spanish typing without Windows. LatinTest <tables> tools/latin/cases.txt also compares what is
// offered with the cases, which the iPhone's tests read as well: "text in front|typed<TAB>offers".
#include <cstdio>
#include <fstream>
#include <string>

#include "../common/Protocol.h"
#include "../server/Latin.h"

using namespace ayime;
namespace key = proto::key;

namespace {
int g_failed = 0;

std::string Utf8(const std::wstring& text) {
    std::string out;
    for (wchar_t w : text) {
        const auto c = unsigned(w);
        if (c < 0x80) out += char(c);
        else if (c < 0x800) (out += char(0xC0 | c >> 6)) += char(0x80 | (c & 0x3F));
        else ((out += char(0xE0 | c >> 12)) += char(0x80 | (c >> 6 & 0x3F))) += char(0x80 | (c & 0x3F));
    }
    return out;
}

std::wstring FromUtf8(const std::string& s) {
    std::wstring out;
    for (size_t i = 0; i < s.size();) {
        const auto c = uint8_t(s[i]);
        if (c < 0x80) out += wchar_t(c), i += 1;
        else if (c < 0xE0) out += wchar_t((c & 0x1F) << 6 | (uint8_t(s[i + 1]) & 0x3F)), i += 2;
        else out += wchar_t((c & 0x0F) << 12 | (uint8_t(s[i + 1]) & 0x3F) << 6 | (uint8_t(s[i + 2]) & 0x3F)), i += 3;
    }
    return out;
}

void Compare(const LatinWords& words, const char* file, bool print) {
    std::ifstream in(file, std::ios::binary);
    int count = 0;
    for (std::string whole; std::getline(in, whole); ++count) {
        const std::string line = whole.substr(0, whole.find('\t'));
        const size_t bar = line.find('|');
        const std::wstring front = FromUtf8(line.substr(0, bar)), typed = FromUtf8(line.substr(bar + 1));
        std::string out = line + "\t";
        if (typed.empty()) {
            out += "→";
            for (const auto& w : words.Follow(front)) out += " " + Utf8(w);
        } else {
            const auto offer = words.For(typed, front);
            out += offer.replaces ? "!" : " ";
            for (const auto& w : offer.items) out += " " + Utf8(w);
        }
        if (print) {
            std::puts(out.c_str());
        } else if (out != whole) {
            ++g_failed;
            std::printf("FAILED: %s, expected %s\n", out.c_str(), whole.c_str());
        }
    }
    if (!print && !count) ++g_failed, std::puts("FAILED: no cases");
}
}  // namespace

int main(int argc, char** argv) {
    LatinWords words;
    if (argc < 2 || !words.Load(argv[1])) {
        std::puts("FAILED: no tables");
        return 1;
    }
    if (argc > 2) Compare(words, argv[2], argc > 3);
    if (argc > 3) return 0;

    // `keys`: what is pressed ("<" delete, "\n" Enter, "\x1b" Escape, ">" the right arrow); the result
    // is what an application would hold, and in brackets what is still being typed.
    auto check = [&](const char* keys, const std::wstring& expected) {
        LatinInput input;
        std::wstring text;
        for (const char* k = keys; *k; ++k) {
            const uint32_t sym = *k == '<' ? key::BackSpace : *k == '\n' ? key::Return : *k == '\x1b' ? key::Escape
                                 : *k == '>' ? key::Right : uint8_t(*k);
            const auto a = input.Key(words, sym, 0);
            text += a.commit;
            if (a.eaten) continue;
            if (*k == '<') {
                if (!text.empty()) text.pop_back();
            } else {
                text += wchar_t(uint8_t(*k));
            }
        }
        if (!input.Word().empty()) text += L"[" + input.Word() + L"]";
        if (text == expected) return;
        ++g_failed;
        std::printf("FAILED: %s = %s, expected %s\n", keys, Utf8(text).c_str(), Utf8(expected).c_str());
    };
    check("tambien ", L"tambi\xe9n ");
    check("Tambien, ", L"Tambi\xe9n, ");
    check("tambien\n", L"tambien");
    check("tambien2", L"tambien");
    check("tambien2si ", L"tambien si ");
    check("tambien2.", L"tambien.");
    check("tambien2 si ", L"tambien si ");
    check("hola<", L"[hol]");
    check("hola<<<<", L"");
    check("hola <", L"hola");
    check("hola\x1b", L"hola");
    check("tambien> ", L"tambien ");
    check("esta' ", L"est\xe1 ");
    check("esta'' ", L"esta ");
    check("man~ana ", L"ma\xf1" L"ana ");
    check("pingu\"ino ", L"ping\xfcino ");
    check("30 dias ", L"30 d\xed" L"as ");
    check("hola? ", L"hola? ");
    check("\n\n", L"\n\n");
    check("buenos2", L"buenos d\xed" L"as");
    check("me gusta2tambien ", L"me gusta el tambi\xe9n ");
    check("que", L"[que]");
    std::printf(g_failed ? "%d failed\n" : "OK: Spanish\n", g_failed);
    return g_failed ? 1 : 0;
}
