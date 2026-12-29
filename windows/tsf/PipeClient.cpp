#include "PipeClient.h"

#include <algorithm>
#include <atomic>
#include <cstring>
#include <vector>

#include "../common/Pipe.h"
#include "Globals.h"

namespace ayime::tsf {
namespace {
// The engine takes new words and settings in between two keys and is opened anew for that, which takes
// up to two seconds on slow computers. A key pressed then would come out as a letter.
constexpr DWORD kCallTimeoutMs = 2500;
constexpr DWORD kStuckTimeoutMs = 800;    // it did not answer the last time either
constexpr ULONGLONG kRetryAfterMs = 1000;   // don't hammer a missing server on every key
constexpr ULONGLONG kLaunchEveryMs = 10000;
std::atomic<ULONGLONG> g_lastLaunch{0};

bool TokenFlag(TOKEN_INFORMATION_CLASS cls) {
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return false;
    DWORD value = 0, size = 0;
    const bool ok = GetTokenInformation(token, cls, &value, sizeof(value), &size);
    CloseHandle(token);
    return ok && value != 0;
}

// The server is started at sign-in. As a fallback the text service starts it,
// but never from sandboxed, elevated or service processes.
bool MayLaunchServer() {
    if (TokenFlag(TokenIsAppContainer) || TokenFlag(TokenElevation)) return false;
    DWORD session = 0;
    if (!ProcessIdToSessionId(GetCurrentProcessId(), &session) || session == 0) return false;
    const std::wstring sid = CurrentUserSid();
    return !sid.empty() && sid != L"S-1-5-18" && sid != L"S-1-5-19" && sid != L"S-1-5-20";
}
// The installer records where AYIMEServer.exe lives; the text service itself
// sits in a per-version folder below it (tsf\<version>\).
std::wstring InstallDirectory() {
    wchar_t buf[MAX_PATH * 2];
    DWORD size = sizeof(buf);
    if (RegGetValueW(HKEY_LOCAL_MACHINE, L"Software\\AY-IME", L"InstallDir", RRF_RT_REG_SZ | RRF_SUBKEY_WOW6464KEY,
                     nullptr, buf, &size) == ERROR_SUCCESS)
        return buf;
    std::wstring dir = ModuleDirectory();
    for (int up = 0; up < 2; ++up) {
        if (GetFileAttributesW((dir + L"\\AYIMEServer.exe").c_str()) != INVALID_FILE_ATTRIBUTES) break;
        const size_t slash = dir.find_last_of(L'\\');
        if (slash == std::wstring::npos) break;
        dir.resize(slash);
    }
    return dir;
}
}  // namespace

void PipeClient::Close() {
    if (pipe_ != INVALID_HANDLE_VALUE) CloseHandle(pipe_);
    pipe_ = INVALID_HANDLE_VALUE;
    if (event_) CloseHandle(event_);
    event_ = nullptr;
}

void PipeClient::LaunchServer() {
    const ULONGLONG now = GetTickCount64();
    ULONGLONG prev = g_lastLaunch.load();
    if (prev && now - prev < kLaunchEveryMs) return;
    if (!g_lastLaunch.compare_exchange_strong(prev, now)) return;
    if (!MayLaunchServer()) return;

    const std::wstring dir = InstallDirectory();
    const std::wstring exe = dir + L"\\AYIMEServer.exe";
    if (GetFileAttributesW(exe.c_str()) == INVALID_FILE_ATTRIBUTES) return;
    std::wstring cmd = L"\"" + exe + L"\"";
    STARTUPINFOW si{sizeof(si)};
    PROCESS_INFORMATION pi{};
    // Break away from the application's job so closing the app doesn't kill the server.
    BOOL ok = CreateProcessW(exe.c_str(), cmd.data(), nullptr, nullptr, FALSE,
                             CREATE_BREAKAWAY_FROM_JOB | DETACHED_PROCESS, nullptr, dir.c_str(), &si, &pi);
    if (!ok) {
        cmd = L"\"" + exe + L"\"";
        ok = CreateProcessW(exe.c_str(), cmd.data(), nullptr, nullptr, FALSE, DETACHED_PROCESS, nullptr,
                            dir.c_str(), &si, &pi);
    }
    if (ok) {
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
    }
}

bool PipeClient::Connect() {
    if (pipe_ != INVALID_HANDLE_VALUE) return true;
    const ULONGLONG now = GetTickCount64();
    if (lastFailure_ && now - lastFailure_ < kRetryAfterMs) return false;
    if (name_.empty()) name_ = PipeName();

    // Request individual client rights without FILE_CREATE_PIPE_INSTANCE so AppContainer / LPAC
    // clients connect cleanly under the server's least-privilege pipe DACL.
    constexpr DWORD kAccess =
        FILE_READ_DATA | FILE_WRITE_DATA | FILE_READ_ATTRIBUTES | FILE_WRITE_ATTRIBUTES | SYNCHRONIZE;
    for (int attempt = 0; attempt < 2; ++attempt) {
        pipe_ = CreateFileW(name_.c_str(), kAccess, 0, nullptr, OPEN_EXISTING,
                            FILE_FLAG_OVERLAPPED | SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION, nullptr);
        if (pipe_ != INVALID_HANDLE_VALUE) break;
        const DWORD err = GetLastError();
        if (err == ERROR_PIPE_BUSY && WaitNamedPipeW(name_.c_str(), 50)) continue;
        if (err == ERROR_FILE_NOT_FOUND) LaunchServer();
        lastFailure_ = now;
        return false;
    }
    if (pipe_ == INVALID_HANDLE_VALUE) {
        lastFailure_ = now;
        return false;
    }
    DWORD mode = PIPE_READMODE_MESSAGE;
    if (!SetNamedPipeHandleState(pipe_, &mode, nullptr, nullptr)) {
        Close();
        lastFailure_ = now;
        return false;
    }
    event_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!event_) {
        Close();
        lastFailure_ = now;
        return false;
    }
    lastFailure_ = 0;
    ++generation_;
    return true;
}

bool PipeClient::Call(proto::Command command, proto::Response& resp, uint32_t arg0, uint32_t arg1, const RECT* rect,
                      const std::wstring& text) {
    resp = proto::Response();
    proto::Request req;
    req.command = command;
    req.arg0 = arg0;
    req.arg1 = arg1;
    if (rect) {
        req.rect[0] = rect->left;
        req.rect[1] = rect->top;
        req.rect[2] = rect->right;
        req.rect[3] = rect->bottom;
    }

    const size_t extra = std::min<size_t>(text.size(), 1024) * sizeof(wchar_t);
    std::vector<uint8_t> message(sizeof(req) + extra);
    std::memcpy(message.data(), &req, sizeof(req));
    if (extra) std::memcpy(message.data() + sizeof(req), text.data(), extra);

    for (int attempt = 0; attempt < 2; ++attempt) {
        if (!Connect()) return false;
        OVERLAPPED ov{};
        ov.hEvent = event_;
        ResetEvent(event_);
        DWORD read = 0;
        BOOL ok = TransactNamedPipe(pipe_, message.data(), DWORD(message.size()), buffer_, sizeof(buffer_), &read, &ov);
        if (!ok && GetLastError() == ERROR_IO_PENDING) {
            const DWORD patience = timedOut_ ? kStuckTimeoutMs : kCallTimeoutMs;
            if (WaitForSingleObject(event_, patience) != WAIT_OBJECT_0) {
                timedOut_ = true;
                CancelIoEx(pipe_, &ov);
                GetOverlappedResult(pipe_, &ov, &read, TRUE);
                Close();
                lastFailure_ = GetTickCount64();
                return false;   // server is stuck: don't retry, don't block the app
            }
            ok = GetOverlappedResult(pipe_, &ov, &read, FALSE);
        }
        if (ok) {
            timedOut_ = false;
            if (proto::Decode(buffer_, read, resp)) return true;
            // Malformed payload is not a transport disconnect: don't replay the keystroke.
            Close();
            resp = proto::Response();
            return false;
        }
        Close();   // broken pipe (server restarted): reconnect once
    }
    resp = proto::Response();
    return false;
}

}  // namespace ayime::tsf
