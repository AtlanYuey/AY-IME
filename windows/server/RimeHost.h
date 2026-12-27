// librime inside AYIMEServer. All calls are serialized by the caller (one mutex).
#pragma once

#include <rime_api.h>

#include <atomic>
#include <cstdint>
#include <filesystem>
#include <string>
#include <vector>

#include "../common/Protocol.h"

namespace ayime {

struct Candidate {
    std::wstring label;
    std::wstring text;
    std::wstring comment;
};

// What the candidate window shows for the focused session.
struct CandidateState {
    bool composing = false;
    bool asciiMode = false;
    std::wstring preedit;
    size_t caret = 0;
    std::vector<Candidate> candidates;   // current page only
    int highlighted = 0;
    int pageNo = 0;
    bool lastPage = true;
};

class RimeHost {
public:
    struct Paths {
        std::filesystem::path shared;    // <install>\data
        std::filesystem::path user;      // %APPDATA%\AY-IME\Rime
        std::filesystem::path logs;
    };

    bool Start(const Paths& paths);
    void Stop();
    // Compiles schemas/dictionaries. Blocks; returns false when the schema did not build.
    bool Deploy(bool fullCheck);   // true when 万象 can be used, even if an extra dictionary failed
    bool DeployHadErrors() const { return deployOutcome_.load() < 0; }
    // librime's sync_user_data: merge snapshots in <user>/sync and export our own. Blocks.
    // Closes every session.
    bool SyncUserData();
    bool IsStarted() const { return started_; }

    // Opens a session that is never used and loads the dictionaries. librime unloads them with
    // the last session, and loading again on the first key of an app can take longer than the
    // text service waits, so that key would come out as English.
    void WarmUp();

    RimeSessionId CreateSession();
    void DestroySession(RimeSessionId s);
    bool EnsureSession(RimeSessionId& s);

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
    static void OnNotification(void* context, RimeSessionId session, const char* type, const char* value);
    void FillResponse(RimeSessionId s, proto::Response& r);

    RimeApi* api_ = nullptr;
    bool started_ = false;
    bool setupDone_ = false;
    std::atomic<int> deployOutcome_{0};  // 0 = none, 1 = success, -1 = failure
    Paths paths_;
    std::string shared_, user_, logs_, staging_, prebuilt_;
};

}  // namespace ayime
