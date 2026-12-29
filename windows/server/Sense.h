// The small language model that reads the whole text in front of the caret (shared/sense), as a
// library of its own next to the server: one for processors with AVX2, one for all others. Without
// the library or the model the engine chooses words as it does by itself.
#pragma once

#include <windows.h>

#include <atomic>
#include <condition_variable>
#include <filesystem>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

namespace ayime {

class Sense {
public:
    Sense();
    ~Sense();

    // Loads the library from `program` and the model in the background; both stay until Stop().
    void Start(const std::filesystem::path& program, const std::filesystem::path& model,
               const std::filesystem::path& answers);
    void Stop();
    bool Ready() const { return ready_; }

    // The file with the answers, as the engine opens it.
    const std::string& AnswerPath() const { return answerPath_; }
    // `ask` is the property "ay_ask" of the engine; the answer is in the file when this returns.
    void Answer(const std::string& before, const char* ask);
    // Reads the text in the background, before the next word begins.
    void ReadSoon(std::string before);
    // Milliseconds that an answer took lately.
    float Time();

private:
    struct Library;
    void Work(std::filesystem::path program, std::filesystem::path model);

    std::unique_ptr<Library> library_;
    void* model_ = nullptr;
    std::string answerPath_;
    HANDLE answers_ = INVALID_HANDLE_VALUE;
    std::atomic<bool> ready_{false};

    std::thread worker_;
    std::mutex mutex_;
    std::condition_variable wake_;
    std::string text_;       // to be read
    bool waiting_ = false;   // `text_` is new
    bool stopping_ = false;
};

}  // namespace ayime
