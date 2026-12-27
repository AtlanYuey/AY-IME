// Types into Notepad through the real keyboard path (SendInput -> TSF -> AY-IME)
// and saves a screenshot after every step, so CI shows what a user would see:
// inline composition, candidate window position, what gets committed.
//
//   AYIMETypeTest.exe <output folder>
//
// Prints the final document text. Exit code 0 when every phrase came out as expected
// (each key reached the engine exactly once).
#include <windows.h>
#include <msctf.h>

#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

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

HWND FindNotepad() {
    for (int i = 0; i < 100; ++i) {
        if (HWND w = FindWindowW(L"Notepad", nullptr)) return w;
        Sleep(200);
    }
    return nullptr;
}

bool Foreground(HWND w) {
    ShowWindow(w, SW_SHOWNORMAL);
    SetWindowPos(w, HWND_TOP, 120, 80, 900, 560, 0);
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

}  // namespace

int wmain(int argc, wchar_t** argv) {
    SetConsoleOutputCP(CP_UTF8);
    setvbuf(stdout, nullptr, _IONBF, 0);
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    g_out = argc > 1 ? argv[1] : L".";
    CreateDirectoryW(g_out.c_str(), nullptr);

    STARTUPINFOW si{sizeof(si)};
    PROCESS_INFORMATION pi{};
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
    expect(L"abc今天天气很");   // English after the first Shift, Chinese again after the second
    // 。 and 好 deleted after the composition was emptied.
    if (text.size() < 5 || text.compare(text.size() - 5, 5, L"今天天气很") != 0) {
        std::printf("FAILED: a held Backspace did not go on to delete committed text\n");
        ok = false;
    }
    if (ok) std::printf("OK: typed in Notepad\n");
    return ok ? 0 : 1;
}
