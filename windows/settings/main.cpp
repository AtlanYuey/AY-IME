// AYIMESettings.exe — the settings window.
//
// A frameless window (rounded, with frosted glass behind it on Windows 11) filled by a
// WebView2 page drawn in the iOS / macOS settings style, window buttons included. The page only
// edits %APPDATA%\AY-IME\settings.json; AYIMEServer watches that file and applies
// changes immediately. Sync pairing goes through the server's control pipe.
#include <windows.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <windowsx.h>
#include <uxtheme.h>
#include <dwrite_3.h>
#include <wrl/client.h>

#include <WebView2.h>

#include <algorithm>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <functional>
#include <map>
#include <memory>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include "../common/Accent.h"
#include "../common/Pipe.h"
#include "../common/Utf.h"
#include "../server/Backdrop.h"
#include "../server/Json.h"
#include "../server/SettingsLog.h"
#include "resource.h"

namespace fs = std::filesystem;
using Microsoft::WRL::ComPtr;
using namespace ayime;

namespace {
constexpr wchar_t kClass[] = L"AYIME.Settings";
constexpr wchar_t kTitle[] = L"月影输入法 设置";
constexpr wchar_t kHost[] = L"ayime.local";
constexpr wchar_t kFontsHost[] = L"fonts.ayime.local";
constexpr wchar_t kLegalHost[] = L"legal.ayime.local";
constexpr wchar_t kUserFontsHost[] = L"userfonts.ayime.local";
constexpr wchar_t kStartUrl[] = L"https://ayime.local/index.html";
constexpr wchar_t kRepoPrefix[] = L"https://github.com/AtlanYuey/AY-IME";
constexpr wchar_t kRuntimeUrl[] = L"https://go.microsoft.com/fwlink/p/?LinkId=2124703";
constexpr int kWidth = 980, kHeight = 700, kMinWidth = 720, kMinHeight = 520;  // DIPs

// ---------------------------------------------------------------- COM callbacks

template <class I, class... A>
class Handler final : public I {
public:
    Handler(REFIID iid, std::function<HRESULT(A...)> fn) : iid_(iid), fn_(std::move(fn)) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == IID_IUnknown || riid == iid_) {
            *ppv = static_cast<I*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return InterlockedIncrement(&ref_); }
    ULONG STDMETHODCALLTYPE Release() override {
        const LONG r = InterlockedDecrement(&ref_);
        if (!r) delete this;
        return r;
    }
    HRESULT STDMETHODCALLTYPE Invoke(A... args) override { return fn_(args...); }

private:
    LONG ref_ = 1;
    IID iid_;
    std::function<HRESULT(A...)> fn_;
};

template <class M> struct InvokeArgs;
template <class C, class... A> struct InvokeArgs<HRESULT (STDMETHODCALLTYPE C::*)(A...)> {
    template <class I> using Impl = Handler<I, A...>;
};

template <class I, class F> ComPtr<I> Callback(REFIID iid, F&& fn) {
    using Impl = typename InvokeArgs<decltype(&I::Invoke)>::template Impl<I>;
    ComPtr<I> p;
    p.Attach(new Impl(iid, std::forward<F>(fn)));
    return p;
}

std::wstring TakeString(LPWSTR s) {
    std::wstring out = s ? s : L"";
    if (s) CoTaskMemFree(s);
    return out;
}

bool IsAllowedExternalUrl(const std::wstring& url) {
    // Signing in to ChatGPT and Google happens in the user's own browser.
    if (url.rfind(L"https://accounts.google.com/", 0) == 0) return true;
    if (url == kRuntimeUrl || url == L"https://chatgpt.com/settings/usage" || url.rfind(L"https://auth.openai.com/", 0) == 0) return true;
    const size_t n = wcslen(kRepoPrefix);
    return url.rfind(kRepoPrefix, 0) == 0 && (url.size() == n || url[n] == L'/' || url[n] == L'?');
}

// ---------------------------------------------------------------- files

fs::path KnownFolder(REFKNOWNFOLDERID id) {
    PWSTR path = nullptr;
    fs::path out;
    if (SUCCEEDED(SHGetKnownFolderPath(id, KF_FLAG_CREATE, nullptr, &path)) && path) out = path;
    CoTaskMemFree(path);
    return out;
}

std::string ReadText(const fs::path& p) {
    std::ifstream f(p, std::ios::binary);
    std::stringstream ss;
    ss << f.rdbuf();
    std::string s = ss.str();
    if (s.size() >= 3 && static_cast<unsigned char>(s[0]) == 0xEF &&
        static_cast<unsigned char>(s[1]) == 0xBB && static_cast<unsigned char>(s[2]) == 0xBF) {
        s.erase(0, 3);
    }
    return s;
}

bool WriteTextAtomic(const fs::path& p, const std::string& text) {
    std::error_code ec;
    fs::create_directories(p.parent_path(), ec);
    fs::path tmp = p;
    tmp += L"." + std::to_wstring(GetCurrentThreadId()) + L".tmp";
    {
        std::ofstream f(tmp, std::ios::binary | std::ios::trunc);
        if (!f) return false;
        f.write(text.data(), std::streamsize(text.size()));
        f.flush();
        if (!f) {
            fs::remove(tmp, ec);
            return false;
        }
    }
    for (int i = 0; i < 4; ++i) {
        if (MoveFileExW(tmp.c_str(), p.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) return true;
        Sleep(25);
    }
    fs::remove(tmp, ec);
    return false;
}

// Raw JSON text if it parses as an object, otherwise "{}".
std::string ObjectOrEmpty(const std::string& text) {
    json::Value v;
    return (!text.empty() && json::Parse(text, v) && v.type == json::Value::Type::Object) ? text : "{}";
}

std::string Q(const std::wstring& s) { return json::Quote(WideToUtf8(s)); }

bool SystemIsDark() {
    DWORD value = 1, size = sizeof(value);
    RegGetValueW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
                 L"AppsUseLightTheme", RRF_RT_REG_DWORD, nullptr, &value, &size);
    return value == 0;
}

std::string AccentJson() {
    const AccentPalette p = ReadAccentPalette();
    auto hex = [](uint32_t c) {
        char buf[16];
        snprintf(buf, sizeof(buf), "\"#%06X\"", unsigned(c & 0xFFFFFF));
        return std::string(buf);
    };
    return "\"accent\":{\"light\":" + hex(p.dark1) + ",\"dark\":" + hex(p.light2) + ",\"light1\":" + hex(p.light1) +
           ",\"base\":" + hex(p.base) + "}";
}

// ---------------------------------------------------------------- app

struct App {
    HINSTANCE instance = nullptr;
    HWND hwnd = nullptr;
    fs::path installDir, dataDir, userFontsDir;
    ComPtr<ICoreWebView2Environment> env;
    ComPtr<ICoreWebView2Controller> controller;
    ComPtr<ICoreWebView2> webview;
    std::unique_ptr<Backdrop> glass;
    bool effects = false;        // Windows shows transparency effects
    bool mica = false;           // the page is translucent
    bool systemBackdrop = false; // …over the system's acrylic, not `glass`
    bool dark = false;
    bool openAi = false;         // start at the translation page
} g;

void UpdateWebViewBackground() {
    if (!g.controller) return;
    ComPtr<ICoreWebView2Controller2> controller2;
    if (SUCCEEDED(g.controller->QueryInterface(IID_ICoreWebView2Controller2,
                                               reinterpret_cast<void**>(controller2.GetAddressOf())))) {
        // Transparent over the glass; otherwise match CSS --page (#0F1012 / #F5F5F7).
        const COREWEBVIEW2_COLOR clear{0, 0, 0, 0};
        const COREWEBVIEW2_COLOR solid =
            g.dark ? COREWEBVIEW2_COLOR{255, 15, 16, 18} : COREWEBVIEW2_COLOR{255, 245, 245, 247};
        controller2->put_DefaultBackgroundColor(g.mica ? clear : solid);
    }
}

void ApplyFrame() {
    g.dark = SystemIsDark();
    const BOOL dark = g.dark;
    DwmSetWindowAttribute(g.hwnd, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &dark, sizeof(dark));
    const int corners = 2;  // DWMWCP_ROUND
    DwmSetWindowAttribute(g.hwnd, 33 /* DWMWA_WINDOW_CORNER_PREFERENCE */, &corners, sizeof(corners));
    // What is behind the window shows through, blurred, under the page's neutral tint. The
    // candidate window's glass first: the system's own acrylic adds a heavy tint and turns
    // solid whenever the window is inactive.
    g.mica = g.effects = Backdrop::Enabled();
    if (!g.mica) g.glass.reset();
    else if (!g.glass) g.glass = Backdrop::CreateBehindChildren(g.hwnd);
    if (!g.glass) {
        const int backdrop = g.mica ? 3 /* DWMSBT_TRANSIENTWINDOW */ : 1 /* DWMSBT_NONE */;
        const bool set = SUCCEEDED(
            DwmSetWindowAttribute(g.hwnd, 38 /* DWMWA_SYSTEMBACKDROP_TYPE */, &backdrop, sizeof(backdrop)));
        g.systemBackdrop = g.mica = g.mica && set;
        const int margin = g.mica ? -1 : 0;
        const MARGINS margins{margin, margin, margin, margin};
        DwmExtendFrameIntoClientArea(g.hwnd, &margins);
    }
    InvalidateRect(g.hwnd, nullptr, TRUE);
    UpdateWebViewBackground();
}

void Post(const std::string& json) {
    if (g.webview) g.webview->PostWebMessageAsJson(Utf8ToWide(json).c_str());
}

void OpenExternal(const std::wstring& target, const wchar_t* verb = L"open") {
    ShellExecuteW(g.hwnd, verb, target.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
}

void RunServer(const wchar_t* args) {
    const fs::path exe = g.installDir / L"AYIMEServer.exe";
    ShellExecuteW(nullptr, L"open", exe.c_str(), args, g.installDir.c_str(), SW_HIDE);
}

constexpr UINT WM_APP_PAGE = WM_APP + 9;   // show the translation page
constexpr UINT WM_APP_POST = WM_APP + 1;   // wParam: refreshStatus (0/1), lParam: new std::string (JSON)

std::string LastLogLine(const fs::path& dataDir) {
    std::ifstream f(dataDir / L"Logs" / L"AYIMEServer.log", std::ios::binary);
    std::string line, last;
    while (std::getline(f, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (!line.empty()) last = line;
    }
    // Drop the timestamp and thread id.
    if (auto p = last.find("] "); p != std::string::npos) last = last.substr(p + 2);
    return last;
}

// Starts the engine and reports whether it came up, and why not.
void StartServerAndReport() {
    const fs::path exe = g.installDir / L"AYIMEServer.exe";
    const HWND hwnd = g.hwnd;
    std::thread([exe, dir = g.installDir, dataDir = g.dataDir, hwnd] {
        auto report = [hwnd](bool ok, const std::string& error) {
            auto* msg = new std::string("{\"type\":\"engineStart\",\"ok\":" + std::string(ok ? "true" : "false") +
                                        ",\"error\":" + json::Quote(error) + "}");
            if (!PostMessageW(hwnd, WM_APP_POST, 1, reinterpret_cast<LPARAM>(msg))) delete msg;
        };
        if (FindWindowW(L"AYIME.Server", nullptr)) return report(true, "");
        std::error_code ec;
        if (!fs::exists(exe, ec)) return report(false, "找不到 AYIMEServer.exe，请重新安装月影输入法。");
        std::wstring cmd = L"\"" + exe.wstring() + L"\"";
        STARTUPINFOW si{sizeof(si)};
        PROCESS_INFORMATION pi{};
        if (!CreateProcessW(exe.c_str(), cmd.data(), nullptr, nullptr, FALSE, 0, nullptr, dir.c_str(), &si, &pi))
            return report(false, "无法启动引擎（错误 " + std::to_string(GetLastError()) + "）。");
        CloseHandle(pi.hThread);
        bool ok = false;
        std::string error;
        for (int i = 0; i < 50; ++i) {
            if (FindWindowW(L"AYIME.Server", nullptr)) { ok = true; break; }
            if (WaitForSingleObject(pi.hProcess, 200) == WAIT_OBJECT_0) {
                DWORD code = 0;
                GetExitCodeProcess(pi.hProcess, &code);
                char hex[16];
                snprintf(hex, sizeof(hex), "0x%08lX", code);
                error = "引擎启动后立即退出（代码 " + std::string(hex) + "）。";
                if (const std::string last = LastLogLine(dataDir); !last.empty()) error += "日志：" + last;
                break;
            }
        }
        if (!ok && error.empty()) error = "引擎没有响应。";
        CloseHandle(pi.hProcess);
        report(ok, error);
    }).detach();
}

// Font families of a collection, with their Chinese display names where available.
void CollectFamilies(IDWriteFontCollection* collection, std::map<std::wstring, std::wstring>& out) {
    const UINT32 count = collection->GetFontFamilyCount();
    for (UINT32 i = 0; i < count; ++i) {
        ComPtr<IDWriteFontFamily> family;
        ComPtr<IDWriteLocalizedStrings> names;
        if (FAILED(collection->GetFontFamily(i, &family)) || FAILED(family->GetFamilyNames(&names))) continue;
        auto get = [&](const wchar_t* locale) -> std::wstring {
            UINT32 index = 0, length = 0;
            BOOL exists = FALSE;
            if (FAILED(names->FindLocaleName(locale, &index, &exists)) || !exists) return L"";
            if (FAILED(names->GetStringLength(index, &length))) return L"";
            std::wstring s(length + 1, L'\0');
            if (FAILED(names->GetString(index, s.data(), length + 1))) return L"";
            s.resize(length);
            return s;
        };
        std::wstring en = get(L"en-us");
        if (en.empty()) {
            UINT32 length = 0;
            if (SUCCEEDED(names->GetStringLength(0, &length))) {
                en.assign(length + 1, L'\0');
                names->GetString(0, en.data(), length + 1);
                en.resize(length);
            }
        }
        if (en.empty() || en[0] == L'@') continue;  // vertical-writing aliases
        std::wstring zh = get(L"zh-cn");
        out[en] = zh.empty() ? en : zh;
    }
}

bool IsValidFontFile(const fs::path& filePath) {
    ComPtr<IDWriteFactory5> dwrite;
    if (FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory5),
                                   reinterpret_cast<IUnknown**>(dwrite.GetAddressOf()))))
        return true;
    ComPtr<IDWriteFontSetBuilder1> builder;
    ComPtr<IDWriteFontFile> file;
    ComPtr<IDWriteFontSet> set;
    if (FAILED(dwrite->CreateFontSetBuilder(&builder)) ||
        FAILED(dwrite->CreateFontFileReference(filePath.c_str(), nullptr, &file)) ||
        FAILED(builder->AddFontFile(file.Get())) || FAILED(builder->CreateFontSet(&set)))
        return false;
    return set->GetFontCount() > 0;
}

// "100 900" for a variable font, "" for one with a fixed weight.
std::string VariableWeights(IDWriteFontSet* set) {
    ComPtr<IDWriteFontSet1> set1;
    DWRITE_FONT_AXIS_RANGE ranges[16];
    UINT32 count = 0;
    if (!set || FAILED(set->QueryInterface(__uuidof(IDWriteFontSet1), reinterpret_cast<void**>(set1.GetAddressOf()))) ||
        FAILED(set1->GetFontAxisRanges(ranges, UINT32(std::size(ranges)), &count)))
        return "";
    for (UINT32 i = 0; i < count; ++i)
        if (ranges[i].axisTag == DWRITE_FONT_AXIS_TAG_WEIGHT && ranges[i].minValue < ranges[i].maxValue)
            return std::to_string(int(ranges[i].minValue)) + " " + std::to_string(int(ranges[i].maxValue));
    return "";
}

std::string FontsJson() {
    ComPtr<IDWriteFactory5> dwrite;
    std::map<std::wstring, std::wstring> system;
    std::string user = "[";
    if (SUCCEEDED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory5),
                                      reinterpret_cast<IUnknown**>(dwrite.GetAddressOf())))) {
        ComPtr<IDWriteFontCollection1> sys;
        if (SUCCEEDED(dwrite->GetSystemFontCollection(FALSE, &sys, FALSE))) CollectFamilies(sys.Get(), system);

        std::error_code ec;
        bool first = true;
        for (const auto& entry : fs::directory_iterator(g.userFontsDir, ec)) {
            if (!entry.is_regular_file(ec)) continue;
            std::wstring ext = entry.path().extension().wstring();
            std::transform(ext.begin(), ext.end(), ext.begin(), ::towlower);
            if (ext != L".ttf" && ext != L".otf" && ext != L".ttc" && ext != L".otc") continue;
            ComPtr<IDWriteFontSetBuilder1> builder;
            ComPtr<IDWriteFontFile> file;
            ComPtr<IDWriteFontSet> set;
            ComPtr<IDWriteFontCollection1> collection;
            std::map<std::wstring, std::wstring> families;
            if (SUCCEEDED(dwrite->CreateFontSetBuilder(&builder)) &&
                SUCCEEDED(dwrite->CreateFontFileReference(entry.path().c_str(), nullptr, &file)) &&
                SUCCEEDED(builder->AddFontFile(file.Get())) && SUCCEEDED(builder->CreateFontSet(&set)) &&
                SUCCEEDED(dwrite->CreateFontCollectionFromFontSet(set.Get(), &collection)))
                CollectFamilies(collection.Get(), families);
            const std::string weights = VariableWeights(set.Get());
            for (const auto& [en, local] : families) {
                user += (first ? "" : ",");
                user += "{\"file\":" + Q(entry.path().filename().wstring()) + ",\"family\":" + Q(en) +
                        ",\"display\":" + Q(local) + ",\"weights\":" + json::Quote(weights) + "}";
                first = false;
            }
        }
    }
    user += "]";
    std::string sys = "[";
    bool first = true;
    for (const auto& [en, local] : system) {
        sys += (first ? "" : ",");
        sys += "{\"family\":" + Q(en) + ",\"display\":" + Q(local) + "}";
        first = false;
    }
    sys += "]";
    return "\"fonts\":" + sys + ",\"userFonts\":" + user;
}

std::string StatusJson() {
    const std::string state = ObjectOrEmpty(ReadText(g.dataDir / L"state.json"));
    const bool running = FindWindowW(L"AYIME.Server", nullptr) != nullptr;
    const std::string grammar = ObjectOrEmpty(ReadText(g.dataDir / L"grammar.json"));
    // "AYW1 v18.4.5", see shared/words: the changes of 万象 that came after the package
    std::string line;
    std::getline(std::ifstream(g.dataDir / L"Rime" / L"ay_main.txt", std::ios::binary), line);
    const size_t space = line.find(' ');
    return std::string("\"state\":") + state + ",\"main\":" + json::Quote(space == line.npos ? "" : line.substr(space + 1)) +
           ",\"grammar\":" + grammar + ",\"serverRunning\":" +
           (running ? "true" : "false");
}

// One request/response on the server's control pipe (only this user can open it).
std::string Control(const std::string& request) {
    std::string buffer(64 * 1024, '\0');
    DWORD read = 0;
    if (!CallNamedPipeW(ControlPipeName().c_str(), const_cast<char*>(request.data()), DWORD(request.size()),
                        buffer.data(), DWORD(buffer.size()), &read, 1500))
        return R"({"ok":false,"error":"server"})";
    buffer.resize(read);
    return ObjectOrEmpty(buffer);
}

std::wstring InstalledVersion() {
    wchar_t buf[64];
    DWORD size = sizeof(buf);
    if (RegGetValueW(HKEY_LOCAL_MACHINE, L"Software\\AY-IME", L"Version", RRF_RT_REG_SZ | RRF_SUBKEY_WOW6464KEY,
                     nullptr, buf, &size) == ERROR_SUCCESS)
        return buf;
    return L"开发版";
}

void SendInit() {
    std::error_code ec;
    const bool bundled = fs::exists(g.installDir / L"fonts" / L"AtlanYueySansSCVariable.ttf", ec);
    std::string msg = "{\"type\":\"init\",\"settings\":" + ObjectOrEmpty(ReadText(g.dataDir / L"settings.json")) +
                      "," + FontsJson() + "," + StatusJson() + ",\"version\":" + Q(InstalledVersion()) +
                      ",\"bundledFont\":" + (bundled ? "true" : "false") + ",\"mica\":" + (g.mica ? "true" : "false") +
                      ",\"dark\":" + (g.dark ? "true" : "false") + "," + AccentJson() +
                      (g.openAi ? ",\"page\":\"ai\"" : "") + "}";
    g.openAi = false;
    Post(msg);
}

// settings.json changes under the open window when another device changed something.
void WatchSettings(HWND hwnd, HANDLE stop) {
    const fs::path file = g.dataDir / L"settings.json";
    const HANDLE change = FindFirstChangeNotificationW(g.dataDir.c_str(), FALSE, FILE_NOTIFY_CHANGE_LAST_WRITE | FILE_NOTIFY_CHANGE_FILE_NAME);
    if (change == INVALID_HANDLE_VALUE) return;
    std::string last = ReadText(file);
    const HANDLE waits[2] = {change, stop};
    while (WaitForMultipleObjects(2, waits, FALSE, INFINITE) == WAIT_OBJECT_0) {
        std::string now = ReadText(file);
        json::Value tree;
        if (now != last && json::Parse(now, tree)) {
            last = std::move(now);
            auto* out = new std::string("{\"type\":\"settings\",\"settings\":" + json::Dump(tree) + "}");
            if (!PostMessageW(hwnd, WM_APP_POST, 0, reinterpret_cast<LPARAM>(out))) delete out;
        }
        if (!FindNextChangeNotification(change)) break;
    }
    FindCloseChangeNotification(change);
}

void CopyText(const std::wstring& text) {
    if (!OpenClipboard(g.hwnd)) return;
    EmptyClipboard();
    const size_t bytes = (text.size() + 1) * sizeof(wchar_t);
    if (HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, bytes)) {
        if (void* p = GlobalLock(memory)) {
            memcpy(p, text.c_str(), bytes);
            GlobalUnlock(memory);
            if (SetClipboardData(CF_UNICODETEXT, memory)) memory = nullptr;
        }
        if (memory) GlobalFree(memory);
    }
    CloseClipboard();
}

std::wstring PickFolder() {
    ComPtr<IFileOpenDialog> dialog;
    if (FAILED(CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog)))) return {};
    DWORD options = 0;
    dialog->GetOptions(&options);
    dialog->SetOptions(options | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST);
    dialog->SetTitle(L"选择网盘的文件夹");
    ComPtr<IShellItem> item;
    PWSTR path = nullptr;
    if (FAILED(dialog->Show(g.hwnd)) || FAILED(dialog->GetResult(&item)) || FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &path))) return {};
    return TakeString(path);
}

void ImportFonts() {
    ComPtr<IFileOpenDialog> dialog;
    if (FAILED(CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog)))) return;
    const COMDLG_FILTERSPEC types[] = {{L"字体文件", L"*.ttf;*.otf;*.ttc;*.otc"}};
    dialog->SetFileTypes(1, types);
    dialog->SetTitle(L"导入字体");
    DWORD options = 0;
    dialog->GetOptions(&options);
    dialog->SetOptions(options | FOS_ALLOWMULTISELECT | FOS_FILEMUSTEXIST | FOS_FORCEFILESYSTEM);
    if (FAILED(dialog->Show(g.hwnd))) return;
    ComPtr<IShellItemArray> items;
    if (FAILED(dialog->GetResults(&items))) return;
    DWORD count = 0;
    items->GetCount(&count);
    std::error_code ec;
    fs::create_directories(g.userFontsDir, ec);
    int skipped = 0;
    for (DWORD i = 0; i < count; ++i) {
        ComPtr<IShellItem> item;
        PWSTR path = nullptr;
        if (FAILED(items->GetItemAt(i, &item)) || FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &path))) continue;
        const fs::path src = TakeString(path);
        if (!IsValidFontFile(src)) {
            ++skipped;
            continue;
        }
        fs::copy_file(src, g.userFontsDir / src.filename(), fs::copy_options::overwrite_existing, ec);
        if (ec) ++skipped;
    }
    std::string err = skipped ? ",\"fontError\":\"部分文件不是有效字体或无法复制\"" : "";
    Post("{\"type\":\"fonts\"," + FontsJson() + err + "}");
}

void RemoveFont(const std::wstring& name) {
    // Only plain file names inside the user font folder.
    if (name.empty() || name.find_first_of(L"\\/:") != std::wstring::npos || name == L"." || name == L"..") return;
    std::error_code ec;
    const bool removed = fs::remove(g.userFontsDir / name, ec);
    std::string err;
    if (!removed && ec) err = ",\"fontError\":\"该字体正被使用，请先切换其他字体后重试\"";
    Post("{\"type\":\"fonts\"," + FontsJson() + err + "}");
}

// The page draws the window buttons and the draggable top, since there is no title bar.
void WindowCommand(const std::string& op) {
    if (op == "close") {
        PostMessageW(g.hwnd, WM_CLOSE, 0, 0);
    } else if (op == "minimize") {
        ShowWindow(g.hwnd, SW_MINIMIZE);
    } else if (op == "maximize") {
        ShowWindow(g.hwnd, IsZoomed(g.hwnd) ? SW_RESTORE : SW_MAXIMIZE);
    } else {
        const int hit = op == "drag"      ? HTCAPTION
                        : op == "top"      ? HTTOP
                        : op == "topLeft"  ? HTTOPLEFT
                        : op == "topRight" ? HTTOPRIGHT
                                           : 0;
        if (!hit || GetAsyncKeyState(GetSystemMetrics(SM_SWAPBUTTON) ? VK_RBUTTON : VK_LBUTTON) >= 0) return;
        POINT pt{};
        GetCursorPos(&pt);
        ReleaseCapture();
        // Posted, so that WebView2's message handler does not wait for the drag to end.
        PostMessageW(g.hwnd, WM_NCLBUTTONDOWN, WPARAM(hit), MAKELPARAM(pt.x, pt.y));
    }
}

void PostWindowState(bool active) {
    Post(std::string("{\"type\":\"window\",\"zoomed\":") + (IsZoomed(g.hwnd) ? "true" : "false") + ",\"active\":" +
         (active ? "true" : "false") + "}");
}

void HandleMessage(const std::wstring& raw) {
    json::Value msg;
    if (!json::Parse(WideToUtf8(raw), msg) || msg.type != json::Value::Type::Object) return;
    auto str = [&](const char* key) {
        const json::Value* v = msg.get(key);
        return v ? v->asString("") : std::string();
    };
    const std::string cmd = str("cmd");
    if (cmd == "init") {
        SendInit();
    } else if (cmd == "save") {
        // Only what was changed in this window: the engine writes there too, what other devices changed.
        json::Value tree, changes;
        if (msg.get("changes")) changes = *msg.get("changes");
        if (!json::Parse(ReadText(g.dataDir / L"settings.json"), tree) || tree.type != json::Value::Type::Object)
            tree = msg.get("settings") ? *msg.get("settings") : json::Obj();
        for (const auto& [path, value] : changes.object) prefs::Set(tree, path, value);
        const bool ok = WriteTextAtomic(g.dataDir / L"settings.json", json::Pretty(tree));
        Post(std::string("{\"type\":\"saved\",\"ok\":") + (ok ? "true" : "false") + "}");
    } else if (cmd == "window") {
        WindowCommand(str("op"));
    } else if (cmd == "status") {
        Post("{\"type\":\"status\"," + StatusJson() + "}");
    } else if (cmd == "deploy") {
        RunServer(L"/deploy");
    } else if (cmd == "hotwords") {
        RunServer(L"/hotwords");
    } else if (cmd == "firewall") {
        // Windows asks for permission first.
        ShellExecuteW(g.hwnd, L"runas", (g.installDir / L"AYIMEServer.exe").c_str(), L"/firewall", g.installDir.c_str(), SW_HIDE);
    } else if (cmd == "startServer") {
        StartServerAndReport();
    } else if (cmd == "openLogs") {
        std::error_code ec;
        const fs::path logs = g.dataDir / L"Logs";
        fs::create_directories(logs, ec);
        if (fs::is_directory(logs, ec)) OpenExternal(logs.wstring(), L"explore");
    } else if (cmd == "sync") {
        const std::string op = str("op");
        if (op != "status" && op != "pair" && op != "cancelPair" && op != "remove" && op != "rename") return;
        std::string request = "{\"cmd\":" + json::Quote("sync." + op);
        if (op == "remove" || op == "rename") request += ",\"id\":" + json::Quote(str("id"));
        if (op == "rename") request += ",\"name\":" + json::Quote(str("name"));
        request += "}";
        const HWND hwnd = g.hwnd;
        std::thread([hwnd, op, request] {
            auto* out = new std::string("{\"type\":\"sync\",\"op\":" + json::Quote(op) + ",\"result\":" +
                                        Control(request) + "}");
            if (!PostMessageW(hwnd, WM_APP_POST, 0, reinterpret_cast<LPARAM>(out))) delete out;
        }).detach();
    } else if (cmd == "ai") {
        static const char* const kOps[] = {"get", "save", "models", "remove", "use", "target", "test", "signin",
                                           "signinCancel", "signout", "accountModels", "accountModel"};
        const std::string op = str("op");
        if (std::none_of(std::begin(kOps), std::end(kOps), [&](const char* known) { return op == known; })) return;
        json::Value request = json::Obj();
        request.object["cmd"] = json::Str("ai." + op);
        if (msg.get("id")) request.object["id"] = json::Str(str("id"));
        if (msg.get("service")) request.object["service"] = *msg.get("service");
        const HWND hwnd = g.hwnd;
        const int seq = msg.get("seq") ? int(msg.get("seq")->asNumber(0)) : 0;
        std::thread([hwnd, op, seq, request = json::Dump(request)] {
            const std::string answer = Control(request);
            json::Value parsed;
            if (op == "signin" && json::Parse(answer, parsed)) {
                const std::wstring url = Utf8ToWide(json::Text(parsed, "open"));
                if (IsAllowedExternalUrl(url)) {
                    const HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
                    OpenExternal(url);
                    if (SUCCEEDED(com)) CoUninitialize();
                }
            }
            auto* out = new std::string("{\"type\":\"ai\",\"seq\":" + std::to_string(seq) + ",\"result\":" + answer + "}");
            if (!PostMessageW(hwnd, WM_APP_POST, 0, reinterpret_cast<LPARAM>(out))) delete out;
        }).detach();
    } else if (cmd == "cloud") {
        static const char* const kOps[] = {"get", "connect", "signin", "signinCancel", "disconnect", "again", "on", "now", "pick"};
        const std::string op = str("op");
        if (std::none_of(std::begin(kOps), std::end(kOps), [&](const char* known) { return op == known; })) return;
        const int seq = msg.get("seq") ? int(msg.get("seq")->asNumber(0)) : 0;
        const std::string head = "{\"type\":\"cloud\",\"seq\":" + std::to_string(seq) + ",\"result\":";
        if (op == "pick") {
            Post(head + "{\"folder\":" + json::Quote(WideToUtf8(PickFolder())) + "}}");
            return;
        }
        json::Value request = json::Obj();
        request.object["cmd"] = json::Str("cloud." + op);
        for (const char* field : {"id", "kind", "url", "user", "pass", "folder", "password", "on"})
            if (msg.get(field)) request.object[field] = *msg.get(field);
        const HWND hwnd = g.hwnd;
        std::thread([hwnd, op, head, request = json::Dump(request)] {
            std::string answer = Control(request);
            json::Value parsed;
            if (op == "signin" && json::Parse(answer, parsed)) {
                const std::wstring url = Utf8ToWide(json::Text(parsed, "url"));
                if (IsAllowedExternalUrl(url)) {
                    const HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
                    OpenExternal(url);
                    if (SUCCEEDED(com)) CoUninitialize();
                }
            }
            auto* out = new std::string(head + answer + "}");
            if (!PostMessageW(hwnd, WM_APP_POST, 0, reinterpret_cast<LPARAM>(out))) delete out;
        }).detach();
    } else if (cmd == "copy") {
        CopyText(Utf8ToWide(str("text")));
    } else if (cmd == "importFont") {
        ImportFonts();
    } else if (cmd == "removeFont") {
        RemoveFont(Utf8ToWide(str("file")));
    } else if (cmd == "open") {
        const std::string target = str("target");
        std::error_code ec;
        if (target == "userFolder") {
            const fs::path dir = g.dataDir / L"Rime";
            fs::create_directories(dir, ec);
            if (fs::is_directory(dir, ec)) OpenExternal(dir.wstring(), L"explore");
        } else if (target == "fontsFolder") {
            fs::create_directories(g.userFontsDir, ec);
            if (fs::is_directory(g.userFontsDir, ec)) OpenExternal(g.userFontsDir.wstring(), L"explore");
        } else if (target == "inputSettings") {
            OpenExternal(L"ms-settings:regionlanguage");
        } else if (target == "url") {
            const std::wstring url = Utf8ToWide(str("url"));
            if (IsAllowedExternalUrl(url)) OpenExternal(url);
        }
    }
}

// ---------------------------------------------------------------- WebView2

void ResizeWebView() {
    if (!g.controller) return;
    RECT rc;
    GetClientRect(g.hwnd, &rc);
    g.controller->put_Bounds(rc);
}

HRESULT OnController(HRESULT hr, ICoreWebView2Controller* controller) {
    if (FAILED(hr) || !controller) return hr;
    g.controller = controller;
    g.controller->get_CoreWebView2(&g.webview);
    UpdateWebViewBackground();

    ComPtr<ICoreWebView2Settings> settings;
    if (SUCCEEDED(g.webview->get_Settings(&settings))) {
#ifdef NDEBUG
        settings->put_AreDevToolsEnabled(FALSE);
#endif
        settings->put_AreDefaultContextMenusEnabled(FALSE);
        settings->put_AreHostObjectsAllowed(FALSE);
        settings->put_IsBuiltInErrorPageEnabled(FALSE);
        settings->put_IsStatusBarEnabled(FALSE);
        settings->put_IsZoomControlEnabled(FALSE);
        ComPtr<ICoreWebView2Settings3> settings3;
        if (SUCCEEDED(settings->QueryInterface(IID_ICoreWebView2Settings3, reinterpret_cast<void**>(settings3.GetAddressOf()))))
            settings3->put_AreBrowserAcceleratorKeysEnabled(FALSE);
        ComPtr<ICoreWebView2Settings4> settings4;
        if (SUCCEEDED(settings->QueryInterface(IID_ICoreWebView2Settings4, reinterpret_cast<void**>(settings4.GetAddressOf())))) {
            settings4->put_IsGeneralAutofillEnabled(FALSE);
            settings4->put_IsPasswordAutosaveEnabled(FALSE);
        }
    }

    ComPtr<ICoreWebView2_3> webview3;
    if (SUCCEEDED(g.webview->QueryInterface(IID_ICoreWebView2_3, reinterpret_cast<void**>(webview3.GetAddressOf())))) {
        // Scope each virtual host to only the subfolder it needs (never expose binaries/data).
        webview3->SetVirtualHostNameToFolderMapping(kHost, (g.installDir / L"settings").c_str(),
                                                    COREWEBVIEW2_HOST_RESOURCE_ACCESS_KIND_DENY_CORS);
        webview3->SetVirtualHostNameToFolderMapping(kFontsHost, (g.installDir / L"fonts").c_str(),
                                                    COREWEBVIEW2_HOST_RESOURCE_ACCESS_KIND_ALLOW);
        webview3->SetVirtualHostNameToFolderMapping(kLegalHost, (g.installDir / L"legal").c_str(),
                                                    COREWEBVIEW2_HOST_RESOURCE_ACCESS_KIND_ALLOW);
        std::error_code ec;
        fs::create_directories(g.userFontsDir, ec);
        webview3->SetVirtualHostNameToFolderMapping(kUserFontsHost, g.userFontsDir.c_str(),
                                                    COREWEBVIEW2_HOST_RESOURCE_ACCESS_KIND_ALLOW);
    }

    EventRegistrationToken token{};
    g.webview->add_WebMessageReceived(
        Callback<ICoreWebView2WebMessageReceivedEventHandler>(
            IID_ICoreWebView2WebMessageReceivedEventHandler,
            [](ICoreWebView2*, ICoreWebView2WebMessageReceivedEventArgs* args) -> HRESULT {
                LPWSTR json = nullptr;
                if (SUCCEEDED(args->get_WebMessageAsJson(&json))) HandleMessage(TakeString(json));
                return S_OK;
            }).Get(),
        &token);

    // Stay on our own page; allow-listed links open in the default browser.
    g.webview->add_NavigationStarting(
        Callback<ICoreWebView2NavigationStartingEventHandler>(
            IID_ICoreWebView2NavigationStartingEventHandler,
            [](ICoreWebView2*, ICoreWebView2NavigationStartingEventArgs* args) -> HRESULT {
                LPWSTR uri = nullptr;
                args->get_Uri(&uri);
                const std::wstring url = TakeString(uri);
                if (url.rfind(L"https://ayime.local/", 0) != 0) {
                    args->put_Cancel(TRUE);
                    if (IsAllowedExternalUrl(url)) OpenExternal(url);
                }
                return S_OK;
            }).Get(),
        &token);
    g.webview->add_NewWindowRequested(
        Callback<ICoreWebView2NewWindowRequestedEventHandler>(
            IID_ICoreWebView2NewWindowRequestedEventHandler,
            [](ICoreWebView2*, ICoreWebView2NewWindowRequestedEventArgs* args) -> HRESULT {
                LPWSTR uri = nullptr;
                args->get_Uri(&uri);
                const std::wstring url = TakeString(uri);
                if (IsAllowedExternalUrl(url)) OpenExternal(url);
                args->put_Handled(TRUE);
                return S_OK;
            }).Get(),
        &token);

    ResizeWebView();
    g.webview->Navigate(kStartUrl);
    return S_OK;
}

HRESULT OnEnvironment(HRESULT hr, ICoreWebView2Environment* env) {
    if (FAILED(hr) || !env) {
        const int choice = MessageBoxW(g.hwnd,
                                       L"设置界面需要 Microsoft Edge WebView2 运行时（Windows 11 已自带）。\n\n"
                                       L"是否打开微软官网下载？",
                                       kTitle, MB_YESNO | MB_ICONINFORMATION);
        if (choice == IDYES) OpenExternal(kRuntimeUrl);
        DestroyWindow(g.hwnd);
        return S_OK;
    }
    g.env = env;
    return env->CreateCoreWebView2Controller(
        g.hwnd, Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
                    IID_ICoreWebView2CreateCoreWebView2ControllerCompletedHandler, OnController)
                    .Get());
}

void CreateWebView() {
    const fs::path userData = KnownFolder(FOLDERID_LocalAppData) / L"AY-IME" / L"WebView2";
    HRESULT hr = CreateCoreWebView2EnvironmentWithOptions(
        nullptr, userData.c_str(), nullptr,
        Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
            IID_ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler, OnEnvironment)
            .Get());
    if (FAILED(hr)) OnEnvironment(hr, nullptr);
}

// ---------------------------------------------------------------- window

LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    switch (msg) {
        case WM_CREATE: {
            g.hwnd = hwnd;
            const WTA_OPTIONS noCaption{WTNCA_NODRAWCAPTION | WTNCA_NODRAWICON, WTNCA_NODRAWCAPTION | WTNCA_NODRAWICON};
            SetWindowThemeAttribute(hwnd, WTA_NONCLIENT, const_cast<WTA_OPTIONS*>(&noCaption), sizeof(noCaption));
            SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                         SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
            ApplyFrame();
            CreateWebView();
            return 0;
        }
        case WM_NCCALCSIZE:
            if (wp) {
                // No title bar. The borders at the sides and the bottom stay, for resizing.
                RECT& client = reinterpret_cast<NCCALCSIZE_PARAMS*>(lp)->rgrc[0];
                const LONG top = client.top;
                const LRESULT result = DefWindowProcW(hwnd, msg, wp, lp);
                client.top = top;
                if (IsZoomed(hwnd)) {   // a maximized window hangs over the screen by its borders
                    const UINT dpi = GetDpiForWindow(hwnd);
                    client.top += GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi) +
                                  GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
                }
                return result;
            }
            break;
        case WM_SIZE:
            ResizeWebView();
            if (g.controller) g.controller->put_IsVisible(wp != SIZE_MINIMIZED);
            if (wp != SIZE_MINIMIZED) PostWindowState(GetForegroundWindow() == hwnd);
            return 0;
        case WM_MOVE:
            if (g.controller) g.controller->NotifyParentWindowPositionChanged();
            return 0;
        case WM_DPICHANGED: {
            const RECT* r = reinterpret_cast<const RECT*>(lp);
            SetWindowPos(hwnd, nullptr, r->left, r->top, r->right - r->left, r->bottom - r->top,
                         SWP_NOZORDER | SWP_NOACTIVATE);
            return 0;
        }
        case WM_GETMINMAXINFO: {
            UINT dpi = GetDpiForWindow(hwnd);
            if (!dpi) dpi = 96;
            auto* mmi = reinterpret_cast<MINMAXINFO*>(lp);
            mmi->ptMinTrackSize.x = MulDiv(kMinWidth, int(dpi), 96);
            mmi->ptMinTrackSize.y = MulDiv(kMinHeight, int(dpi), 96);
            return 0;
        }
        case WM_SETTINGCHANGE:
            if (lp && wcscmp(reinterpret_cast<const wchar_t*>(lp), L"ImmersiveColorSet") == 0) {
                ApplyFrame();
                Post(std::string("{\"type\":\"theme\",\"dark\":") + (g.dark ? "true" : "false") + ",\"mica\":" +
                     (g.mica ? "true" : "false") + "," + AccentJson() + "}");
            }
            return 0;
        case WM_DWMCOLORIZATIONCOLORCHANGED:
            Post(std::string("{\"type\":\"theme\",\"dark\":") + (g.dark ? "true" : "false") + "," + AccentJson() + "}");
            return 0;
        case WM_ACTIVATE:
            // The transparency setting or battery saver may have changed meanwhile.
            if (LOWORD(wp) != WA_INACTIVE && g.effects != Backdrop::Enabled())
                SendMessageW(hwnd, WM_SETTINGCHANGE, 0, reinterpret_cast<LPARAM>(L"ImmersiveColorSet"));
            PostWindowState(LOWORD(wp) != WA_INACTIVE);
            // Refresh status (hot words, engine) whenever the window comes back.
            if (LOWORD(wp) != WA_INACTIVE) Post("{\"type\":\"status\"," + StatusJson() + "}");
            return 0;
        case WM_APP_POST: {
            std::unique_ptr<std::string> json(reinterpret_cast<std::string*>(lp));
            if (json) Post(*json);
            if (wp) Post("{\"type\":\"status\"," + StatusJson() + "}");
            return 0;
        }
        case WM_APP_PAGE:
            Post("{\"type\":\"page\",\"page\":\"ai\"}");
            return 0;
        case WM_ERASEBKGND:
            return 1;
        case WM_PAINT: {
            // Black is "transparent" where the frame extends into the client area (the system's
            // acrylic shows through); our own glass covers whatever is painted here.
            PAINTSTRUCT ps;
            HDC dc = BeginPaint(hwnd, &ps);
            const COLORREF bg = g.systemBackdrop && g.mica ? RGB(0, 0, 0) : (g.dark ? RGB(15, 16, 18) : RGB(245, 245, 247));
            HBRUSH brush = CreateSolidBrush(bg);
            FillRect(dc, &ps.rcPaint, brush);
            DeleteObject(brush);
            EndPaint(hwnd, &ps);
            return 0;
        }
        case WM_DESTROY:
            g.controller.Reset();
            g.webview.Reset();
            g.env.Reset();
            g.glass.reset();
            PostQuitMessage(0);
            return 0;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

fs::path ModuleDir(HINSTANCE instance) {
    wchar_t path[MAX_PATH * 2];
    GetModuleFileNameW(instance, path, DWORD(std::size(path)));
    return fs::path(path).parent_path();
}
}  // namespace

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR arguments, int show) {
    SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_APPLICATION_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
    SetDllDirectoryW(L"");

    const bool ai = arguments && wcsstr(arguments, L"/page ai");   // opened to set up translation
    g.openAi = ai;

    // One settings window at a time.
    HANDLE single = CreateMutexW(nullptr, TRUE, L"Local\\AYIME.Settings");
    if (GetLastError() == ERROR_ALREADY_EXISTS) {
        if (HWND existing = FindWindowW(kClass, nullptr)) {
            if (IsIconic(existing)) ShowWindow(existing, SW_RESTORE);
            SetForegroundWindow(existing);
            if (ai) PostMessageW(existing, WM_APP_PAGE, 0, 0);
        }
        if (single) CloseHandle(single);
        return 0;
    }

    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) {
        if (single) CloseHandle(single);
        return 1;
    }

    g.instance = instance;
    g.installDir = ModuleDir(instance);
    std::error_code ec;
    if (!fs::exists(g.installDir / L"settings" / L"index.html", ec) &&
        fs::exists(g.installDir.parent_path() / L"settings", ec))
        g.installDir = g.installDir.parent_path();
    g.dataDir = KnownFolder(FOLDERID_RoamingAppData) / L"AY-IME";
    g.userFontsDir = g.dataDir / L"Fonts";

    WNDCLASSEXW wc{sizeof(wc)};
    wc.lpfnWndProc = WndProc;
    wc.hInstance = instance;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.lpszClassName = kClass;
    wc.hIcon = LoadIconW(instance, MAKEINTRESOURCEW(IDI_AYIME));
    wc.hIconSm = static_cast<HICON>(LoadImageW(instance, MAKEINTRESOURCEW(IDI_AYIME), IMAGE_ICON,
                                               GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_SHARED));
    RegisterClassExW(&wc);

    // Centre on the monitor under the cursor, sized for its DPI.
    POINT cursor{};
    GetCursorPos(&cursor);
    HMONITOR monitor = MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST);
    MONITORINFO mi{sizeof(mi)};
    GetMonitorInfoW(monitor, &mi);
    UINT dpiX = 96, dpiY = 96;
    using GetDpiForMonitorFn = HRESULT(WINAPI*)(HMONITOR, int, UINT*, UINT*);
    if (HMODULE shcore = LoadLibraryW(L"shcore.dll")) {
        if (auto fn = reinterpret_cast<GetDpiForMonitorFn>(reinterpret_cast<void*>(GetProcAddress(shcore, "GetDpiForMonitor"))))
            fn(monitor, 0, &dpiX, &dpiY);
        FreeLibrary(shcore);
    }
    const RECT work = mi.rcWork;
    const int w = std::min<int>(MulDiv(kWidth, int(dpiX), 96), work.right - work.left);
    const int h = std::min<int>(MulDiv(kHeight, int(dpiY), 96), work.bottom - work.top);
    const int x = work.left + (work.right - work.left - w) / 2;
    const int y = work.top + (work.bottom - work.top - h) / 2;

    // Without WS_SYSMENU: DWM would draw its own window buttons through the glass.
    HWND hwnd = CreateWindowExW(0, kClass, kTitle, WS_OVERLAPPEDWINDOW & ~WS_SYSMENU, x, y, w, h, nullptr,
                                nullptr, instance, nullptr);
    if (!hwnd) {
        CoUninitialize();
        if (single) CloseHandle(single);
        return 1;
    }
    ShowWindow(hwnd, show);
    UpdateWindow(hwnd);
    const HANDLE stop = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    std::thread watcher(WatchSettings, hwnd, stop);

    MSG msg;
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
    SetEvent(stop);
    watcher.join();
    CloseHandle(stop);
    CoUninitialize();
    if (single) CloseHandle(single);
    return 0;
}
