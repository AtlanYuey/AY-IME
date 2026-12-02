// The 万象 grammar model ranks whole sentences (librime-octagram). At ~390 MB
// it is too big for the installer, so the server fetches it in the background
// into the Rime user folder; an interrupted download resumes where it stopped.
#pragma once

#include <atomic>
#include <cstdint>
#include <filesystem>
#include <string>

namespace ayime::grammar {

constexpr wchar_t kFileName[] = L"wanxiang-lts-zh-hans.gram";

bool Installed(const std::filesystem::path& userDir);
// Deletes the model and any partial download. librime must not have it open.
void Remove(const std::filesystem::path& userDir);

// Status for the settings app, in %APPDATA%\AY-IME\grammar.json:
// {"state":"off|waiting|downloading|ready|failed","done":bytes,"total":bytes,"error":"..."}
void WriteStatus(const std::string& state, uint64_t done = 0, uint64_t total = 0, const std::string& error = {});

// Blocking; run on a worker thread. Returns true once the complete file is in
// place. Returns false on errors (see `error`) or as soon as `cancel` is set.
bool Download(const std::filesystem::path& userDir, const std::atomic<bool>& cancel, std::string& error);

}  // namespace ayime::grammar
