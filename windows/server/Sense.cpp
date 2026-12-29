#include "Sense.h"

#include <intrin.h>

#include <memory>

#include "../../shared/sense/sense.h"
#include "../common/Utf.h"
#include "Log.h"

namespace ayime {
namespace fs = std::filesystem;

struct Sense::Library {
    HMODULE module = nullptr;
    decltype(&ay_sense_open) open = nullptr;
    decltype(&ay_sense_close) close = nullptr;
    decltype(&ay_sense_read) read = nullptr;
    decltype(&ay_sense_answer) answer = nullptr;
    decltype(&ay_sense_time) time = nullptr;

    ~Library() {
        if (module) FreeLibrary(module);
    }

    bool Load(const fs::path& path) {
        module = LoadLibraryExW(path.c_str(), nullptr, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
        auto find = [&](auto& function, const char* name) {
            function = module ? reinterpret_cast<std::remove_reference_t<decltype(function)>>(
                                    reinterpret_cast<void*>(GetProcAddress(module, name)))
                              : nullptr;
            return function != nullptr;
        };
        return find(open, "ay_sense_open") && find(close, "ay_sense_close") && find(read, "ay_sense_read") &&
               find(answer, "ay_sense_answer") && find(time, "ay_sense_time");
    }
};

Sense::Sense() = default;
Sense::~Sense() { Stop(); }

// What the library for new processors was built with. Windows says whether it lets programs use AVX2.
static bool HasAvx2() {
    constexpr DWORD kAvx2 = 40;   // PF_AVX2_INSTRUCTIONS_AVAILABLE
    if (!IsProcessorFeaturePresent(kAvx2)) return false;
    int one[4]{}, seven[4]{};
    __cpuid(one, 1);
    __cpuidex(seven, 7, 0);
    const bool fma = one[2] & (1 << 12), f16c = one[2] & (1 << 29), bmi2 = seven[1] & (1 << 8);
    return fma && f16c && bmi2;
}

void Sense::Start(const fs::path& program, const fs::path& model, const fs::path& answers) {
    if (worker_.joinable()) return;
    // The server's code page is UTF-8 (AYIMEServer.manifest), and the engine opens files with it.
    answerPath_ = WideToUtf8(answers.wstring());
    answers_ = CreateFileW(answers.c_str(), GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
                           CREATE_ALWAYS, FILE_ATTRIBUTE_TEMPORARY, nullptr);
    if (answers_ == INVALID_HANDLE_VALUE) {
        log::Write("model: no file for the answers, error " + std::to_string(GetLastError()));
        return;
    }
    stopping_ = false;
    worker_ = std::thread([this, program, model] { Work(program, model); });
}

void Sense::Stop() {
    ready_ = false;
    {
        std::lock_guard lock(mutex_);
        stopping_ = true;
    }
    wake_.notify_all();
    if (worker_.joinable()) worker_.join();
    if (const float time = model_ ? library_->time(static_cast<ay_sense*>(model_)) : 0; time > 0)
        log::Write("model: an answer took " + std::to_string(int(time * 10 + 0.5f) / 10) + "." + std::to_string(int(time * 10 + 0.5f) % 10) + " ms");
    if (model_) library_->close(static_cast<ay_sense*>(model_));
    model_ = nullptr;
    library_.reset();
    if (answers_ != INVALID_HANDLE_VALUE) CloseHandle(answers_);
    answers_ = INVALID_HANDLE_VALUE;
}

void Sense::Work(fs::path program, fs::path model) {
    const ULONGLONG started = GetTickCount64();
    const bool avx2 = HasAvx2();
    const wchar_t* name = avx2 ? L"AYIMESense.avx2.dll" : L"AYIMESense.base.dll";
    auto library = std::make_unique<Library>();
    if (!library->Load(program / name)) {
        log::Write(std::wstring(L"model: cannot load ") + name);
        return;
    }
    // One thread: two answer a little sooner, but wait for each other up to a second when all
    // processors are busy, for instance while the dictionaries are compiled.
    void* opened = library->open(WideToUtf8(model.wstring()).c_str(), 1);
    if (!opened) {
        log::Write(L"model: cannot read " + model.wstring());
        return;
    }
    library->read(static_cast<ay_sense*>(opened), "\xE4\xBB\x8A\xE5\xA4\xA9");   // 今天: loads it from the disk
    library_ = std::move(library);
    model_ = opened;
    ready_ = true;
    log::Write(std::string("model: ready after ") + std::to_string(GetTickCount64() - started) + " ms, " +
               (avx2 ? "AVX2" : "no AVX2"));

    std::unique_lock lock(mutex_);
    while (!stopping_) {
        wake_.wait(lock, [this] { return stopping_ || waiting_; });
        if (stopping_) break;
        const std::string text = std::move(text_);
        waiting_ = false;
        lock.unlock();
        library_->read(static_cast<ay_sense*>(model_), text.c_str());
        lock.lock();
    }
}

void Sense::ReadSoon(std::string before) {
    if (!ready_ || before.empty()) return;
    {
        std::lock_guard lock(mutex_);
        text_ = std::move(before);
        waiting_ = true;
    }
    wake_.notify_one();
}

void Sense::Answer(const std::string& before, const char* ask) {
    char out[AY_SENSE_ANSWER];
    if (!ready_) return;
    const ULONGLONG started = GetTickCount64();
    library_->answer(static_cast<ay_sense*>(model_), before.c_str(), ask, out);
    if (const ULONGLONG ms = GetTickCount64() - started; ms > 100)
        log::Write("model: slow answer, " + std::to_string(ms) + " ms, " + std::to_string(int(Time())) + " ms on average");
    // Always the same size, so there is nothing to cut off and the file can stay open.
    OVERLAPPED start{};
    DWORD written = 0;
    WriteFile(answers_, out, sizeof(out), &written, &start);
}

float Sense::Time() { return ready_ ? library_->time(static_cast<ay_sense*>(model_)) : 0; }

}  // namespace ayime
