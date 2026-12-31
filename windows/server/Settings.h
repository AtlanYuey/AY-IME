// User settings shared with the iOS edition (see docs/SETTINGS.md) and the
// Rime patch files generated from them.
#pragma once

#include <filesystem>
#include <map>
#include <optional>
#include <string>

#include "Json.h"

namespace ayime {

struct Settings {
    // appearance
    std::string theme = "system";        // system | light | dark
    std::string fontFamily = "system";   // system = AtlanYuey Sans, rounded = AtlanYuey Sans R, os = 微软雅黑, or a family
    double fontSize = 16;                // windows.fontSize: candidate size in DIPs (px at 100%)
    int fontWeight = 400;                // 100…900, any value: the bundled fonts are variable
    int candidateCount = 9;              // windows.candidateCount: page size, 3…9
    bool showPinyin = false;             // windows.showPinyin: pinyin row inside the candidate window
    std::string accent = "system";
    // input
    bool fuzzy_zh_z = false, fuzzy_ch_c = false, fuzzy_sh_s = false;
    bool fuzzy_n_l = false, fuzzy_f_h = false, fuzzy_r_l = false;
    bool fuzzy_an_ang = false, fuzzy_en_eng = false, fuzzy_in_ing = false;
    bool spaceSelectsFirst = true;
    bool directCapitals = true;   // Shift + letter types the capital; off: it looks for English words
    bool typeset = true;                 // 自动排版: 我有 3 辆汽车 (common/Typeset.h)
    bool faces = true;                   // 哈哈 also offers 😂 and (≧▽≦)
    bool fixTypos = true;                // nijao also offers 你好
    bool sense = true;                   // a small language model reads the text in front (Sense.h)
    bool pairSymbols = true;             // windows.pairSymbols: 《 gives 《》 with the caret in between
    bool traditional = false;
    // hot words
    bool hotwordsAutoUpdate = true;
    // LAN sync (docs/SYNC.md)
    bool syncEnabled = false;
    bool syncClipboard = true;
    bool syncDictionary = true;
    bool syncAi = true;                          // AI services and preferences
    bool syncSettings = true;                    // these settings themselves; also through the cloud
    // windows
    std::string candidateLayout = "horizontal";  // horizontal | vertical
    int cornerRadius = 14;
    int transparency = 60;                       // 0 = solid … 100 = barely tinted glass
    bool trayIcon = false;                       // keep an icon in the notification area
    std::string toggleKey = "shift";             // shift | ctrl | none
    bool pageMinusEqual = true;
    bool pageCommaPeriod = true;
    std::string selectKeys = "none";             // none | semicolon_quote
    bool spanishShortcut = true;                 // Ctrl+Alt+E: Spanish, and back to Chinese
    bool translateShortcut = true;               // Ctrl+Alt+T turns AI translation on and off
    bool grammarModel = true;                    // download the 万象 grammar model (~390 MB)

    static std::filesystem::path Directory();     // %APPDATA%\AY-IME
    static std::filesystem::path FilePath();
    static std::optional<Settings> TryLoad();
    static Settings Load();
    void Save() const;
    Settings Sanitized() const;
    static Settings FromJson(const json::Value& root);
    void Put(json::Value& root) const;            // keeps what else is there, e.g. settings of the iOS edition
};

// The settings as the other devices get them: every one with the time of its last change, kept in
// settings-log.json (SettingsLog.h). What was changed in settings.json since then is noted first.
json::Value SharedSettings();
// From another device; returns whether something was new. Writes settings.json when it concerns
// this computer, and then all of it goes on like after a change in the settings window.
bool MergeSettings(const json::Value& remote);

// Renders the Rime patch files for `s`. Must match ios/Shared/RimeConfigWriter.swift
// for the shared parts.
struct RimeConfig {
    std::map<std::string, std::string> files;  // file name -> UTF-8 content
    std::string hash;                          // SHA-256 of all files
};
RimeConfig RenderRimeConfig(const Settings& s);
// Writes changed files into `userDir`; returns the config hash.
std::string WriteRimeConfig(const Settings& s, const std::filesystem::path& userDir);

}  // namespace ayime
