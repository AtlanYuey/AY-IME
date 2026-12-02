// AYIMEServer core: pipe connections, Rime sessions, deployment and the UI thread.
#pragma once

#include <windows.h>

#include <atomic>
#include <filesystem>
#include <map>
#include <memory>
#include <mutex>
#include <string>

#include "CandidateWindow.h"
#include "Hotwords.h"
#include "RimeHost.h"
#include "Settings.h"

namespace ayime {

class Server {
public:
    explicit Server(HINSTANCE instance);
    int Run();   // message loop on the calling (UI) thread

    // Message posted to the UI window.
    enum : UINT {
        WM_APP_STATE = WM_APP + 1,   // candidate state changed
        WM_APP_MODETIP,              // wParam: ascii
        WM_APP_DEPLOYED,             // wParam: success
        WM_APP_SETTINGS,             // settings.json changed on disk
        WM_APP_HOTWORDS,             // wParam: HotwordResult
        WM_APP_TRAY,
        WM_APP_AWAIT,                // lParam: client id waiting for its caret rectangle
    };

private:
    struct Client {
        uint64_t id = 0;
        RimeSessionId session = 0;
        HWND refresh = nullptr;
        RECT caret{};
        bool lastAscii = false;
        bool composing = false;
        bool awaitingCaret = false;  // composition just started; publish once the caret arrives
    };

    // Pipe side (worker threads)
    void AcceptLoop();
    void ServeClient(HANDLE pipe);
    proto::Response Handle(const proto::Request& req, std::shared_ptr<Client>& client);
    void Publish(const Client& c);  // requires mutex_

    // Engine
    void StartDeploy(bool force);
    void DeployWorker(bool force);
    void StartHotwordUpdate(bool userInitiated);
    void WatchSettings();

    // UI thread
    static LRESULT CALLBACK WndProc(HWND, UINT, WPARAM, LPARAM);
    LRESULT Handle(UINT msg, WPARAM wp, LPARAM lp);
    void AddTrayIcon();
    void ShowTrayMenu();
    void Notify(const std::wstring& title, const std::wstring& text);
    void SelectByMouse(int index);
    void PageByMouse(bool backward);
    void OpenSettingsApp();

    HINSTANCE instance_;
    HWND hwnd_ = nullptr;
    UINT taskbarCreated_ = 0;
    UINT refreshMessage_ = 0;
    std::filesystem::path installDir_, dataDir_, userDir_;
    std::string bundledDataVersion_, bundledHotwordsVersion_;

    std::mutex mutex_;   // guards everything below plus all Rime calls
    RimeHost rime_;
    Settings settings_;
    bool ready_ = false;
    std::map<uint64_t, std::shared_ptr<Client>> clients_;
    uint64_t nextClient_ = 1;
    uint64_t active_ = 0;
    bool globalAscii_ = false;   // 中/英 is shared by all applications

    std::mutex uiMutex_;  // pending state for the UI thread
    CandidateState pendingState_;
    RECT pendingCaret_{};

    std::atomic<bool> deploying_{false};
    std::atomic<bool> deployAgain_{false};
    std::atomic<bool> updatingHotwords_{false};
    std::atomic<bool> running_{true};
    bool notifyHotwords_ = false;
    CandidateWindow candidates_;
};

}  // namespace ayime
