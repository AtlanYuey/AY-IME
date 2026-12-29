// Hot words and the words of games and other topics: downloads what the `hotwords` workflow published
// into the Rime user folder. No reinstall needed.
#pragma once

#include <filesystem>
#include <string>

namespace ayime {

struct EngineState {
    std::string dataVersion;
    std::string deployedConfigHash;
    std::string deployedWords;     // which hot words and words of topics are in the build
    std::string build = "build";   // folder with the compiled data in use: build or build-b
    double deployStamp = 0;
    std::string hotwordsVersion;
    double hotwordsCheckedAt = 0;

    static std::filesystem::path FilePath();
    static EngineState Load();
    void Save() const;
};

enum class HotwordResult { UpToDate, Updated, Failed };

// Blocking; run on a worker thread. `bundledVersion` is the version shipped in the installer, in `sharedDir`.
HotwordResult UpdateHotwords(const std::filesystem::path& sharedDir, const std::filesystem::path& userDir,
                             const std::string& bundledVersion, std::string& message);
// Removes the downloaded files, so that the ones of the installer count, and what older versions used.
void ForgetHotwords(const std::filesystem::path& userDir, bool downloaded);

std::string ReadTextFile(const std::filesystem::path& p);
int CompareVersions(const std::string& a, const std::string& b);

}  // namespace ayime
