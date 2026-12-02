// Talks to a running AYIMEServer.exe the way the text service does and types
// "nihao" + space. CI uses it to check that an installed copy really produces
// Chinese text, not only that it builds.
//
//   AYIMEPipeTest.exe [timeout seconds] [screenshot.bmp]
//
// Exit code 0 when the commit is 你好. With a file name it also saves
// screenshots of the candidate window while "nihao" is being typed, in the
// light theme and (as <name>-dark.bmp) in the dark theme.
#include <windows.h>

#include <algorithm>
#include <cstdio>
#include <string>
#include <vector>

#include "../common/Pipe.h"
#include "../common/Protocol.h"

namespace {

using namespace ayime;

std::string Utf8(const std::wstring& text) {
    if (text.empty()) return {};
    int size = WideCharToMultiByte(CP_UTF8, 0, text.data(), int(text.size()), nullptr, 0, nullptr, nullptr);
    std::string out(size, '\0');
    WideCharToMultiByte(CP_UTF8, 0, text.data(), int(text.size()), out.data(), size, nullptr, nullptr);
    return out;
}

class Connection {
public:
    ~Connection() {
        if (pipe_ != INVALID_HANDLE_VALUE) CloseHandle(pipe_);
    }

    bool Open(DWORD timeoutMs) {
        const std::wstring name = PipeName();
        const ULONGLONG deadline = GetTickCount64() + timeoutMs;
        while (GetTickCount64() < deadline) {
            pipe_ = CreateFileW(name.c_str(), GENERIC_READ | GENERIC_WRITE, 0, nullptr, OPEN_EXISTING, 0, nullptr);
            if (pipe_ != INVALID_HANDLE_VALUE) {
                DWORD mode = PIPE_READMODE_MESSAGE;
                SetNamedPipeHandleState(pipe_, &mode, nullptr, nullptr);
                return true;
            }
            if (GetLastError() == ERROR_PIPE_BUSY) WaitNamedPipeW(name.c_str(), 1000);
            else Sleep(500);
        }
        std::printf("FAILED: pipe %s did not open (error %lu)\n", Utf8(name).c_str(), GetLastError());
        return false;
    }

    bool Send(proto::Command command, uint32_t arg0, uint32_t arg1, proto::Response& response,
              const RECT* rect = nullptr) {
        proto::Request req;
        req.command = command;
        req.session = session_;
        req.arg0 = arg0;
        req.arg1 = arg1;
        if (rect) {
            req.rect[0] = rect->left;
            req.rect[1] = rect->top;
            req.rect[2] = rect->right;
            req.rect[3] = rect->bottom;
        }
        std::vector<uint8_t> buffer(proto::kMaxMessage);
        DWORD read = 0;
        if (!TransactNamedPipe(pipe_, &req, sizeof(req), buffer.data(), DWORD(buffer.size()), &read, nullptr)) {
            std::printf("FAILED: pipe transaction (error %lu)\n", GetLastError());
            return false;
        }
        if (!proto::Decode(buffer.data(), read, response)) {
            std::printf("FAILED: malformed response (%lu bytes)\n", read);
            return false;
        }
        if (response.session) session_ = response.session;
        return true;
    }

private:
    HANDLE pipe_ = INVALID_HANDLE_VALUE;
    uint64_t session_ = 0;
};

// Saves a part of the screen as a 32-bit BMP. Best effort: CI desktops may be locked.
bool SaveScreen(const RECT& area, const wchar_t* path) {
    const int width = area.right - area.left, height = area.bottom - area.top;
    HDC screen = GetDC(nullptr);
    if (!screen) return false;
    HDC memory = CreateCompatibleDC(screen);
    HBITMAP bitmap = CreateCompatibleBitmap(screen, width, height);
    HGDIOBJ old = SelectObject(memory, bitmap);
    bool ok = BitBlt(memory, 0, 0, width, height, screen, area.left, area.top, SRCCOPY | CAPTUREBLT) != FALSE;
    SelectObject(memory, old);

    BITMAPINFOHEADER info{};
    info.biSize = sizeof(info);
    info.biWidth = width;
    info.biHeight = -height;   // top-down
    info.biPlanes = 1;
    info.biBitCount = 32;
    info.biCompression = BI_RGB;
    std::vector<uint8_t> pixels(size_t(width) * height * 4);
    if (ok) ok = GetDIBits(memory, bitmap, 0, height, pixels.data(), reinterpret_cast<BITMAPINFO*>(&info), DIB_RGB_COLORS) == height;
    DeleteObject(bitmap);
    DeleteDC(memory);
    ReleaseDC(nullptr, screen);
    if (!ok) return false;

    BITMAPFILEHEADER file{};
    file.bfType = 0x4D42;
    file.bfOffBits = sizeof(file) + sizeof(info);
    file.bfSize = DWORD(file.bfOffBits + pixels.size());
    FILE* out = nullptr;
    if (_wfopen_s(&out, path, L"wb") != 0 || !out) return false;
    fwrite(&file, sizeof(file), 1, out);
    fwrite(&info, sizeof(info), 1, out);
    fwrite(pixels.data(), 1, pixels.size(), out);
    fclose(out);
    return true;
}

// Captures the candidate window (with room for its shadow) into `path`.
void ShotCandidates(const std::wstring& path) {
    HWND window = FindWindowW(L"AYIME.Candidates", nullptr);
    RECT rect{};
    if (!window || !GetWindowRect(window, &rect)) {
        std::printf("screenshot: no candidate window\n");
        return;
    }
    std::printf("candidate window: visible %d, %ld,%ld %ldx%ld\n", IsWindowVisible(window) ? 1 : 0, rect.left,
                rect.top, rect.right - rect.left, rect.bottom - rect.top);
    const RECT area{std::max(0L, rect.left - 40), std::max(0L, rect.top - 40), rect.right + 40, rect.bottom + 40};
    std::printf(SaveScreen(area, path.c_str()) ? "screenshot saved\n" : "screenshot failed\n");
}

// Switches the apps / system theme the way Settings does.
void SetDarkTheme(bool dark) {
    HKEY key = nullptr;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize", 0,
                      KEY_SET_VALUE, &key) != ERROR_SUCCESS)
        return;
    const DWORD light = dark ? 0 : 1;
    RegSetValueExW(key, L"AppsUseLightTheme", 0, REG_DWORD, reinterpret_cast<const BYTE*>(&light), sizeof(light));
    RegSetValueExW(key, L"SystemUsesLightTheme", 0, REG_DWORD, reinterpret_cast<const BYTE*>(&light), sizeof(light));
    RegCloseKey(key);
    DWORD_PTR result = 0;
    SendMessageTimeoutW(HWND_BROADCAST, WM_SETTINGCHANGE, 0, reinterpret_cast<LPARAM>(L"ImmersiveColorSet"),
                        SMTO_ABORTIFHUNG, 3000, &result);
}

}  // namespace

int wmain(int argc, wchar_t** argv) {
    SetConsoleOutputCP(CP_UTF8);
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    setvbuf(stdout, nullptr, _IONBF, 0);
    const DWORD timeoutMs = (argc > 1 ? _wtoi(argv[1]) : 300) * 1000;
    const ULONGLONG deadline = GetTickCount64() + timeoutMs;

    // The pipe opens as soon as the server is up (before the schema is deployed).
    Connection pipe;
    if (!pipe.Open(std::min<DWORD>(timeoutMs, 60 * 1000))) return 1;
    proto::Response r;
    if (!pipe.Send(proto::Command::Hello, proto::kVersion, 0, r)) return 1;
    std::printf("connected, flags 0x%08x\n", r.flags);
    if (!pipe.Send(proto::Command::FocusIn, 0, 0, r)) return 1;

    // The first start deploys the schema; until then keys are not eaten.
    for (;;) {
        if (!pipe.Send(proto::Command::ProcessKey, 'n', 0, r)) return 1;
        if (r.eaten()) break;
        if (GetTickCount64() > deadline) {
            std::printf("FAILED: engine never became ready (flags 0x%08x)\n", r.flags);
            return 1;
        }
        std::printf("waiting for the engine (flags 0x%08x)\n", r.flags);
        Sleep(3000);
    }

    for (char c : std::string("ihao")) {
        if (!pipe.Send(proto::Command::ProcessKey, uint32_t(c), 0, r)) return 1;
    }
    std::printf("preedit: %s\n", Utf8(r.preedit).c_str());

    if (argc > 2) {
        // Put the candidate window somewhere known, let it animate in, then capture it.
        const RECT caret{240, 200, 242, 222};
        if (!pipe.Send(proto::Command::SetCaretRect, 0, 0, r, &caret)) return 1;
        Sleep(1500);
        ShotCandidates(argv[2]);

        std::wstring dark = argv[2];
        const size_t dot = dark.rfind(L'.');
        dark.insert(dot == std::wstring::npos ? dark.size() : dot, L"-dark");
        SetDarkTheme(true);
        Sleep(1500);
        ShotCandidates(dark);
        SetDarkTheme(false);
        Sleep(500);
    }
    if (!pipe.Send(proto::Command::ProcessKey, proto::key::Space, 0, r)) return 1;
    const std::wstring commit = r.commit;
    std::printf("commit: %s\n", Utf8(commit).c_str());
    pipe.Send(proto::Command::EndSession, 0, 0, r);

    if (commit != L"你好") {
        std::printf("FAILED: expected 你好\n");
        return 1;
    }
    std::printf("OK: typed 你好\n");
    return 0;
}
