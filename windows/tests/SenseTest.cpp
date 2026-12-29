// How long the small model takes on this computer, with the library for old and for new processors.
//   AYIMESenseTest <install folder>
// Windows on ARM translates both, and the newer one is not always the faster one there.
#include <windows.h>

#include <algorithm>
#include <atomic>
#include <cstdio>
#include <string>
#include <thread>
#include <vector>

#include "../../shared/sense/sense.h"

namespace {

double Now() {
    LARGE_INTEGER now, second;
    QueryPerformanceCounter(&now);
    QueryPerformanceFrequency(&second);
    return double(now.QuadPart) * 1000 / double(second.QuadPart);
}

template <class F>
bool Find(HMODULE module, const char* name, F& function) {
    function = reinterpret_cast<F>(reinterpret_cast<void*>(GetProcAddress(module, name)));
    return function != nullptr;
}

const char* kTexts[] = {"我们在海边钓了很多", "外面下了一整天的", "那只猫饿了，", "今天天气很好，我们一起去公园走一走，然后",
                        "会议改到明天下午三点了，麻烦你", "这道菜的味道不错，就是有点", "他昨天晚上加班到很晚，今天早上又", "你好"};
const char* kWords = "\t\t鱼\t与\t雨\t于\t语\t玉\t遇\t余\t预\t育\t欲\t域";

void Report(const char* what, std::vector<double> times) {
    std::sort(times.begin(), times.end());
    std::printf("  %s: median %.1f ms, nine of ten under %.1f ms, longest %.1f ms\n", what, times[times.size() / 2],
                times[times.size() * 9 / 10], times.back());
}

bool Test(const std::wstring& folder, const wchar_t* name) {
    std::printf("%ls\n", name);
    HMODULE module = LoadLibraryExW((folder + L"\\" + name).c_str(), nullptr,
                                    LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
    decltype(&ay_sense_open) open;
    decltype(&ay_sense_close) close;
    decltype(&ay_sense_score) score;
    decltype(&ay_sense_answer) answer;
    if (!module || !Find(module, "ay_sense_open", open) || !Find(module, "ay_sense_close", close) ||
        !Find(module, "ay_sense_score", score) || !Find(module, "ay_sense_answer", answer)) {
        std::printf("FAILED: cannot be loaded, error %lu\n", GetLastError());
        return false;
    }
    char path[MAX_PATH * 3]{};
    WideCharToMultiByte(CP_UTF8, 0, (folder + L"\\data\\sense\\model.gguf").c_str(), -1, path, sizeof(path), nullptr, nullptr);
    const double began = Now();
    ay_sense* sense = open(path, 1);
    if (!sense) {
        std::printf("FAILED: cannot read the model\n");
        return false;
    }
    std::printf("  open after %.0f ms\n", Now() - began);
    auto ask = [&](int rounds) {
        std::vector<double> times;
        for (int i = 0; i < rounds; ++i) {
            for (const char* text : kTexts) {
                // A different end every time, so that nothing is known from the last round.
                const std::string before = std::string(text) + (i % 2 ? "一" : "") + std::to_string(i);
                const char* words[] = {"鱼", "与", "雨", "于", "语", "玉", "遇", "余", "预", "育", "欲", "域"};
                float scores[12];
                const double start = Now();
                score(sense, before.c_str(), words, 12, scores);
                times.push_back(Now() - start);
            }
        }
        return times;
    };
    ask(1);
    Report("quiet", ask(12));
    std::atomic<bool> stop{false};
    std::vector<std::thread> busy;
    for (unsigned i = 0; i < std::max(1u, std::thread::hardware_concurrency()); ++i)
        busy.emplace_back([&] { for (volatile unsigned n = 0; !stop;) n = n + 1; });
    Sleep(200);
    Report("all processors busy", ask(12));
    stop = true;
    for (auto& thread : busy) thread.join();

    // What the server does: the right word, and no pause.
    char out[AY_SENSE_ANSWER + 1]{};
    int silent = 0;
    for (int i = 0; i < 60; ++i) {
        answer(sense, kTexts[0], (std::to_string(i) + kWords).c_str(), out);
        silent += std::string(out).find_last_not_of(' ') < 4;
    }
    std::printf("  60 questions, %d without an answer: %.60s\n", silent, out);
    close(sense);
    return true;
}

}  // namespace

int wmain(int argc, wchar_t** argv) {
    SetConsoleOutputCP(CP_UTF8);
    if (argc < 2) return 2;
    USHORT process = 0, machine = 0;
    IsWow64Process2(GetCurrentProcess(), &process, &machine);
    std::printf("machine %04x, %u processors, AVX2 %s\n", machine, std::thread::hardware_concurrency(),
                IsProcessorFeaturePresent(40) ? "yes" : "no");
    bool ok = Test(argv[1], L"AYIMESense.base.dll");
    if (IsProcessorFeaturePresent(40)) ok = Test(argv[1], L"AYIMESense.avx2.dll") && ok;
    return ok ? 0 : 1;
}
