// Daily hot words: downloads the dictionary published by the `hotwords`
// workflow into the Rime user folder. No reinstall needed.
#pragma once

#include <filesystem>
#include <string>

namespace ayime {

struct EngineState {
    std::string dataVersion;
    std::string deployedConfigHash;
    std::string build = "build";   // folder with the compiled data in use: build or build-b
    double deployStamp = 0;
    std::string hotwordsVersion;
    double hotwordsCheckedAt = 0;

    static std::filesystem::path FilePath();
    static EngineState Load();
    void Save() const;
};

enum class HotwordResult { UpToDate, Updated, Failed };

// Blocking; run on a worker thread. `bundledVersion` is the version shipped in the installer.
HotwordResult UpdateHotwords(const std::filesystem::path& userDir, const std::string& bundledVersion,
                             std::string& message);

std::string ReadTextFile(const std::filesystem::path& p);
int CompareVersions(const std::string& a, const std::string& b);

}  // namespace ayime
