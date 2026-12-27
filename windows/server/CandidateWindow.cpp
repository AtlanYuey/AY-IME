#include "CandidateWindow.h"

#include <shellscalingapi.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>

#include "../common/Accent.h"
#include "../common/Utf.h"
#include "Log.h"

namespace ayime {
namespace fs = std::filesystem;

namespace {
constexpr wchar_t kClassName[] = L"AYIME.Candidates";
constexpr UINT_PTR kAnimTimer = 1;
constexpr UINT_PTR kTipTimer = 2;
constexpr ULONGLONG kAnimMs = 110;
constexpr wchar_t kDefaultFamily[] = L"AtlanYuey Sans SC Variable";    // fontFamily "system"
constexpr wchar_t kRoundedFamily[] = L"AtlanYuey Sans R SC Variable";  // fontFamily "rounded"
constexpr wchar_t kWindowsFamily[] = L"Microsoft YaHei UI";            // fontFamily "os", and the fallback

D2D1_COLOR_F Rgba(float r, float g, float b, float a = 1) { return D2D1::ColorF(r, g, b, a); }

D2D1_COLOR_F FromColorRef(COLORREF c, float a = 1.f) {
    return Rgba(GetRValue(c) / 255.f, GetGValue(c) / 255.f, GetBValue(c) / 255.f, a);
}

D2D1_COLOR_F FromHex(const std::string& hex, bool& ok) {
    ok = false;
    std::string s = hex;
    if (!s.empty() && s[0] == '#') s.erase(0, 1);
    if (s.size() != 6) return {};
    unsigned v = 0;
    for (char c : s) {
        v <<= 4;
        if (c >= '0' && c <= '9') v |= unsigned(c - '0');
        else if (c >= 'a' && c <= 'f') v |= unsigned(c - 'a' + 10);
        else if (c >= 'A' && c <= 'F') v |= unsigned(c - 'A' + 10);
        else return {};
    }
    ok = true;
    return Rgba(((v >> 16) & 255) / 255.f, ((v >> 8) & 255) / 255.f, (v & 255) / 255.f);
}

float RelativeLuminance(const D2D1_COLOR_F& c) {
    auto lin = [](float v) { return v <= 0.03928f ? (v / 12.92f) : std::pow((v + 0.055f) / 1.055f, 2.4f); };
    return 0.2126f * lin(c.r) + 0.7152f * lin(c.g) + 0.0722f * lin(c.b);
}

DWORD ReadDword(HKEY root, const wchar_t* path, const wchar_t* name, DWORD fallback) {
    DWORD value = 0, size = sizeof(value);
    if (RegGetValueW(root, path, name, RRF_RT_REG_DWORD, nullptr, &value, &size) == ERROR_SUCCESS) return value;
    return fallback;
}

D2D1_RECT_F Lerp(const D2D1_RECT_F& a, const D2D1_RECT_F& b, float t) {
    return D2D1::RectF(a.left + (b.left - a.left) * t, a.top + (b.top - a.top) * t,
                       a.right + (b.right - a.right) * t, a.bottom + (b.bottom - a.bottom) * t);
}

D2D1_RECT_F Offset(const D2D1_RECT_F& r, float dx, float dy) {
    return D2D1::RectF(r.left + dx, r.top + dy, r.right + dx, r.bottom + dy);
}

bool Contains(const D2D1_RECT_F& r, float x, float y) {
    return x >= r.left && x < r.right && y >= r.top && y < r.bottom;
}

float Snap(float v, float scale) { return std::round(v * scale) / scale; }

// Strips control newlines/tabs so multi-line candidates cannot shatter single-line layout.
std::wstring SanitizeSingleLine(const std::wstring& s) {
    std::wstring out;
    out.reserve(s.size());
    for (wchar_t c : s) {
        if (c == L'\r' || c == L'\n' || c == L'\t') out += L' ';
        else if (c >= 0x20 || c == 0) {
            if (c != 0) out += c;
        }
    }
    return out;
}

// UTF-16 surrogate-safe truncation so emoji / CJK Ext-B pairs are never split in half.
std::wstring TruncateSurrogateSafe(const std::wstring& s, size_t maxUnits) {
    if (s.size() <= maxUnits) return s;
    size_t n = maxUnits;
    if (n > 0 && s[n - 1] >= 0xD800 && s[n - 1] <= 0xDBFF) --n;
    return s.substr(0, n) + L"\x2026";
}

bool HasRect(const RECT& r) { return r.right > r.left || r.bottom > r.top || r.left != 0 || r.top != 0; }
}  // namespace

bool CandidateWindow::Create(HINSTANCE instance, const fs::path& fontsDir, const fs::path& userFontsDir) {
    instance_ = instance;
    fontsDir_ = fontsDir;
    userFontsDir_ = userFontsDir;

    WNDCLASSEXW wc{sizeof(wc)};
    wc.lpfnWndProc = WndProc;
    wc.hInstance = instance;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.lpszClassName = kClassName;
    RegisterClassExW(&wc);

    hwnd_ = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_NOREDIRECTIONBITMAP,
                            kClassName, L"", WS_POPUP, 0, 0, 1, 1, nullptr, nullptr, instance, this);
    if (!hwnd_) return false;
    backdrop_ = Backdrop::Create(hwnd_);
    log::Write(!backdrop_             ? "candidate window: no backdrop"
               : Backdrop::Enabled() ? "candidate window: frosted backdrop on"
                                     : "candidate window: frosted backdrop off (effects are disabled)");
    if (FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory5),
                                   reinterpret_cast<IUnknown**>(dwrite_.GetAddressOf()))))
        return false;
    LoadFonts();
    ReadSystemColors();
    return CreateDevice();
}

void CandidateWindow::Destroy() {
    ReleaseDevice();
    backdrop_.reset();
    if (hwnd_) DestroyWindow(hwnd_);
    hwnd_ = nullptr;
}

bool CandidateWindow::CreateDevice() {
    UINT flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
    HRESULT hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, flags, nullptr, 0,
                                   D3D11_SDK_VERSION, &d3d_, nullptr, nullptr);
    if (FAILED(hr))
        hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_WARP, nullptr, flags, nullptr, 0, D3D11_SDK_VERSION,
                               &d3d_, nullptr, nullptr);
    if (FAILED(hr)) return false;
    if (FAILED(d3d_.As(&dxgiDevice_))) return false;
    if (FAILED(CreateDXGIFactory2(0, IID_PPV_ARGS(&dxgiFactory_)))) return false;

    D2D1_FACTORY_OPTIONS options{};
    if (FAILED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, __uuidof(ID2D1Factory1), &options,
                                 reinterpret_cast<void**>(d2dFactory_.GetAddressOf()))))
        return false;
    if (FAILED(d2dFactory_->CreateDevice(dxgiDevice_.Get(), &d2dDevice_))) return false;
    if (FAILED(d2dDevice_->CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE, &dc_))) return false;
    dc_->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);

    if (!backdrop_) {
        if (FAILED(DCompositionCreateDevice(dxgiDevice_.Get(), IID_PPV_ARGS(&dcomp_)))) return false;
        if (FAILED(dcomp_->CreateTargetForHwnd(hwnd_, TRUE, &target_))) return false;
        if (FAILED(dcomp_->CreateVisual(&visual_))) return false;
        target_->SetRoot(visual_.Get());
    }
    swapChain_.Reset();
    swapWidth_ = swapHeight_ = 0;
    return true;
}

void CandidateWindow::ReleaseDevice() {
    if (dc_) dc_->SetTarget(nullptr);
    if (backdrop_) backdrop_->SetSwapChain(nullptr);
    visual_.Reset();
    target_.Reset();
    dcomp_.Reset();
    swapChain_.Reset();
    dc_.Reset();
    d2dDevice_.Reset();
    d2dFactory_.Reset();
    dxgiFactory_.Reset();
    dxgiDevice_.Reset();
    d3d_.Reset();
    swapWidth_ = swapHeight_ = 0;
}

bool CandidateWindow::EnsureSwapChain(UINT width, UINT height) {
    if (!d3d_ && !CreateDevice()) return false;
    if (width == 0 || height == 0) return false;
    if (swapChain_ && width == swapWidth_ && height == swapHeight_) return true;
    dc_->SetTarget(nullptr);
    if (!swapChain_) {
        DXGI_SWAP_CHAIN_DESC1 d{};
        d.Width = width;
        d.Height = height;
        d.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
        d.SampleDesc.Count = 1;
        d.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
        d.BufferCount = 2;
        d.SwapEffect = DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;
        d.AlphaMode = DXGI_ALPHA_MODE_PREMULTIPLIED;
        if (FAILED(dxgiFactory_->CreateSwapChainForComposition(d3d_.Get(), &d, nullptr, &swapChain_))) return false;
        if (backdrop_) backdrop_->SetSwapChain(swapChain_.Get());
        else visual_->SetContent(swapChain_.Get());
    } else if (FAILED(swapChain_->ResizeBuffers(2, width, height, DXGI_FORMAT_B8G8R8A8_UNORM, 0))) {
        return false;
    }
    swapWidth_ = width;
    swapHeight_ = height;
    return true;
}

void CandidateWindow::LoadFonts() {
    fonts_.Reset();
    variableFonts_.Reset();
    Microsoft::WRL::ComPtr<IDWriteFontSetBuilder1> builder;
    if (!dwrite_ || FAILED(dwrite_->CreateFontSetBuilder(&builder))) return;
    bool any = false;
    for (const auto& dir : {fontsDir_, userFontsDir_}) {
        std::error_code ec;
        if (dir.empty() || !fs::is_directory(dir, ec)) continue;
        for (const auto& entry : fs::directory_iterator(dir, ec)) {
            auto ext = entry.path().extension().wstring();
            std::transform(ext.begin(), ext.end(), ext.begin(), ::towlower);
            if (ext != L".ttf" && ext != L".otf" && ext != L".ttc" && ext != L".otc") continue;
            Microsoft::WRL::ComPtr<IDWriteFontFile> file;
            if (SUCCEEDED(dwrite_->CreateFontFileReference(entry.path().c_str(), nullptr, &file)) &&
                SUCCEEDED(builder->AddFontFile(file.Get())))
                any = true;
        }
    }
    if (!any) return;
    Microsoft::WRL::ComPtr<IDWriteFontSet> set;
    if (FAILED(builder->CreateFontSet(&set))) return;
    dwrite_->CreateFontCollectionFromFontSet(set.Get(), &fonts_);
    // Families by their typographic name: the only model that takes any weight of a variable font.
    Microsoft::WRL::ComPtr<IDWriteFactory6> factory6;
    if (SUCCEEDED(dwrite_.As(&factory6)))
        factory6->CreateFontCollectionFromFontSet(set.Get(), DWRITE_FONT_FAMILY_MODEL_TYPOGRAPHIC,
                                                  variableFonts_.GetAddressOf());
}

// A format at exactly `weight` when the family is a bundled or imported variable font.
Microsoft::WRL::ComPtr<IDWriteTextFormat> CandidateWindow::MakeVariableFormat(const std::wstring& family, float size,
                                                                              int weight) {
    Microsoft::WRL::ComPtr<IDWriteFactory6> factory6;
    UINT32 index = 0;
    BOOL exists = FALSE;
    if (!variableFonts_ || FAILED(dwrite_.As(&factory6)) ||
        FAILED(variableFonts_->FindFamilyName(family.c_str(), &index, &exists)) || !exists)
        return nullptr;
    Microsoft::WRL::ComPtr<IDWriteFontFamily2> fontFamily;
    Microsoft::WRL::ComPtr<IDWriteFontSet1> faces;
    if (FAILED(variableFonts_->GetFontFamily(index, fontFamily.GetAddressOf())) || FAILED(fontFamily->GetFontSet(faces.GetAddressOf())))
        return nullptr;
    DWRITE_FONT_AXIS_RANGE ranges[16];
    UINT32 count = 0;
    if (FAILED(faces->GetFontAxisRanges(ranges, UINT32(std::size(ranges)), &count))) return nullptr;
    const auto* wght = std::find_if(ranges, ranges + count, [](const DWRITE_FONT_AXIS_RANGE& r) {
        return r.axisTag == DWRITE_FONT_AXIS_TAG_WEIGHT && r.minValue < r.maxValue;
    });
    if (wght == ranges + count) return nullptr;
    const DWRITE_FONT_AXIS_VALUE value{DWRITE_FONT_AXIS_TAG_WEIGHT,
                                       std::clamp(float(weight), wght->minValue, wght->maxValue)};
    Microsoft::WRL::ComPtr<IDWriteTextFormat3> format;
    if (FAILED(factory6->CreateTextFormat(family.c_str(), variableFonts_.Get(), &value, 1, size, L"zh-CN", &format)))
        return nullptr;
    return format;
}

void CandidateWindow::ReloadFonts() {
    LoadFonts();
    if (hwnd_ && IsWindowVisible(hwnd_)) {
        Layout();
        Place(caret_);
    }
}

void CandidateWindow::ReadSystemColors() {
    HIGHCONTRASTW hc{sizeof(hc)};
    highContrast_ = SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(hc), &hc, 0) && (hc.dwFlags & HCF_HIGHCONTRASTON);
    if (highContrast_) {
        translucent_ = false;
        background_ = FromColorRef(GetSysColor(COLOR_WINDOW));
        text_ = FromColorRef(GetSysColor(COLOR_WINDOWTEXT));
        secondary_ = FromColorRef(GetSysColor(COLOR_GRAYTEXT));
        border_ = text_;
        accent_ = FromColorRef(GetSysColor(COLOR_HIGHLIGHT));
        selectedText_ = FromColorRef(GetSysColor(COLOR_HIGHLIGHTTEXT));
        dark_ = RelativeLuminance(background_) < 0.35f;
        return;
    }

    if (settings_.theme == "dark") dark_ = true;
    else if (settings_.theme == "light") dark_ = false;
    else
        dark_ = ReadDword(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
                          L"AppsUseLightTheme", 1) == 0;

    bool ok = false;
    accent_ = FromHex(settings_.accent, ok);
    if (!ok) {
        // The Windows accent colour (Windows blue by default); a lighter shade on dark.
        const AccentPalette palette = ReadAccentPalette();
        const uint32_t c = dark_ ? palette.light1 : palette.base;
        accent_ = Rgba(((c >> 16) & 255) / 255.f, ((c >> 8) & 255) / 255.f, (c & 255) / 255.f);
    }
    // Over the frosted backdrop the card is a neutral tint; windows.transparency says how thin.
    const float clear = float(settings_.transparency) / 100.f;
    translucent_ = backdrop_ && Backdrop::Enabled();
    if (dark_) {
        // Neutral graphite, no tint.
        background_ = Rgba(0.10f, 0.105f, 0.115f, translucent_ ? 1.0f - 0.85f * clear : 1.0f);
        border_ = Rgba(1, 1, 1, 0.13f);
        text_ = Rgba(0.96f, 0.96f, 0.97f);
        // The thinner the tint, the closer the small print moves to the text colour.
        const float lift = translucent_ ? 0.18f * clear : 0.f;
        secondary_ = Rgba(0.63f + lift, 0.63f + lift, 0.67f + lift);
    } else {
        background_ = Rgba(0.985f, 0.985f, 0.99f, translucent_ ? 1.0f - 0.75f * clear : 1.0f);
        border_ = Rgba(0, 0, 0, 0.10f);
        text_ = Rgba(0.11f, 0.11f, 0.12f);
        const float lift = translucent_ ? 0.24f * clear : 0.f;
        secondary_ = Rgba(0.45f - lift, 0.45f - lift, 0.48f - lift);
    }
    // Adaptive foreground for WCAG readability on bright/yellow/cyan accent colors.
    selectedText_ = RelativeLuminance(accent_) > 0.40f ? Rgba(0.07f, 0.07f, 0.08f) : Rgba(1, 1, 1);
}

void CandidateWindow::ApplySettings(const Settings& settings) {
    settings_ = settings;
    LoadFonts();
    ReadSystemColors();
    if (hwnd_ && IsWindowVisible(hwnd_)) {
        Layout();
        if (!modeTip_ && state_.highlighted >= 0 && state_.highlighted < int(items_.size()))
            pill_ = pillTo_ = items_[size_t(state_.highlighted)].rect;
        Place(caret_);
    }
}

Microsoft::WRL::ComPtr<IDWriteTextFormat> CandidateWindow::MakeFormat(float size, int weight) {
    const std::string& choice = settings_.fontFamily;
    const bool bundled = choice == "system" || choice == "rounded";
    std::wstring family = choice == "system"    ? kDefaultFamily
                          : choice == "rounded" ? kRoundedFamily
                          : choice == "os"      ? kWindowsFamily
                                                : Utf8ToWide(choice);
    if (auto variable = MakeVariableFormat(family, size, weight)) {
        variable->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
        return variable;
    }
    IDWriteFontCollection* collection = nullptr;
    if (fonts_) {
        UINT32 index = 0;
        BOOL exists = FALSE;
        if (SUCCEEDED(fonts_->FindFamilyName(family.c_str(), &index, &exists)) && exists) collection = fonts_.Get();
    }
    if (!collection && bundled) family = kWindowsFamily;
    Microsoft::WRL::ComPtr<IDWriteTextFormat> format;
    dwrite_->CreateTextFormat(family.c_str(), collection, DWRITE_FONT_WEIGHT(weight), DWRITE_FONT_STYLE_NORMAL,
                              DWRITE_FONT_STRETCH_NORMAL, size, L"zh-CN", &format);
    if (format) format->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
    return format;
}

void CandidateWindow::Layout() {
    items_.clear();
    preedit_.Reset();
    preeditDividerY_ = -1.f;
    preeditDisplayCaret_ = 0;
    hasPager_ = false;
    prevRect_ = nextRect_ = D2D1::RectF();
    pagerDividerX_ = pagerDividerY_ = -1.f;
    cardText_.Reset();
    cardTitle_.Reset();
    cardHint_.Reset();

    const float size = float(settings_.fontSize);
    const float s = Scale();

    if (modeTip_) {
        auto f = MakeFormat(size * 1.12f, 600);
        Item item;
        if (f && SUCCEEDED(dwrite_->CreateTextLayout(tipGlyph_.c_str(), UINT32(tipGlyph_.size()), f.Get(), 400, 200,
                                                     &item.text)) &&
            item.text) {
            DWRITE_TEXT_METRICS m{};
            item.text->GetMetrics(&m);
            float side = Snap(size * 2, s);
            item.rect = D2D1::RectF(0, 0, side, side);
            item.textAt = D2D1::Point2F(Snap((side - m.widthIncludingTrailingWhitespace) / 2, s),
                                        Snap((side - m.height) / 2, s));
            items_.push_back(std::move(item));
            card_ = D2D1::SizeF(side, side);
        } else {
            card_ = D2D1::SizeF(36, 36);
        }
        cardRadius_ = std::min(12.f, card_.height / 2);
        pillRadius_ = 8;
        textInset_ = 0;
        return;
    }

    if (state_.card.state != TranslationCard::State::None) {
        LayoutCard();
        return;
    }

    auto textFormat = MakeFormat(size, settings_.fontWeight);
    auto labelFormat = MakeFormat(size * 0.7f, 400);
    auto commentFormat = MakeFormat(size * 0.72f, 400);
    if (!textFormat || !labelFormat || !commentFormat) return;

    // Cap maximum candidate/card width to 85% of the current monitor's work area.
    float maxCardDip = 1200.f;
    if (HMONITOR mon = MonitorFromRect(&caret_, MONITOR_DEFAULTTONEAREST)) {
        MONITORINFO mi{sizeof(mi)};
        if (GetMonitorInfoW(mon, &mi)) {
            maxCardDip = std::max(320.f, float(mi.rcWork.right - mi.rcWork.left) * 0.85f / s);
        }
    }

    // One inset on every side, as in macOS menus: the highlight sits the same distance
    // from the card's top, bottom and leading edge, and its corners are concentric with
    // the card's (radius = card radius - inset, a capsule once the card is one).
    // settings/ui/app.js draws its preview by the same rules: change both.
    const float inset = std::max(3.f, std::round(size * 0.16f));
    // Between two words there is room for about a character, or they read as one sentence.
    const bool vertical = settings_.candidateLayout == "vertical";
    const float gap = vertical ? 2.f : std::round(size * 0.5f), labelGap = std::round(size * 0.26f);
    // The row is sized by the characters, not by the font's line height, which differs a lot
    // between fonts (AtlanYuey Sans: 1.5 em) and made the window tall.
    const float itemHeight = std::round(size * 1.5f);
    float inkMiddle = -0.38f * size;   // of a full-size character, from the baseline
    {
        ComPtr<IDWriteTextLayout> probe;
        if (SUCCEEDED(dwrite_->CreateTextLayout(L"\x56FD", 1, textFormat.Get(), 400, 200, &probe)) && probe) {
            DWRITE_OVERHANG_METRICS o{};
            DWRITE_LINE_METRICS lm{};
            UINT32 n = 0;
            if (SUCCEEDED(probe->GetOverhangMetrics(&o)) && SUCCEEDED(probe->GetLineMetrics(&lm, 1, &n)) && n > 0) {
                const float middle = (-o.top + 200 + o.bottom) / 2 - lm.baseline;
                if (middle > -size && middle < 0) inkMiddle = middle;
            }
        }
    }
    cardRadius_ = std::min(float(settings_.cornerRadius), itemHeight / 2 + inset);
    pillRadius_ = std::clamp(cardRadius_ - inset, 3.f, itemHeight / 2);
    // Text clears the highlight's curve; a capsule needs a little more room at its ends.
    const float padX = std::round(std::max(size * 0.36f, pillRadius_ * 0.45f + 1));
    textInset_ = inset + padX;
    const float edgeX = inset, edgeY = inset;

    float top = edgeY;
    float preeditWidth = 0;
    if (settings_.showPinyin && !state_.preedit.empty()) {
        std::wstring cleanPre = SanitizeSingleLine(state_.preedit);
        const bool truncated = cleanPre.size() > 64;
        std::wstring displayPre = TruncateSurrogateSafe(cleanPre, 64);
        preeditDisplayCaret_ = std::min(state_.caret, truncated ? (displayPre.size() - 1) : displayPre.size());
        auto f = MakeFormat(size * 0.8f, 400);
        if (f && SUCCEEDED(dwrite_->CreateTextLayout(displayPre.c_str(), UINT32(displayPre.size()), f.Get(),
                                                     maxCardDip - 2 * (edgeX + padX), 256, &preedit_)) &&
            preedit_) {
            DWRITE_TEXT_METRICS m{};
            preedit_->GetMetrics(&m);
            preeditAt_ = D2D1::Point2F(Snap(edgeX + padX, s), Snap(top + 2, s));
            preeditWidth = std::min(maxCardDip, m.widthIncludingTrailingWhitespace + 2 * (edgeX + padX) + 4);
            top += m.height + 6;
            if (!state_.candidates.empty()) {
                preeditDividerY_ = Snap(top - 2, s);
                top += 4;
            }
        }
    }

    const float maxItemTextW = std::max(140.f, maxCardDip - 2 * (edgeX + padX) - 60.f);
    const bool showPager = !state_.candidates.empty() && (state_.pageNo > 0 || !state_.lastPage);

    struct Measured {
        Item item;
        DWRITE_TEXT_METRICS lm{}, tm{}, cm{};
        DWRITE_LINE_METRICS lineL{}, lineT{}, lineC{};
        float h = 0;
    };
    std::vector<Measured> measured;
    measured.reserve(state_.candidates.size());
    float maxLabelW = 0;
    float maxRowH = itemHeight;

    for (size_t i = 0; i < state_.candidates.size(); ++i) {
        const auto& c = state_.candidates[i];
        Measured m;
        std::wstring label = c.label.empty() ? std::to_wstring(i + 1) : TruncateSurrogateSafe(SanitizeSingleLine(c.label), 4);
        std::wstring text = TruncateSurrogateSafe(SanitizeSingleLine(c.text), 36);
        std::wstring comment = TruncateSurrogateSafe(SanitizeSingleLine(c.comment), 24);

        if (FAILED(dwrite_->CreateTextLayout(label.c_str(), UINT32(label.size()), labelFormat.Get(), 120, 120, &m.item.label)) ||
            !m.item.label)
            continue;
        if (FAILED(dwrite_->CreateTextLayout(text.c_str(), UINT32(text.size()), textFormat.Get(), maxItemTextW, 256, &m.item.text)) ||
            !m.item.text)
            continue;
        if (!comment.empty()) {
            dwrite_->CreateTextLayout(comment.c_str(), UINT32(comment.size()), commentFormat.Get(), maxItemTextW * 0.6f,
                                      256, &m.item.comment);
        }
        m.item.label->GetMetrics(&m.lm);
        m.item.text->GetMetrics(&m.tm);
        if (m.item.comment) m.item.comment->GetMetrics(&m.cm);
        UINT32 n = 0;
        m.item.label->GetLineMetrics(&m.lineL, 1, &n);
        m.item.text->GetLineMetrics(&m.lineT, 1, &n);
        if (m.item.comment) m.item.comment->GetLineMetrics(&m.lineC, 1, &n);

        m.h = itemHeight;
        maxLabelW = std::max(maxLabelW, m.lm.widthIncludingTrailingWhitespace);
        maxRowH = std::max(maxRowH, m.h);
        measured.push_back(std::move(m));
    }

    float x = edgeX, y = top, maxRight = 0;
    for (auto& m : measured) {
        const float lw = vertical ? maxLabelW : m.lm.widthIncludingTrailingWhitespace;
        const float rowH = vertical ? m.h : maxRowH;
        const float w = padX + lw + labelGap + m.tm.widthIncludingTrailingWhitespace +
                        (m.item.comment ? labelGap + m.cm.widthIncludingTrailingWhitespace : 0) + padX;
        m.item.rect = D2D1::RectF(x, y, x + w, y + rowH);
        float cx = x + padX;
        // Align labels, candidates, and comments on a shared optical baseline.
        const float baseline = y + rowH / 2.f - inkMiddle;
        m.item.labelAt = D2D1::Point2F(Snap(cx + (lw - m.lm.widthIncludingTrailingWhitespace) * 0.5f, s),
                                       Snap(baseline - m.lineL.baseline, s));
        cx += lw + labelGap;
        m.item.textAt = D2D1::Point2F(Snap(cx, s), Snap(baseline - m.lineT.baseline, s));
        cx += m.tm.widthIncludingTrailingWhitespace + labelGap;
        if (m.item.comment) {
            m.item.commentAt = D2D1::Point2F(Snap(cx, s), Snap(baseline - m.lineC.baseline, s));
        }
        maxRight = std::max(maxRight, x + w);
        if (vertical) y += rowH + gap;
        else x += w + gap;
        items_.push_back(std::move(m.item));
    }

    if (vertical && !items_.empty()) {
        float widest = std::max(maxRight - edgeX, std::max(0.f, preeditWidth - 2 * edgeX));
        if (showPager) widest = std::max(widest, 64.f);
        for (auto& item : items_) item.rect.right = item.rect.left + widest;
        maxRight = edgeX + widest;
        y -= gap;
        if (showPager) {
            hasPager_ = true;
            pagerDividerY_ = Snap(y + 4.f, s);
            const float btnW = 26.f, btnH = 20.f;
            const float rowTop = y + 7.f;
            nextRect_ = D2D1::RectF(maxRight - btnW, rowTop, maxRight, rowTop + btnH);
            prevRect_ = D2D1::RectF(nextRect_.left - btnW, rowTop, nextRect_.left, rowTop + btnH);
            y = rowTop + btnH;
        }
    } else if (!items_.empty()) {
        if (showPager) {
            x -= std::round(gap / 2);
            hasPager_ = true;
            pagerDividerX_ = Snap(x + 3.f, s);
            const float btnW = std::max(16.f, std::round(size));
            const float px = x + 6.f;
            prevRect_ = D2D1::RectF(px, y, px + btnW, y + maxRowH);
            nextRect_ = D2D1::RectF(prevRect_.right, y, prevRect_.right + btnW, y + maxRowH);
            maxRight = std::max(maxRight, nextRect_.right);
        }
        y += maxRowH;
    }

    card_ = D2D1::SizeF(Snap(std::max(maxRight + edgeX, preeditWidth), s), Snap(y + edgeY, s));
    cardRadius_ = std::min({cardRadius_, card_.height / 2, card_.width / 2});
}

// The translation, wrapped, above a small line that says what translates and what the keys do.
void CandidateWindow::LayoutCard() {
    const float size = float(settings_.fontSize);
    const float s = Scale();
    auto textFormat = MakeFormat(size, settings_.fontWeight);
    auto smallFormat = MakeFormat(size * 0.7f, 400);
    card_ = D2D1::SizeF(36, 36);
    if (!textFormat || !smallFormat) return;
    textFormat->SetWordWrapping(DWRITE_WORD_WRAPPING_WRAP);

    float room = 900.f;
    if (HMONITOR mon = MonitorFromRect(&caret_, MONITOR_DEFAULTTONEAREST)) {
        MONITORINFO mi{sizeof(mi)};
        if (GetMonitorInfoW(mon, &mi)) room = float(mi.rcWork.right - mi.rcWork.left) * 0.85f / s;
    }
    const float padX = std::round(size * 0.8f), padY = std::round(size * 0.5f);
    const float widest = std::max(200.f, std::min(size * 30.f, room) - 2 * padX);

    auto make = [&](const std::wstring& text, IDWriteTextFormat* format, float width, ComPtr<IDWriteTextLayout>& out,
                    DWRITE_TEXT_METRICS& m) {
        m = DWRITE_TEXT_METRICS{};
        if (text.empty() || FAILED(dwrite_->CreateTextLayout(text.c_str(), UINT32(text.size()), format, width, 4000, &out)) || !out)
            return;
        out->GetMetrics(&m);
    };
    std::wstring text = state_.card.text;
    if (text.size() > 1200) text = TruncateSurrogateSafe(text, 1200);   // all of it is typed, not all is shown
    DWRITE_TEXT_METRICS body{}, title{}, hint{};
    make(text, textFormat.Get(), widest, cardText_, body);
    make(state_.card.title, smallFormat.Get(), widest, cardTitle_, title);
    make(state_.card.hint, smallFormat.Get(), widest, cardHint_, hint);

    const float gap = std::round(size * 1.4f);
    const float footer = title.widthIncludingTrailingWhitespace + gap + hint.widthIncludingTrailingWhitespace;
    const float width = std::min(std::max(body.widthIncludingTrailingWhitespace, footer), std::max(widest, footer));
    const float bodyBottom = padY + body.height;
    const float footerTop = bodyBottom + std::round(size * 0.25f);
    cardTextAt_ = D2D1::Point2F(Snap(padX, s), Snap(padY, s));
    cardTitleAt_ = D2D1::Point2F(Snap(padX, s), Snap(footerTop, s));
    cardHintAt_ = D2D1::Point2F(Snap(padX + width - hint.widthIncludingTrailingWhitespace, s), Snap(footerTop, s));
    card_ = D2D1::SizeF(Snap(width + 2 * padX, s), Snap(footerTop + std::max(title.height, hint.height) + padY, s));
    cardRadius_ = std::min(float(settings_.cornerRadius), size);
    pillRadius_ = 6;
    textInset_ = padX;
}

void CandidateWindow::Place(const RECT& caret) {
    RECT anchor = caret;
    if (!HasRect(anchor)) {
        // Fallback when the focused app never reported a caret (e.g. games, legacy controls).
        GUITHREADINFO gti{sizeof(gti)};
        if (GetGUIThreadInfo(0, &gti) && gti.hwndCaret && !IsRectEmpty(&gti.rcCaret)) {
            POINT a{gti.rcCaret.left, gti.rcCaret.top}, b{gti.rcCaret.right, gti.rcCaret.bottom};
            if (ClientToScreen(gti.hwndCaret, &a) && ClientToScreen(gti.hwndCaret, &b))
                anchor = RECT{a.x, a.y, b.x, b.y};
        }
        if (!HasRect(anchor)) {
            if (HWND fg = GetForegroundWindow()) {
                RECT wr{};
                if (GetWindowRect(fg, &wr) && !IsRectEmpty(&wr))
                    anchor = RECT{wr.left + 32, wr.bottom - 64, wr.left + 34, wr.bottom - 44};
            }
        }
        if (!HasRect(anchor)) {
            POINT pt{};
            if (GetCursorPos(&pt)) anchor = RECT{pt.x, pt.y, pt.x + 2, pt.y + 20};
        }
    }

    HMONITOR monitor = MonitorFromRect(&anchor, MONITOR_DEFAULTTONEAREST);
    UINT dx = 96, dy = 96;
    if (FAILED(GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &dx, &dy))) dx = 96;
    if (dx != dpi_) {
        dpi_ = dx;
        Layout();
    }
    MONITORINFO mi{sizeof(mi)};
    GetMonitorInfoW(monitor, &mi);
    const float s = Scale();
    const int w = int(std::ceil((card_.width + 2 * margin_) * s));
    const int h = int(std::ceil((card_.height + 2 * margin_) * s));
    const int m = int(std::lround(margin_ * s));
    // The first candidate's number lines up with the caret.
    int x = anchor.left - m - int(std::lround(textInset_ * s));
    const int gapPx = int(std::lround(4 * s));
    int yBelow = anchor.bottom + gapPx - m;
    int yAbove = anchor.top - h + m - gapPx;
    int y = yBelow;
    if (yBelow + h - m > mi.rcWork.bottom) {
        const int spaceBelow = int(mi.rcWork.bottom) - anchor.bottom;
        const int spaceAbove = anchor.top - int(mi.rcWork.top);
        if (spaceAbove >= spaceBelow) y = yAbove;
    }
    const int minX = int(mi.rcWork.left) - m;
    const int maxX = std::max(minX, int(mi.rcWork.right) - w + m);
    const int minY = int(mi.rcWork.top) - m;
    const int maxY = std::max(minY, int(mi.rcWork.bottom) - h + m);
    x = std::clamp(x, minX, maxX);
    y = std::clamp(y, minY, maxY);
    if (!EnsureSwapChain(UINT(w), UINT(h))) return;
    Render();
    SetWindowPos(hwnd_, HWND_TOPMOST, x, y, w, h, SWP_NOACTIVATE | SWP_SHOWWINDOW);
}

void CandidateWindow::Update(const CandidateState& state, const RECT& caret) {
    const bool card = state.card.state != TranslationCard::State::None;
    if (state.composing || card || !state.candidates.empty()) KillTimer(hwnd_, kTipTimer);
    else if (modeTip_ && IsWindowVisible(hwnd_)) return;   // the tip hides itself
    modeTip_ = false;
    const bool samePage = IsWindowVisible(hwnd_) && state.pageNo == lastPage_ && state.preedit == state_.preedit &&
                          state.candidates.size() == state_.candidates.size() && state_.composing;
    state_ = state;
    if (!card && state.candidates.empty() && (!settings_.showPinyin || state.preedit.empty())) {
        Hide();
        return;
    }
    if (HasRect(caret)) caret_ = caret;
    // Battery saver and remote sessions switch the blur off without telling.
    if (backdrop_ && !highContrast_ && !IsWindowVisible(hwnd_) && translucent_ != Backdrop::Enabled()) ReadSystemColors();
    Layout();

    const int hi = state_.highlighted;
    if (hi >= 0 && hi < int(items_.size())) {
        D2D1_RECT_F target = items_[size_t(hi)].rect;
        if (samePage && lastHighlighted_ >= 0 && lastHighlighted_ != hi) {
            pillFrom_ = pill_;
            pillTo_ = target;
            animStart_ = GetTickCount64();
            animating_ = true;
            SetTimer(hwnd_, kAnimTimer, USER_TIMER_MINIMUM, nullptr);
        } else {
            pill_ = pillTo_ = target;
            animating_ = false;
            KillTimer(hwnd_, kAnimTimer);
        }
    }
    lastHighlighted_ = hi;
    lastPage_ = state.pageNo;
    pressed_ = kHitNone;
    RefreshHover();
    Place(caret_);
}

void CandidateWindow::ShowModeTip(const wchar_t* glyph, bool muted, const RECT& caret) {
    if (state_.composing && IsWindowVisible(hwnd_)) return;
    modeTip_ = true;
    tipGlyph_ = glyph;
    tipMuted_ = muted;
    if (HasRect(caret)) caret_ = caret;
    Layout();
    if (!items_.empty()) pill_ = pillTo_ = items_[0].rect;
    Place(caret_);
    SetTimer(hwnd_, kTipTimer, 900, nullptr);
}

void CandidateWindow::Hide() {
    KillTimer(hwnd_, kAnimTimer);
    KillTimer(hwnd_, kTipTimer);
    animating_ = false;
    lastHighlighted_ = -1;
    lastPage_ = -1;
    hover_ = kHitNone;
    pressed_ = kHitNone;
    wheelAccum_ = hwheelAccum_ = 0;
    modeTip_ = false;
    state_ = CandidateState();
    if (IsWindowVisible(hwnd_)) ShowWindow(hwnd_, SW_HIDE);
}

void CandidateWindow::Render(bool allowRetry) {
    if (!swapChain_ || !dc_) return;
    const float s = Scale();
    Microsoft::WRL::ComPtr<IDXGISurface> surface;
    if (FAILED(swapChain_->GetBuffer(0, IID_PPV_ARGS(&surface)))) return;
    D2D1_BITMAP_PROPERTIES1 props = D2D1::BitmapProperties1(
        D2D1_BITMAP_OPTIONS_TARGET | D2D1_BITMAP_OPTIONS_CANNOT_DRAW,
        D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED), float(dpi_), float(dpi_));
    Microsoft::WRL::ComPtr<ID2D1Bitmap1> bitmap;
    if (FAILED(dc_->CreateBitmapFromDxgiSurface(surface.Get(), &props, &bitmap))) return;
    dc_->SetDpi(float(dpi_), float(dpi_));

    const float radius = cardRadius_;
    const float pillRadius = pillRadius_;
    const float ox = Snap(margin_, s), oy = Snap(margin_, s);
    const D2D1_ROUNDED_RECT card =
        D2D1::RoundedRect(D2D1::RectF(ox, oy, ox + card_.width, oy + card_.height), radius, radius);
    const float halfPx = 0.5f / s;
    const D2D1_ROUNDED_RECT borderRect =
        D2D1::RoundedRect(D2D1::RectF(ox + halfPx, oy + halfPx, ox + card_.width - halfPx, oy + card_.height - halfPx),
                          std::max(0.f, radius - halfPx), std::max(0.f, radius - halfPx));

    // Shape for the shadow, recorded into a command list.
    Microsoft::WRL::ComPtr<ID2D1CommandList> shape;
    Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> brush;
    if (!highContrast_ && SUCCEEDED(dc_->CreateCommandList(&shape))) {
        dc_->SetTarget(shape.Get());
        dc_->BeginDraw();
        dc_->CreateSolidColorBrush(Rgba(0, 0, 0, 1), &brush);
        dc_->FillRoundedRectangle(card, brush.Get());
        dc_->EndDraw();
        shape->Close();
    }

    dc_->SetTarget(bitmap.Get());
    dc_->BeginDraw();
    dc_->Clear(Rgba(0, 0, 0, 0));
    if (!brush) dc_->CreateSolidColorBrush(Rgba(0, 0, 0, 1), &brush);

    Microsoft::WRL::ComPtr<ID2D1Effect> shadow;
    if (shape && SUCCEEDED(dc_->CreateEffect(CLSID_D2D1Shadow, &shadow))) {
        shadow->SetInput(0, shape.Get());
        shadow->SetValue(D2D1_SHADOW_PROP_BLUR_STANDARD_DEVIATION, 6.0f);
        shadow->SetValue(D2D1_SHADOW_PROP_COLOR, D2D1::Vector4F(0, 0, 0, dark_ ? 0.45f : 0.18f));
        dc_->DrawImage(shadow.Get(), D2D1::Point2F(0, 3));
    }

    // Replace (not blend) the card pixels: the shadow must not darken the glass.
    brush->SetColor(background_);
    dc_->SetPrimitiveBlend(D2D1_PRIMITIVE_BLEND_COPY);
    dc_->FillRoundedRectangle(card, brush.Get());
    dc_->SetPrimitiveBlend(D2D1_PRIMITIVE_BLEND_SOURCE_OVER);
    brush->SetColor(border_);
    dc_->DrawRoundedRectangle(borderRect, brush.Get(), (highContrast_ ? 2.0f : 1.0f) / s);

    if (modeTip_) {
        if (!items_.empty() && items_[0].text) {
            if (!tipMuted_ && !highContrast_) {
                const float inset = 4.f;
                brush->SetColor(Rgba(accent_.r, accent_.g, accent_.b, dark_ ? 0.24f : 0.14f));
                const D2D1_RECT_F badge = D2D1::RectF(ox + inset, oy + inset, ox + card_.width - inset, oy + card_.height - inset);
                dc_->FillRoundedRectangle(D2D1::RoundedRect(badge, std::max(4.f, radius - inset), std::max(4.f, radius - inset)),
                                          brush.Get());
            }
            brush->SetColor(tipMuted_ ? secondary_ : (highContrast_ ? text_ : accent_));
            dc_->DrawTextLayout(D2D1::Point2F(ox + items_[0].textAt.x, oy + items_[0].textAt.y), items_[0].text.Get(),
                                brush.Get(), D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
        }
    } else if (cardText_) {
        auto draw = [&](const D2D1_POINT_2F& at, IDWriteTextLayout* layout, const D2D1_COLOR_F& color) {
            if (!layout) return;
            brush->SetColor(color);
            dc_->DrawTextLayout(D2D1::Point2F(ox + at.x, oy + at.y), layout, brush.Get(), D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
        };
        draw(cardTextAt_, cardText_.Get(), state_.card.state == TranslationCard::State::Ready ? text_ : secondary_);
        draw(cardTitleAt_, cardTitle_.Get(), highContrast_ ? text_ : accent_);
        draw(cardHintAt_, cardHint_.Get(), secondary_);
    } else {
        if (preedit_) {
            brush->SetColor(secondary_);
            dc_->DrawTextLayout(D2D1::Point2F(ox + preeditAt_.x, oy + preeditAt_.y), preedit_.Get(), brush.Get(),
                                D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
            // Subtle caret bar inside the preedit row so Left/Right editing is visible.
            float cx = 0, cy = 0;
            DWRITE_HIT_TEST_METRICS hm{};
            if (SUCCEEDED(preedit_->HitTestTextPosition(UINT32(preeditDisplayCaret_), FALSE, &cx, &cy, &hm))) {
                brush->SetColor(accent_);
                const float x0 = Snap(ox + preeditAt_.x + cx, s);
                const float y0 = Snap(oy + preeditAt_.y + hm.top + 1.5f, s);
                const float y1 = Snap(oy + preeditAt_.y + hm.top + hm.height - 1.5f, s);
                dc_->FillRectangle(D2D1::RectF(x0, y0, x0 + std::max(1.5f, 1.5f / s), std::max(y0 + 2.f, y1)), brush.Get());
            }
            if (preeditDividerY_ >= 0.f) {
                brush->SetColor(Rgba(text_.r, text_.g, text_.b, dark_ ? 0.08f : 0.07f));
                const float dy = oy + preeditDividerY_;
                dc_->DrawLine(D2D1::Point2F(ox + 8.f, dy), D2D1::Point2F(ox + card_.width - 8.f, dy), brush.Get(), 1.0f / s);
            }
        }
        const int hi = state_.highlighted;
        if (hover_ >= 0 && hover_ != hi && hover_ < int(items_.size())) {
            brush->SetColor(Rgba(text_.r, text_.g, text_.b, 0.07f));
            dc_->FillRoundedRectangle(D2D1::RoundedRect(Offset(items_[size_t(hover_)].rect, ox, oy), pillRadius, pillRadius),
                                      brush.Get());
        }
        if (hi >= 0 && hi < int(items_.size())) {
            brush->SetColor(accent_);
            dc_->FillRoundedRectangle(D2D1::RoundedRect(Offset(pill_, ox, oy), pillRadius, pillRadius), brush.Get());
        }
        const D2D1_COLOR_F selLabel = Rgba(selectedText_.r, selectedText_.g, selectedText_.b, 0.80f);
        const D2D1_COLOR_F selComment = Rgba(selectedText_.r, selectedText_.g, selectedText_.b, 0.75f);
        for (size_t i = 0; i < items_.size(); ++i) {
            const Item& item = items_[i];
            // 2D intersection ratio handles both horizontal and vertical highlight slides cleanly.
            const D2D1_RECT_F& r = item.rect;
            const float oxOverlap = std::max(0.f, std::min(r.right, pill_.right) - std::max(r.left, pill_.left));
            const float oyOverlap = std::max(0.f, std::min(r.bottom, pill_.bottom) - std::max(r.top, pill_.top));
            const float area = std::max(1.f, (r.right - r.left) * (r.bottom - r.top));
            const bool selected = int(i) == hi && (oxOverlap * oyOverlap) / area > 0.5f;
            if (item.label) {
                brush->SetColor(selected ? selLabel : secondary_);
                dc_->DrawTextLayout(D2D1::Point2F(ox + item.labelAt.x, oy + item.labelAt.y), item.label.Get(), brush.Get());
            }
            if (item.text) {
                brush->SetColor(selected ? selectedText_ : text_);
                dc_->DrawTextLayout(D2D1::Point2F(ox + item.textAt.x, oy + item.textAt.y), item.text.Get(), brush.Get(),
                                    D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
            }
            if (item.comment) {
                brush->SetColor(selected ? selComment : secondary_);
                dc_->DrawTextLayout(D2D1::Point2F(ox + item.commentAt.x, oy + item.commentAt.y), item.comment.Get(),
                                    brush.Get(), D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
            }
        }
        if (hasPager_) {
            brush->SetColor(Rgba(text_.r, text_.g, text_.b, dark_ ? 0.08f : 0.07f));
            if (pagerDividerX_ >= 0.f) {
                const float dx = ox + pagerDividerX_;
                dc_->DrawLine(D2D1::Point2F(dx, oy + prevRect_.top + 5.f),
                              D2D1::Point2F(dx, oy + prevRect_.bottom - 5.f), brush.Get(), 1.0f / s);
            }
            if (pagerDividerY_ >= 0.f) {
                const float dy = oy + pagerDividerY_;
                dc_->DrawLine(D2D1::Point2F(ox + 8.f, dy), D2D1::Point2F(ox + card_.width - 8.f, dy), brush.Get(), 1.0f / s);
            }
            auto drawChevron = [&](const D2D1_RECT_F& rect, bool isPrev, bool enabled, bool hovered) {
                const D2D1_RECT_F r = Offset(rect, ox, oy);
                if (enabled && hovered) {
                    brush->SetColor(Rgba(text_.r, text_.g, text_.b, 0.08f));
                    dc_->FillRoundedRectangle(D2D1::RoundedRect(r, std::min(pillRadius, 6.f), std::min(pillRadius, 6.f)),
                                              brush.Get());
                }
                const float cx = (r.left + r.right) * 0.5f;
                const float cy = (r.top + r.bottom) * 0.5f;
                const float d = 3.2f;
                const float stroke = std::max(1.25f, 1.25f / s);
                brush->SetColor(enabled ? secondary_ : Rgba(secondary_.r, secondary_.g, secondary_.b, 0.28f));
                if (isPrev) {
                    dc_->DrawLine(D2D1::Point2F(cx + d * 0.5f, cy - d), D2D1::Point2F(cx - d * 0.5f, cy), brush.Get(), stroke);
                    dc_->DrawLine(D2D1::Point2F(cx - d * 0.5f, cy), D2D1::Point2F(cx + d * 0.5f, cy + d), brush.Get(), stroke);
                } else {
                    dc_->DrawLine(D2D1::Point2F(cx - d * 0.5f, cy - d), D2D1::Point2F(cx + d * 0.5f, cy), brush.Get(), stroke);
                    dc_->DrawLine(D2D1::Point2F(cx + d * 0.5f, cy), D2D1::Point2F(cx - d * 0.5f, cy + d), brush.Get(), stroke);
                }
            };
            drawChevron(prevRect_, true, state_.pageNo > 0, hover_ == kHitPrev);
            drawChevron(nextRect_, false, !state_.lastPage, hover_ == kHitNext);
        }
    }

    HRESULT hr = dc_->EndDraw();
    dc_->SetTarget(nullptr);
    bitmap.Reset();
    surface.Reset();
    if (hr == HRESULT(D2DERR_RECREATE_TARGET)) {
        const UINT oldW = swapWidth_, oldH = swapHeight_;
        ReleaseDevice();
        if (allowRetry && CreateDevice() && oldW && oldH && EnsureSwapChain(oldW, oldH)) Render(false);
        return;
    }
    if (backdrop_) {
        backdrop_->Update(ox * s, oy * s, card_.width * s, card_.height * s, radius * s, translucent_);
    }
    hr = swapChain_->Present(0, 0);
    if (hr == HRESULT(DXGI_ERROR_DEVICE_REMOVED) || hr == HRESULT(DXGI_ERROR_DEVICE_RESET)) {
        const UINT oldW = swapWidth_, oldH = swapHeight_;
        ReleaseDevice();
        if (allowRetry && CreateDevice() && oldW && oldH && EnsureSwapChain(oldW, oldH)) Render(false);
        return;
    }
    if (dcomp_) dcomp_->Commit();
}

bool CandidateWindow::InCard(POINT client) const {
    if (modeTip_) return false;
    const float s = Scale();
    const float x = client.x / s - margin_, y = client.y / s - margin_;
    if (x < 0 || y < 0 || x >= card_.width || y >= card_.height) return false;
    const float r = cardRadius_;
    if (r <= 0.f) return true;
    const float dx = x < r ? (r - x) : (x > card_.width - r ? (x - (card_.width - r)) : 0.f);
    const float dy = y < r ? (r - y) : (y > card_.height - r ? (y - (card_.height - r)) : 0.f);
    return dx * dx + dy * dy <= r * r;
}

int CandidateWindow::HitTest(POINT p) const {
    if (modeTip_) return kHitNone;
    const float s = Scale();
    const float x = p.x / s - margin_, y = p.y / s - margin_;
    if (cardText_) return state_.card.state != TranslationCard::State::Waiting && InCard(p) ? 0 : kHitNone;
    const float half = settings_.candidateLayout == "vertical" ? 0.f : std::round(float(settings_.fontSize) * 0.25f);
    for (size_t i = 0; i < items_.size(); ++i) {
        D2D1_RECT_F r = items_[i].rect;   // the space between two words belongs to them
        r.left -= half;
        r.right += half;
        if (Contains(r, x, y)) return int(i);
    }
    if (hasPager_) {
        if (state_.pageNo > 0 && Contains(prevRect_, x, y)) return kHitPrev;
        if (!state_.lastPage && Contains(nextRect_, x, y)) return kHitNext;
    }
    return kHitNone;
}

void CandidateWindow::RefreshHover() {
    if (!hwnd_ || !IsWindowVisible(hwnd_)) {
        hover_ = kHitNone;
        return;
    }
    POINT pt{};
    if (GetCursorPos(&pt) && ScreenToClient(hwnd_, &pt)) hover_ = HitTest(pt);
    else hover_ = kHitNone;
}

LRESULT CALLBACK CandidateWindow::WndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_NCCREATE) {
        auto cs = reinterpret_cast<CREATESTRUCTW*>(lp);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(cs->lpCreateParams));
    }
    auto self = reinterpret_cast<CandidateWindow*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (self && self->hwnd_ == hwnd) return self->Handle(msg, wp, lp);
    return DefWindowProcW(hwnd, msg, wp, lp);
}

LRESULT CandidateWindow::Handle(UINT msg, WPARAM wp, LPARAM lp) {
    switch (msg) {
        case WM_NCHITTEST: {
            if (modeTip_) return HTTRANSPARENT;
            POINT p{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
            ScreenToClient(hwnd_, &p);
            return InCard(p) ? HTCLIENT : HTTRANSPARENT;
        }
        case WM_MOUSEACTIVATE:
            return MA_NOACTIVATE;
        case WM_SETCURSOR:
            if (LOWORD(lp) == HTCLIENT) {
                SetCursor(LoadCursorW(nullptr, hover_ != kHitNone ? IDC_HAND : IDC_ARROW));
                return TRUE;
            }
            break;
        case WM_TIMER:
            if (wp == kAnimTimer) {
                float t = float(GetTickCount64() - animStart_) / float(kAnimMs);
                if (t >= 1) {
                    t = 1;
                    animating_ = false;
                    KillTimer(hwnd_, kAnimTimer);
                }
                const float e = 1 - (1 - t) * (1 - t) * (1 - t);
                pill_ = Lerp(pillFrom_, pillTo_, e);
                Render();
            } else if (wp == kTipTimer) {
                KillTimer(hwnd_, kTipTimer);
                if (modeTip_) Hide();
            }
            return 0;
        case WM_MOUSEMOVE: {
            POINT p{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
            int h = HitTest(p);
            if (h != hover_) {
                hover_ = h;
                Render();
            }
            TRACKMOUSEEVENT tme{sizeof(tme), TME_LEAVE, hwnd_, 0};
            TrackMouseEvent(&tme);
            return 0;
        }
        case WM_MOUSELEAVE:
            pressed_ = kHitNone;
            if (hover_ != kHitNone) {
                hover_ = kHitNone;
                Render();
            }
            return 0;
        case WM_LBUTTONDOWN: {
            POINT p{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
            pressed_ = HitTest(p);
            return 0;
        }
        case WM_LBUTTONUP: {
            POINT p{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
            const int hit = HitTest(p);
            const int down = pressed_;
            pressed_ = kHitNone;
            if (hit != kHitNone && hit == down) {
                if (hit >= 0 && onSelect) onSelect(hit);
                else if (hit == kHitPrev && onPage) onPage(true);
                else if (hit == kHitNext && onPage) onPage(false);
            }
            return 0;
        }
        case WM_MOUSEWHEEL: {
            wheelAccum_ += GET_WHEEL_DELTA_WPARAM(wp);
            while (wheelAccum_ >= WHEEL_DELTA) {
                wheelAccum_ -= WHEEL_DELTA;
                if (onPage) onPage(true);
            }
            while (wheelAccum_ <= -WHEEL_DELTA) {
                wheelAccum_ += WHEEL_DELTA;
                if (onPage) onPage(false);
            }
            return 0;
        }
        case WM_MOUSEHWHEEL: {
            hwheelAccum_ += GET_WHEEL_DELTA_WPARAM(wp);
            while (hwheelAccum_ >= WHEEL_DELTA) {
                hwheelAccum_ -= WHEEL_DELTA;
                if (onPage) onPage(false);
            }
            while (hwheelAccum_ <= -WHEEL_DELTA) {
                hwheelAccum_ += WHEEL_DELTA;
                if (onPage) onPage(true);
            }
            return 0;
        }
        case WM_SETTINGCHANGE:
            if (wp == SPI_SETHIGHCONTRAST ||
                (lp && wcscmp(reinterpret_cast<const wchar_t*>(lp), L"ImmersiveColorSet") == 0)) {
                ReadSystemColors();
                if (IsWindowVisible(hwnd_)) Render();
            }
            break;
        case WM_DWMCOLORIZATIONCOLORCHANGED:
            ReadSystemColors();
            if (IsWindowVisible(hwnd_)) Render();
            break;
    }
    return DefWindowProcW(hwnd_, msg, wp, lp);
}

}  // namespace ayime
