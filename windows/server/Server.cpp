#include "Server.h"

#include <sddl.h>
#include <shellapi.h>

#include <chrono>
#include <thread>
#include <vector>

#include "../common/Pipe.h"
#include "../common/Utf.h"
#include "Json.h"
#include "resource.h"

namespace ayime {
namespace fs = std::filesystem;

namespace {
constexpr wchar_t kWindowClass[] = L"AYIME.Server";
constexpr UINT_PTR kHotwordTimer = 10;
constexpr UINT kHotwordFirstCheckMs = 90 * 1000;
constexpr UINT kHotwordIntervalMs = 6 * 3600 * 1000;
constexpr UINT_PTR kAwaitTimer = 11;
constexpr UINT kAwaitMs = 120;   // fallback when a caret rectangle never arrives
constexpr UINT kTrayId = 1;

enum MenuId : UINT {
    kMenuSettings = 1, kMenuDeploy, kMenuHotwords, kMenuUserFolder, kMenuQuit = 9,
};

double NowSeconds() {
    using namespace std::chrono;
    return double(duration_cast<seconds>(system_clock::now().time_since_epoch()).count());
}

fs::path ModuleDir(HINSTANCE instance) {
    wchar_t path[MAX_PATH * 4];
    GetModuleFileNameW(instance, path, DWORD(std::size(path)));
    return fs::path(path).parent_path();
}

std::string Trim(std::string s) {
    while (!s.empty() && (s.back() == '\n' || s.back() == '\r' || s.back() == ' ')) s.pop_back();
    return s;
}
}  // namespace

Server::Server(HINSTANCE instance) : instance_(instance) {
    installDir_ = ModuleDir(instance);
    dataDir_ = installDir_ / L"data";
    userDir_ = Settings::Directory() / L"Rime";
    bundledDataVersion_ = Trim(ReadTextFile(dataDir_ / L"ay_data_version.txt"));
    json::Value manifest;
    if (json::Parse(ReadTextFile(dataDir_ / L"ay_hotwords.manifest.json"), manifest) && manifest.get("version"))
        bundledHotwordsVersion_ = manifest.get("version")->asString("");
}

int Server::Run() {
    HANDLE single = CreateMutexW(nullptr, TRUE, proto::kServerMutex);
    if (GetLastError() == ERROR_ALREADY_EXISTS) {
        if (single) CloseHandle(single);
        return 0;
    }

    WNDCLASSEXW wc{sizeof(wc)};
    wc.lpfnWndProc = WndProc;
    wc.hInstance = instance_;
    wc.lpszClassName = kWindowClass;
    RegisterClassExW(&wc);
    hwnd_ = CreateWindowExW(0, kWindowClass, L"AY-IME", WS_OVERLAPPED, 0, 0, 0, 0, nullptr, nullptr, instance_, this);
    if (!hwnd_) return 1;
    taskbarCreated_ = RegisterWindowMessageW(L"TaskbarCreated");
    refreshMessage_ = RegisterWindowMessageW(proto::kRefreshMessage);

    settings_ = Settings::Load();
    candidates_.Create(instance_, installDir_ / L"fonts", Settings::Directory() / L"Fonts");
    candidates_.ApplySettings(settings_);
    candidates_.onSelect = [this](int i) { SelectByMouse(i); };
    candidates_.onPage = [this](bool backward) { PageByMouse(backward); };
    AddTrayIcon();

    StartDeploy(false);
    std::thread([this] { AcceptLoop(); }).detach();
    std::thread([this] { WatchSettings(); }).detach();
    SetTimer(hwnd_, kHotwordTimer, kHotwordFirstCheckMs, nullptr);

    MSG msg;
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }

    running_ = false;
    NOTIFYICONDATAW nid{sizeof(nid)};
    nid.hWnd = hwnd_;
    nid.uID = kTrayId;
    Shell_NotifyIconW(NIM_DELETE, &nid);
    candidates_.Destroy();
    {
        std::lock_guard lock(mutex_);
        ready_ = false;
        // A deployment still compiling owns librime; the process exit cleans up.
        if (!deploying_) rime_.Stop();
    }
    if (single) CloseHandle(single);
    return 0;
}

// ---------------------------------------------------------------- pipes

void Server::AcceptLoop() {
    const std::wstring name = PipeName();
    const std::wstring sddl = L"D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;" + CurrentUserSid() +
                              L")(A;;GA;;;AC)(A;;GA;;;S-1-15-2-2)S:(ML;;NW;;;LW)";
    PSECURITY_DESCRIPTOR sd = nullptr;
    ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl.c_str(), SDDL_REVISION_1, &sd, nullptr);
    SECURITY_ATTRIBUTES sa{sizeof(sa), sd, FALSE};

    while (running_) {
        HANDLE pipe = CreateNamedPipeW(name.c_str(), PIPE_ACCESS_DUPLEX,
                                       PIPE_TYPE_MESSAGE | PIPE_READMODE_MESSAGE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
                                       PIPE_UNLIMITED_INSTANCES, proto::kMaxMessage, proto::kMaxMessage, 0,
                                       sd ? &sa : nullptr);
        if (pipe == INVALID_HANDLE_VALUE) {
            Sleep(500);
            continue;
        }
        BOOL connected = ConnectNamedPipe(pipe, nullptr) ? TRUE : (GetLastError() == ERROR_PIPE_CONNECTED);
        if (!connected || !running_) {
            CloseHandle(pipe);
            continue;
        }
        std::thread([this, pipe] { ServeClient(pipe); }).detach();
    }
    if (sd) LocalFree(sd);
}

void Server::ServeClient(HANDLE pipe) {
    std::shared_ptr<Client> client;
    {
        std::lock_guard lock(mutex_);
        client = std::make_shared<Client>();
        client->id = nextClient_++;
        clients_[client->id] = client;
    }
    std::vector<uint8_t> buffer(proto::kMaxMessage);
    while (running_) {
        DWORD read = 0;
        if (!ReadFile(pipe, buffer.data(), DWORD(buffer.size()), &read, nullptr) || read < sizeof(proto::Request)) break;
        proto::Request req;
        std::memcpy(&req, buffer.data(), sizeof(req));
        proto::Response resp = Handle(req, client);
        auto bytes = proto::Encode(resp);
        DWORD written = 0;
        if (!WriteFile(pipe, bytes.data(), DWORD(bytes.size()), &written, nullptr)) break;
    }
    {
        std::lock_guard lock(mutex_);
        if (ready_ && client->session) rime_.DestroySession(client->session);
        if (active_ == client->id) {
            active_ = 0;
            {
                std::lock_guard ui(uiMutex_);
                pendingState_ = CandidateState();
            }
            PostMessageW(hwnd_, WM_APP_STATE, 0, 0);
        }
        clients_.erase(client->id);
    }
    DisconnectNamedPipe(pipe);
    CloseHandle(pipe);
}

proto::Response Server::Handle(const proto::Request& req, std::shared_ptr<Client>& client) {
    std::lock_guard lock(mutex_);
    proto::Response r;
    Client& c = *client;
    auto ensure = [&] {
        if (!ready_) return false;
        const RimeSessionId before = c.session;
        if (!rime_.EnsureSession(c.session)) return false;
        if (c.session != before) {   // fresh session: default state
            c.lastAscii = false;
            c.composing = false;
        }
        return true;
    };

    auto syncAscii = [&] {
        // Every application shares one 中/英 state.
        if (c.lastAscii != globalAscii_) {
            rime_.SetAsciiMode(c.session, globalAscii_);
            c.lastAscii = globalAscii_;
        }
    };

    switch (req.command) {
        case proto::Command::Hello:
            break;
        case proto::Command::ProcessKey: {
            if (!ensure()) break;
            if (!c.composing) syncAscii();
            r = rime_.ProcessKey(c.session, req.arg0, req.arg1);
            active_ = c.id;
            const bool ascii = r.asciiMode();
            if (ascii != c.lastAscii) {
                c.lastAscii = globalAscii_ = ascii;
                if (!r.composing()) PostMessageW(hwnd_, WM_APP_MODETIP, ascii ? 1 : 0, LPARAM(c.id));
            }
            const bool started = r.composing() && !c.composing;
            c.composing = r.composing();
            if (started) {
                // Wait for the text service to report where the composition is.
                c.awaitingCaret = true;
                PostMessageW(hwnd_, WM_APP_AWAIT, 0, LPARAM(c.id));
            } else {
                Publish(c);
            }
            break;
        }
        case proto::Command::Fetch:
            if (!ensure()) break;
            r = rime_.Snapshot(c.session);
            c.composing = r.composing();
            Publish(c);
            break;
        case proto::Command::FocusIn:
            active_ = c.id;
            c.refresh = reinterpret_cast<HWND>(static_cast<uintptr_t>(req.arg0));
            if (ensure()) {
                if (!c.composing) syncAscii();
                r = rime_.Snapshot(c.session);
                c.composing = r.composing();
            }
            Publish(c);
            break;
        case proto::Command::FocusOut:
            if (active_ == c.id) {
                active_ = 0;
                {
                    std::lock_guard ui(uiMutex_);
                    pendingState_ = CandidateState();
                }
                PostMessageW(hwnd_, WM_APP_STATE, 0, 0);
            }
            break;
        case proto::Command::SetCaretRect:
            c.caret = RECT{req.rect[0], req.rect[1], req.rect[2], req.rect[3]};
            c.awaitingCaret = false;
            Publish(c);
            break;
        case proto::Command::ClearComposition:
            if (ensure()) {
                rime_.Clear(c.session);
                r = rime_.Snapshot(c.session);
                c.composing = false;
            }
            Publish(c);
            break;
        case proto::Command::SetAsciiMode:
            if (ensure()) {
                const bool ascii = req.arg0 != 0;
                rime_.SetAsciiMode(c.session, ascii);
                c.lastAscii = globalAscii_ = ascii;
                r = rime_.Snapshot(c.session);
                c.composing = r.composing();
                PostMessageW(hwnd_, WM_APP_MODETIP, ascii ? 1 : 0, LPARAM(c.id));
            }
            Publish(c);
            break;
        case proto::Command::EndSession:
            if (ready_ && c.session) rime_.DestroySession(c.session);
            c.session = 0;
            c.composing = false;
            break;
        case proto::Command::OpenSettings:
            PostMessageW(hwnd_, WM_COMMAND, kMenuSettings, 0);
            break;
        case proto::Command::Deploy:
            PostMessageW(hwnd_, WM_COMMAND, kMenuDeploy, 0);
            break;
    }
    r.session = c.id;
    return r;
}

void Server::Publish(const Client& c) {
    if (c.id != active_ || c.awaitingCaret) return;
    CandidateState st;
    if (ready_ && c.session) st = rime_.State(c.session);
    {
        std::lock_guard ui(uiMutex_);
        pendingState_ = std::move(st);
        pendingCaret_ = c.caret;
    }
    PostMessageW(hwnd_, WM_APP_STATE, 0, 0);
}

void Server::SelectByMouse(int index) {
    std::lock_guard lock(mutex_);
    auto it = clients_.find(active_);
    if (it == clients_.end() || !ready_ || !it->second->session) return;
    Client& c = *it->second;
    rime_.SelectOnPage(c.session, index);
    Publish(c);
    // The text service fetches the commit inside an edit session.
    if (c.refresh) PostMessageW(c.refresh, refreshMessage_, 0, 0);
}

void Server::PageByMouse(bool backward) {
    std::lock_guard lock(mutex_);
    auto it = clients_.find(active_);
    if (it == clients_.end() || !ready_ || !it->second->session) return;
    rime_.ChangePage(it->second->session, backward);
    Publish(*it->second);
}

// ---------------------------------------------------------------- engine

void Server::StartDeploy(bool force) {
    if (deploying_.exchange(true)) {
        deployAgain_ = true;
        return;
    }
    std::thread([this, force] { DeployWorker(force); }).detach();
}

void Server::DeployWorker(bool force) {
    do {
        {
            std::lock_guard lock(mutex_);
            ready_ = false;
            for (auto& [id, c] : clients_) {
                c->session = 0;
                c->composing = c->awaitingCaret = c->lastAscii = false;
            }
            rime_.Stop();
            std::lock_guard ui(uiMutex_);
            pendingState_ = CandidateState();
        }
        PostMessageW(hwnd_, WM_APP_STATE, 0, 0);

        const Settings s = Settings::Load();
        const std::string hash = WriteRimeConfig(s, userDir_);
        EngineState state = EngineState::Load();
        const bool full = force || state.dataVersion != bundledDataVersion_ || state.deployedConfigHash != hash;

        RimeHost::Paths paths{dataDir_, userDir_, Settings::Directory() / L"Logs"};
        bool ok = false;
        {
            std::lock_guard lock(mutex_);
            ok = rime_.Start(paths);
        }
        // ready_ is false, so nothing else touches librime while it compiles.
        if (ok) ok = rime_.Deploy(full);
        if (ok) {
            state = EngineState::Load();
            state.dataVersion = bundledDataVersion_;
            state.deployedConfigHash = hash;
            state.deployStamp = NowSeconds();
            state.Save();
        }
        {
            std::lock_guard lock(mutex_);
            ready_ = ok;
        }
        PostMessageW(hwnd_, WM_APP_DEPLOYED, ok ? 1 : 0, full ? 1 : 0);
        force = false;
    } while (deployAgain_.exchange(false));
    deploying_ = false;
}

void Server::StartHotwordUpdate(bool userInitiated) {
    if (updatingHotwords_.exchange(true)) return;
    notifyHotwords_ = userInitiated;
    std::thread([this, userInitiated] {
        Settings s = Settings::Load();
        EngineState state = EngineState::Load();
        const bool due = NowSeconds() - state.hotwordsCheckedAt > 6 * 3600;
        HotwordResult result = HotwordResult::UpToDate;
        if (userInitiated || (s.hotwordsAutoUpdate && due)) {
            std::string message;
            result = UpdateHotwords(userDir_, bundledHotwordsVersion_, message);
        }
        updatingHotwords_ = false;
        PostMessageW(hwnd_, WM_APP_HOTWORDS, WPARAM(result), 0);
    }).detach();
}

void Server::WatchSettings() {
    const fs::path dir = Settings::Directory();
    std::string last = ReadTextFile(Settings::FilePath());
    HANDLE change = FindFirstChangeNotificationW(dir.c_str(), FALSE,
                                                 FILE_NOTIFY_CHANGE_LAST_WRITE | FILE_NOTIFY_CHANGE_FILE_NAME);
    if (change == INVALID_HANDLE_VALUE) return;
    while (running_) {
        if (WaitForSingleObject(change, 1000) == WAIT_OBJECT_0) {
            Sleep(200);  // let the writer finish
            std::string now = ReadTextFile(Settings::FilePath());
            if (now != last) {
                last = now;
                PostMessageW(hwnd_, WM_APP_SETTINGS, 0, 0);
            }
            if (!FindNextChangeNotification(change)) break;
        }
    }
    FindCloseChangeNotification(change);
}

// ---------------------------------------------------------------- UI thread

LRESULT CALLBACK Server::WndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_NCCREATE) {
        auto cs = reinterpret_cast<CREATESTRUCTW*>(lp);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(cs->lpCreateParams));
    }
    auto self = reinterpret_cast<Server*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (self) return self->Handle(msg, wp, lp);
    return DefWindowProcW(hwnd, msg, wp, lp);
}

LRESULT Server::Handle(UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == taskbarCreated_ && taskbarCreated_) {
        AddTrayIcon();
        return 0;
    }
    switch (msg) {
        case WM_APP_STATE: {
            CandidateState st;
            RECT caret;
            {
                std::lock_guard ui(uiMutex_);
                st = pendingState_;
                caret = pendingCaret_;
            }
            candidates_.Update(st, caret);
            return 0;
        }
        case WM_APP_MODETIP: {
            RECT caret;
            {
                std::lock_guard ui(uiMutex_);
                caret = pendingCaret_;
            }
            candidates_.ShowModeTip(wp != 0, caret);
            return 0;
        }
        case WM_APP_DEPLOYED:
            if (!wp) Notify(L"月影输入法", L"部署失败，请在托盘菜单中重新部署，或查看日志。");
            else if (lp) Notify(L"月影输入法", L"词库已就绪。");
            return 0;
        case WM_APP_SETTINGS: {
            Settings s = Settings::Load();
            {
                std::lock_guard lock(mutex_);
                settings_ = s;
            }
            candidates_.ApplySettings(s);
            if (RenderRimeConfig(s).hash != EngineState::Load().deployedConfigHash) StartDeploy(false);
            return 0;
        }
        case WM_APP_HOTWORDS: {
            auto result = HotwordResult(wp);
            if (result == HotwordResult::Updated) StartDeploy(false);
            if (notifyHotwords_) {
                if (result == HotwordResult::Updated) Notify(L"月影输入法", L"热词已更新。");
                else if (result == HotwordResult::UpToDate) Notify(L"月影输入法", L"热词已是最新。");
                else Notify(L"月影输入法", L"暂时无法获取热词，请检查网络后重试。");
                notifyHotwords_ = false;
            }
            return 0;
        }
        case WM_APP_AWAIT:
            SetTimer(hwnd_, kAwaitTimer, kAwaitMs, nullptr);
            return 0;
        case WM_TIMER:
            if (wp == kAwaitTimer) {
                KillTimer(hwnd_, kAwaitTimer);
                std::lock_guard lock(mutex_);
                auto it = clients_.find(active_);
                if (it != clients_.end() && it->second->awaitingCaret) {
                    it->second->awaitingCaret = false;
                    Publish(*it->second);
                }
                return 0;
            }
            if (wp == kHotwordTimer) {
                SetTimer(hwnd_, kHotwordTimer, kHotwordIntervalMs, nullptr);
                StartHotwordUpdate(false);
            }
            return 0;
        case WM_APP_TRAY:
            if (LOWORD(lp) == WM_CONTEXTMENU || LOWORD(lp) == WM_RBUTTONUP || LOWORD(lp) == WM_LBUTTONUP) ShowTrayMenu();
            return 0;
        case WM_COMMAND:
            switch (LOWORD(wp)) {
                case kMenuSettings: OpenSettingsApp(); break;
                case kMenuDeploy: StartDeploy(true); break;
                case kMenuHotwords: StartHotwordUpdate(true); break;
                case kMenuUserFolder:
                    ShellExecuteW(nullptr, L"open", userDir_.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
                    break;
                case kMenuQuit: DestroyWindow(hwnd_); break;
            }
            return 0;
        case WM_CLOSE:
            DestroyWindow(hwnd_);
            return 0;
        case WM_DESTROY:
            PostQuitMessage(0);
            return 0;
    }
    return DefWindowProcW(hwnd_, msg, wp, lp);
}

void Server::AddTrayIcon() {
    NOTIFYICONDATAW nid{sizeof(nid)};
    nid.hWnd = hwnd_;
    nid.uID = kTrayId;
    nid.uFlags = NIF_ICON | NIF_TIP | NIF_MESSAGE | NIF_SHOWTIP;
    nid.uCallbackMessage = WM_APP_TRAY;
    nid.hIcon = static_cast<HICON>(LoadImageW(instance_, MAKEINTRESOURCEW(IDI_AYIME), IMAGE_ICON,
                                              GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), 0));
    wcscpy_s(nid.szTip, L"月影输入法");
    Shell_NotifyIconW(NIM_ADD, &nid);
    nid.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIconW(NIM_SETVERSION, &nid);
}

void Server::ShowTrayMenu() {
    HMENU menu = CreatePopupMenu();
    AppendMenuW(menu, MF_STRING, kMenuSettings, L"设置…");
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING | (deploying_ ? MF_GRAYED : 0), kMenuDeploy,
                deploying_ ? L"正在部署…" : L"重新部署");
    AppendMenuW(menu, MF_STRING | (updatingHotwords_ ? MF_GRAYED : 0), kMenuHotwords, L"检查热词更新");
    AppendMenuW(menu, MF_STRING, kMenuUserFolder, L"打开用户文件夹");
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, kMenuQuit, L"退出");
    POINT pt;
    GetCursorPos(&pt);
    SetForegroundWindow(hwnd_);
    TrackPopupMenuEx(menu, TPM_RIGHTBUTTON | TPM_BOTTOMALIGN, pt.x, pt.y, hwnd_, nullptr);
    PostMessageW(hwnd_, WM_NULL, 0, 0);
    DestroyMenu(menu);
}

void Server::Notify(const std::wstring& title, const std::wstring& text) {
    NOTIFYICONDATAW nid{sizeof(nid)};
    nid.hWnd = hwnd_;
    nid.uID = kTrayId;
    nid.uFlags = NIF_INFO;
    nid.dwInfoFlags = NIIF_NONE | NIIF_RESPECT_QUIET_TIME;
    wcsncpy_s(nid.szInfoTitle, title.c_str(), _TRUNCATE);
    wcsncpy_s(nid.szInfo, text.c_str(), _TRUNCATE);
    Shell_NotifyIconW(NIM_MODIFY, &nid);
}

void Server::OpenSettingsApp() {
    fs::path app = installDir_ / L"AYIMESettings.exe";
    if (!fs::exists(app)) app = installDir_ / L"settings" / L"AYIMESettings.exe";
    ShellExecuteW(nullptr, L"open", app.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
}

}  // namespace ayime
