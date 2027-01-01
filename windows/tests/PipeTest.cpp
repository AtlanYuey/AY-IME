// Talks to a running AYIMEServer.exe the way the text service does and types
// "nihao" + space. CI uses it to check that an installed copy really produces
// Chinese text, not only that it builds.
//
//   AYIMEPipeTest.exe [timeout seconds] [screenshot.bmp]
//   AYIMEPipeTest.exe --type <letters>     only says what they become with a space
//
// Exit code 0 when the commit is 你好. With a file name it also saves
// screenshots of the candidate window while "nihao" is being typed, in the
// light theme and (as <name>-dark.bmp) in the dark theme.
#include <windows.h>

#include <algorithm>
#include <cstdio>
#include <cstring>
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
              const RECT* rect = nullptr, const std::wstring& text = {}) {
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
        std::vector<uint8_t> message(sizeof(req) + text.size() * sizeof(wchar_t));
        std::memcpy(message.data(), &req, sizeof(req));
        if (!text.empty()) std::memcpy(message.data() + sizeof(req), text.data(), text.size() * sizeof(wchar_t));
        if (!TransactNamedPipe(pipe_, message.data(), DWORD(message.size()), buffer.data(), DWORD(buffer.size()), &read, nullptr)) {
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

// Captures the candidate window or the menu (with room for its shadow) into `path`.
void ShotWindow(const std::wstring& path, const wchar_t* name = L"AYIME.Candidates") {
    HWND window = FindWindowW(name, nullptr);
    RECT rect{};
    if (!window || !GetWindowRect(window, &rect)) {
        std::printf("screenshot: no such window\n");
        return;
    }
    std::printf("window: visible %d, %ld,%ld %ldx%ld\n", IsWindowVisible(window) ? 1 : 0, rect.left,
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

// Another time zone, `minutes` west of this one.
static bool MoveClock(long minutes) {
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_ADJUST_PRIVILEGES, &token)) return false;
    TOKEN_PRIVILEGES wanted{1, {{{}, SE_PRIVILEGE_ENABLED}}};
    LookupPrivilegeValueW(nullptr, L"SeTimeZonePrivilege", &wanted.Privileges[0].Luid);
    AdjustTokenPrivileges(token, FALSE, &wanted, 0, nullptr, nullptr);
    CloseHandle(token);
    TIME_ZONE_INFORMATION zone{};
    if (GetTimeZoneInformation(&zone) == TIME_ZONE_ID_INVALID) return false;
    zone.Bias += minutes;
    const bool moved = SetTimeZoneInformation(&zone) != 0;
    std::printf("time zone moved by %ld minutes: %d\n", minutes, moved);
    return moved;
}

static int TypeOnly(const std::wstring& letters) {
    Connection pipe;
    proto::Response r;
    if (!pipe.Open(20 * 1000) || !pipe.Send(proto::Command::Hello, proto::kVersion, 0, r) || !pipe.Send(proto::Command::FocusIn, 0, 0, r)) return 1;
    for (const wchar_t c : letters + L' ')
        if (!pipe.Send(proto::Command::ProcessKey, uint32_t(c), 0, r)) return 1;
    std::printf("typed: %s\n", Utf8(r.commit).c_str());
    return 0;
}

int wmain(int argc, wchar_t** argv) {
    SetConsoleOutputCP(CP_UTF8);
    if (argc > 2 && std::wstring(argv[1]) == L"--type") return TypeOnly(argv[2]);
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    setvbuf(stdout, nullptr, _IONBF, 0);
    const DWORD timeoutMs = (argc > 1 ? _wtoi(argv[1]) : 300) * 1000;
    const ULONGLONG deadline = GetTickCount64() + timeoutMs;
    auto variant = [&](const wchar_t* suffix) {
        std::wstring name = argv[2];
        const size_t dot = name.rfind(L'.');
        return name.insert(dot == std::wstring::npos ? name.size() : dot, suffix);
    };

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
        ShotWindow(argv[2]);

        std::wstring dark = argv[2];
        dark = variant(L"-dark");
        SetDarkTheme(true);
        Sleep(1500);
        ShotWindow(dark);
        // The menu of the input indicator, then the one of the notification icon.
        const RECT at{260, 420, 260, 420};
        if (!pipe.Send(proto::Command::ShowMenu, 0, 0, r, &at)) return 1;
        std::printf("menu %s\n", r.eaten() ? "shown" : "not shown");
        Sleep(700);
        ShotWindow(variant(L"-menu-dark"), L"AYIME.Menu");
        pipe.Send(proto::Command::ShowMenu, 0, 0, r, &at);   // once more closes it
        SetDarkTheme(false);
        Sleep(700);
        pipe.Send(proto::Command::ShowMenu, 0, 0, r, &at);
        Sleep(700);
        ShotWindow(variant(L"-menu"), L"AYIME.Menu");
        pipe.Send(proto::Command::ShowMenu, 0, 0, r, &at);
        Sleep(300);
        SetCursorPos(300, 560);
        if (HWND server = FindWindowW(L"AYIME.Server", nullptr)) PostMessageW(server, WM_APP + 6, 1, WM_CONTEXTMENU);
        Sleep(700);
        SetCursorPos(360, 400);
        Sleep(300);
        ShotWindow(variant(L"-menu-icon"), L"AYIME.Menu");
        pipe.Send(proto::Command::ShowMenu, 0, 0, r, &at);
        Sleep(300);
    }
    if (!pipe.Send(proto::Command::ProcessKey, proto::key::Space, 0, r)) return 1;
    const std::wstring commit = r.commit;
    std::printf("commit: %s\n", Utf8(commit).c_str());
    if (commit != L"你好") {
        std::printf("FAILED: expected 你好\n");
        return 1;
    }

    // The small model has read the text in front: without it all of these begin with 与 or 他.
    const struct { const wchar_t* front; const char* keys; const wchar_t* word; } sensed[] = {
        {L"我们在海边钓了很多", "yu", L"鱼"}, {L"外面下了一整天的", "yu", L"雨"}, {L"那只猫饿了，", "ta", L"它"}};
    int understood = 0;
    for (const auto& one : sensed) {
        const RECT told{1, 0, 0, 0};
        bool first = true;
        for (const char* key = one.keys; *key; ++key, first = false)
            if (!pipe.Send(proto::Command::ProcessKey, uint32_t(*key), 0, r, first ? &told : nullptr, first ? one.front : L"")) return 1;
        if (!pipe.Send(proto::Command::ProcessKey, proto::key::Space, 0, r)) return 1;
        std::printf("%s + %s: %s\n", Utf8(one.front).c_str(), one.keys, Utf8(r.commit).c_str());
        understood += r.commit == one.word;
    }
    std::printf(understood == 3 ? "ok     the text in front is understood\n" : "FAILED: the text in front is not understood\n");
    std::printf("OK: typed 你好\n");

    // Capitals. Windows reports Caps Lock as it is after the key.
    namespace k = proto::key;
    int failed = 0;
    auto check = [&](const char* name, bool ok) {
        failed += !ok;
        std::printf("%s %s (eaten %d, English %d, composing %d, commit \"%s\")\n", ok ? "ok    " : "FAILED", name, r.eaten(),
                    r.asciiMode(), r.composing(), Utf8(r.commit).c_str());
    };
    auto press = [&](uint32_t key, uint32_t mask = 0) { return pipe.Send(proto::Command::ProcessKey, key, mask, r); };
    auto type = [&](const char* keys) {
        for (; *keys; ++keys) press(uint32_t(*keys));
    };
    auto lock = [&](bool on) {
        press(k::Caps_Lock, on ? k::LockMask : 0);
        press(k::Caps_Lock, (on ? k::LockMask : 0) | k::ReleaseMask);
    };
    auto typed = [&] { return !r.eaten() && !r.composing() && r.commit.empty(); };   // the application types it
    lock(true);
    press('A', k::LockMask);
    check("a capital is typed as it is", typed());
    press('B', k::LockMask);
    check("and the next one", typed());
    lock(false);
    check("still in Chinese after the capitals", !r.asciiMode());
    type("nihao");
    check("pinyin again", r.composing());
    press(k::Space);
    check("你好 again", r.commit == L"你好");
    type("wo");
    lock(true);
    check("Caps Lock leaves the pinyin alone", r.composing());
    press('A', k::LockMask);
    check("the word, then the capital", r.eaten() && r.commit == L"我A" && !r.composing());
    lock(false);
    press('C', k::ShiftMask);
    check("Shift + letter", typed());
    type("nihao");
    press('D', k::ShiftMask);
    check("Shift + letter after pinyin", r.eaten() && r.commit == L"你好D" && !r.composing());
    press('n');
    check("and pinyin goes on", r.composing() && !r.asciiMode());
    press(k::Escape);

    // v and a calculation, u and the parts of a character.
    type("v123*456");
    check("a calculation", r.eaten() && r.composing());
    if (argc > 2) {
        Sleep(700);
        ShotWindow(variant(L"-v"));
    }
    press(k::Space);
    check("its result", r.commit == L"56088");
    type("v123b");
    check("a letter chooses", r.commit == L"壹佰贰拾叁" && !r.composing());
    type("v2^10");
    press(k::Return);
    check("Enter as well", r.commit == L"1024");
    type("umumu");
    if (argc > 2) {
        Sleep(700);
        ShotWindow(variant(L"-u"));
    }
    press(k::Space);
    check("two trees", r.commit == L"林");
    // i and what one wants to know.
    SYSTEMTIME now;
    GetLocalTime(&now);
    type("i");
    if (argc > 2) {
        Sleep(700);
        ShotWindow(variant(L"-i"));
    }
    type("rq");
    press(k::Space);
    check("the date", r.commit == std::to_wstring(now.wYear) + L"年" + std::to_wstring(now.wMonth) + L"月" + std::to_wstring(now.wDay) + L"日");
    type("isj");
    press(k::Space);
    check("the time", r.commit.size() == 5 && r.commit[2] == L':' && r.commit.substr(0, 2) == std::to_wstring(100 + now.wHour).substr(1));
    if (MoveClock(-300)) {
        GetLocalTime(&now);
        type("isj");
        press(k::Space);
        check("the time after a journey", r.commit.substr(0, 2) == std::to_wstring(100 + now.wHour).substr(1));
        MoveClock(300);
    }
    type("i");
    press(k::Space);
    check("i alone stays a letter", r.commit.find(L"i") != std::wstring::npos && r.commit.size() <= 2);
    type("nijao");
    check("a key beside the right one", r.composing());
    press(k::Space);
    check("你好 all the same", r.commit == L"你好");
    type("jintiantisnqi");
    press(k::Space);
    check("in a longer one", r.commit == L"今天天气");
    // What was chosen for "li" says nothing about "l"; games are in the dictionary, first and learned.
    type("li");
    press(k::Space);
    check("a character", r.commit == L"里");
    auto behind = [&](const wchar_t* front, char key) {
        const RECT told{1, 0, 0, 0};
        pipe.Send(proto::Command::ProcessKey, uint32_t(key), 0, r, &told, front);
        press(k::Space);
    };
    behind(L"我已经告诉他", 'l');
    check("了 for l, all the same", r.commit == L"了");
    behind(L"这件事情我", 'b');
    check("不 for b", r.commit == L"不");
    type("shengyiwu");
    press(k::Space);
    check("a word of a game", r.commit == L"圣遗物");
    type("naxida");
    press(k::Space);
    check("a name of the same game", r.commit == L"纳西妲");
    type("cangjian");
    press(k::Space);
    check("a word of another game", r.commit == L"藏剑");
    type("video");
    press(k::Space);
    check("v also begins English words", r.commit.find(L"video") != std::wstring::npos);

    // Spanish, chosen in the menu (kMenuSpanish).
    const HWND server = FindWindowW(L"AYIME.Server", nullptr);
    SendMessageTimeoutW(server, WM_COMMAND, 11, 0, SMTO_NORMAL, 5000, nullptr);
    pipe.Send(proto::Command::Fetch, 0, 0, r);
    check("Spanish", r.spanish() && r.asciiMode() && !r.composing());
    type("tambien");
    check("a Spanish word", r.eaten() && r.composing() && r.preedit == L"tambien");
    if (argc > 2) {
        Sleep(700);
        ShotWindow(variant(L"-spanish"));
    }
    press(k::Space);
    check("with its accent", r.eaten() && r.commit == L"tambi\x00E9n " && !r.composing());
    press(k::Space);
    check("a space is the application's", typed() || (!r.eaten() && r.spanish()));
    press('?');
    check("a question mark", r.commit == L"?" && (r.flags & proto::kSymbol));
    type("espana");
    press(k::Return);
    check("Enter leaves it as typed", r.eaten() && r.commit == L"espana");
    press(k::Space);
    type("buenos");
    press('2');
    check("two words at once", r.commit == L"buenos d\x00ED" L"as");
    type("a");
    check("then a space by itself", r.commit == L" " && r.preedit == L"a");
    press(k::Shift_L);
    press(k::Shift_L, k::ShiftMask | k::ReleaseMask);
    check("Shift goes back to Chinese", r.commit == L"a" && !r.spanish() && !r.asciiMode() && !r.composing());
    type("nihao");
    press(k::Space);
    check("你好 after Spanish", r.commit == L"你好");
    pipe.Send(proto::Command::EndSession, 0, 0, r);
    return failed ? 1 : 0;
}
