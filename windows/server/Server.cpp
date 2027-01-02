#include "Server.h"

#include "Builder.h"

#include <sddl.h>
#include <shellapi.h>

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cstring>
#include <fstream>
#include <thread>
#include <vector>

#include "../common/Pairs.h"
#include "../common/Pipe.h"
#include "../common/Utf.h"
#include "Json.h"
#include "Http.h"
#include "Log.h"
#include "Snapshots.h"
#include "resource.h"

namespace ayime {
namespace fs = std::filesystem;

namespace {
constexpr wchar_t kWindowClass[] = L"AYIME.Server";
constexpr UINT_PTR kHotwordTimer = 10;
constexpr UINT kHotwordFirstCheckMs = 90 * 1000;
constexpr UINT kHotwordIntervalMs = 2 * 3600 * 1000;
constexpr UINT_PTR kTrayTimer = 12;    // takes back an icon lent to a message
constexpr UINT_PTR kAwaitTimer = 11;
constexpr UINT_PTR kTranslateTimer = 13;
constexpr UINT kTranslateAfterMs = 450;   // a pause in typing: ask for the translation
constexpr UINT kAwaitMs = 120;   // fallback when a caret rectangle never arrives
constexpr UINT kTrayId = 1;
constexpr int kMaxMainClients = 256;
constexpr int kMaxControlClients = 16;

enum MenuId : UINT {
    kMenuSettings = 1,
    kMenuDeploy = 2,
    kMenuHotwords = 3,
    kMenuUserFolder = 4,
    kMenuLogs = 5,
    kMenuChinese = 6,
    kMenuEnglish = 10,
    kMenuSpanish = 11,
    kMenuTraditional = 7,
    kMenuTranslate = 8,
    kMenuQuit = 9,
};

struct RemoteClip {
    std::wstring text;
    std::string fromName;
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

bool PipeConnectOverlapped(HANDLE pipe, HANDLE ioEvent, HANDLE shutdownEvent) {
    ResetEvent(ioEvent);
    OVERLAPPED ov{};
    ov.hEvent = ioEvent;
    if (ConnectNamedPipe(pipe, &ov)) return true;
    const DWORD err = GetLastError();
    if (err == ERROR_PIPE_CONNECTED) return true;
    if (err != ERROR_IO_PENDING) return false;
    HANDLE waits[2] = {ioEvent, shutdownEvent};
    if (WaitForMultipleObjects(2, waits, FALSE, INFINITE) != WAIT_OBJECT_0) {
        CancelIoEx(pipe, &ov);
        DWORD dummy = 0;
        GetOverlappedResult(pipe, &ov, &dummy, TRUE);
        return false;
    }
    DWORD dummy = 0;
    return GetOverlappedResult(pipe, &ov, &dummy, FALSE) != FALSE;
}

bool PipeReadOverlapped(HANDLE pipe, void* buffer, DWORD size, DWORD& read, HANDLE ioEvent, HANDLE shutdownEvent,
                        DWORD timeoutMs = INFINITE) {
    read = 0;
    ResetEvent(ioEvent);
    OVERLAPPED ov{};
    ov.hEvent = ioEvent;
    if (ReadFile(pipe, buffer, size, &read, &ov)) return true;
    if (GetLastError() != ERROR_IO_PENDING) return false;
    HANDLE waits[2] = {ioEvent, shutdownEvent};
    if (WaitForMultipleObjects(2, waits, FALSE, timeoutMs) != WAIT_OBJECT_0) {
        CancelIoEx(pipe, &ov);
        GetOverlappedResult(pipe, &ov, &read, TRUE);
        return false;
    }
    return GetOverlappedResult(pipe, &ov, &read, FALSE) != FALSE;
}

bool PipeWriteOverlapped(HANDLE pipe, const void* buffer, DWORD size, DWORD& written, HANDLE ioEvent,
                         HANDLE shutdownEvent, DWORD timeoutMs = 5000) {
    written = 0;
    ResetEvent(ioEvent);
    OVERLAPPED ov{};
    ov.hEvent = ioEvent;
    if (WriteFile(pipe, buffer, size, &written, &ov)) return true;
    if (GetLastError() != ERROR_IO_PENDING) return false;
    HANDLE waits[2] = {ioEvent, shutdownEvent};
    if (WaitForMultipleObjects(2, waits, FALSE, timeoutMs) != WAIT_OBJECT_0) {
        CancelIoEx(pipe, &ov);
        GetOverlappedResult(pipe, &ov, &written, TRUE);
        return false;
    }
    return GetOverlappedResult(pipe, &ov, &written, FALSE) != FALSE;
}

std::wstring FontFolderSignature(const fs::path& dir) {
    std::error_code ec;
    if (!fs::is_directory(dir, ec)) return {};
    std::vector<std::wstring> entries;
    for (const auto& entry : fs::directory_iterator(dir, ec)) {
        if (!entry.is_regular_file(ec)) continue;
        const auto mtime = entry.last_write_time(ec).time_since_epoch().count();
        const auto size = entry.file_size(ec);
        entries.push_back(entry.path().filename().wstring() + L"|" + std::to_wstring(size) + L"|" +
                          std::to_wstring(mtime));
    }
    std::sort(entries.begin(), entries.end());
    std::wstring out;
    for (const auto& e : entries) {
        out += e;
        out += L'\n';
    }
    return out;
}
}  // namespace

Server::Server(HINSTANCE instance) : instance_(instance) {
    installDir_ = ModuleDir(instance);
    dataDir_ = installDir_ / L"data";
    userDir_ = Settings::Directory() / L"Rime";
    bundledDataVersion_ = Trim(ReadTextFile(dataDir_ / L"ay_data_version.txt"));
    json::Value manifest;
    if (json::Parse(ReadTextFile(dataDir_ / L"ay_words.json"), manifest) && manifest.get("version"))
        bundledHotwordsVersion_ = manifest.get("version")->asString("");
}

void Server::BeginWorker() {
    std::lock_guard lock(workerMutex_);
    ++activeWorkers_;
}

void Server::EndWorker() {
    {
        std::lock_guard lock(workerMutex_);
        if (activeWorkers_ > 0) --activeWorkers_;
    }
    workerCv_.notify_all();
}

int Server::Run() {
    HANDLE single = CreateMutexW(nullptr, TRUE, proto::kServerMutex);
    if (!single) {
        log::Write("CreateMutex failed: " + std::to_string(GetLastError()));
        return 1;
    }
    if (GetLastError() == ERROR_ALREADY_EXISTS) {
        log::Write("already running");
        CloseHandle(single);
        return 0;
    }

    shutdownEvent_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!shutdownEvent_) {
        CloseHandle(single);
        return 1;
    }

    WNDCLASSEXW wc{sizeof(wc)};
    wc.lpfnWndProc = WndProc;
    wc.hInstance = instance_;
    wc.lpszClassName = kWindowClass;
    RegisterClassExW(&wc);
    hwnd_ = CreateWindowExW(0, kWindowClass, L"AY-IME", WS_OVERLAPPED, 0, 0, 0, 0, nullptr, nullptr, instance_, this);
    if (!hwnd_) {
        log::Write("CreateWindow failed: " + std::to_string(GetLastError()));
        CloseHandle(shutdownEvent_);
        shutdownEvent_ = nullptr;
        CloseHandle(single);
        return 1;
    }
    taskbarCreated_ = RegisterWindowMessageW(L"TaskbarCreated");
    refreshMessage_ = RegisterWindowMessageW(proto::kRefreshMessage);

    log::Write(L"install dir: " + installDir_.wstring());
    settings_ = Settings::Load();
    globalTraditional_ = settings_.traditional;
    if (!candidates_.Create(instance_, installDir_ / L"fonts", Settings::Directory() / L"Fonts"))
        log::Write("candidate window: graphics device unavailable");
    candidates_.ApplySettings(settings_);
    candidates_.onSelect = [this](int i) { SelectByMouse(i); };
    candidates_.onPage = [this](bool backward) { PageByMouse(backward); };
    menuDrawn_ = menu_.Create(instance_, installDir_ / L"fonts", Settings::Directory() / L"Fonts");
    menu_.ApplySettings(settings_);
    menu_.onCommand = [this](int command) { PostMessageW(hwnd_, WM_COMMAND, WPARAM(command), 0); };
    UpdateTrayIcon();

    ai_ = std::make_unique<Ai>(installDir_ / L"settings" / L"ai" / L"catalog.json");
    ai_->Load();
    ai_->onChange = [this] {
        PostMessageW(hwnd_, WM_APP_TRANSLATE, 1, 0);
        SetupChanged();
    };
    ai_->accountElsewhere = [this] { return sync_ && sync_->AccountElsewhere(); };
    ai_->translateElsewhere = [this](const std::string& text, const std::string& target) {
        return sync_ ? sync_->TranslateElsewhere(text, target) : std::string();
    };
    sync_ = std::make_unique<SyncService>(static_cast<SyncHost&>(*this));
    cloud_ = std::make_unique<Cloud>(static_cast<SyncHost&>(*this));
    cloud_->onAccount = [this] { sync_->AiChanged(); };
    cloud_->deviceName = [this] { return sync_->Name(); };
    cloud_->config = [this] { return CloudConfig(); };
    cloud_->onConfig = [this](const json::Value& v) { TakeCloudConfig(v); };
    ApplySync(settings_);
    cloud_->Start();
    rime_.SetSense(&sense_);
    ApplySense(settings_.sense);

    StartDeploy(kCheck);
    log::Write("ready for connections");
    acceptThread_ = std::thread([this] { AcceptLoop(); });
    controlThread_ = std::thread([this] { ControlLoop(); });
    watchThread_ = std::thread([this] { WatchSettings(); });
    SetTimer(hwnd_, kHotwordTimer, kHotwordFirstCheckMs, nullptr);

    MSG msg;
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }

    running_ = false;
    grammarCancel_ = true;
    SetEvent(shutdownEvent_);
    syncCv_.notify_all();
    if (clipboardListening_) {
        RemoveClipboardFormatListener(hwnd_);
        clipboardListening_ = false;
    }
    http::End();
    cloud_->Shutdown();
    sync_->Shutdown();

    if (acceptThread_.joinable()) acceptThread_.join();
    if (controlThread_.joinable()) controlThread_.join();
    if (watchThread_.joinable()) watchThread_.join();

    {
        std::unique_lock lock(workerMutex_);
        workerCv_.wait_for(lock, std::chrono::seconds(8), [&] { return activeWorkers_ == 0; });
    }

    NOTIFYICONDATAW nid{sizeof(nid)};
    nid.hWnd = hwnd_;
    nid.uID = kTrayId;
    Shell_NotifyIconW(NIM_DELETE, &nid);
    candidates_.Destroy();
    menu_.Destroy();
    {
        std::lock_guard lock(mutex_);
        ready_ = false;
        rime_.Stop();
    }
    sense_.Stop();
    CloseHandle(shutdownEvent_);
    shutdownEvent_ = nullptr;
    CloseHandle(single);
    return 0;
}

// ---------------------------------------------------------------- pipes

void Server::AcceptLoop() {
    const std::wstring name = PipeName();
    const std::wstring userSid = CurrentUserSid();
    if (userSid.empty()) {
        log::Write("pipe: cannot resolve current user SID");
        return;
    }
    // Grant sandboxed AppContainer / LPAC clients only R/W + attributes + synchronize
    // (0x0012019B excludes FILE_CREATE_PIPE_INSTANCE, WRITE_DAC, WRITE_OWNER, DELETE).
    const std::wstring sddl = L"D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;" + userSid +
                              L")(A;;0x0012019B;;;AC)(A;;0x0012019B;;;S-1-15-2-2)S:(ML;;NW;;;LW)";
    PSECURITY_DESCRIPTOR sd = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl.c_str(), SDDL_REVISION_1, &sd, nullptr)) {
        log::Write("pipe: invalid security descriptor: " + std::to_string(GetLastError()));
        return;
    }
    SECURITY_ATTRIBUTES sa{sizeof(sa), sd, FALSE};
    HANDLE ioEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!ioEvent) {
        LocalFree(sd);
        return;
    }

    bool firstInstance = true;
    int firstRetries = 0;
    while (running_) {
        const DWORD openMode = PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED |
                               (firstInstance ? FILE_FLAG_FIRST_PIPE_INSTANCE : 0);
        HANDLE pipe = CreateNamedPipeW(name.c_str(), openMode,
                                       PIPE_TYPE_MESSAGE | PIPE_READMODE_MESSAGE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
                                       PIPE_UNLIMITED_INSTANCES, proto::kMaxMessage, proto::kMaxMessage, 0, &sa);
        if (pipe == INVALID_HANDLE_VALUE) {
            const DWORD err = GetLastError();
            if (firstInstance && err == ERROR_ACCESS_DENIED && ++firstRetries >= 15) {
                log::Write("pipe: first instance already owned by another process");
                break;
            }
            if (WaitForSingleObject(shutdownEvent_, 200) == WAIT_OBJECT_0) break;
            continue;
        }
        firstInstance = false;
        if (!PipeConnectOverlapped(pipe, ioEvent, shutdownEvent_) || !running_) {
            CloseHandle(pipe);
            continue;
        }
        if (mainClients_.load() >= kMaxMainClients) {
            DisconnectNamedPipe(pipe);
            CloseHandle(pipe);
            continue;
        }
        ++mainClients_;
        BeginWorker();
        std::thread([this, pipe] {
            ServeClient(pipe);
            --mainClients_;
            EndWorker();
        }).detach();
    }
    CloseHandle(ioEvent);
    LocalFree(sd);
}

void Server::ServeClient(HANDLE pipe) {
    HANDLE ioEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!ioEvent) {
        DisconnectNamedPipe(pipe);
        CloseHandle(pipe);
        return;
    }

    ULONG clientPid = 0;
    GetNamedPipeClientProcessId(pipe, &clientPid);

    std::shared_ptr<Client> client;
    {
        std::lock_guard lock(mutex_);
        client = std::make_shared<Client>();
        client->id = nextClient_++;
        client->pid = clientPid;
        clients_[client->id] = client;
    }
    std::vector<uint8_t> buffer(proto::kMaxMessage);
    while (running_) {
        DWORD read = 0;
        if (!PipeReadOverlapped(pipe, buffer.data(), DWORD(buffer.size()), read, ioEvent, shutdownEvent_) ||
            read < sizeof(proto::Request))
            break;
        proto::Request req;
        std::memcpy(&req, buffer.data(), sizeof(req));
        const ULONGLONG received = GetTickCount64();
        std::wstring front((read - sizeof(req)) / sizeof(wchar_t), L'\0');
        if (!front.empty()) std::memcpy(front.data(), buffer.data() + sizeof(req), front.size() * sizeof(wchar_t));
        proto::Response resp = Handle(req, client, front);
        if (const ULONGLONG ms = GetTickCount64() - received; ms > 150)
            log::Write("slow answer: request " + std::to_string(uint32_t(req.command)) + " took " +
                       std::to_string(ms) + " ms");
        auto bytes = proto::Encode(resp);
        DWORD written = 0;
        if (!PipeWriteOverlapped(pipe, bytes.data(), DWORD(bytes.size()), written, ioEvent, shutdownEvent_)) break;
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
    CloseHandle(ioEvent);
    DisconnectNamedPipe(pipe);
    CloseHandle(pipe);
}

// ---------------------------------------------------------------- control channel

void Server::ControlLoop() {
    // Only this user (and SYSTEM / administrators) — never sandboxed apps.
    const std::wstring name = ControlPipeName();
    const std::wstring userSid = CurrentUserSid();
    if (userSid.empty()) return;
    const std::wstring sddl = L"D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;" + userSid + L")";
    PSECURITY_DESCRIPTOR sd = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl.c_str(), SDDL_REVISION_1, &sd, nullptr)) return;
    SECURITY_ATTRIBUTES sa{sizeof(sa), sd, FALSE};
    HANDLE ioEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!ioEvent) {
        LocalFree(sd);
        return;
    }
    constexpr DWORD kBuffer = 64 * 1024;
    bool firstInstance = true;
    int firstRetries = 0;

    while (running_) {
        const DWORD openMode = PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED |
                               (firstInstance ? FILE_FLAG_FIRST_PIPE_INSTANCE : 0);
        HANDLE pipe = CreateNamedPipeW(name.c_str(), openMode,
                                       PIPE_TYPE_MESSAGE | PIPE_READMODE_MESSAGE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
                                       PIPE_UNLIMITED_INSTANCES, kBuffer, kBuffer, 0, &sa);
        if (pipe == INVALID_HANDLE_VALUE) {
            const DWORD err = GetLastError();
            if (firstInstance && err == ERROR_ACCESS_DENIED && ++firstRetries >= 15) {
                log::Write("control pipe: first instance already owned by another process");
                break;
            }
            if (WaitForSingleObject(shutdownEvent_, 300) == WAIT_OBJECT_0) break;
            continue;
        }
        firstInstance = false;
        if (!PipeConnectOverlapped(pipe, ioEvent, shutdownEvent_) || !running_) {
            CloseHandle(pipe);
            continue;
        }
        if (controlClients_.load() >= kMaxControlClients) {
            DisconnectNamedPipe(pipe);
            CloseHandle(pipe);
            continue;
        }
        ++controlClients_;
        BeginWorker();
        std::thread([this, pipe, kBuffer] {
            HANDLE ev = CreateEventW(nullptr, TRUE, FALSE, nullptr);
            if (ev) {
                std::string request(kBuffer, '\0');
                DWORD read = 0;
                if (PipeReadOverlapped(pipe, request.data(), kBuffer, read, ev, shutdownEvent_, 5000)) {
                    request.resize(read);
                    const std::string response = HandleControl(request);
                    DWORD written = 0;
                    if (PipeWriteOverlapped(pipe, response.data(), DWORD(response.size()), written, ev, shutdownEvent_,
                                            5000)) {
                        FlushFileBuffers(pipe);
                    }
                }
                CloseHandle(ev);
            }
            DisconnectNamedPipe(pipe);
            CloseHandle(pipe);
            --controlClients_;
            EndWorker();
        }).detach();
    }
    CloseHandle(ioEvent);
    LocalFree(sd);
}

// The settings page asks for the state every second or so; what is found comes with a later answer.
void Server::LookAtFirewall() {
    const ULONGLONG now = GetTickCount64();
    ULONGLONG last = firewallAt_;
    if ((last && now - last < 3000) || !firewallAt_.compare_exchange_strong(last, now)) return;
    BeginWorker();
    std::thread([this] {
        if (SUCCEEDED(CoInitializeEx(nullptr, COINIT_MULTITHREADED))) {
            firewall_ = firewall::Check(firewall::ProgramPath());
            CoUninitialize();
        }
        EndWorker();
    }).detach();
}

std::string Server::HandleControl(const std::string& text) {
    json::Value req;
    if (!json::Parse(text, req)) return R"({"ok":false,"error":"bad-request"})";
    const std::string cmd = req.get("cmd") ? req.get("cmd")->asString("") : "";
    if (cmd == "ping") return R"({"ok":true})";
    if (cmd.rfind("ai.", 0) == 0) return ai_->HandleControl(cmd, req);
    if (!sync_ || !cloud_) return R"({"ok":false,"error":"starting"})";
    if (cmd == "cloud.get") return cloud_->State();
    if (cmd == "cloud.connect") return cloud_->Connect(req);
    if (cmd == "cloud.signin") return cloud_->SignIn();
    if (cmd == "cloud.signinCancel") return cloud_->CancelSignIn(), cloud_->State();
    if (cmd == "cloud.disconnect") return cloud_->Disconnect(json::Text(req, "id"));
    if (cmd == "cloud.again") return cloud_->StartAgain(json::Text(req, "id"));
    if (cmd == "cloud.on") return cloud_->SwitchOn(json::Text(req, "id"), req.get("on") && req.get("on")->asBool(false)), cloud_->State();
    if (cmd == "cloud.now") return cloud_->SyncNow(), cloud_->State();
    if (cmd == "sync.status" || cmd == "sync.pair") {
        LookAtFirewall();
        std::string answer = cmd == "sync.pair" ? sync_->BeginPairing() : sync_->StatusJson();
        answer.pop_back();
        return answer + ",\"firewall\":\"" + firewall::Name(firewall_) + "\"}";
    }
    if (cmd == "sync.cancelPair") return sync_->CancelPairing();
    if (cmd == "sync.rename") return sync_->RenameDevice(json::Text(req, "id"), json::Text(req, "name"));
    if (cmd == "sync.remove") return sync_->RemoveDevice(req.get("id") ? req.get("id")->asString("") : "");
    return R"({"ok":false,"error":"unknown"})";
}

void Server::MarkSymbol(proto::Response& r) const {
    if (r.spanish() && r.eaten() && (r.commit == L"?" || r.commit == L"!")) r.flags |= proto::kSymbol;
    if (r.composing() || r.asciiMode() || !pairs::EndsWithSymbol(r.commit)) return;
    r.flags |= proto::kSymbol | (settings_.pairSymbols ? proto::kPairSymbol : 0u);
}

// ---------------------------------------------------------------- Spanish

// From the menu or the shortcut; what is being typed is finished first.
void Server::SetLanguage(Language to) {
    if (to == CurrentLanguage()) return;
    if (to == Language::Spanish && !latinWords_.Loaded() && !latinWords_.Load(dataDir_)) {
        log::Write("the Spanish words are missing");
        return;
    }
    HWND refresh = nullptr;
    for (auto& [id, client] : clients_) {
        Client& c = *client;
        std::wstring rest;
        if (spanish_) {
            rest = c.latin.Finish();
            c.latin.Forget();
        } else if (c.composing && ready_ && c.session) {
            rest = Utf8ToWide(rime_.Input(c.session));
            rime_.Clear(c.session);
        }
        c.composing = false;
        if (!rest.empty() && translate_) {
            c.draft += rest;
            DraftChanged(c);
        } else {
            c.readyCommit += rest;
        }
        if (id == active_ && c.refresh && IsWindow(c.refresh)) refresh = c.refresh;
    }
    spanish_ = to == Language::Spanish;
    globalAscii_ = to == Language::English;
    if (auto it = clients_.find(active_); it != clients_.end()) {
        Client& c = *it->second;
        if (ready_ && c.session && c.lastAscii != globalAscii_) {
            rime_.SetAsciiMode(c.session, globalAscii_);
            c.lastAscii = globalAscii_;
        }
        Publish(c);
    }
    if (refresh) PostMessageW(refresh, refreshMessage_, 0, 0);
    PostMessageW(hwnd_, WM_APP_MODETIP, spanish_ ? 3 : globalAscii_ ? 1 : 0, 0);
}

// The key that switches 中/英 was tapped: back to Chinese.
bool Server::LeavesSpanish(Client& c, uint32_t keysym, uint32_t mask) {
    namespace k = proto::key;
    const bool isKey = settings_.toggleKey == "shift"  ? keysym == k::Shift_L || keysym == k::Shift_R
                       : settings_.toggleKey == "ctrl" ? keysym == k::Control_L || keysym == k::Control_R
                                                       : false;
    if (!(mask & k::ReleaseMask)) {
        if (isKey && c.toggling == keysym) return false;   // held down: it repeats
        c.toggling = isKey ? keysym : 0;
        c.toggledAt = GetTickCount64();
        return false;
    }
    const bool tapped = isKey && c.toggling == keysym && GetTickCount64() - c.toggledAt < 500;
    if (isKey) c.toggling = 0;
    return tapped;
}

CandidateState Server::LatinState(const Client& c) const {
    CandidateState st;
    st.asciiMode = true;
    if (c.latin.Word().empty()) return st;
    st.composing = true;
    st.preedit = c.latin.Word();
    st.caret = st.preedit.size();
    for (const auto& item : c.latin.Items())
        st.candidates.push_back({std::to_wstring(st.candidates.size() + 1), item, L""});
    st.highlighted = c.latin.Highlighted();
    return st;
}

// The character that the application types for a key, 0 for none.
static wchar_t Typed(uint32_t keysym) {
    if ((keysym >= 0x20 && keysym < 0x7F) || (keysym >= 0xA0 && keysym <= 0xFF)) return wchar_t(keysym);
    if (keysym >= 0xFFAA && keysym <= 0xFFB9) return wchar_t(keysym - 0xFFAA + L'*');   // number pad: * + , - . / 0 … 9
    if (keysym > 0x01000000 && keysym < 0x01010000) return wchar_t(keysym & 0xFFFF);
    return 0;
}

// What a key that the application got did to the text in front of the caret. Used until the program says
// what is there, which browsers and old programs do not.
static void TypeInFront(std::wstring& front, uint32_t keysym) {
    namespace key = proto::key;
    if (const wchar_t c = Typed(keysym)) {
        front.push_back(c);
        if (front.size() > 400) front.erase(0, 200);
    } else if (keysym == key::Return || keysym == key::KP_Enter) {
        front.push_back(L'\n');
    } else if (keysym == key::BackSpace) {
        const bool pair = !front.empty() && front.back() >= 0xDC00 && front.back() <= 0xDFFF;
        for (int i = pair ? 2 : 1; i > 0 && !front.empty(); --i) front.pop_back();
    } else if (keysym < key::Shift_L || keysym > key::Alt_R) {
        front.clear();   // an arrow key: the caret went elsewhere
    }
}

void Server::WroteInFront(Client& c, const std::wstring& text) {
    if (text.empty()) return;
    typeset::Write(c.front, text);
    if (c.front.size() > 200) c.front.erase(0, c.front.size() - 200);
    sense_.ReadSoon(WideToUtf8(c.front));
}

void Server::ApplySense(bool on) {
    std::lock_guard lock(mutex_);   // nobody is in the engine
    if (on) sense_.Start(installDir_, dataDir_ / L"sense" / L"model.gguf", Settings::Directory() / L"sense.tmp");
    else sense_.Stop();
}

proto::Response Server::Handle(const proto::Request& req, std::shared_ptr<Client>& client, const std::wstring& front) {
    std::lock_guard lock(mutex_);
    proto::Response r;
    Client& c = *client;
    auto ensure = [&] {
        if (!ready_) return false;
        const RimeSessionId before = c.session;
        if (!rime_.EnsureSession(c.session)) return false;
        if (c.session != before) {   // fresh session: default state
            c.lastAscii = false;
            c.lastTraditional = false;
            c.composing = false;
            if (globalTraditional_) {
                rime_.SetTraditional(c.session, true);
                c.lastTraditional = true;
            }
        }
        return true;
    };

    auto syncModes = [&] {
        // Every application shares one 中/英 and 简/繁 state.
        if (c.lastAscii != globalAscii_) {
            rime_.SetAsciiMode(c.session, globalAscii_);
            c.lastAscii = globalAscii_;
        }
        if (c.lastTraditional != globalTraditional_) {
            rime_.SetTraditional(c.session, globalTraditional_);
            c.lastTraditional = globalTraditional_;
        }
    };

    switch (req.command) {
        case proto::Command::Hello:
            if (globalAscii_) r.flags |= proto::kAsciiMode;
            if (globalTraditional_) r.flags |= proto::kTraditional;
            Decorate(c, r);
            break;
        case proto::Command::ProcessKey: {
            if (spanish_) {
                lastKeyAt_ = GetTickCount64();
                active_ = c.id;
                c.front.clear();   // not followed here
                c.typesets = false;
                const bool wasShown = c.composing || !c.draft.empty();
                if (LeavesSpanish(c, req.arg0, req.arg1)) {
                    r.commit = c.latin.Finish();
                    c.latin.Forget();
                    c.composing = false;
                    spanish_ = globalAscii_ = false;
                    if (ensure()) syncModes();
                    if (globalTraditional_) r.flags |= proto::kTraditional;
                    PostMessageW(hwnd_, WM_APP_MODETIP, 0, LPARAM(c.id));
                } else {
                    auto answer = c.latin.Key(latinWords_, req.arg0, req.arg1);
                    if (answer.eaten) r.flags |= proto::kEaten;
                    r.commit = std::move(answer.commit);
                    r.flags |= proto::kAsciiMode | (c.latin.Word().empty() ? 0u : proto::kComposing);
                }
                TypeIntoDraft(c, r, req.arg0, req.arg1 & ~proto::key::LockMask);
                Decorate(c, r, r.eaten());
                MarkSymbol(r);
                if (r.composing() && !wasShown) {
                    c.awaitingCaret = true;
                    PostMessageW(hwnd_, WM_APP_AWAIT, 0, LPARAM(c.id));
                } else {
                    Publish(c);
                }
                break;
            }
            if (!ensure()) break;
            if (!c.composing) syncModes();
            lastKeyAt_ = GetTickCount64();
            if (cloud_) cloud_->KeyPressed();
            const uint32_t mods = req.arg1 & ~proto::key::LockMask;
            const bool isRelease = (req.arg1 & proto::key::ReleaseMask) != 0;
            const bool isPlain = !(mods & (proto::key::ControlMask | proto::key::AltMask | proto::key::SuperMask));
            if (!isRelease) {
                if (req.rect[0]) c.front = front;
                else if (req.rect[1] & proto::kCaretMoved) c.front.clear();
                c.typesets = settings_.typeset && (req.rect[1] & proto::kTypesets);
                c.takesBack = c.typesets && (req.rect[1] & proto::kTakesBack);
            }
            const bool typesets = c.typesets && !translate_ && c.draft.empty();
            const typeset::Kind wordKind = c.lastAscii ? typeset::Kind::Raw : typeset::Kind::Word;
            std::wstring behind;   // the character that typeAfterWord adds
            bool handledLocally = false;
            // The word that is highlighted, then the character itself.
            auto typeAfterWord = [&] {
                std::wstring committed;
                for (int step = 0; step < 8; ++step) {
                    r = rime_.ProcessKey(c.session, proto::key::Space, 0);
                    committed += r.commit;
                    if (!r.composing() || !r.eaten()) break;
                }
                if (r.composing()) {
                    rime_.Clear(c.session);
                    r = rime_.Snapshot(c.session);
                }
                behind.assign(1, static_cast<wchar_t>(req.arg0));
                r.commit = std::move(committed);
                r.flags |= proto::kEaten;
                handledLocally = true;
            };

            // Honour input.spaceSelectsFirst == false: Space commits raw input instead of candidate 1.
            if (!settings_.spaceSelectsFirst && c.composing && req.arg0 == proto::key::Space && mods == 0) {
                const std::string raw = rime_.Input(c.session);
                rime_.Clear(c.session);
                r = rime_.Snapshot(c.session);
                r.flags |= proto::kEaten;
                r.commit = Utf8ToWide(raw);
                handledLocally = true;
            }
            // Honour windows.pageKeys without "minus_equal": stop -/= from paging (unless in / V R command input).
            else if (!settings_.pageMinusEqual && c.composing && !isRelease &&
                     (req.arg0 == '-' || req.arg0 == '=') &&
                     (mods & (proto::key::ControlMask | proto::key::AltMask | proto::key::ShiftMask)) == 0) {
                const std::string raw = rime_.Input(c.session);
                const bool specialMode = !raw.empty() && (raw[0] == '/' || raw[0] == 'V' || raw[0] == 'R');
                if (!specialMode) typeAfterWord();
            }
            // Caps Lock is not for the engine: it would switch 中/英 with it, and the wrong way round,
            // since Windows reports the lock as it is after the key and not as it was before. That left
            // everybody in English who had typed capitals. Here the lock is only looked at with each letter.
            else if (req.arg0 == proto::key::Caps_Lock) {
                r = rime_.Snapshot(c.session);
                handledLocally = true;
            }
            // Capitals are text, in Chinese mode as well: no candidates for them.
            else if (!isRelease && !c.lastAscii && req.arg0 < 0x80 && std::isalpha(int(req.arg0)) &&
                     (mods & ~proto::key::ShiftMask) == 0 &&
                     ((req.arg1 & proto::key::LockMask) || (settings_.directCapitals && (mods & proto::key::ShiftMask)))) {
                const std::string raw = c.composing ? rime_.Input(c.session) : std::string();
                if (raw.empty()) {
                    r = rime_.Snapshot(c.session);   // the application types it
                    handledLocally = true;
                } else if (std::all_of(raw.begin(), raw.end(), [](char ch) { return (ch >= 'a' && ch <= 'z') || ch == '\''; })) {
                    typeAfterWord();
                }
            }

            if (!handledLocally) {
                if (!c.composing && !isRelease && !c.lastAscii && req.arg0 >= 'a' && req.arg0 <= 'z') {
                    rime_.Follow(c.session, c.front + c.draft);
                }
                r = rime_.ProcessKey(c.session, req.arg0, mods);
            }
            if (typesets) {
                if (!r.commit.empty()) r.commit = c.typist.Write(r.commit, c.front, wordKind, c.takesBack);
                if (!behind.empty()) {
                    std::wstring line = c.front;
                    typeset::Write(line, r.commit);
                    behind = c.typist.Write(behind, line, typeset::Kind::Key, false);
                }
            }
            r.commit += behind;
            bool passes = false;   // the application gets the key
            if (!r.eaten() && !isRelease && isPlain) {
                // Numbers, capitals and English are typed by the application, unless a space comes with them.
                std::wstring text, line = c.front;
                typeset::Write(line, r.commit);
                const wchar_t typed = Typed(req.arg0);
                if (typesets && !r.composing()) {
                    if (req.arg0 == proto::key::BackSpace) {
                        const size_t count = c.typist.Backspace(line);
                        if (count > 1 && c.takesBack) text.assign(count, typeset::kBack);
                    } else if (req.arg0 == proto::key::Delete && (req.rect[1] & proto::kSpaceBehind)) {
                        c.typist.DeleteSpace(line);
                    } else if (typed) {
                        text = c.typist.Write(std::wstring_view(&typed, 1), line, c.lastAscii ? typeset::Kind::Raw : typeset::Kind::Key,
                                              c.takesBack && r.commit.empty());
                        if (text.size() == 1 && text[0] == typed) text.clear();
                    }
                }
                passes = text.empty();
                if (!passes) {
                    r.commit += text;
                    r.flags |= proto::kEaten;
                }
            }
            active_ = c.id;
            const bool ascii = r.asciiMode();
            if (ascii != c.lastAscii) {
                c.lastAscii = globalAscii_ = ascii;
                if (!r.composing()) PostMessageW(hwnd_, WM_APP_MODETIP, ascii ? 1 : 0, LPARAM(c.id));
            }
            const bool trad = r.traditional();
            if (trad != c.lastTraditional) {
                c.lastTraditional = globalTraditional_ = trad;
            }
            const bool wasShown = c.composing || !c.draft.empty();
            c.composing = r.composing();
            TypeIntoDraft(c, r, req.arg0, mods);
            WroteInFront(c, r.commit);
            if (passes) TypeInFront(c.front, req.arg0);
            Decorate(c, r, r.eaten());   // no text can come with a key the application gets
            MarkSymbol(r);
            if (!ascii && !r.commit.empty()) {
                exported_ = false;
                if (cloud_) cloud_->WordsChanged();
            }
            const bool started = r.composing() && !wasShown;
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
            if (translate_ && !r.commit.empty()) {   // a candidate picked with the mouse
                c.draft += r.commit;
                r.commit.clear();
                DraftChanged(c);
            }
            if (c.typesets && !r.commit.empty() && c.draft.empty())
                r.commit = c.typist.Write(r.commit, c.front, typeset::Kind::Word, false);
            WroteInFront(c, r.commit);
            if (!r.commit.empty()) {
                exported_ = false;
                if (cloud_) cloud_->WordsChanged();
            }
            Decorate(c, r);
            MarkSymbol(r);
            Publish(c);
            break;
        case proto::Command::FocusIn: {
            active_ = c.id;
            c.front.clear();
            c.awaitingCaret = false;
            c.latin.Forget();
            HWND candidateHwnd = reinterpret_cast<HWND>(static_cast<uintptr_t>(req.arg0));
            if (candidateHwnd && IsWindow(candidateHwnd)) {
                DWORD hwndPid = 0;
                GetWindowThreadProcessId(candidateHwnd, &hwndPid);
                c.refresh = (c.pid == 0 || hwndPid == c.pid) ? candidateHwnd : nullptr;
            } else {
                c.refresh = nullptr;
            }
            if (ensure()) {
                if (!c.composing) syncModes();
                r = rime_.Snapshot(c.session);
                c.composing = r.composing();
            } else {
                if (globalAscii_) r.flags |= proto::kAsciiMode;
                if (globalTraditional_) r.flags |= proto::kTraditional;
            }
            Decorate(c, r);
            Publish(c);
            break;
        }
        case proto::Command::FocusOut:
            c.awaitingCaret = false;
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
            c.awaitingCaret = false;
            if (ensure()) {
                rime_.Clear(c.session);
                r = rime_.Snapshot(c.session);
                c.composing = false;
            }
            // The half-typed pinyin goes; finished text is the user's and stays.
            if (!c.draft.empty()) r.commit = TakeDraft(c, c.translation != TranslationCard::State::Ready);
            if (spanish_) r.commit += c.latin.Finish();   // letters are finished text as well
            c.latin.Forget();
            Decorate(c, r);
            Publish(c);
            break;
        case proto::Command::SetAsciiMode:
            if (spanish_) {
                const std::wstring word = c.latin.Finish();
                if (translate_ && !word.empty()) {
                    c.draft += word;
                    DraftChanged(c);
                } else {
                    c.readyCommit += word;   // goes out with this answer
                }
                c.latin.Forget();
                spanish_ = false;
            }
            if (ensure()) {
                const bool ascii = req.arg0 != 0;
                rime_.SetAsciiMode(c.session, ascii);
                c.lastAscii = globalAscii_ = ascii;
                r = rime_.Snapshot(c.session);
                c.composing = r.composing();
                if (translate_ && !r.commit.empty()) {
                    c.draft += r.commit;
                    r.commit.clear();
                    DraftChanged(c);
                }
                PostMessageW(hwnd_, WM_APP_MODETIP, ascii ? 1 : 0, LPARAM(c.id));
            }
            Decorate(c, r);
            Publish(c);
            break;
        case proto::Command::ToggleTraditional:
            globalTraditional_ = !globalTraditional_;
            if (ensure()) {
                rime_.SetTraditional(c.session, globalTraditional_);
                c.lastTraditional = globalTraditional_;
                r = rime_.Snapshot(c.session);
                c.composing = r.composing();
            } else {
                if (globalAscii_) r.flags |= proto::kAsciiMode;
                if (globalTraditional_) r.flags |= proto::kTraditional;
            }
            Decorate(c, r);
            Publish(c);
            break;
        case proto::Command::ToggleTranslate:
            if (req.arg0 == 1 && !settings_.translateShortcut) break;   // the application gets the key
            if (ensure()) {
                r = rime_.Snapshot(c.session);
                c.composing = r.composing();
            } else {
                if (globalAscii_) r.flags |= proto::kAsciiMode;
                if (globalTraditional_) r.flags |= proto::kTraditional;
            }
            r.flags |= proto::kEaten;
            SetTranslate(!translate_, &c, &r);
            Decorate(c, r);
            Publish(c);
            break;
        case proto::Command::EndSession:
            if (ready_ && c.session) rime_.DestroySession(c.session);
            c.session = 0;
            c.composing = false;
            c.awaitingCaret = false;
            c.latin = LatinInput();
            TakeDraft(c, true);
            break;
        case proto::Command::OpenSettings:
            PostMessageW(hwnd_, WM_COMMAND, kMenuSettings, 0);
            break;
        case proto::Command::ShowMenu:
            {
                std::lock_guard ui(uiMutex_);
                menuAt_ = POINT{req.rect[0], req.rect[1]};
            }
            PostMessageW(hwnd_, WM_APP_MENU, 0, 0);
            r.flags |= proto::kEaten;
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
    if (spanish_) st = LatinState(c);
    else if (ready_ && c.session) st = rime_.State(c.session);
    if (!st.composing && st.candidates.empty()) st.card = Card(c);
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
    if (it == clients_.end() || (!spanish_ && (!ready_ || !it->second->session))) return;
    Client& c = *it->second;
    if (spanish_ && c.composing) {
        const std::wstring word = c.latin.Choose(size_t(std::max(index, 0))).commit;
        c.composing = false;
        if (translate_) {
            c.draft += word;
            DraftChanged(c);
        } else {
            c.readyCommit += word;
        }
        Publish(c);
        if (c.refresh && IsWindow(c.refresh)) PostMessageW(c.refresh, refreshMessage_, 0, 0);
        return;
    }
    if (!c.composing && !c.draft.empty()) {   // a click on the translation
        if (c.translation == TranslationCard::State::Waiting) return;
        c.readyCommit = TakeDraft(c, c.translation != TranslationCard::State::Ready);
        Publish(c);
        if (c.refresh && IsWindow(c.refresh)) PostMessageW(c.refresh, refreshMessage_, 0, 0);
        return;
    }
    rime_.SelectOnPage(c.session, index);
    Publish(c);
    // The text service fetches the commit inside an edit session.
    if (c.refresh && IsWindow(c.refresh)) PostMessageW(c.refresh, refreshMessage_, 0, 0);
}

void Server::PageByMouse(bool backward) {
    std::lock_guard lock(mutex_);
    auto it = clients_.find(active_);
    if (it == clients_.end() || spanish_ || !ready_ || !it->second->session) return;
    rime_.ChangePage(it->second->session, backward);
    Publish(*it->second);
}

// ---------------------------------------------------------------- engine

void Server::StartDeploy(int work) {
    deployWork_ |= work;
    KickMaintenance();
}

void Server::KickMaintenance() {
    if (deploying_.exchange(true)) return;   // the running worker picks the request up
    BeginWorker();
    std::thread([this] {
        MaintenanceWorker();
        EndWorker();
    }).detach();
}

void Server::MaintenanceWorker() {
    for (;;) {
        if (!running_) {
            deploying_ = false;
            return;
        }
        if (const int work = deployWork_.exchange(0)) {
            DeployOnce(work);
            continue;
        }
        if (syncPending_.exchange(false)) {
            SyncOnce();
            continue;
        }
        deploying_ = false;
        // A request that arrived after the checks above still needs a worker.
        if (running_ && (deployWork_ || syncPending_) && !deploying_.exchange(true)) continue;
        return;
    }
}

// Runs `work` with every session closed, at a moment when nobody is typing. It keeps the engine
// lock, so a key pressed right then waits for the engine instead of coming out as a letter: up to
// seconds on a slow computer, which feels like a frozen one. What nobody waits for is therefore only
// done when somebody has stopped typing for a while, not between two words.
std::optional<bool> Server::WhileNobodyTypes(bool patient, const std::function<bool()>& work) {
    const ULONGLONG begin = GetTickCount64();
    for (;;) {
        {
            std::lock_guard lock(mutex_);
            if (!running_ || (patient && (deployWork_ & kUrgent))) return std::nullopt;
            bool composing = false;
            for (auto& [id, c] : clients_) composing = composing || c->composing || !c->draft.empty();
            const ULONGLONG now = GetTickCount64(), pause = now - lastKeyAt_, waited = now - begin;
            // A word can be left half-typed, too.
            const ULONGLONG wanted = composing                         ? (patient ? 300'000 : 20'000)
                                     : patient && waited < 20 * 60'000 ? 15'000
                                                                       : 1'200;
            if (!ready_ || pause > wanted || (!composing && !patient && waited > 60'000)) {
                for (auto& [id, c] : clients_) {
                    if (c->composing && c->refresh && IsWindow(c->refresh))
                        PostMessageW(c->refresh, refreshMessage_, 0, 0);
                    c->session = 0;
                    c->composing = c->awaitingCaret = c->lastAscii = c->lastTraditional = false;
                }
                {
                    std::lock_guard ui(uiMutex_);
                    pendingState_ = CandidateState();
                }
                PostMessageW(hwnd_, WM_APP_STATE, 0, 0);
                const bool ok = work();
                if (auto it = clients_.find(active_); it != clients_.end() && !it->second->draft.empty()) Publish(*it->second);
                return ok;
            }
        }
        if (WaitForSingleObject(shutdownEvent_, 100) == WAIT_OBJECT_0) return std::nullopt;
    }
}

// Reads files that were just compiled once, so that Windows has them in memory and the virus scanner
// is done with them. Opening them takes seconds otherwise on slow machines, and keys wait for that.
static void ReadAhead(const fs::path& folder) {
    std::error_code ec;
    std::vector<char> buffer(1 << 20);
    for (fs::directory_iterator it(folder, ec), end; !ec && it != end; it.increment(ec)) {
        std::error_code type;
        if (!it->is_regular_file(type)) continue;
        std::ifstream file(it->path(), std::ios::binary);
        while (file.read(buffer.data(), std::streamsize(buffer.size())) || file.gcount() > 0) {}
    }
}

// Opens the engine on the compiled data in `staging`, closing it first if it is open.
std::optional<bool> Server::OpenEngine(const fs::path& staging, bool keepGrammarModel, bool patient) {
    if (rime_.IsStarted()) ReadAhead(staging);
    return WhileNobodyTypes(patient, [&] {
        const ULONGLONG started = GetTickCount64();
        rime_.Stop();
        const ULONGLONG closed = GetTickCount64();
        if (!keepGrammarModel) grammar::Remove(userDir_);   // not mapped now
        std::error_code ec;
        if (!fs::exists(userDir_ / L"wanxiang.userdb", ec)) snapshots::Forget(userDir_);
        ready_ = rime_.Start({dataDir_, userDir_, staging, Settings::Directory() / L"Logs"});
        const ULONGLONG opened = GetTickCount64();
        ready_ = ready_ && rime_.WarmUp();
        log::Write(L"engine: " + staging.filename().wstring() + (ready_ ? L" open in " : L" cannot be used, ") +
                   std::to_wstring(GetTickCount64() - started) + L" ms (closing " + std::to_wstring(closed - started) +
                   L", opening " + std::to_wstring(opened - closed) + L")");
        if (!ready_) rime_.Stop();   // lets go of the files, which get compiled again
        return ready_;
    });
}

void Server::DeployOnce(int work) {
    const Settings s = Settings::Load();
    // The running engine reads none of these files: only the compiled ones.
    const std::string hash = WriteRimeConfig(s, userDir_);
    EngineState state = EngineState::Load();
    // If an installer upgrade bundled newer hot words than an older downloaded user dict,
    // remove the stale user copy so librime builds from the newer shared data.
    ForgetHotwords(userDir_, !bundledHotwordsVersion_.empty() &&
                                 CompareVersions(bundledHotwordsVersion_, state.hotwordsVersion) > 0);

    const std::string words = bundledDataVersion_ + " " + state.hotwordsVersion;
    auto folder = [&](const std::string& name) { return userDir_ / Utf8ToWide(name); };
    bool open = rime_.IsStarted();
    bool usable = builder::Usable(folder(state.build));
    // Type with what there is; changed settings and words follow from the background.
    if (usable && (!open || (work & kReopen))) usable = open = OpenEngine(folder(state.build), s.grammarModel, false).value_or(false);
    if (!running_) return;
    if (usable && !(work & (kCompile | kRebuild)) && state.dataVersion == bundledDataVersion_ &&
        state.deployedConfigHash == hash && state.deployedWords == words) {
        PostMessageW(hwnd_, WM_APP_DEPLOYED, 1, 0);
        return;
    }

    const std::string target = !usable ? state.build : state.build == "build" ? "build-b" : "build";
    if (work & kRebuild || !usable) builder::Clear(folder(target));
    else builder::Prepare(folder(state.build), folder(target), state.deployedWords != words);
    log::Write("build: " + target + (work & kRebuild || !usable ? " from scratch" : ""));
    const ULONGLONG started = GetTickCount64();
    const builder::Result result =
        builder::Run({dataDir_, userDir_, folder(target), Settings::Directory() / L"Logs"}, shutdownEvent_);
    if (result == builder::Result::Cancelled || !running_) return;
    bool ok = result != builder::Result::Failed;
    log::Write(std::string("build: ") + (ok ? "ok" : "FAILED") + " in " + std::to_string(GetTickCount64() - started) + " ms");
    if (result == builder::Result::Partial)
        log::Write("build: some dictionaries did not compile (see the rime logs); typing goes on without them");
    if (ok) {
        const std::optional<bool> opened = OpenEngine(folder(target), s.grammarModel, usable && !(work & kUrgent));
        if (!running_) return;
        if (!opened) {   // together with what came in between
            deployWork_ |= work;
            return;
        }
        ok = *opened;
    }
    if (!running_) return;
    if (ok) {
        state = EngineState::Load();
        state.dataVersion = bundledDataVersion_;
        state.deployedConfigHash = hash;
        state.deployedWords = words;
        state.deployStamp = NowSeconds();
        state.build = target;
        state.Save();
    } else if (usable) {
        OpenEngine(folder(state.build), s.grammarModel, false);   // back to the build that works
    }
    PostMessageW(hwnd_, WM_APP_DEPLOYED, ok ? 1 : 0, ok && !usable ? 1 : 0);
}

// ---------------------------------------------------------------- user dictionary sync

bool Server::SyncUserData(std::chrono::seconds timeout) {
    uint64_t ticket;
    {
        std::lock_guard lock(syncWaitMutex_);
        ticket = ++syncRequested_;
    }
    syncPending_ = true;
    KickMaintenance();
    std::unique_lock lock(syncWaitMutex_);
    syncCv_.wait_for(lock, timeout, [&] { return syncDone_ >= ticket || !running_; });
    return syncDone_ >= ticket && syncOk_;
}

void Server::RequestUserSync() {
    {
        std::lock_guard lock(syncWaitMutex_);
        ++syncRequested_;
    }
    syncPending_ = true;
    KickMaintenance();
}

void Server::SyncOnce() {
    uint64_t target;
    {
        std::lock_guard lock(syncWaitMutex_);
        target = syncRequested_;
    }
    const std::string own = OwnInstallationId(userDir_);
    bool ok = exported_ && !snapshots::Waiting(userDir_, own);   // nothing new, here or elsewhere
    if (!ok) {
        snapshots::Wake(userDir_);
        const std::optional<bool> merged = WhileNobodyTypes(true, [&] {
            if (!ready_) return false;
            const ULONGLONG started = GetTickCount64();
            snapshots::Before(userDir_, own);
            const bool done = rime_.MergeWords();   // closes every session; the next key opens a new one
            rime_.WarmUp();
            const ULONGLONG ended = GetTickCount64();
            snapshots::After(userDir_, own, done);
            exported_ = done;
            log::Write("dictionary sync: " + std::to_string(ended - started) + " ms");
            return done;
        });
        if (!merged) {   // whoever waits for it goes on waiting
            syncPending_ = true;
            return;
        }
        ok = *merged;
    }
    {
        std::lock_guard lock(syncWaitMutex_);
        syncDone_ = std::max(syncDone_, target);
        syncOk_ = ok;
    }
    syncCv_.notify_all();
}

// ---------------------------------------------------------------- clipboard

void Server::ApplySync(const Settings& s) {
    SyncService::Options o;
    o.enabled = s.syncEnabled;
    o.clipboard = s.syncClipboard;
    o.dictionary = s.syncDictionary;
    o.ai = s.syncAi;
    o.settings = s.syncSettings;
    sync_->Apply(o);
    const bool listen = s.syncEnabled && s.syncClipboard;
    if (listen == clipboardListening_) return;
    if (listen) AddClipboardFormatListener(hwnd_);
    else RemoveClipboardFormatListener(hwnd_);
    clipboardListening_ = listen;
}

void Server::SetClipboardText(const std::wstring& text, const std::string& fromName) {
    auto clip = new RemoteClip{text, fromName};
    if (!PostMessageW(hwnd_, WM_APP_CLIPSET, 0, reinterpret_cast<LPARAM>(clip))) delete clip;
}

void Server::OnPaired(const std::string& name) {
    auto copy = new std::string(name);
    if (!PostMessageW(hwnd_, WM_APP_PAIRED, 0, reinterpret_cast<LPARAM>(copy))) delete copy;
}

void Server::OnClipboardUpdate() {
    if (!clipboardListening_) return;
    // Password managers and similar tools mark content that must not leave the PC.
    static const UINT exclude = RegisterClipboardFormatW(L"ExcludeClipboardContentFromMonitorProcessing");
    static const UINT viewerIgnore = RegisterClipboardFormatW(L"Clipboard Viewer Ignore");
    static const UINT history = RegisterClipboardFormatW(L"CanIncludeInClipboardHistory");
    static const UINT cloud = RegisterClipboardFormatW(L"CanUploadToCloudClipboard");
    if (!IsClipboardFormatAvailable(CF_UNICODETEXT)) {
        if (CountClipboardFormats() > 0) sync_->ClipboardTaken();
        return;
    }
    bool opened = false;
    for (int i = 0; i < 5 && !opened; ++i) {
        opened = OpenClipboard(hwnd_) != FALSE;
        if (!opened) Sleep(15);
    }
    if (!opened) return;
    auto denied = [](UINT format) {
        if (!format || !IsClipboardFormatAvailable(format)) return false;
        HANDLE h = GetClipboardData(format);
        if (!h) return true;   // fail closed if format is present but unreadable
        bool allowed = false;
        if (auto p = static_cast<const DWORD*>(GlobalLock(h))) {
            allowed = GlobalSize(h) >= sizeof(DWORD) && *p != 0;
            GlobalUnlock(h);
        }
        return !allowed;
    };
    std::wstring text;
    const bool blocked = (exclude && IsClipboardFormatAvailable(exclude)) ||
                         (viewerIgnore && IsClipboardFormatAvailable(viewerIgnore)) ||
                         denied(history) || denied(cloud);
    if (!blocked) {
        if (HANDLE h = GetClipboardData(CF_UNICODETEXT)) {
            if (auto p = static_cast<const wchar_t*>(GlobalLock(h))) {
                text.assign(p, wcsnlen(p, GlobalSize(h) / sizeof(wchar_t)));
                GlobalUnlock(h);
            }
        }
    }
    CloseClipboard();
    const bool ours = !remoteClip_.empty() && text == remoteClip_;
    remoteClip_.clear();
    if (ours) return;   // it came from another device
    if (text.empty() || text.size() > 512 * 1024) sync_->ClipboardTaken();
    else sync_->AddClip(WideToUtf8(text));
}

void Server::StartHotwordUpdate(bool userInitiated) {
    if (userInitiated) notifyHotwords_ = true;
    if (updatingHotwords_.exchange(true)) return;
    BeginWorker();
    std::thread([this, userInitiated] {
        Settings s = Settings::Load();
        EngineState state = EngineState::Load();
        const bool due = NowSeconds() - state.hotwordsCheckedAt > 2 * 3600 - 300;
        HotwordResult result = HotwordResult::UpToDate;
        if (running_ && (userInitiated || (s.hotwordsAutoUpdate && due))) {
            std::string message;
            result = UpdateHotwords(dataDir_, userDir_, bundledHotwordsVersion_, message);
        }
        updatingHotwords_ = false;
        if (running_) PostMessageW(hwnd_, WM_APP_HOTWORDS, WPARAM(result), 0);
        EndWorker();
    }).detach();
}

void Server::StartGrammarDownload() {
    if (!running_) return;
    if (!Settings::Load().grammarModel) {
        grammar::WriteStatus("off");
        return;
    }
    if (grammar::Installed(userDir_) || grammar::Installed(dataDir_)) {
        grammar::WriteStatus("ready");
        return;
    }
    if (grammarBusy_.exchange(true)) return;
    grammarCancel_ = false;
    grammar::WriteStatus("downloading");
    log::Write("grammar model: downloading");
    BeginWorker();
    std::thread([this] {
        std::string error;
        const bool ok = grammar::Download(userDir_, grammarCancel_, error);
        if (ok) {
            grammar::WriteStatus("ready");
            log::Write("grammar model: ready");
        } else if (grammarCancel_ && running_) {
            grammar::Remove(userDir_);
            grammar::WriteStatus("off");
            log::Write("grammar model: turned off");
        } else if (running_) {
            log::Write("grammar model: " + error + " (will retry)");
        }
        grammarBusy_ = false;
        if (running_) PostMessageW(hwnd_, WM_APP_GRAMMAR, ok ? 1 : 0, 0);
        EndWorker();
    }).detach();
}

void Server::WatchSettings() {
    const fs::path dir = Settings::Directory();
    const fs::path fontsDir = dir / L"Fonts";
    std::string last = ReadTextFile(Settings::FilePath());
    std::wstring lastFonts = FontFolderSignature(fontsDir);
    HANDLE change = FindFirstChangeNotificationW(dir.c_str(), TRUE,
                                                 FILE_NOTIFY_CHANGE_LAST_WRITE | FILE_NOTIFY_CHANGE_FILE_NAME |
                                                     FILE_NOTIFY_CHANGE_SIZE);
    if (change == INVALID_HANDLE_VALUE) return;
    HANDLE waits[2] = {change, shutdownEvent_};
    while (running_) {
        const DWORD w = WaitForMultipleObjects(2, waits, FALSE, INFINITE);
        if (w != WAIT_OBJECT_0) break;
        if (WaitForSingleObject(shutdownEvent_, 200) == WAIT_OBJECT_0) break;  // let the writer finish
        std::string now = ReadTextFile(Settings::FilePath());
        if (!now.empty() && now != last) {
            last = std::move(now);
            PostMessageW(hwnd_, WM_APP_SETTINGS, 0, 0);
        }
        std::wstring nowFonts = FontFolderSignature(fontsDir);
        if (nowFonts != lastFonts) {
            lastFonts = std::move(nowFonts);
            PostMessageW(hwnd_, WM_APP_FONTS, 0, 0);
        }
        if (!FindNextChangeNotification(change)) break;
    }
    FindCloseChangeNotification(change);
}

// ---------------------------------------------------------------- UI thread

LRESULT CALLBACK Server::WndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_NCCREATE) {
        auto cs = reinterpret_cast<CREATESTRUCTW*>(lp);
        auto server = static_cast<Server*>(cs->lpCreateParams);
        // Handle() passes hwnd_ to DefWindowProc, and creation messages arrive before
        // CreateWindowEx returns: without this, WM_NCCREATE fails and so does the window.
        if (server) server->hwnd_ = hwnd;
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(server));
    }
    auto self = reinterpret_cast<Server*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (self && self->hwnd_ == hwnd) return self->Handle(msg, wp, lp);
    return DefWindowProcW(hwnd, msg, wp, lp);
}

LRESULT Server::Handle(UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == taskbarCreated_ && taskbarCreated_) {
        trayShown_ = false;   // a new taskbar starts empty
        UpdateTrayIcon();
        return 0;
    }
    switch (msg) {
        case WM_APP_STATE: {
            UpdateShortcut();
            CandidateState st;
            RECT caret;
            {
                std::lock_guard ui(uiMutex_);
                st = pendingState_;
                caret = pendingCaret_;
            }
            if (st.composing) menu_.Hide();   // typing goes on
            candidates_.Update(st, caret);
            return 0;
        }
        case WM_APP_MODETIP: {
            RECT caret;
            {
                std::lock_guard ui(uiMutex_);
                caret = pendingCaret_;
            }
            candidates_.ShowModeTip(wp == 3 ? L"西" : wp == 2 ? L"译" : wp ? L"英" : L"中", wp == 1, caret);
            return 0;
        }
        case WM_APP_MENU: {
            POINT at;
            {
                std::lock_guard ui(uiMutex_);
                at = menuAt_;
            }
            ShowMenu(at, false);
            return 0;
        }
        case WM_APP_DEPLOYED:
            if (!wp) Notify(L"月影输入法", L"词库没有编译成功。请在设置的「词库」里重建，或查看日志。");
            else if (lp) Notify(L"月影输入法", L"词库已就绪。");
            if (wp) StartGrammarDownload();
            return 0;
        case WM_APP_GRAMMAR:
            // The engine loads the model when it opens.
            if (wp) StartDeploy(kReopen);
            return 0;
        case WM_APP_FONTS:
            candidates_.ReloadFonts();
            menu_.ReloadFonts();
            return 0;
        case WM_APP_SETTINGS: {
            auto loaded = Settings::TryLoad();
            if (!loaded) return 0;   // keep live settings if file is mid-write or invalid
            Settings s = *loaded;
            {
                std::lock_guard lock(mutex_);
                const bool tradChanged = s.traditional != settings_.traditional;
                settings_ = s;
                if (tradChanged) {
                    globalTraditional_ = s.traditional;
                    if (ready_) {
                        for (auto& [id, c] : clients_) {
                            if (c->session) {
                                rime_.SetTraditional(c->session, globalTraditional_);
                                c->lastTraditional = globalTraditional_;
                            }
                        }
                    }
                }
            }
            ApplySense(s.sense);
            candidates_.ApplySettings(s);
            menu_.ApplySettings(s);
            UpdateShortcut();
            UpdateTrayIcon();
            ApplySync(s);
            SetupChanged();
            if (RenderRimeConfig(s).hash != EngineState::Load().deployedConfigHash) StartDeploy(kCheck);
            if (s.grammarModel) {
                grammarCancel_ = false;
                StartGrammarDownload();
            } else if (!grammarCancel_.exchange(true)) {
                grammar::WriteStatus("off");
                // A running download stops and cleans up; an installed model goes while the engine is closed.
                if (grammar::Installed(userDir_)) StartDeploy(kReopen);
                else if (!grammarBusy_) grammar::Remove(userDir_);
            }
            return 0;
        }
        case WM_APP_HOTWORDS: {
            auto result = HotwordResult(wp);
            if (result == HotwordResult::Updated) StartDeploy(notifyHotwords_ ? kCompile | kNow : kCompile);
            if (notifyHotwords_.exchange(false)) {
                if (result == HotwordResult::Updated) Notify(L"月影输入法", L"热词已更新。");
                else if (result == HotwordResult::UpToDate) Notify(L"月影输入法", L"热词已是最新。");
                else Notify(L"月影输入法", L"暂时无法获取热词，请检查网络后重试。");
            }
            return 0;
        }
        case WM_APP_TRANSLATE:
            if (wp) {   // another service or language: what is shown no longer applies
                std::lock_guard lock(mutex_);
                for (auto& [id, c] : clients_) {
                    c->translation = TranslationCard::State::None;
                    c->source.clear();
                }
            }
            SetTimer(hwnd_, kTranslateTimer, kTranslateAfterMs, nullptr);
            return 0;
        case WM_APP_AWAIT:
            SetTimer(hwnd_, kAwaitTimer, kAwaitMs, nullptr);
            return 0;
        case WM_CLIPBOARDUPDATE:
            OnClipboardUpdate();
            return 0;
        case WM_APP_CLIPSET: {
            std::unique_ptr<RemoteClip> clip(reinterpret_cast<RemoteClip*>(lp));
            if (!clip || !clipboardListening_) return 0;
            bool opened = false;
            for (int i = 0; i < 5 && !opened; ++i) {
                opened = OpenClipboard(hwnd_) != FALSE;
                if (!opened) Sleep(15);
            }
            if (!opened) return 0;
            EmptyClipboard();
            bool placed = false;
            const size_t bytes = (clip->text.size() + 1) * sizeof(wchar_t);
            if (HGLOBAL mem = GlobalAlloc(GMEM_MOVEABLE, bytes)) {
                if (void* p = GlobalLock(mem)) {
                    std::memcpy(p, clip->text.c_str(), bytes);
                    GlobalUnlock(mem);
                    if (SetClipboardData(CF_UNICODETEXT, mem)) {
                        remoteClip_ = clip->text;
                        placed = true;
                        mem = nullptr;   // owned by the clipboard now
                    }
                }
                if (mem) GlobalFree(mem);
            }
            CloseClipboard();
            // Copied texts go around all the time: say it once.
            if (placed && !clipNoticeShown_) {
                clipNoticeShown_ = true;
                const std::wstring from = clip->fromName.empty() ? L"另一台设备" : L"「" + Utf8ToWide(clip->fromName) + L"」";
                Notify(L"月影输入法", from + L"上复制的文字已经在剪贴板里，直接粘贴就行。以后不再提示。");
            }
            return 0;
        }
        case WM_APP_PAIRED: {
            std::unique_ptr<std::string> name(reinterpret_cast<std::string*>(lp));
            if (name) Notify(L"月影输入法", L"已与「" + Utf8ToWide(*name) + L"」配对。");
            return 0;
        }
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
            if (wp == kTranslateTimer) {
                KillTimer(hwnd_, kTranslateTimer);
                OnTranslateTimer();
                return 0;
            }
            if (wp == kTrayTimer) {
                KillTimer(hwnd_, kTrayTimer);
                UpdateTrayIcon();
                return 0;
            }
            if (wp == kHotwordTimer) {
                SetTimer(hwnd_, kHotwordTimer, kHotwordIntervalMs, nullptr);
                StartHotwordUpdate(false);
                StartGrammarDownload();   // retries an interrupted download
            }
            return 0;
        case WM_HOTKEY:
            if (wp == kTranslateHotkey) SendMessageW(hwnd_, WM_COMMAND, kMenuTranslate, 0);
            if (wp == kSpanishHotkey) {
                std::lock_guard lock(mutex_);
                SetLanguage(spanish_ ? Language::Chinese : Language::Spanish);
            }
            return 0;
        case WM_APP_TRAY:
            if (LOWORD(lp) == WM_CONTEXTMENU || LOWORD(lp) == WM_RBUTTONUP || LOWORD(lp) == WM_LBUTTONUP) {
                POINT at{};
                GetCursorPos(&at);
                ShowMenu(at, true);
            }
            return 0;
        case WM_COMMAND:
            switch (LOWORD(wp)) {
                case kMenuSettings: OpenSettingsApp(lp == 1 ? L"ai" : nullptr); break;
                case kMenuDeploy: StartDeploy(kRebuild); break;
                case kMenuHotwords: StartHotwordUpdate(true); break;
                case kMenuChinese:
                case kMenuEnglish:
                case kMenuSpanish: {
                    std::lock_guard lock(mutex_);
                    SetLanguage(LOWORD(wp) == kMenuSpanish   ? Language::Spanish
                                : LOWORD(wp) == kMenuEnglish ? Language::English
                                                             : Language::Chinese);
                    break;
                }
                case kMenuTranslate: {
                    HWND refresh = nullptr;
                    {
                        std::lock_guard lock(mutex_);
                        auto it = clients_.find(active_);
                        SetTranslate(!translate_, it == clients_.end() ? nullptr : it->second.get(), nullptr);
                        if (it != clients_.end()) {
                            if (it->second->refresh && IsWindow(it->second->refresh)) refresh = it->second->refresh;
                            Publish(*it->second);
                        }
                    }
                    if (refresh) PostMessageW(refresh, refreshMessage_, 0, 0);
                    break;
                }
                case kMenuTraditional: {
                    Settings copy;
                    HWND refresh = nullptr;
                    {
                        std::lock_guard lock(mutex_);
                        globalTraditional_ = !globalTraditional_;
                        settings_.traditional = globalTraditional_;
                        copy = settings_;
                        if (ready_) {
                            for (auto& [id, c] : clients_) {
                                if (c->session) {
                                    rime_.SetTraditional(c->session, globalTraditional_);
                                    c->lastTraditional = globalTraditional_;
                                }
                            }
                        }
                        auto it = clients_.find(active_);
                        if (it != clients_.end() && it->second->refresh && IsWindow(it->second->refresh)) refresh = it->second->refresh;
                    }
                    if (refresh) PostMessageW(refresh, refreshMessage_, 0, 0);   // its icon in the taskbar
                    copy.Save();
                    break;
                }
                case kMenuUserFolder: {
                    std::error_code ec;
                    fs::create_directories(userDir_, ec);
                    if (fs::is_directory(userDir_, ec))
                        ShellExecuteW(nullptr, L"explore", userDir_.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
                    break;
                }
                case kMenuLogs: {
                    const fs::path logs = Settings::Directory() / L"Logs";
                    std::error_code ec;
                    fs::create_directories(logs, ec);
                    if (fs::is_directory(logs, ec))
                        ShellExecuteW(nullptr, L"explore", logs.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
                    break;
                }
                case kMenuQuit: DestroyWindow(hwnd_); break;
            }
            return 0;
        case WM_QUERYENDSESSION:
            return TRUE;
        case WM_ENDSESSION:
            if (wp) {
                running_ = false;
                grammarCancel_ = true;
                if (shutdownEvent_) SetEvent(shutdownEvent_);
                std::lock_guard lock(mutex_);
                ready_ = false;
                rime_.Stop();
                DestroyWindow(hwnd_);
            }
            return 0;
        case WM_SETTINGCHANGE:
            if (trayShown_ && lp && wcscmp(reinterpret_cast<const wchar_t*>(lp), L"ImmersiveColorSet") == 0) {
                NOTIFYICONDATAW nid{sizeof(nid)};
                nid.hWnd = hwnd_;
                nid.uID = kTrayId;
                nid.uFlags = NIF_ICON;
                nid.hIcon = TrayIcon();
                Shell_NotifyIconW(NIM_MODIFY, &nid);
            }
            break;
        case WM_CLOSE:
            DestroyWindow(hwnd_);
            return 0;
        case WM_DESTROY:
            PostQuitMessage(0);
            return 0;
    }
    return DefWindowProcW(hwnd_, msg, wp, lp);
}

// The icon stays only when the settings ask for it; the input menu in the taskbar and the
// start menu open the settings too.
void Server::UpdateTrayIcon() {
    if (settings_.trayIcon) {
        if (!trayShown_) AddTrayIcon();
    } else if (trayShown_) {
        NOTIFYICONDATAW nid{sizeof(nid)};
        nid.hWnd = hwnd_;
        nid.uID = kTrayId;
        Shell_NotifyIconW(NIM_DELETE, &nid);
        trayShown_ = false;
    }
}

// For the colour of the taskbar.
HICON Server::TrayIcon() const {
    DWORD light = 0, size = sizeof(light);
    if (RegGetValueW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
                     L"SystemUsesLightTheme", RRF_RT_REG_DWORD, nullptr, &light, &size) != ERROR_SUCCESS)
        light = 0;
    return static_cast<HICON>(LoadImageW(instance_, MAKEINTRESOURCEW(light ? IDI_TRAY_LIGHT : IDI_TRAY_DARK), IMAGE_ICON,
                                         GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_SHARED));
}

void Server::AddTrayIcon() {
    trayShown_ = true;
    NOTIFYICONDATAW nid{sizeof(nid)};
    nid.hWnd = hwnd_;
    nid.uID = kTrayId;
    nid.uFlags = NIF_ICON | NIF_TIP | NIF_MESSAGE | NIF_SHOWTIP;
    nid.uCallbackMessage = WM_APP_TRAY;
    nid.hIcon = TrayIcon();
    wcscpy_s(nid.szTip, L"月影输入法");
    Shell_NotifyIconW(NIM_ADD, &nid);
    nid.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIconW(NIM_SETVERSION, &nid);
}

// From the notification icon, or from the input indicator in the taskbar: then the application
// keeps the focus, so that what is chosen applies to it.
void Server::ShowMenu(POINT at, bool fromIcon) {
    if (menu_.Visible()) {
        menu_.Hide();
        return;
    }
    bool trad = false, translate = false, shortcut = false;
    Language language = Language::Chinese;
    {
        std::lock_guard lock(mutex_);
        language = CurrentLanguage();
        trad = globalTraditional_;
        translate = translate_;
        shortcut = settings_.translateShortcut;
    }
    using Kind = MenuItem::Kind;
    // The icons of Windows (Segoe Fluent Icons): settings, sync, folder, page, power.
    std::vector<MenuItem> items;
    items.push_back({.kind = Kind::Choice, .options = {{L"中文", kMenuChinese}, {L"英文", kMenuEnglish}, {L"西班牙文", kMenuSpanish}},
                     .chosen = int(language)});
    items.push_back({.kind = Kind::Switch, .command = kMenuTraditional, .text = L"繁体输出", .icon = L"繁", .on = trad});
    items.push_back({.kind = Kind::Switch, .command = kMenuTranslate, .text = L"AI 翻译", .icon = L"译",
                     .hint = shortcut ? L"Ctrl+Alt+T" : L"", .on = translate});
    items.push_back({.kind = Kind::Separator});
    if (fromIcon) {
        items.push_back({.command = kMenuHotwords, .text = updatingHotwords_ ? L"正在更新热词…" : L"检查热词更新",
                         .icon = L"\xE895", .enabled = !updatingHotwords_});
        items.push_back({.command = kMenuUserFolder, .text = L"打开用户文件夹", .icon = L"\xE8B7"});
        items.push_back({.command = kMenuLogs, .text = L"查看日志", .icon = L"\xE7C3"});
        items.push_back({.kind = Kind::Separator});
    }
    items.push_back({.command = kMenuSettings, .text = L"设置", .icon = L"\xE713"});
    if (fromIcon) items.push_back({.command = kMenuQuit, .text = L"退出", .icon = L"\xE7E8"});
    if (menuDrawn_ && menu_.Show(items, at, fromIcon)) return;

    // For screen readers, or without a graphics device: a menu of Windows.
    HMENU menu = CreatePopupMenu();
    for (const MenuItem& item : items) {
        if (item.kind == Kind::Separator) AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        else if (item.kind == Kind::Choice)
            for (size_t i = 0; i < item.options.size(); ++i)
                AppendMenuW(menu, MF_STRING | (int(i) == item.chosen ? MF_CHECKED : 0), UINT_PTR(item.options[i].command),
                            item.options[i].text.c_str());
        else
            AppendMenuW(menu, MF_STRING | (item.kind == Kind::Switch && item.on ? MF_CHECKED : 0) | (item.enabled ? 0 : MF_GRAYED),
                        UINT_PTR(item.command), item.text.c_str());
    }
    SetForegroundWindow(hwnd_);
    TrackPopupMenuEx(menu, TPM_RIGHTBUTTON | TPM_BOTTOMALIGN, at.x, at.y, hwnd_, nullptr);
    PostMessageW(hwnd_, WM_NULL, 0, 0);
    DestroyMenu(menu);
}

void Server::Notify(const std::wstring& title, const std::wstring& text) {
    if (!settings_.trayIcon) {
        // Windows shows messages only for an icon that exists: lend it one for a while.
        if (!trayShown_) AddTrayIcon();
        SetTimer(hwnd_, kTrayTimer, 10'000, nullptr);
    }
    NOTIFYICONDATAW nid{sizeof(nid)};
    nid.hWnd = hwnd_;
    nid.uID = kTrayId;
    nid.uFlags = NIF_INFO;
    nid.dwInfoFlags = NIIF_NONE | NIIF_RESPECT_QUIET_TIME;
    wcsncpy_s(nid.szInfoTitle, title.c_str(), _TRUNCATE);
    wcsncpy_s(nid.szInfo, text.c_str(), _TRUNCATE);
    Shell_NotifyIconW(NIM_MODIFY, &nid);
}

void Server::OpenSettingsApp(const wchar_t* page) {
    fs::path app = installDir_ / L"AYIMESettings.exe";
    std::error_code ec;
    if (!fs::exists(app, ec)) app = installDir_ / L"settings" / L"AYIMESettings.exe";
    const std::wstring arguments = page ? std::wstring(L"/page ") + page : std::wstring();
    if (fs::exists(app, ec))
        ShellExecuteW(nullptr, L"open", app.c_str(), page ? arguments.c_str() : nullptr, nullptr, SW_SHOWNORMAL);
}

}  // namespace ayime
