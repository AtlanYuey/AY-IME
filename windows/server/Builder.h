// Compiles schemas and dictionaries in a process of its own, into a folder the running engine
// does not use. Typing goes on with the previous build; afterwards the server switches over
// in a fraction of a second. A damaged dictionary cannot take the engine down either.
#pragma once

#include <windows.h>

#include <filesystem>
#include <string>

namespace ayime::builder {

struct Paths {
    std::filesystem::path shared, user, staging, logs;
};

enum class Result {
    Ok,
    Partial,   // something optional (a hot-word file, say) did not compile; the rest is usable
    Failed,
    Cancelled,
};

// True when `staging` holds a build the engine can open.
bool Usable(const std::filesystem::path& staging);

// Makes `to` a copy of the finished build `from`, so only what changed gets compiled.
void Prepare(const std::filesystem::path& from, const std::filesystem::path& to, bool newWords);
// Removes the build in `staging`, for a compilation from scratch.
void Clear(const std::filesystem::path& staging);

// Blocks until the build is done or `cancel` is signalled.
Result Run(const Paths& paths, HANDLE cancel);

// Entry point of the helper process: AYIMEServer.exe /build <shared> <user> <staging> <logs>
bool IsHelper(int argc, wchar_t** argv);
int HelperMain(wchar_t** argv);

}  // namespace ayime::builder
