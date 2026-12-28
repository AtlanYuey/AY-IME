#include "LangBarButton.h"

#include <olectl.h>

#include <algorithm>
#include <cstring>

#include "TextService.h"

namespace ayime::tsf {
namespace {
enum MenuId : UINT { kMenuToggle = 1, kMenuTraditional, kMenuSettings, kMenuTranslate };

bool TaskbarIsLight() {
    DWORD value = 0, size = sizeof(value);
    if (RegGetValueW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
                     L"SystemUsesLightTheme", RRF_RT_REG_DWORD, nullptr, &value, &size) != ERROR_SUCCESS)
        return false;
    return value != 0;
}

// Draws 中 / 繁 / 英 / 西 / 译 as an anti-aliased glyph in the taskbar's text colour.
HICON MakeModeIcon(const wchar_t* glyph) {
    const int size = std::max(16, GetSystemMetrics(SM_CXSMICON));
    BITMAPINFO bmi{};
    bmi.bmiHeader.biSize = sizeof(bmi.bmiHeader);
    bmi.bmiHeader.biWidth = size;
    bmi.bmiHeader.biHeight = -size;   // top-down
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    bmi.bmiHeader.biCompression = BI_RGB;

    HDC screen = GetDC(nullptr);
    HDC dc = screen ? CreateCompatibleDC(screen) : nullptr;
    void* bits = nullptr;
    HBITMAP color = screen ? CreateDIBSection(screen, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0) : nullptr;
    if (screen) ReleaseDC(nullptr, screen);
    if (!dc || !color || !bits) {
        if (dc) DeleteDC(dc);
        if (color) DeleteObject(color);
        return nullptr;
    }
    HGDIOBJ oldBitmap = SelectObject(dc, color);
    std::memset(bits, 0, size_t(size) * size * 4);

    // White on black first; the brightness becomes the alpha channel below.
    HFONT font = CreateFontW(-MulDiv(size, 15, 16), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                             OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, ANTIALIASED_QUALITY, DEFAULT_PITCH,
                             L"Microsoft YaHei UI");
    HGDIOBJ oldFont = font ? SelectObject(dc, font) : nullptr;
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, RGB(255, 255, 255));
    RECT rc{0, 0, size, size};
    DrawTextW(dc, glyph, 1, &rc, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
    GdiFlush();
    if (oldFont) SelectObject(dc, oldFont);
    if (font) DeleteObject(font);

    const bool light = TaskbarIsLight();
    const BYTE fg = light ? 0x1C : 0xFF;
    auto* px = static_cast<BYTE*>(bits);
    for (int i = 0; i < size * size; ++i) {
        BYTE* p = px + i * 4;
        const BYTE a = p[0] > p[1] ? (p[0] > p[2] ? p[0] : p[2]) : (p[1] > p[2] ? p[1] : p[2]);
        const BYTE c = BYTE(fg * a / 255);   // premultiplied
        p[0] = p[1] = p[2] = c;
        p[3] = a;
    }
    SelectObject(dc, oldBitmap);
    DeleteDC(dc);

    // 1bpp AND mask must be zeroed (0 = use 32-bit alpha channel, never uninitialized heap).
    const size_t maskStride = size_t((size + 15) / 16) * 2;
    std::vector<BYTE> maskBits(maskStride * size_t(size), 0);
    HBITMAP mask = CreateBitmap(size, size, 1, 1, maskBits.data());
    ICONINFO ii{};
    ii.fIcon = TRUE;
    ii.hbmColor = color;
    ii.hbmMask = mask;
    HICON icon = mask ? CreateIconIndirect(&ii) : nullptr;
    DeleteObject(color);
    if (mask) DeleteObject(mask);
    return icon;
}
}  // namespace

LangBarButton::LangBarButton(TextService* service) : service_(service) { DllAddRef(); }

LangBarButton::~LangBarButton() {
    sinks_.clear();
    DllRelease();
}

STDMETHODIMP LangBarButton::QueryInterface(REFIID riid, void** ppv) {
    if (!ppv) return E_POINTER;
    if (riid == IID_IUnknown || riid == __uuidof(ITfLangBarItem) || riid == __uuidof(ITfLangBarItemButton)) {
        *ppv = static_cast<ITfLangBarItemButton*>(this);
    } else if (riid == __uuidof(ITfSource)) {
        *ppv = static_cast<ITfSource*>(this);
    } else {
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    AddRef();
    return S_OK;
}

STDMETHODIMP LangBarButton::GetInfo(TF_LANGBARITEMINFO* info) {
    if (!info) return E_INVALIDARG;
    *info = TF_LANGBARITEMINFO{};
    info->clsidService = kClsid;
    info->guidItem = kGuidLbiInputMode;
    info->dwStyle = TF_LBI_STYLE_BTN_BUTTON | TF_LBI_STYLE_SHOWNINTRAY;
    info->ulSort = 0;
    wcsncpy_s(info->szDescription, L"中/英", _TRUNCATE);
    return S_OK;
}

STDMETHODIMP LangBarButton::GetStatus(DWORD* status) {
    if (!status) return E_INVALIDARG;
    *status = 0;
    return S_OK;
}

STDMETHODIMP LangBarButton::Show(BOOL) { return E_NOTIMPL; }

STDMETHODIMP LangBarButton::GetTooltipString(BSTR* tip) {
    if (!tip) return E_INVALIDARG;
    const wchar_t* text = spanish_       ? L"西班牙文模式（左键切回中文，右键菜单）"
                          : ascii_       ? L"英文模式（左键切换，右键菜单）"
                          : translate_   ? L"中文模式，AI 翻译已打开（左键切换，右键菜单）"
                          : traditional_ ? L"中文繁体模式（左键切换，右键菜单）"
                                         : L"中文模式（左键切换，右键菜单）";
    *tip = SysAllocString(text);
    return *tip ? S_OK : E_OUTOFMEMORY;
}

STDMETHODIMP LangBarButton::OnClick(TfLBIClick click, POINT pt, const RECT*) {
    if (!service_) return S_OK;
    if (click == TF_LBI_CLK_LEFT) service_->ToggleAsciiMode();
    else ShowMenu(pt);
    return S_OK;
}

STDMETHODIMP LangBarButton::InitMenu(ITfMenu* menu) {
    if (!menu) return E_INVALIDARG;
    const wchar_t* toggle = ascii_ ? L"切换到中文" : L"切换到英文";
    menu->AddMenuItem(kMenuToggle, 0, nullptr, nullptr, toggle, ULONG(wcslen(toggle)), nullptr);
    menu->AddMenuItem(kMenuTraditional, traditional_ ? TF_LBMENUF_CHECKED : 0, nullptr, nullptr, L"繁体输出", 4, nullptr);
    menu->AddMenuItem(kMenuTranslate, translate_ ? TF_LBMENUF_CHECKED : 0, nullptr, nullptr, L"AI 翻译", 5, nullptr);
    menu->AddMenuItem(0, TF_LBMENUF_SEPARATOR, nullptr, nullptr, nullptr, 0, nullptr);
    menu->AddMenuItem(kMenuSettings, 0, nullptr, nullptr, L"设置…", 3, nullptr);
    return S_OK;
}

STDMETHODIMP LangBarButton::OnMenuSelect(UINT id) {
    if (!service_) return S_OK;
    switch (id) {
        case kMenuToggle: service_->ToggleAsciiMode(); break;
        case kMenuTraditional: service_->ToggleTraditional(); break;
        case kMenuTranslate: service_->ToggleTranslate(); break;
        case kMenuSettings: service_->OpenSettings(); break;
    }
    return S_OK;
}

STDMETHODIMP LangBarButton::GetIcon(HICON* icon) {
    if (!icon) return E_INVALIDARG;
    *icon = MakeModeIcon(Glyph());   // the caller destroys it
    return *icon ? S_OK : E_FAIL;
}

STDMETHODIMP LangBarButton::GetText(BSTR* text) {
    if (!text) return E_INVALIDARG;
    *text = SysAllocString(Glyph());
    return *text ? S_OK : E_OUTOFMEMORY;
}

STDMETHODIMP LangBarButton::AdviseSink(REFIID riid, IUnknown* sink, DWORD* cookie) {
    if (!sink || !cookie) return E_INVALIDARG;
    if (riid != __uuidof(ITfLangBarItemSink)) return CONNECT_E_CANNOTCONNECT;
    Microsoft::WRL::ComPtr<ITfLangBarItemSink> typed;
    if (FAILED(sink->QueryInterface(IID_PPV_ARGS(&typed))) || !typed) return E_NOINTERFACE;
    const DWORD c = nextCookie_++;
    sinks_.emplace_back(c, std::move(typed));
    *cookie = c;
    return S_OK;
}

STDMETHODIMP LangBarButton::UnadviseSink(DWORD cookie) {
    auto it = std::find_if(sinks_.begin(), sinks_.end(), [&](const auto& p) { return p.first == cookie; });
    if (it == sinks_.end()) return CONNECT_E_NOCONNECTION;
    sinks_.erase(it);
    return S_OK;
}

void LangBarButton::NotifySinks(DWORD flags) {
    // Copy so a sink callback can safely unadvise during notification.
    auto copy = sinks_;
    for (auto& [_, sink] : copy) {
        if (sink) sink->OnUpdate(flags);
    }
}

void LangBarButton::SetAscii(bool ascii) {
    if (ascii == ascii_) return;
    ascii_ = ascii;
    NotifySinks(TF_LBI_ICON | TF_LBI_TEXT | TF_LBI_TOOLTIP);
}

void LangBarButton::SetTraditional(bool traditional) {
    if (traditional == traditional_) return;
    traditional_ = traditional;
    NotifySinks(TF_LBI_ICON | TF_LBI_TEXT | TF_LBI_TOOLTIP);
}

void LangBarButton::SetTranslate(bool translate) {
    if (translate == translate_) return;
    translate_ = translate;
    NotifySinks(TF_LBI_ICON | TF_LBI_TEXT | TF_LBI_TOOLTIP);
}

void LangBarButton::SetSpanish(bool spanish) {
    if (spanish == spanish_) return;
    spanish_ = spanish;
    NotifySinks(TF_LBI_ICON | TF_LBI_TEXT | TF_LBI_TOOLTIP);
}

const wchar_t* LangBarButton::Glyph() const {
    return spanish_ ? L"西" : ascii_ ? L"英" : translate_ ? L"译" : traditional_ ? L"繁" : L"中";
}

void LangBarButton::ShowMenu(POINT pt) {
    if (service_ && service_->ShowMenu(pt)) return;
    HMENU menu = CreatePopupMenu();
    AppendMenuW(menu, MF_STRING, kMenuToggle, ascii_ ? L"切换到中文" : L"切换到英文");
    AppendMenuW(menu, MF_STRING | (traditional_ ? MF_CHECKED : 0), kMenuTraditional, L"繁体输出");
    AppendMenuW(menu, MF_STRING | (translate_ ? MF_CHECKED : 0), kMenuTranslate, L"AI 翻译");
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, kMenuSettings, L"设置…");
    // A menu needs an owner window that can take the foreground.
    HWND owner = CreateWindowExW(WS_EX_TOOLWINDOW, L"STATIC", L"", WS_POPUP, pt.x, pt.y, 0, 0, nullptr, nullptr,
                                 g_module, nullptr);
    if (owner) {
        SetForegroundWindow(owner);
        const UINT id = UINT(TrackPopupMenuEx(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON | TPM_BOTTOMALIGN,
                                              pt.x, pt.y, owner, nullptr));
        PostMessageW(owner, WM_NULL, 0, 0);
        DestroyWindow(owner);
        if (id) OnMenuSelect(id);
    }
    DestroyMenu(menu);
}

}  // namespace ayime::tsf
