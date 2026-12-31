// Types into Notepad through the real keyboard path (SendInput -> TSF -> AY-IME)
// and saves a screenshot after every step, so CI shows what a user would see:
// inline composition, candidate window position, what gets committed.
//
//   AYIMETypeTest.exe <output folder> [<install folder>]
//
// Prints the final document text. Exit code 0 when every phrase came out as expected
// (each key reached the engine exactly once). With the install folder it goes on in Edge
// (a Chromium application, like most of today's editors and chats) and opens the settings.
#include <winsock2.h>
#include <windows.h>
#include <msctf.h>
#include <tlhelp32.h>
#include <shellapi.h>
#include <dbghelp.h>

#include <atomic>
#include <cstdint>
#include <cstdio>
#include <initializer_list>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "../common/Pipe.h"

#ifndef TF_IPPMF_FORSESSION
#define TF_IPPMF_FORSESSION 0x20000000
#endif
#ifndef TF_IPPMF_DONTCARECURRENTINPUTLANGUAGE
#define TF_IPPMF_DONTCARECURRENTINPUTLANGUAGE 0x00000004
#endif

namespace {

// Must match tsf/Globals.h.
constexpr CLSID kClsid = {0xEF5FF7C8, 0x38F6, 0x4EAC, {0x8E, 0x1D, 0x22, 0x31, 0x32, 0x24, 0x5F, 0xEA}};
constexpr GUID kProfile = {0x613ACB2B, 0x0E8D, 0x4C55, {0xB2, 0x76, 0x7E, 0x02, 0xEB, 0xD1, 0x5E, 0xBE}};
constexpr LANGID kLangId = MAKELANGID(LANG_CHINESE, SUBLANG_CHINESE_SIMPLIFIED);

std::wstring g_out;
int g_shot = 0;

std::string Utf8(const std::wstring& text) {
    if (text.empty()) return {};
    int size = WideCharToMultiByte(CP_UTF8, 0, text.data(), int(text.size()), nullptr, 0, nullptr, nullptr);
    std::string out(size, '\0');
    WideCharToMultiByte(CP_UTF8, 0, text.data(), int(text.size()), out.data(), size, nullptr, nullptr);
    return out;
}

void Shot(const wchar_t* name) {
    Sleep(700);   // let the candidate window animate
    const int x = GetSystemMetrics(SM_XVIRTUALSCREEN), y = GetSystemMetrics(SM_YVIRTUALSCREEN);
    const int w = GetSystemMetrics(SM_CXVIRTUALSCREEN), h = GetSystemMetrics(SM_CYVIRTUALSCREEN);
    HDC screen = GetDC(nullptr);
    HDC mem = CreateCompatibleDC(screen);
    HBITMAP bmp = CreateCompatibleBitmap(screen, w, h);
    HGDIOBJ old = SelectObject(mem, bmp);
    BitBlt(mem, 0, 0, w, h, screen, x, y, SRCCOPY | CAPTUREBLT);
    SelectObject(mem, old);
    BITMAPINFOHEADER info{};
    info.biSize = sizeof(info);
    info.biWidth = w;
    info.biHeight = -h;
    info.biPlanes = 1;
    info.biBitCount = 32;
    info.biCompression = BI_RGB;
    std::vector<uint8_t> pixels(size_t(w) * h * 4);
    GetDIBits(mem, bmp, 0, h, pixels.data(), reinterpret_cast<BITMAPINFO*>(&info), DIB_RGB_COLORS);
    DeleteObject(bmp);
    DeleteDC(mem);
    ReleaseDC(nullptr, screen);

    wchar_t file[MAX_PATH];
    swprintf_s(file, L"%s\\%02d-%s.bmp", g_out.c_str(), ++g_shot, name);
    BITMAPFILEHEADER header{};
    header.bfType = 0x4D42;
    header.bfOffBits = sizeof(header) + sizeof(info);
    header.bfSize = DWORD(header.bfOffBits + pixels.size());
    FILE* f = nullptr;
    if (_wfopen_s(&f, file, L"wb") == 0 && f) {
        fwrite(&header, sizeof(header), 1, f);
        fwrite(&info, sizeof(info), 1, f);
        fwrite(pixels.data(), 1, pixels.size(), f);
        fclose(f);
    }
    HWND cand = FindWindowW(L"AYIME.Candidates", nullptr);
    RECT r{};
    if (cand) GetWindowRect(cand, &r);
    std::printf("shot %02d %s: candidate window %s %ld,%ld %ldx%ld\n", g_shot, Utf8(name).c_str(),
                cand && IsWindowVisible(cand) ? "visible" : "hidden", r.left, r.top, r.right - r.left,
                r.bottom - r.top);
}

void Key(WORD vk, bool down) {
    INPUT in{};
    in.type = INPUT_KEYBOARD;
    in.ki.wVk = vk;
    in.ki.wScan = WORD(MapVirtualKeyW(vk, MAPVK_VK_TO_VSC));
    in.ki.dwFlags = down ? 0 : KEYEVENTF_KEYUP;
    SendInput(1, &in, sizeof(in));
    Sleep(40);
}

// All at once, as if the program were too busy to take the first key before the last one is typed.
void Burst(std::initializer_list<std::pair<WORD, bool>> keys) {
    std::vector<INPUT> in;
    for (const auto& [vk, down] : keys) {
        INPUT i{};
        i.type = INPUT_KEYBOARD;
        i.ki.wVk = vk;
        i.ki.wScan = WORD(MapVirtualKeyW(vk, MAPVK_VK_TO_VSC));
        i.ki.dwFlags = down ? 0 : KEYEVENTF_KEYUP;
        in.push_back(i);
    }
    SendInput(UINT(in.size()), in.data(), sizeof(INPUT));
    Sleep(200);
}

void Tap(WORD vk) {
    Key(vk, true);
    Key(vk, false);
}

void Type(const char* letters) {
    for (const char* p = letters; *p; ++p) {
        const SHORT scan = VkKeyScanW(wchar_t(*p));
        Tap(LOBYTE(scan));
    }
}

void Chord(WORD modifier, WORD vk) {
    Key(modifier, true);
    Tap(vk);
    Key(modifier, false);
}

std::wstring ClipboardText() {
    std::wstring text;
    for (int i = 0; i < 10 && !OpenClipboard(nullptr); ++i) Sleep(100);
    if (HANDLE h = GetClipboardData(CF_UNICODETEXT)) {
        if (auto p = static_cast<const wchar_t*>(GlobalLock(h))) {
            text = p;
            GlobalUnlock(h);
        }
    }
    CloseClipboard();
    return text;
}

void CopyText(const std::wstring& text) {
    for (int i = 0; i < 10 && !OpenClipboard(nullptr); ++i) Sleep(100);
    EmptyClipboard();
    if (HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, (text.size() + 1) * sizeof(wchar_t))) {
        if (void* p = GlobalLock(memory)) {
            memcpy(p, text.c_str(), (text.size() + 1) * sizeof(wchar_t));
            GlobalUnlock(memory);
            SetClipboardData(CF_UNICODETEXT, memory);
        }
    }
    CloseClipboard();
}

HWND FindNotepad() {
    for (int i = 0; i < 100; ++i) {
        if (HWND w = FindWindowW(L"Notepad", nullptr)) return w;
        Sleep(200);
    }
    return nullptr;
}

std::wstring ProcessName(DWORD pid) {
    std::wstring name = L"?";
    if (HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid)) {
        wchar_t path[MAX_PATH]{};
        DWORD size = MAX_PATH;
        if (QueryFullProcessImageNameW(process, 0, path, &size)) name = path;
        CloseHandle(process);
    }
    return name.substr(name.rfind(L'\\') + 1);
}

// The stacks of a program, for the logs.
void Dump(DWORD pid, const wchar_t* name) {
    HANDLE process = OpenProcess(PROCESS_QUERY_INFORMATION | PROCESS_VM_READ | PROCESS_DUP_HANDLE, FALSE, pid);
    HANDLE file = CreateFileW((g_out + L"\\" + name + L".dmp").c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, 0, nullptr);
    if (process && file != INVALID_HANDLE_VALUE)
        std::printf("dump of %lu: %d\n", pid, MiniDumpWriteDump(process, pid, file, MiniDumpWithThreadInfo, nullptr, nullptr, nullptr));
    if (file != INVALID_HANDLE_VALUE) CloseHandle(file);
    if (process) CloseHandle(process);
}

void PrintWindow(const char* what, HWND w) {
    wchar_t cls[128]{};
    DWORD pid = 0;
    const DWORD thread = w ? GetWindowThreadProcessId(w, &pid) : 0;
    if (w) GetClassNameW(w, cls, 128);
    std::printf("  %s: %p %ls, %ls %lu thread %lu\n", what, static_cast<void*>(w), cls, w ? ProcessName(pid).c_str() : L"-", pid, thread);
}

// Who has the keyboard, and every window that does not answer.
void PrintWindows() {
    PrintWindow("foreground", GetForegroundWindow());
    GUITHREADINFO gui{sizeof(gui)};
    if (GetGUIThreadInfo(0, &gui)) PrintWindow("focus", gui.hwndFocus);
    auto check = [](HWND w) {
        DWORD_PTR result = 0;
        if (!SendMessageTimeoutW(w, WM_NULL, 0, 0, SMTO_NORMAL, 400, &result)) PrintWindow("does not answer", w);
    };
    EnumWindows([](HWND w, LPARAM f) { (*reinterpret_cast<decltype(check)*>(f))(w); return TRUE; }, LPARAM(&check));
    for (HWND w = nullptr; (w = FindWindowExW(HWND_MESSAGE, w, nullptr, nullptr)) != nullptr;) check(w);
}

// A program that no longer answers would block this one for good: says so, and keeps its stacks.
bool Answers(HWND w) {
    DWORD_PTR result = 0;
    if (SendMessageTimeoutW(w, WM_NULL, 0, 0, SMTO_NORMAL, 20000, &result)) return true;
    DWORD pid = 0;
    GetWindowThreadProcessId(w, &pid);
    std::printf("FAILED: %ls (process %lu) does not answer\n", ProcessName(pid).c_str(), pid);
    PrintWindows();
    Dump(pid, L"not-answering");
    if (HWND server = FindWindowW(L"AYIME.Server", nullptr)) {
        GetWindowThreadProcessId(server, &pid);
        Dump(pid, L"server");
    }
    return false;
}

// The program is busy: waits for it, says for how long, and keeps its stacks from the middle of that.
void WaitFor(HWND w, const wchar_t* dump) {
    DWORD_PTR result = 0;
    const ULONGLONG began = GetTickCount64();
    if (SendMessageTimeoutW(w, WM_NULL, 0, 0, SMTO_NORMAL, 1000, &result)) return;
    DWORD pid = 0;
    GetWindowThreadProcessId(w, &pid);
    PrintWindow(IsWindow(w) ? "busy" : "gone", w);
    Dump(pid, dump);
    Answers(w);
    std::printf("  answered after %llu ms\n", GetTickCount64() - began);
}

bool Foreground(HWND w) {
    if (!Answers(w)) ExitProcess(3);
    ShowWindowAsync(w, SW_SHOWNORMAL);
    SetWindowPos(w, HWND_TOP, 120, 80, 900, 560, SWP_ASYNCWINDOWPOS);
    for (int i = 0; i < 20 && GetForegroundWindow() != w; ++i) {
        // The foreground lock lets the thread that owns the foreground, or one that just
        // sent input, hand it over: join that thread's input queue and tap Alt.
        HWND current = GetForegroundWindow();
        const DWORD them = current ? GetWindowThreadProcessId(current, nullptr) : 0;
        const DWORD us = GetCurrentThreadId();
        if (them && them != us) AttachThreadInput(us, them, TRUE);
        Key(VK_MENU, true);
        Key(VK_MENU, false);
        BringWindowToTop(w);
        SetForegroundWindow(w);
        SetFocus(w);
        if (them && them != us) AttachThreadInput(us, them, FALSE);
        Sleep(300);
    }
    Sleep(500);
    return GetForegroundWindow() == w;
}

void ActivateProfile() {
    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    ITfInputProcessorProfiles* profiles = nullptr;
    if (SUCCEEDED(CoCreateInstance(CLSID_TF_InputProcessorProfiles, nullptr, CLSCTX_INPROC_SERVER,
                                   IID_ITfInputProcessorProfiles, reinterpret_cast<void**>(&profiles)))) {
        std::printf("enable profile: 0x%08lx\n",
                    profiles->EnableLanguageProfile(kClsid, kLangId, kProfile, TRUE));
        ITfInputProcessorProfileMgr* mgr = nullptr;
        if (SUCCEEDED(profiles->QueryInterface(IID_ITfInputProcessorProfileMgr, reinterpret_cast<void**>(&mgr)))) {
            std::printf("activate for session: 0x%08lx\n",
                        mgr->ActivateProfile(TF_PROFILETYPE_INPUTPROCESSOR, kLangId, kClsid, kProfile, nullptr,
                                             TF_IPPMF_FORSESSION | TF_IPPMF_DONTCARECURRENTINPUTLANGUAGE));
            mgr->Release();
        }
        profiles->Release();
    }
}

void Mouse(DWORD flags) {
    INPUT in{};
    in.type = INPUT_MOUSE;
    in.mi.dwFlags = flags;
    SendInput(1, &in, sizeof(in));
    Sleep(60);
}

void Click(int x, int y) {
    SetCursorPos(x, y);
    Sleep(120);
    Mouse(MOUSEEVENTF_LEFTDOWN);
    Mouse(MOUSEEVENTF_LEFTUP);
    Sleep(500);
}

// A window of our own to switch to; coloured, so that glass in front of it is visible.
LRESULT CALLBACK StageProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg != WM_PAINT) return DefWindowProcW(hwnd, msg, wp, lp);
    PAINTSTRUCT ps;
    HDC dc = BeginPaint(hwnd, &ps);
    RECT rc;
    GetClientRect(hwnd, &rc);
    const COLORREF colors[] = {RGB(10, 100, 220), RGB(48, 176, 199), RGB(255, 149, 0), RGB(240, 244, 250), RGB(20, 24, 32)};
    for (int i = 0; i * 120 < rc.right; ++i) {
        RECT stripe{i * 120, 0, i * 120 + 120, rc.bottom};
        HBRUSH brush = CreateSolidBrush(colors[i % 5]);
        FillRect(dc, &stripe, brush);
        DeleteObject(brush);
    }
    EndPaint(hwnd, &ps);
    return 0;
}

HWND CreateStage() {
    WNDCLASSW wc{};
    wc.lpfnWndProc = StageProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = L"AYIME.TestStage";
    RegisterClassW(&wc);
    return CreateWindowExW(WS_EX_TOOLWINDOW, wc.lpszClassName, L"stage", WS_POPUP, 0, 0, GetSystemMetrics(SM_CXSCREEN),
                           GetSystemMetrics(SM_CYSCREEN), nullptr, nullptr, wc.hInstance, nullptr);
}

void Pump(int ms) {
    for (const ULONGLONG end = GetTickCount64() + ms; GetTickCount64() < end; Sleep(10)) {
        MSG msg;
        while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) DispatchMessageW(&msg);
    }
}

// The ARM image opens the Start menu and a WSL console by itself; they would take the keys.
void ClearDesktop() {
    EnumWindows([](HWND w, LPARAM) {
        wchar_t cls[64]{};
        GetClassNameW(w, cls, 64);
        wchar_t title[128]{};
        GetWindowTextW(w, title, 128);   // the console of the test machine itself stays
        if (!wcscmp(cls, L"CASCADIA_HOSTING_WINDOW_CLASS") && wcsstr(title, L"wsl")) PostMessageW(w, WM_CLOSE, 0, 0);
        return TRUE;
    }, 0);
    HWND stage = CreateStage();
    ShowWindow(stage, SW_SHOW);
    Key(VK_ESCAPE, true);
    Key(VK_ESCAPE, false);
    Pump(700);
    Foreground(stage);
    Pump(300);
    DestroyWindow(stage);
    Pump(300);
}

// Brings the stage to the front and hides it again: the application loses the focus.
void SwitchAway(HWND stage) {
    ShowWindow(stage, SW_SHOW);
    Foreground(stage);
    Pump(500);
    ShowWindow(stage, SW_HIDE);
    Pump(300);
}

std::wstring Title(HWND w) {
    wchar_t text[256]{};
    GetWindowTextW(w, text, 256);
    return text;
}

HWND FindTitle(const wchar_t* prefix) {
    struct Search { std::wstring prefix; HWND found; } search{prefix, nullptr};
    EnumWindows([](HWND w, LPARAM lp) -> BOOL {
        auto* s = reinterpret_cast<Search*>(lp);
        if (!IsWindowVisible(w) || Title(w).rfind(s->prefix, 0) != 0) return TRUE;
        s->found = w;
        return FALSE;
    }, reinterpret_cast<LPARAM>(&search));
    return search.found;
}

bool WriteAll(const std::wstring& path, const std::string& text) {
    FILE* f = nullptr;
    if (_wfopen_s(&f, path.c_str(), L"wb") != 0 || !f) return false;
    fwrite(text.data(), 1, text.size(), f);
    fclose(f);
    return true;
}

// ---------------------------------------------------------------- AI translation

// A tiny "AI service" on this machine that knows two sentences.
constexpr u_short kServicePort = 18233;
std::atomic<int> g_requests{0};

void AnswerTranslation(SOCKET s) {
    std::string request;
    char buf[8192];
    size_t head = std::string::npos, length = 0;
    while (head == std::string::npos || request.size() < head + 4 + length) {
        const int n = recv(s, buf, sizeof(buf), 0);
        if (n <= 0) break;
        request.append(buf, size_t(n));
        if (head == std::string::npos && (head = request.find("\r\n\r\n")) != std::string::npos) {
            for (size_t at = 0; at < head; at = request.find("\r\n", at) + 2)
                if (_strnicmp(request.c_str() + at, "content-length:", 15) == 0) length = size_t(atoi(request.c_str() + at + 15));
        }
    }
    ++g_requests;
    Sleep(300);
    const char* text = request.find("\xE4\xBD\xA0\xE5\xA5\xBD\xE4\xB8\x96\xE7\x95\x8C") != std::string::npos ? "Hello, world!"   // 你好世界
                       : request.find("\xE4\xB8\x96\xE7\x95\x8C") != std::string::npos ? "The world"                                  // 世界
                                                                                         : "Something else";
    const std::string body = std::string("{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"") + text + "\"}}]}";
    const std::string answer = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: " +
                               std::to_string(body.size()) + "\r\n\r\n" + body;
    send(s, answer.data(), int(answer.size()), 0);
    shutdown(s, SD_SEND);
    while (recv(s, buf, sizeof(buf), 0) > 0) {}
    closesocket(s);
}

bool StartService() {
    WSADATA wsa;
    if (WSAStartup(MAKEWORD(2, 2), &wsa)) return false;
    SOCKET listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_port = htons(kServicePort);
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(listener, reinterpret_cast<sockaddr*>(&address), sizeof(address)) || listen(listener, 8)) return false;
    std::thread([listener] {
        for (;;) {
            SOCKET s = accept(listener, nullptr, nullptr);
            if (s == INVALID_SOCKET) return;
            std::thread(AnswerTranslation, s).detach();
        }
    }).detach();
    return true;
}

std::string Control(const std::string& request) {
    std::string answer(64 * 1024, '\0');
    DWORD read = 0;
    if (!CallNamedPipeW(ayime::ControlPipeName().c_str(), const_cast<char*>(request.data()), DWORD(request.size()), answer.data(),
                        DWORD(answer.size()), &read, 3000))
        return "no answer (" + std::to_string(GetLastError()) + ")";
    answer.resize(read);
    return answer;
}

void ToggleTranslation() {
    Key(VK_CONTROL, true);
    Key(VK_MENU, true);
    Tap('T');
    Key(VK_MENU, false);
    Key(VK_CONTROL, false);
    Sleep(300);
}

// Chinese goes in, English comes out. `expect` compares what the page's text box holds.
template <typename Expect, typename Clear>
bool TestTranslation(HWND edge, Expect expect, Clear clear) {
    if (!StartService()) {
        std::printf("FAILED: no test service\n");
        return false;
    }
    const std::string saved = Control("{\"cmd\":\"ai.save\",\"service\":{\"provider\":\"other\",\"name\":\"Test\",\"url\":\"http://127.0.0.1:" +
                                      std::to_string(kServicePort) + "/v1\",\"model\":\"mock\"}}");
    std::printf("AI service: %s\n", saved.c_str());
    clear();
    ToggleTranslation();
    Shot(L"translate-on");
    Type("nihao");
    Shot(L"translate-typing");
    Tap(VK_SPACE);
    Type("shijie");
    Shot(L"translate-second-word");
    Tap(VK_SPACE);
    expect(L"finished words wait in the composition", L"你好世界");
    Sleep(1000);
    Shot(L"translate-ready");
    Tap(VK_RETURN);
    expect(L"Enter commits the translation", L"Hello, world!");

    // Enter before the translation is there.
    Type("nihao");
    Tap(VK_SPACE);
    Type("shijie");
    Tap(VK_SPACE);
    Tap(VK_RETURN);
    expect(L"Enter at once waits for it", L"Hello, world!Hello, world!");

    clear();
    Type("shijie");
    Tap(VK_SPACE);
    Sleep(1200);
    Chord(VK_SHIFT, VK_RETURN);
    expect(L"Shift+Enter commits the original", L"世界");
    Type("nihao");
    Tap(VK_SPACE);
    Tap(VK_BACK);
    expect(L"Backspace edits the finished words", L"世界你");
    Tap(VK_ESCAPE);
    expect(L"Esc drops them", L"世界");

    Type("nihao");
    Tap(VK_SPACE);
    Type("ces");
    RECT at{};
    GetWindowRect(edge, &at);
    Click(at.left + 750, at.top + 450);
    expect(L"a click elsewhere keeps the words, not the pinyin", L"世界你好");
    Click(at.left + 300, at.top + 150);
    Tap(VK_END);
    ToggleTranslation();
    Type("shijie");
    Tap(VK_SPACE);
    expect(L"switched off", L"世界你好世界");
    std::printf("the service got %d requests\n", g_requests.load());
    return true;
}

// 自动排版: spaces between Chinese and numbers or English, whole signs. `edits`: the program lets us
// change what is in front of the caret, which browsers do not.
template <typename Expect, typename Clear>
void TestTypeset(Expect expect, Clear clear, bool edits) {
    clear();
    Type("woyou");
    Tap(VK_SPACE);
    Type("3");
    expect(L"a space in front of a number", L"我有 3");
    Type("0");
    Type("tian");
    Tap(VK_SPACE);
    expect(L"and behind it", L"我有 30 天");
    Shot(L"typeset");
    if (edits) {
        Tap(VK_BACK);
        expect(L"the space goes with the last character behind it", L"我有 30");
        Tap(VK_BACK);
        Tap(VK_BACK);
        expect(L"the one before as well", L"我有");
    } else {
        clear();
        Type("woyou");
        Tap(VK_SPACE);
    }
    Type("5");
    expect(L"typed again", L"我有 5");
    Tap(VK_LEFT);
    Tap(VK_BACK);
    Type("3");
    expect(L"a space that was deleted does not come back", L"我有35");
    clear();
    Type("yueying");
    Tap(VK_SPACE);
    Chord(VK_SHIFT, 'A');
    expect(L"the name of this input method", L"月影A");
    Type("nihao");
    Tap(VK_SPACE);
    Chord(VK_SHIFT, 'B');
    expect(L"any other word", L"月影A 你好 B");
    clear();
    Type("nihao");
    Tap(VK_SPACE);
    for (int i = 0; i < 3; ++i) Tap(VK_OEM_PERIOD);
    expect(L"three full stops", edits ? L"你好……" : L"你好。。。");
    clear();
    Type("nihao");
    Tap(VK_SPACE);
    Type("3.14,ranhou");
    Tap(VK_SPACE);
    expect(L"the point of a number and a comma behind it", L"你好 3.14，然后");
}

// Chromium turns a composition into text itself when it sees a click or loses the focus.
bool TestEdge(HWND stage) {
    wchar_t full[MAX_PATH]{};
    GetFullPathNameW(g_out.c_str(), MAX_PATH, full, nullptr);
    const std::wstring page = std::wstring(full) + L"\\page.html";
    WriteAll(page,
             "<!doctype html><meta charset=utf-8><title>AYTEST:</title><style>body{margin:0;height:100vh;"
             "background:linear-gradient(120deg,#0a64dc,#30b0c7 40%,#ff9500 75%,#f0f4fa)}textarea{position:absolute;"
             "left:40px;top:40px;width:420px;height:160px;font:20px sans-serif;background:#ffffff66;border:0}</style>"
             "<textarea autofocus></textarea><script>setInterval(()=>document.title='AYTEST:'+"
             "document.querySelector('textarea').value,50)</script>");
    const std::wstring args = L"--no-first-run --no-default-browser-check --disable-sync --user-data-dir=\"" +
                              std::wstring(full) + L"\\edge\" --app=\"file:///" + page + L"\"";
    ShellExecuteW(nullptr, L"open", L"msedge.exe", args.c_str(), nullptr, SW_SHOWNORMAL);
    HWND edge = nullptr;
    for (int i = 0; i < 100 && !(edge = FindTitle(L"AYTEST:")); ++i) Sleep(200);
    if (!edge) {
        std::printf("Edge did not open; skipped\n");
        return true;
    }
    Sleep(2000);
    Foreground(edge);
    ActivateProfile();
    PostMessageW(edge, WM_INPUTLANGCHANGEREQUEST, 0, LPARAM(0x08040804));
    Sleep(1000);
    bool ok = true;
    auto expect = [&](const wchar_t* what, const wchar_t* value) {
        // The page puts its text into the title; give a slow machine a moment.
        std::wstring now;
        for (int i = 0; i < 15 && now != value; ++i) {
            Sleep(200);
            now = Title(edge).substr(7);
        }
        std::printf("Edge, %s: [%s]\n", Utf8(what).c_str(), Utf8(now).c_str());
        if (now == value) return;
        std::printf("FAILED: expected [%s]\n", Utf8(value).c_str());
        ok = false;
        // Was it us, or did another window take the keys?
        HWND front = GetForegroundWindow();
        wchar_t cls[128]{};
        GetClassNameW(front, cls, 128);
        std::printf("  in front: %s [%s] \"%s\"\n", front == edge ? "Edge" : "ANOTHER WINDOW", Utf8(cls).c_str(),
                    Utf8(Title(front)).c_str());
        Shot(L"failed");
    };
    const int x = 120, y = 80;   // set by Foreground()
    Click(x + 300, y + 150);
    Type("nihao");
    Shot(L"edge-typing");
    Tap(VK_SPACE);
    expect(L"typed", L"你好");
    Type("ces");
    Click(x + 750, y + 450);
    expect(L"clicked elsewhere", L"你好");
    Shot(L"edge-clicked-elsewhere");
    Click(x + 300, y + 150);
    Type("ces");
    SwitchAway(stage);
    Foreground(edge);
    expect(L"switched windows", L"你好");
    Click(x + 300, y + 150);
    Tap(VK_END);
    Type("shijie");
    Tap(VK_SPACE);
    expect(L"typed again", L"你好世界");

    auto clear = [] {
        Chord(VK_CONTROL, 'A');
        Tap(VK_DELETE);
        Sleep(200);
    };
    // Paired symbols. The caret has to end up between them, and the quote key reads the text.
    clear();
    Chord(VK_SHIFT, VK_OEM_7);
    expect(L"one key, both quotes", L"“”");
    Type("nihao");
    Tap(VK_SPACE);
    expect(L"the word goes between them", L"“你好”");
    Chord(VK_SHIFT, VK_OEM_7);
    Sleep(200);
    Type("shijie");
    Tap(VK_SPACE);
    expect(L"the closing quote steps over", L"“你好”世界");
    Chord(VK_SHIFT, VK_OEM_COMMA);
    expect(L"book title marks", L"“你好”世界《》");
    Shot(L"edge-pair");
    Tap(VK_BACK);
    expect(L"Backspace takes the empty pair", L"“你好”世界");
    Chord(VK_SHIFT, VK_OEM_COMMA);
    Tap(VK_RIGHT);
    Tap(VK_BACK);
    expect(L"Backspace behind the pair takes the right half", L"“你好”世界《");
    Tap(VK_BACK);
    expect(L"and then the left one", L"“你好”世界");
    Type("nihao");
    Chord(VK_SHIFT, '9');
    Sleep(200);
    Type("shijie");
    Tap(VK_SPACE);
    Chord(VK_SHIFT, '0');
    Tap(VK_OEM_PERIOD);
    expect(L"brackets after a word", L"“你好”世界你好（世界）。");
    // Holding Shift for two symbols in a row; the word after them must still be Chinese.
    clear();
    Key(VK_SHIFT, true);
    Tap(VK_OEM_7);
    Sleep(200);
    Tap(VK_OEM_COMMA);
    Sleep(200);
    Key(VK_SHIFT, false);
    Type("shijie");
    Tap(VK_SPACE);
    expect(L"nested, with Shift held", L"“《世界》”");
    // A quote that is already open in front is closed, not opened again.
    clear();
    Chord(VK_SHIFT, VK_OEM_7);
    Sleep(200);
    Tap(VK_DELETE);
    Type("nihao");
    Tap(VK_SPACE);
    expect(L"only the opening quote is left", L"“你好");
    Chord(VK_SHIFT, VK_OEM_7);
    expect(L"and gets closed", L"“你好”");

    TestTypeset(expect, clear, false);
    if (!TestTranslation(edge, expect, clear)) ok = false;

    // A setting that needs new dictionaries: typing goes on meanwhile, then it works by itself.
    wchar_t appData[MAX_PATH]{};
    GetEnvironmentVariableW(L"APPDATA", appData, MAX_PATH);
    clear();
    WriteAll(std::wstring(appData) + L"\\AY-IME\\settings.json", "{\"input\":{\"fuzzy\":{\"sh_s\":true}}}");
    std::wstring words;
    for (int i = 0; i < 20; ++i) {
        Type("nihao");
        Tap(VK_SPACE);
        Sleep(i % 5 == 4 ? 1500 : 300);
        words += L"你好";
    }
    expect(L"typed while the dictionaries were compiled", words.c_str());
    std::wstring fuzzy;
    const ULONGLONG began = GetTickCount64();
    while (fuzzy != L"世界" && GetTickCount64() - began < 120'000) {
        clear();
        Type("sijie");
        Tap(VK_SPACE);
        Sleep(300);
        fuzzy = Title(edge).substr(7);
        if (fuzzy != L"世界") Sleep(3000);
    }
    std::printf("Edge, sijie with fuzzy s = sh: [%s] after another %llu s\n", Utf8(fuzzy).c_str(),
                (GetTickCount64() - began) / 1000);
    if (fuzzy != L"世界") {
        std::printf("FAILED: a changed fuzzy setting did not take effect by itself\n");
        ok = false;
    }

    // Large, heavy and round, as an extreme of what the settings allow.
    WriteAll(std::wstring(appData) + L"\\AY-IME\\settings.json",
             "{\"appearance\":{\"fontWeight\":870,\"theme\":\"dark\"},\"windows\":{\"fontSize\":26,\"cornerRadius\":24}}");
    Sleep(2500);
    Type("yueying");
    Shot(L"edge-heavy-dark");
    Tap(VK_ESCAPE);
    WriteAll(std::wstring(appData) + L"\\AY-IME\\settings.json",
             "{\"appearance\":{\"fontWeight\":120},\"windows\":{\"fontSize\":26,\"cornerRadius\":8,\"transparency\":90}}");
    Sleep(2500);
    Type("yueying");
    Shot(L"edge-thin-clear");
    Tap(VK_ESCAPE);
    WriteAll(std::wstring(appData) + L"\\AY-IME\\settings.json", "{}");
    PostMessageW(edge, WM_CLOSE, 0, 0);
    return ok;
}

bool TestSettings(HWND stage, const std::wstring& installDir) {
    SetWindowPos(stage, HWND_TOP, 0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN), SWP_SHOWWINDOW);
    Pump(300);
    ShellExecuteW(nullptr, L"open", (installDir + L"\\AYIMESettings.exe").c_str(), L"/page ai", nullptr, SW_SHOWNORMAL);
    HWND window = nullptr;
    for (int i = 0; i < 50 && !(window = FindWindowW(L"AYIME.Settings", nullptr)); ++i) Pump(200);
    if (!window) {
        std::printf("FAILED: the settings window did not open\n");
        return false;
    }
    // Its page is there once the close button turns red under the mouse.
    SetForegroundWindow(window);
    bool loaded = false;
    const ULONGLONG opened = GetTickCount64();
    while (!loaded && GetTickCount64() - opened < 60'000) {
        RECT area{};
        GetClientRect(window, &area);
        POINT at{area.right, 0};
        ClientToScreen(window, &at);
        SetCursorPos(at.x - 60, at.y + 60);
        Pump(60);
        SetCursorPos(at.x - 23, at.y + 16);
        Pump(400);
        HDC screen = GetDC(nullptr);
        const COLORREF c = GetPixel(screen, at.x - 40, at.y + 10);
        ReleaseDC(nullptr, screen);
        loaded = c != CLR_INVALID && GetRValue(c) > 160 && GetGValue(c) < 90 && GetBValue(c) < 90;
    }
    std::printf("settings page: %s after %llu ms\n", loaded ? "there" : "NOT there", GetTickCount64() - opened);
    Pump(1000);
    RECT before{}, client{}, after{};
    GetWindowRect(window, &before);
    GetClientRect(window, &client);
    POINT origin{0, 0};
    ClientToScreen(window, &origin);
    std::printf("settings window %ld,%ld %ldx%ld, client %ld,%ld %ldx%ld\n", before.left, before.top,
                before.right - before.left, before.bottom - before.top, origin.x, origin.y, client.right, client.bottom);
    Shot(L"settings");
    bool ok = loaded;
    if (!loaded) std::printf("FAILED: the close button does not turn red under the mouse\n");
    // Maximize and restore, with the buttons at the top right like in every other window.
    auto button = [&](int fromRight) {
        RECT area{};
        GetClientRect(window, &area);
        POINT at{area.right - fromRight, 16};
        ClientToScreen(window, &at);
        Click(at.x, at.y);
        Pump(800);
    };
    button(69);
    if (!IsZoomed(window)) {
        std::printf("FAILED: the maximize button does nothing\n");
        ok = false;
    } else {
        Shot(L"settings-maximized");
        button(69);
        if (IsZoomed(window)) {
            std::printf("FAILED: the restore button does nothing\n");
            ok = false;
        }
    }
    // Drag it by its top.
    SetCursorPos(origin.x + 600, origin.y + 16);
    Pump(200);
    Mouse(MOUSEEVENTF_LEFTDOWN);
    for (int i = 1; i <= 10; ++i) {
        SetCursorPos(origin.x + 600 - i * 6, origin.y + 16 + i * 3);
        Pump(60);
    }
    Mouse(MOUSEEVENTF_LEFTUP);
    Pump(600);
    GetWindowRect(window, &after);
    std::printf("dragged by %ld,%ld\n", after.left - before.left, after.top - before.top);
    if (after.left == before.left && after.top == before.top) {
        std::printf("FAILED: the settings window cannot be dragged\n");
        ok = false;
    }
    // Its own close button.
    button(23);
    Pump(700);
    if (IsWindow(window)) {
        std::printf("FAILED: the close button does not close the settings window\n");
        Shot(L"settings-not-closed");
        PostMessageW(window, WM_CLOSE, 0, 0);
        ok = false;
    }
    return ok;
}

// An update registers a new DLL while programs are open: Notepad has to go on with it without being
// opened again. Then back to the first one.
struct Module { std::wstring path; const void* base; };

std::vector<Module> TextServices(DWORD pid) {
    std::vector<Module> found;
    HANDLE snap = INVALID_HANDLE_VALUE;
    for (int i = 0; i < 20 && snap == INVALID_HANDLE_VALUE; ++i) {   // fails while the program loads something
        snap = CreateToolhelp32Snapshot(TH32CS_SNAPMODULE, pid);
        if (snap == INVALID_HANDLE_VALUE) Sleep(100);
    }
    if (snap == INVALID_HANDLE_VALUE) {
        std::printf("no list of modules of %lu (%lu)\n", pid, GetLastError());
        return found;
    }
    MODULEENTRY32W m{sizeof(m)};
    for (BOOL more = Module32FirstW(snap, &m); more; more = Module32NextW(snap, &m))
        if (_wcsnicmp(m.szModule, L"AYIME.", 6) == 0) found.push_back({m.szExePath, m.modBaseAddr});
    CloseHandle(snap);
    return found;
}

// The DLL whose text service is at work in the thread: the owner of its message window.
std::wstring Working(DWORD pid, DWORD thread) {
    std::wstring path;
    for (HWND w = nullptr; (w = FindWindowExW(HWND_MESSAGE, w, L"AYIME.TextService.Refresh", nullptr));) {
        if (GetWindowThreadProcessId(w, nullptr) != thread) continue;
        const auto base = reinterpret_cast<const void*>(GetWindowLongPtrW(w, GWLP_HINSTANCE));
        for (const Module& m : TextServices(pid))
            if (m.base == base) path += (path.empty() ? L"" : L" + ") + m.path;
    }
    return path;
}

bool Register(const std::wstring& dll) {
    std::wstring cmd = L"regsvr32.exe /s \"" + dll + L"\"";
    STARTUPINFOW si{sizeof(si)};
    PROCESS_INFORMATION pi{};
    if (!CreateProcessW(nullptr, cmd.data(), nullptr, nullptr, FALSE, 0, nullptr, nullptr, &si, &pi)) return false;
    DWORD code = 1;
    WaitForSingleObject(pi.hProcess, 30000);
    GetExitCodeProcess(pi.hProcess, &code);
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    return code == 0;
}

bool TestUpdate(HWND notepad, HWND stage) {
    DWORD pid = 0;
    const DWORD thread = GetWindowThreadProcessId(notepad, &pid);
    const std::wstring first = Working(pid, thread);
    std::printf("text service at work: %s\n", Utf8(first).c_str());
    const size_t name = first.rfind(L'\\'), folder = name == std::wstring::npos ? name : first.rfind(L'\\', name - 1);
    if (folder == std::wstring::npos) {
        std::printf("FAILED: no text service in Notepad\n");
        PrintWindow(IsWindow(notepad) ? "Notepad" : "Notepad is gone", notepad);
        PrintWindows();
        return false;
    }
    const std::wstring dir = first.substr(0, folder) + L"\\update-test", second = dir + first.substr(name);
    CreateDirectoryW(dir.c_str(), nullptr);
    if (!CopyFileW(first.c_str(), second.c_str(), FALSE)) {
        std::printf("FAILED: the DLL cannot be copied (%lu)\n", GetLastError());
        return false;
    }
    bool ok = true;
    for (const std::wstring& dll : {second, first}) {
        if (!Register(dll)) std::printf("FAILED: not registered\n"), ok = false;
        SwitchAway(stage);
        Foreground(notepad);
        Sleep(800);
        const std::wstring now = Working(pid, thread);
        std::printf("after the update: %s\n", Utf8(now).c_str());
        if (_wcsicmp(now.c_str(), dll.c_str()) != 0) std::printf("FAILED: the new text service did not take over\n"), ok = false;
        Chord(VK_CONTROL, 'A');
        Tap(VK_BACK);
        Type("nihao");
        Tap(VK_SPACE);
        Chord(VK_SHIFT, VK_OEM_COMMA);
        Type("shijie");
        Tap(VK_SPACE);
        Chord(VK_SHIFT, VK_OEM_PERIOD);
        Type("nihao");
        Shot(L"after-update");
        Tap(VK_SPACE);
        Chord(VK_CONTROL, 'A');
        Chord(VK_CONTROL, 'C');
        Sleep(500);
        const std::wstring text = ClipboardText();
        std::printf("document: [%s]\n", Utf8(text).c_str());
        if (text.find(L"你好《世界》你好") != 0) std::printf("FAILED: typing after the update\n"), ok = false;
    }
    return ok;
}

}  // namespace

int wmain(int argc, wchar_t** argv) {
    SetConsoleOutputCP(CP_UTF8);
    setvbuf(stdout, nullptr, _IONBF, 0);
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    g_out = argc > 1 ? argv[1] : L".";
    CreateDirectoryW(g_out.c_str(), nullptr);

    STARTUPINFOW si{sizeof(si)};
    PROCESS_INFORMATION pi{};
    ClearDesktop();
    std::printf("before Notepad:\n");
    PrintWindows();
    wchar_t cmd[] = L"notepad.exe";
    if (!CreateProcessW(nullptr, cmd, nullptr, nullptr, FALSE, 0, nullptr, nullptr, &si, &pi)) {
        std::printf("FAILED: notepad did not start (%lu)\n", GetLastError());
        return 1;
    }
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    HWND notepad = FindNotepad();
    if (!notepad) {
        std::printf("FAILED: no Notepad window\n");
        return 1;
    }
    // Notepad of Windows 11 on ARM stops answering, inside ActivateKeyboardLayout of Windows,
    // when the input method changes in its first second or two; none of our code is in its stacks.
    Sleep(5000);
    Foreground(notepad);
    ActivateProfile();
    // Also ask the window to switch to Chinese, the way the language bar does.
    PostMessageW(notepad, WM_INPUTLANGCHANGEREQUEST, 0, LPARAM(0x08040804));
    Sleep(1500);
    Foreground(notepad);
    const DWORD thread = GetWindowThreadProcessId(notepad, nullptr);
    std::printf("notepad keyboard layout: %p, foreground is notepad: %d\n", GetKeyboardLayout(thread),
                GetForegroundWindow() == notepad);
    Shot(L"start");

    Type("nihao");
    Shot(L"typing-nihao");
    Tap(VK_SPACE);
    Shot(L"after-space");

    Type("zhongguoren");
    Shot(L"typing-zhongguoren");
    Tap('2');
    Shot(L"after-select-2");

    Type("woaini");
    Tap(VK_SPACE);
    Shot(L"after-woaini");

    Tap(VK_OEM_COMMA);
    Shot(L"after-comma");
    Type("2026");
    Shot(L"after-digits");
    Tap(VK_SPACE);
    Shot(L"after-plain-space");

    Type("shurufa");
    Shot(L"typing-shurufa");
    Tap(VK_RETURN);
    Shot(L"after-enter");

    Type("nihao");
    Tap(VK_ESCAPE);
    Shot(L"after-escape");

    // Paired symbols: the caret goes between them, Backspace takes an empty pair.
    Chord(VK_SHIFT, VK_OEM_7);
    Shot(L"pair");
    Type("nihao");
    Tap(VK_SPACE);
    Chord(VK_SHIFT, VK_OEM_COMMA);
    Sleep(300);
    Burst({{VK_BACK, true}, {VK_BACK, false}, {VK_SHIFT, true}, {VK_OEM_7, true}, {VK_OEM_7, false}, {VK_SHIFT, false}});
    Shot(L"after-pair");

    // One tap of Shift switches 中/英, also right after an application shortcut.
    Chord(VK_CONTROL, 'C');
    Sleep(800);
    Tap(VK_SHIFT);
    Type("abc");
    Shot(L"english-after-ctrl-c");
    Chord(VK_CONTROL, 'C');
    Sleep(800);
    Tap(VK_SHIFT);

    Type("jintiantianqihenhao");
    Shot(L"typing-sentence");
    Tap(VK_SPACE);
    Shot(L"after-sentence");
    Tap(VK_OEM_PERIOD);
    Shot(L"after-period");

    // A held Backspace (auto-repeat: key-downs without a key-up) empties a composition,
    // then keeps deleting committed text, like every other IME.
    Type("wo");
    for (int i = 0; i < 4; ++i) {
        Key(VK_BACK, true);
        Sleep(60);
    }
    Key(VK_BACK, false);
    Shot(L"after-held-backspace");

    // Half-typed pinyin disappears when the user clicks elsewhere or switches windows.
    HWND stage = CreateStage();
    Type("ces");
    Shot(L"typing-ces");
    Click(120 + 800, 80 + 330);
    Shot(L"after-click-elsewhere");
    Type("ces");
    SwitchAway(stage);
    Foreground(notepad);
    Shot(L"after-switching-windows");

    Chord(VK_CONTROL, 'A');
    Chord(VK_CONTROL, 'C');
    Sleep(500);
    const std::wstring text = ClipboardText();
    std::printf("document: [%s]\n", Utf8(text).c_str());
    bool ok = true;
    auto expect = [&](const wchar_t* part, bool atStart = false) {
        const size_t at = text.find(part);
        if (at == std::wstring::npos || (atStart && at != 0)) {
            std::printf("FAILED: expected [%s]%s\n", Utf8(part).c_str(), atStart ? " at the start" : "");
            ok = false;
        }
    };
    expect(L"你好", true);
    expect(L"我爱你");
    expect(L"2026 ");
    expect(L"shurufa");   // Enter commits the raw input
    expect(L"shurufa“你好”abc");
    expect(L"abc 今天天气很");   // English after the first Shift, Chinese again after the second
    if (text.find(L"ce") != std::wstring::npos) {
        std::printf("FAILED: half-typed pinyin stayed after clicking elsewhere or switching windows\n");
        ok = false;
    }
    // 。 and 好 deleted after the composition was emptied.
    if (text.size() < 5 || text.compare(text.size() - 5, 5, L"今天天气很") != 0) {
        std::printf("FAILED: a held Backspace did not go on to delete committed text\n");
        ok = false;
    }
    // Text that did not come from us: the model reads it in the document. 与 without it.
    CopyText(L"我们在海边钓了很多");
    Chord(VK_CONTROL, 'A');
    Chord(VK_CONTROL, 'V');
    Sleep(500);
    Type("yu");
    Shot(L"typing-behind-pasted-text");
    Tap(VK_SPACE);
    WaitFor(notepad, L"busy-1");
    Chord(VK_CONTROL, 'A');
    Chord(VK_CONTROL, 'C');
    Sleep(500);
    const std::wstring read = ClipboardText();
    std::printf("behind pasted text: [%s]\n", Utf8(read).c_str());
    if (read.find(L"很多鱼") == std::wstring::npos) {
        std::printf("FAILED: the text in the document was not understood\n");
        ok = false;
    }
    TestTypeset(
        [&](const wchar_t* what, const wchar_t* value) {
            Sleep(300);
            WaitFor(notepad, L"busy-2");
            Chord(VK_CONTROL, 'A');
            Chord(VK_CONTROL, 'C');
            Sleep(500);
            const std::wstring now = ClipboardText();
            Tap(VK_RIGHT);   // the caret behind the text again
            std::printf("Notepad, %s: [%s]\n", Utf8(what).c_str(), Utf8(now).c_str());
            if (now == value) return;
            std::printf("FAILED: expected [%s]\n", Utf8(value).c_str());
            ok = false;
            Shot(L"failed");
        },
        [] {
            Chord(VK_CONTROL, 'A');
            Tap(VK_DELETE);
            Sleep(200);
        },
        true);
    if (ok) std::printf("OK: typed in Notepad\n");
    if (argc > 2) {
        const bool update = TestUpdate(notepad, stage);
        std::printf("Update while Notepad is open: %s\n", update ? "OK" : "FAILED");
        ok = ok && update;
    }
    if (argc > 2) {
        const bool edge = TestEdge(stage);
        const bool settings = TestSettings(stage, argv[2]);
        std::printf("Edge: %s, settings window: %s\n", edge ? "OK" : "FAILED", settings ? "OK" : "FAILED");
        ok = ok && edge && settings;
    }
    return ok ? 0 : 1;
}
