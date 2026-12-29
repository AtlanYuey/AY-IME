// Text that no vocabulary has: the model must answer, soon, and never hang.
//   check <model.gguf>
#include <chrono>
#include <cstdio>
#include <string>

#include "../../shared/sense/sense.h"

int main(int count, char **arg) {
    ay_sense *sense = count > 1 ? ay_sense_open(arg[1], 1) : nullptr;
    if (!sense) return std::printf("FAILED: no model\n"), 1;
    std::string all;   // every character up to U+FFFF, in portions
    int bad = 0, asked = 0;
    const char *words[] = {"\xE9\xB1\xBC", "\xE4\xB8\x8E", "\xF0\x9F\x90\x9F", "\xE4\xB4\x98\xE4\xB4\x99"};   // 鱼 与 🐟 䴘䴙
    const auto start = std::chrono::steady_clock::now();
    float scores[4];
    char next[512], answer[AY_SENSE_ANSWER];
    auto ask = [&](const std::string &text) {
        asked++;
        if (ay_sense_score(sense, text.c_str(), words, 4, scores) != 4) bad++, std::printf("FAILED: no answer to \"%s\"\n", text.c_str());
        ay_sense_next(sense, text.c_str(), next, sizeof next);
    };
    for (int code = 1; code < 0x10000; code++) {
        if (code >= 0xD800 && code < 0xE000) continue;
        if (code < 0x80) all += char(code);
        else if (code < 0x800) all += char(0xC0 | code >> 6), all += char(0x80 | (code & 63));
        else all += char(0xE0 | code >> 12), all += char(0x80 | (code >> 6 & 63)), all += char(0x80 | (code & 63));
        if (code % 61 == 0 && code % 7 == 0) ask(all), all.clear();
    }
    for (const char *text : {"", "\xE6", "\x80\x80\x80", "\xF0\x9F\x91\xA8\xE2\x80\x8D\xF0\x9F\x91\xA9", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "<|endoftext|>", "\n\n\n"}) ask(text);
    for (const char *question : {"", "7", "7\t", "7\t\t\xE9\xB1\xBC", "7\ta\t\t", "\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t"}) ay_sense_answer(sense, "\xE4\xBB\x8A\xE5\xA4\xA9", question, answer);
    const auto took = std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
    ay_sense_close(sense);
    std::printf("%s: %d texts in %.1f s\n", bad ? "FAILED" : "OK", asked, took);
    return bad ? 1 : 0;
}
