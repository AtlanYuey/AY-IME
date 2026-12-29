// librime inside AYIMEServer. All calls are serialized by the caller (one mutex).
#pragma once

#include <rime_api.h>

#include <cstdint>
#include <filesystem>
#include <string>
#include <vector>

#include "../common/Protocol.h"
#include "Sense.h"

namespace ayime {

struct Candidate {
    std::wstring label;
    std::wstring text;
    std::wstring comment;
};

// What the candidate window shows for the focused session.
// AI translation of what has been typed so far, shown instead of candidates.
struct TranslationCard {
    enum class State { None, Waiting, Ready, Failed } state = State::None;
    std::wstring text;    // the translation, or what went wrong
    std::wstring title;   // 英语 · DeepSeek
    std::wstring hint;    // what the keys do
};

struct CandidateState {
    bool composing = false;
    bool asciiMode = false;
    std::wstring preedit;
    size_t caret = 0;
    std::vector<Candidate> candidates;   // current page only
    int highlighted = 0;
    int pageNo = 0;
    bool lastPage = true;
    TranslationCard card;
};

class RimeHost {
public:
    struct Paths {
        std::filesystem::path shared;    // <install>\data
        std::filesystem::path user;      // %APPDATA%\AY-IME\Rime
        std::filesystem::path staging;   // compiled data, see Builder.h
        std::filesystem::path logs;
    };

    bool Start(const Paths& paths);
    void Stop();
    // librime's sync_user_data: merge snapshots in <user>/sync and export our own. Blocks.
    // Closes every session.
    bool SyncUserData();
    bool IsStarted() const { return started_; }

    // Opens a session that is never used and loads the dictionaries. librime unloads them with
    // the last session, and loading again on the first key of an app can take longer than the
    // text service waits, so that key would come out as English.
    // False when typing gives no candidates, that is, the compiled data cannot be used.
    bool WarmUp();

    RimeSessionId CreateSession();
    void DestroySession(RimeSessionId s);
    bool EnsureSession(RimeSessionId& s);

    // Asked by the engine for the words that go on from the text in front (data/rime/lua/ay_rank.lua).
    void SetSense(Sense* sense) { sense_ = sense; }
    // A word begins behind `line`.
    void Follow(RimeSessionId s, const std::wstring& line);

    // Feeds a key and fills the response for the text service.
    proto::Response ProcessKey(RimeSessionId s, uint32_t keysym, uint32_t mask);
    // Response with pending commit (after a mouse selection) and current preedit.
    proto::Response Snapshot(RimeSessionId s);
    std::string Input(RimeSessionId s) const;
    bool SelectOnPage(RimeSessionId s, int index);
    bool DeleteOnPage(RimeSessionId s, int index);
    bool ChangePage(RimeSessionId s, bool backward);
    void Clear(RimeSessionId s);
    void SetAsciiMode(RimeSessionId s, bool ascii);
    void SetTraditional(RimeSessionId s, bool traditional);
    bool GetTraditional(RimeSessionId s) const;
    CandidateState State(RimeSessionId s);

private:
    void FillResponse(RimeSessionId s, proto::Response& r);

    RimeApi* api_ = nullptr;
    bool started_ = false;
    bool setupDone_ = false;
    Paths paths_;
    std::string shared_, user_, logs_, staging_, prebuilt_;
    Sense* sense_ = nullptr;
    std::string line_;   // in front of the word that is being typed, UTF-8
};

}  // namespace ayime
