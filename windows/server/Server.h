// AYIMEServer core: pipe connections, Rime sessions, deployment and the UI thread.
#pragma once

#include <windows.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <filesystem>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>

#include "../common/Typeset.h"
#include "Ai.h"
#include "CandidateWindow.h"
#include "Firewall.h"
#include "Cloud.h"
#include "Grammar.h"
#include "Hotwords.h"
#include "Latin.h"
#include "MenuWindow.h"
#include "RimeHost.h"
#include "Settings.h"
#include "Sync.h"

namespace ayime {

class Server : private SyncHost {
public:
    explicit Server(HINSTANCE instance);
    int Run();   // message loop on the calling (UI) thread

    // Message posted to the UI window.
    enum : UINT {
        WM_APP_STATE = WM_APP + 1,   // candidate state changed
        WM_APP_MODETIP,              // wParam: 0 中, 1 英, 2 译, 3 西
        WM_APP_DEPLOYED,             // wParam: success
        WM_APP_SETTINGS,             // settings.json changed on disk
        WM_APP_HOTWORDS,             // wParam: HotwordResult
        WM_APP_TRAY,
        WM_APP_AWAIT,                // lParam: client id waiting for its caret rectangle
        WM_APP_CLIPSET,              // lParam: RemoteClip* to put on the clipboard
        WM_APP_PAIRED,               // lParam: std::string* device name
        WM_APP_GRAMMAR,              // wParam: grammar model downloaded
        WM_APP_FONTS,                // user Fonts folder changed
        WM_APP_TRANSLATE,            // what is being typed for translation changed
        WM_APP_MENU,                 // the menu of the input indicator, at menuAt_
    };

private:
    struct Client {
        uint64_t id = 0;
        DWORD pid = 0;
        RimeSessionId session = 0;
        HWND refresh = nullptr;
        RECT caret{};
        bool lastAscii = false;
        bool lastTraditional = false;
        bool composing = false;
        bool awaitingCaret = false;  // composition just started; publish once the caret arrives
        std::wstring front;          // in front of the caret, as far as known
        bool typesets = false;       // 自动排版: the text service and the field take part …
        bool takesBack = false;      // … and it can delete in front of the caret
        typeset::Typist typist;

        LatinInput latin;            // Spanish: the word that is being typed
        uint32_t toggling = 0;       // … Shift went down and nothing else since
        ULONGLONG toggledAt = 0;

        // AI translation: finished text stays in the composition until it is translated.
        std::wstring draft;
        TranslationCard::State translation = TranslationCard::State::None;   // of `source`
        std::wstring source, translated;   // translated: the message when it failed
        bool commitWhenReady = false;      // Enter was pressed before the translation arrived
        std::wstring readyCommit;          // picked up by the next Fetch
    };

    // Pipe side (worker threads)
    void AcceptLoop();
    void ServeClient(HANDLE pipe);
    // `front`: the text in front of the caret, if the request brings it.
    proto::Response Handle(const proto::Request& req, std::shared_ptr<Client>& client, const std::wstring& front);
    void Publish(const Client& c);  // requires mutex_
    // Text went to the application: the model reads it while the next word has not begun. Requires mutex_.
    void WroteInFront(Client& c, const std::wstring& text);
    void ApplySense(bool on);

    // Spanish (Server.cpp); all require mutex_.
    enum class Language { Chinese, English, Spanish };
    Language CurrentLanguage() const { return spanish_ ? Language::Spanish : globalAscii_ ? Language::English : Language::Chinese; }
    void SetLanguage(Language to);
    bool LeavesSpanish(Client& c, uint32_t keysym, uint32_t mask);
    CandidateState LatinState(const Client& c) const;

    // AI translation while typing (Translate.cpp); all require mutex_.
    void TypeIntoDraft(Client& c, proto::Response& r, uint32_t keysym, uint32_t mask);
    void DraftChanged(Client& c);
    void StartTranslation(Client& c);
    std::wstring TakeDraft(Client& c, bool original);
    void Decorate(Client& c, proto::Response& r, bool withReady = true);
    // Quotes and brackets: the text service looks at the text around them.
    void MarkSymbol(proto::Response& r) const;
    TranslationCard Card(const Client& c);
    void SetTranslate(bool on, Client* c, proto::Response* r);
    static constexpr int kTranslateHotkey = 1, kSpanishHotkey = 2;
    void UpdateShortcut();     // UI thread; takes mutex_
    void OnTranslateTimer();   // UI thread; takes mutex_

    // Settings app control channel
    void ControlLoop();
    std::string HandleControl(const std::string& request);

    // Engine maintenance (deploy, user dictionary sync) runs on one worker at a time.
    enum Work : int {
        kCheck = 1,     // compile if the settings or the bundled data changed
        kReopen = 2,    // open the engine again (the grammar model came or went)
        kCompile = 4,   // new words: compile what changed
        kRebuild = 8,   // compile everything from scratch
        kNow = 16,      // somebody asked for the new words
        kUrgent = kCheck | kReopen | kRebuild | kNow,   // somebody waits for it
    };
    void StartDeploy(int work);
    void KickMaintenance();
    void MaintenanceWorker();
    void DeployOnce(int work);
    // `patient`: nobody waits for it, so it is done in a long pause only. Nothing when it was given up,
    // because the server ends or something urgent came.
    std::optional<bool> OpenEngine(const std::filesystem::path& staging, bool keepGrammarModel, bool patient);
    std::optional<bool> WhileNobodyTypes(bool patient, const std::function<bool()>& work);
    void SyncOnce();

    // SyncHost
    bool SyncUserData(std::chrono::seconds timeout) override;
    void RequestUserSync() override;
    std::filesystem::path RimeUserDir() const override { return userDir_; }
    void SetClipboardText(const std::wstring& text, const std::string& fromName) override;
    void OnPaired(const std::string& name) override;
    std::string AiSync(const json::Value& remote) override;
    std::string AiTranslate(const json::Value& request) override;
    void SetupChanged();
    json::Value CloudConfig();
    void TakeCloudConfig(const json::Value& v);
    void ApplySync(const Settings& s);   // UI thread
    void OnClipboardUpdate();            // UI thread
    void StartHotwordUpdate(bool userInitiated);
    void StartGrammarDownload();          // UI thread; no-op when off, present or already running
    void WatchSettings();

    // UI thread
    static LRESULT CALLBACK WndProc(HWND, UINT, WPARAM, LPARAM);
    LRESULT Handle(UINT msg, WPARAM wp, LPARAM lp);
    void AddTrayIcon();
    HICON TrayIcon() const;
    void UpdateTrayIcon();
    void ShowMenu(POINT at, bool fromIcon);
    void Notify(const std::wstring& title, const std::wstring& text);
    void SelectByMouse(int index);
    void PageByMouse(bool backward);
    void OpenSettingsApp(const wchar_t* page = nullptr);

    void BeginWorker();
    void LookAtFirewall();
    void EndWorker();

    HINSTANCE instance_;
    HWND hwnd_ = nullptr;
    HANDLE shutdownEvent_ = nullptr;
    UINT taskbarCreated_ = 0;
    UINT refreshMessage_ = 0;
    std::filesystem::path installDir_, dataDir_, userDir_;
    std::string bundledDataVersion_, bundledHotwordsVersion_;

    std::mutex mutex_;   // guards everything below plus all Rime calls
    Sense sense_;
    RimeHost rime_;
    Settings settings_;
    bool trayShown_ = false;   // UI thread
    bool ready_ = false;
    ULONGLONG lastKeyAt_ = 0;
    std::map<uint64_t, std::shared_ptr<Client>> clients_;
    uint64_t nextClient_ = 1;
    uint64_t active_ = 0;
    bool globalAscii_ = false;         // 中/英 is shared by all applications
    bool spanish_ = false;             // Spanish instead of both; shared, too
    LatinWords latinWords_;            // read when Spanish is first used
    bool globalTraditional_ = false;   // 简/繁 is shared by all applications
    bool translate_ = false;           // AI translation while typing, too
    bool shortcutWanted_[2]{};      // UI thread: Ctrl+Alt+T and E are ours while somebody types with us

    std::mutex uiMutex_;  // pending state for the UI thread
    CandidateState pendingState_;
    RECT pendingCaret_{};
    POINT menuAt_{};

    std::mutex workerMutex_;
    std::condition_variable workerCv_;
    int activeWorkers_ = 0;
    std::atomic<int> mainClients_{0};
    std::atomic<int> controlClients_{0};
    std::thread acceptThread_;
    std::thread controlThread_;
    std::thread watchThread_;

    std::atomic<bool> deploying_{false};    // maintenance worker running
    std::atomic<int> deployWork_{0};        // Work flags
    std::atomic<bool> syncPending_{false};
    std::atomic<bool> exported_{false};     // the export has every word that was typed
    std::mutex syncWaitMutex_;
    std::condition_variable syncCv_;
    uint64_t syncRequested_ = 0, syncDone_ = 0;
    bool syncOk_ = false;
    std::atomic<bool> updatingHotwords_{false};
    std::atomic<bool> grammarBusy_{false};
    std::atomic<firewall::State> firewall_{firewall::State::Unknown};
    std::atomic<ULONGLONG> firewallAt_{0};     // when it was last looked at
    std::atomic<bool> grammarCancel_{false};   // the user turned the model off
    std::atomic<bool> running_{true};
    std::atomic<bool> notifyHotwords_{false};
    CandidateWindow candidates_;
    MenuWindow menu_;
    bool menuDrawn_ = false;   // UI thread

    std::unique_ptr<Ai> ai_;
    std::unique_ptr<Cloud> cloud_;
    std::unique_ptr<SyncService> sync_;
    bool clipboardListening_ = false;
    std::wstring remoteClip_;        // text a device just put on the clipboard
    bool clipNoticeShown_ = false;
};

}  // namespace ayime
