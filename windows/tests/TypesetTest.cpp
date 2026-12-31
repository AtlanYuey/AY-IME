// The rules of common/Typeset.h, with the examples both editions share.
//   AYIMETypesetTest.exe shared/typeset/cases.txt
#include "../common/Typeset.h"

#include <cstdio>
#include <fstream>
#include <string>
#include <vector>

using namespace ayime;

namespace {
std::wstring Wide(const std::string& s) {
    std::wstring out;
    for (size_t i = 0; i < s.size();) {
        const unsigned char c = (unsigned char)s[i];
        const int more = c < 0x80 ? 0 : c < 0xE0 ? 1 : c < 0xF0 ? 2 : 3;
        unsigned long u = more == 0 ? c : c & (0x3F >> more);
        for (int k = 1; k <= more; ++k) u = u << 6 | ((unsigned char)s[i + k] & 0x3F);
        i += size_t(more) + 1;
        if (u < 0x10000) {
            out += wchar_t(u);
        } else {
            out += wchar_t(0xD800 + ((u - 0x10000) >> 10));
            out += wchar_t(0xDC00 + ((u - 0x10000) & 0x3FF));
        }
    }
    return out;
}

std::vector<std::string> Split(const std::string& row) {
    std::vector<std::string> out(1);
    for (size_t i = 0; i < row.size(); ++i) {
        if (row[i] == '\t') out.emplace_back();
        else if (row[i] == '\\' && i + 1 < row.size() && row[i + 1] == 'n') out.back() += '\n', ++i;
        else out.back() += row[i];
    }
    return out;
}
}  // namespace

int main(int argc, char** argv) {
    std::ifstream in(argc > 1 ? argv[1] : "shared/typeset/cases.txt", std::ios::binary);
    int count = 0, failed = 0;
    auto check = [&](const char* name, bool ok) {
        if (!ok) ++failed, std::printf("FAILED: %s\n", name);
    };
    for (std::string row; std::getline(in, row);) {
        if (!row.empty() && row.back() == '\r') row.pop_back();
        if (row.empty() || row[0] == '#') continue;
        const auto part = Split(row);
        if (part.size() != 4) {
            check(row.c_str(), false);
            continue;
        }
        const auto kind = part[1] == "key" ? typeset::Kind::Key : part[1] == "raw" ? typeset::Kind::Raw : typeset::Kind::Word;
        std::wstring expected = Wide(part[3]);
        for (wchar_t& c : expected) c = c == L'_' ? typeset::kSpace : c == L'<' ? typeset::kBack : c;
        ++count;
        check(row.c_str(), typeset::Fit(Wide(part[2]), Wide(part[0]), kind) == expected);
    }
    check("too few examples", count > 90);
    check("without taking back", typeset::Fit(L"。", L"等等。。", typeset::Kind::Word, true, false) == L"。" &&
                                     typeset::Fit(L"，", L"iPhone ", typeset::Kind::Word, true, false) == L"，");
    check("a deleted space", typeset::Fit(L"3", L"我有", typeset::Kind::Key, false) == L"3");
    typeset::Unwanted unwanted;
    unwanted.Add(L"我有");
    check("stays away", unwanted.Has(L"我有") && !unwanted.Has(L"他有"));
    check("until a new text", !unwanted.Has(L"") && !unwanted.Has(L"我有"));
    check("plain", typeset::Plain(std::wstring{typeset::kBack, typeset::kSpace, L'3'}) == L" 3" &&
                       typeset::Backs(std::wstring{typeset::kBack, typeset::kBack, L'3'}) == 2);
    std::printf("%s: %d examples\n", failed ? "FAILED" : "OK", count);
    return failed ? 1 : 0;
}
