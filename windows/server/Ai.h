// AI translation: the user's services (any OpenAI-compatible endpoint, or the ChatGPT
// account), their keys, and the translation itself. The providers, languages, prompt
// and per-host tuning come from data/ai/catalog.json, shared with the iOS edition.
//
// Everything is kept in %APPDATA%\AY-IME\ai.dat, encrypted for the Windows user (DPAPI).
// Paired devices exchange the same data over the encrypted LAN channel (docs/SYNC.md).
#pragma once

#include <filesystem>
#include <functional>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <vector>

#include "Json.h"

namespace ayime {

class ChatGpt;

struct AiService {
    std::string id;
    std::string provider;   // catalog id
    std::string name;
    std::string url;
    std::string model;
    std::string key;
    double modified = 0;    // ms since 1970; the newest version wins between devices
    bool deleted = false;
};

struct AiResult {
    bool ok = false;
    std::string text;     // the translation
    std::string error;    // otherwise: one short Chinese sentence
    std::string detail;   // and what the service said, for the settings page
};

class Ai {
public:
    explicit Ai(std::filesystem::path catalog);
    ~Ai();
    Ai(const Ai&) = delete;
    Ai& operator=(const Ai&) = delete;

    void Load();
    // Called (on any thread) after the services, the target language or the account changed.
    std::function<void()> onChange;

    // Another computer of the group is signed in to ChatGPT and translates for this one (Sync.h).
    std::function<bool()> accountElsewhere;
    std::function<std::string(const std::string& text, const std::string& target)> translateElsewhere;

    // Something can translate.
    bool Ready();
    // "英语 · DeepSeek", for the translation card.
    std::string Label();
    // Blocks. Empty service / target: the ones in use.
    AiResult Translate(const std::string& text, const std::string& service = "", const std::string& target = "");

    // Settings app: {"cmd":"ai.…"} -> JSON object. May block on the network.
    std::string HandleControl(const std::string& cmd, const json::Value& request);

    // Paired devices. Export includes the keys.
    json::Value Export();
    void Merge(const json::Value& remote);

private:
    struct Prefs {
        std::string service;        // id, or "chatgpt"
        std::string target = "en";
        double modified = 0;
    };
    AiService* Find(const std::string& id);      // requires mutex_; not deleted
    bool HasChatGpt() const;                     // here, or on another computer
    std::string ActiveId();                      // requires mutex_; empty: nothing usable
    void Save();                                 // requires mutex_
    std::string State();
    std::string SaveService(const json::Value& s);
    std::string Models(const json::Value& s);
    AiResult Chat(const AiService& service, const std::string& system, const std::string& text);
    std::string LanguageText(const std::string& id, const char* field) const;
    json::Value LightOptions(const std::string& host, const std::string& model) const;
    void Changed();

    std::filesystem::path catalogFile_;
    json::Value catalog_;
    std::unique_ptr<ChatGpt> chatgpt_;

    std::mutex mutex_;
    std::vector<AiService> services_;
    Prefs prefs_;
    std::set<std::string> plain_;   // url + model that refused the light options
};

// Shared with ChatGpt.cpp.
double NowMs();
bool WriteSecret(const std::filesystem::path& file, const std::string& text);
std::string ReadSecret(const std::filesystem::path& file);
std::string HttpProblem(int status, const std::string& error);   // short Chinese sentence
std::string ServiceMessage(const std::string& body);             // the error text inside a JSON answer
std::string CleanAnswer(const std::string& answer, const std::string& source);

}  // namespace ayime
