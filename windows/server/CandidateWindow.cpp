#include "CandidateWindow.h"

#include <shellscalingapi.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>

#include "../common/Accent.h"
#include "../common/Utf.h"

namespace ayime {
namespace fs = std::filesystem;

namespace {
constexpr wchar_t kClassName[] = L"AYIME.Candidates";
constexpr UINT_PTR kAnimTimer = 1;
constexpr UINT_PTR kTipTimer = 2;
constexpr ULONGLONG kAnimMs = 110;
constexpr wchar_t kBundledFamily[] = L"HarmonyOS Sans SC";

D2D1_COLOR_F Rgba(float r, float g, float b, float a = 1) { return D2D1::ColorF(r, g, b, a); }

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
    Microsoft::WRL::ComPtr<IDWriteFontSetBuilder1> builder;
    if (FAILED(dwrite_->CreateFontSetBuilder(&builder))) return;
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
    if (SUCCEEDED(builder->CreateFontSet(&set))) dwrite_->CreateFontCollectionFromFontSet(set.Get(), &fonts_);
}

void CandidateWindow::ReadSystemColors() {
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
    // Over the frosted backdrop the card is a neutral tint about as dense as the
    // system's acrylic menus (light stays light over dark content); otherwise nearly opaque.
    translucent_ = backdrop_ && ReadDword(HKEY_CURRENT_USER,
                                          L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
                                          L"EnableTransparency", 1) != 0;
    if (dark_) {
        // Neutral graphite, no tint.
        background_ = Rgba(0.125f, 0.13f, 0.14f, translucent_ ? 0.8f : 0.985f);
        border_ = Rgba(1, 1, 1, 0.11f);
        text_ = Rgba(0.96f, 0.96f, 0.97f);
        secondary_ = Rgba(0.63f, 0.63f, 0.67f);
    } else {
        background_ = Rgba(0.985f, 0.985f, 0.99f, translucent_ ? 0.86f : 0.98f);
        border_ = Rgba(0, 0, 0, 0.10f);
        text_ = Rgba(0.11f, 0.11f, 0.12f);
        secondary_ = Rgba(0.45f, 0.45f, 0.48f);
    }
    selectedText_ = Rgba(1, 1, 1);
}

void CandidateWindow::ApplySettings(const Settings& settings) {
    settings_ = settings;
    LoadFonts();
    ReadSystemColors();
    if (IsWindowVisible(hwnd_)) {
        Layout();
        Render();
    }
}

Microsoft::WRL::ComPtr<IDWriteTextFormat> CandidateWindow::MakeFormat(float size, int weight) {
    std::wstring family = settings_.fontFamily == "system" ? kBundledFamily : Utf8ToWide(settings_.fontFamily);
    IDWriteFontCollection* collection = nullptr;
    if (fonts_) {
        UINT32 index = 0;
        BOOL exists = FALSE;
        if (SUCCEEDED(fonts_->FindFamilyName(family.c_str(), &index, &exists)) && exists) collection = fonts_.Get();
    }
    if (!collection && settings_.fontFamily == "system") family = L"Microsoft YaHei UI";
    Microsoft::WRL::ComPtr<IDWriteTextFormat> format;
    dwrite_->CreateTextFormat(family.c_str(), collection, DWRITE_FONT_WEIGHT(weight), DWRITE_FONT_STYLE_NORMAL,
                              DWRITE_FONT_STRETCH_NORMAL, size, L"zh-CN", &format);
    if (format) format->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
    return format;
}

void CandidateWindow::Layout() {
    items_.clear();
    preedit_.Reset();
    const float size = float(settings_.fontSize);

    if (modeTip_) {
        auto f = MakeFormat(size * 1.15f, 500);
        Item item;
        const wchar_t* t = tipAscii_ ? L"\x82F1" : L"\x4E2D";  // 英 / 中
        dwrite_->CreateTextLayout(t, 1, f.Get(), 400, 200, &item.text);
        DWRITE_TEXT_METRICS m{};
        item.text->GetMetrics(&m);
        float side = std::max(m.widthIncludingTrailingWhitespace, m.height) + 16;
        item.rect = D2D1::RectF(0, 0, side, side);
        item.textAt = D2D1::Point2F((side - m.widthIncludingTrailingWhitespace) / 2, (side - m.height) / 2);
        items_.push_back(std::move(item));
        card_ = D2D1::SizeF(side, side);
        pillRadius_ = 8;
        textInset_ = 0;
        return;
    }

    auto textFormat = MakeFormat(size, settings_.fontWeight);
    auto labelFormat = MakeFormat(size * 0.75f, 400);
    auto commentFormat = MakeFormat(size * 0.72f, 400);
    if (!textFormat || !labelFormat || !commentFormat) return;

    // One inset on every side, as in macOS menus: the highlight sits the same distance
    // from the card's top, bottom and leading edge, and its corners are concentric with
    // the card's (radius = card radius - inset, a capsule once the card is one).
    const float inset = std::max(4.f, std::round(size * 0.25f));
    const float gap = 2, labelGap = std::round(size * 0.3f);
    float lineHeight = size * 1.33f;
    {
        ComPtr<IDWriteTextLayout> probe;
        if (SUCCEEDED(dwrite_->CreateTextLayout(L"\x6C49", 1, textFormat.Get(), 400, 200, &probe))) {
            DWRITE_TEXT_METRICS m{};
            probe->GetMetrics(&m);
            lineHeight = m.height;
        }
    }
    const float padY = std::round(3 + size * 0.12f);
    const float itemHeight = lineHeight + 2 * padY;
    const float cardRadius = std::min(float(settings_.cornerRadius), itemHeight / 2 + inset);
    pillRadius_ = std::clamp(cardRadius - inset, 3.f, itemHeight / 2);
    // Text clears the highlight's curve; a capsule needs a little more room at its ends.
    const float padX = std::round(std::max(size * 0.5f, pillRadius_ * 0.6f + 2));
    textInset_ = inset + padX;
    const float edgeX = inset, edgeY = inset;

    float top = edgeY;
    float preeditWidth = 0;
    if (settings_.showPinyin && !state_.preedit.empty()) {
        auto f = MakeFormat(size * 0.8f, 400);
        dwrite_->CreateTextLayout(state_.preedit.c_str(), UINT32(state_.preedit.size()), f.Get(), 4096, 512, &preedit_);
        DWRITE_TEXT_METRICS m{};
        preedit_->GetMetrics(&m);
        preeditAt_ = D2D1::Point2F(edgeX + padX, top + 2);
        preeditWidth = m.widthIncludingTrailingWhitespace + 2 * (edgeX + padX);
        top += m.height + 2;
    }

    const bool vertical = settings_.candidateLayout == "vertical";
    float x = edgeX, y = top, maxRight = 0;
    std::vector<float> widths;
    for (size_t i = 0; i < state_.candidates.size(); ++i) {
        const auto& c = state_.candidates[i];
        Item item;
        std::wstring label = std::to_wstring(i + 1);
        dwrite_->CreateTextLayout(label.c_str(), UINT32(label.size()), labelFormat.Get(), 400, 200, &item.label);
        dwrite_->CreateTextLayout(c.text.c_str(), UINT32(c.text.size()), textFormat.Get(), 4096, 512, &item.text);
        std::wstring comment = c.comment.size() > 24 ? c.comment.substr(0, 24) + L"\x2026" : c.comment;
        if (!comment.empty())
            dwrite_->CreateTextLayout(comment.c_str(), UINT32(comment.size()), commentFormat.Get(), 4096, 512,
                                      &item.comment);
        DWRITE_TEXT_METRICS lm{}, tm{}, cm{};
        item.label->GetMetrics(&lm);
        item.text->GetMetrics(&tm);
        if (item.comment) item.comment->GetMetrics(&cm);
        const float h = std::max(itemHeight, padY * 2 + std::max({lm.height, tm.height, cm.height}));
        const float w = padX + lm.widthIncludingTrailingWhitespace + labelGap + tm.widthIncludingTrailingWhitespace +
                        (item.comment ? labelGap + cm.widthIncludingTrailingWhitespace : 0) + padX;
        item.rect = D2D1::RectF(x, y, x + w, y + h);
        float cx = x + padX;
        // Numbers share the candidates' baseline.
        DWRITE_LINE_METRICS lineL{}, lineT{};
        UINT32 n = 0;
        item.label->GetLineMetrics(&lineL, 1, &n);
        item.text->GetLineMetrics(&lineT, 1, &n);
        const float textTop = y + (h - tm.height) / 2;
        item.labelAt = D2D1::Point2F(cx, textTop + lineT.baseline - lineL.baseline);
        cx += lm.widthIncludingTrailingWhitespace + labelGap;
        item.textAt = D2D1::Point2F(cx, textTop);
        cx += tm.widthIncludingTrailingWhitespace + labelGap;
        DWRITE_LINE_METRICS lineC{};
        if (item.comment) item.comment->GetLineMetrics(&lineC, 1, &n);
        item.commentAt = D2D1::Point2F(cx, textTop + lineT.baseline - lineC.baseline);
        maxRight = std::max(maxRight, x + w);
        widths.push_back(w);
        if (vertical) y += h + gap;
        else x += w + gap;
        items_.push_back(std::move(item));
    }
    if (vertical && !items_.empty()) {
        // Every row as wide as the widest one, so highlights line up.
        float widest = 0;
        for (float w : widths) widest = std::max(widest, w);
        for (auto& item : items_) item.rect.right = item.rect.left + widest;
        maxRight = edgeX + widest;
        y -= gap;
    } else if (!items_.empty()) {
        y += items_[0].rect.bottom - items_[0].rect.top;
    } else {
        y = top - 4;
    }
    card_ = D2D1::SizeF(std::max(maxRight + edgeX, preeditWidth), y + edgeY);
}

void CandidateWindow::Place(const RECT& caret) {
    HMONITOR monitor = MonitorFromRect(&caret, MONITOR_DEFAULTTONEAREST);
    UINT dx = 96, dy = 96;
    if (FAILED(GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &dx, &dy))) dx = 96;
    dpi_ = dx;
    MONITORINFO mi{sizeof(mi)};
    GetMonitorInfoW(monitor, &mi);
    const float s = Scale();
    const int w = int(std::ceil((card_.width + 2 * margin_) * s));
    const int h = int(std::ceil((card_.height + 2 * margin_) * s));
    const int m = int(margin_ * s);
    // The first candidate's number lines up with the caret.
    int x = caret.left - m - int(textInset_ * s);
    int y = caret.bottom + int(3 * s) - m;
    if (y + h - m > mi.rcWork.bottom) y = caret.top - h + m - int(3 * s);
    x = std::clamp(x, int(mi.rcWork.left) - m, std::max(int(mi.rcWork.left) - m, int(mi.rcWork.right) - w + m));
    if (!EnsureSwapChain(UINT(w), UINT(h))) return;
    Render();
    SetWindowPos(hwnd_, HWND_TOPMOST, x, y, w, h, SWP_NOACTIVATE | SWP_SHOWWINDOW);
}

void CandidateWindow::Update(const CandidateState& state, const RECT& caret) {
    if (state.composing || !state.candidates.empty()) KillTimer(hwnd_, kTipTimer);
    modeTip_ = false;
    const bool samePage = IsWindowVisible(hwnd_) && state.pageNo == lastPage_ &&
                          state.candidates.size() == state_.candidates.size() && state_.composing;
    state_ = state;
    if (!state.composing && state.candidates.empty()) {
        Hide();
        return;
    }
    if (caret.right > caret.left || caret.bottom > caret.top || caret.left || caret.top) caret_ = caret;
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
        }
    }
    lastHighlighted_ = hi;
    lastPage_ = state.pageNo;
    hover_ = -1;
    Place(caret_);
}

void CandidateWindow::ShowModeTip(bool ascii, const RECT& caret) {
    if (state_.composing && IsWindowVisible(hwnd_)) return;
    modeTip_ = true;
    tipAscii_ = ascii;
    if (caret.right > caret.left || caret.bottom > caret.top || caret.left || caret.top) caret_ = caret;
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
    modeTip_ = false;
    state_ = CandidateState();
    if (IsWindowVisible(hwnd_)) ShowWindow(hwnd_, SW_HIDE);
}

void CandidateWindow::Render() {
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

    // A radius beyond half the card's height would just be a capsule.
    const float radius = std::min({modeTip_ ? 12.f : float(settings_.cornerRadius), card_.height / 2, card_.width / 2});
    // The highlight follows the window's curve (concentric corners), set in Layout().
    const float pillRadius = pillRadius_;
    const D2D1_ROUNDED_RECT card =
        D2D1::RoundedRect(D2D1::RectF(margin_, margin_, margin_ + card_.width, margin_ + card_.height), radius, radius);

    // Shape for the shadow, recorded into a command list.
    Microsoft::WRL::ComPtr<ID2D1CommandList> shape;
    Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> brush;
    if (SUCCEEDED(dc_->CreateCommandList(&shape))) {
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
    dc_->DrawRoundedRectangle(card, brush.Get(), 1.0f / s);

    const float ox = margin_, oy = margin_;
    if (modeTip_) {
        if (!items_.empty() && items_[0].text) {
            brush->SetColor(text_);
            dc_->DrawTextLayout(D2D1::Point2F(ox + items_[0].textAt.x, oy + items_[0].textAt.y), items_[0].text.Get(),
                                brush.Get(), D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
        }
    } else {
        if (preedit_) {
            brush->SetColor(secondary_);
            dc_->DrawTextLayout(D2D1::Point2F(ox + preeditAt_.x, oy + preeditAt_.y), preedit_.Get(), brush.Get());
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
        for (size_t i = 0; i < items_.size(); ++i) {
            const Item& item = items_[i];
            // While the highlight slides, text turns white once the pill covers most of it.
            const D2D1_RECT_F& r = item.rect;
            float overlap = std::max(0.f, std::min(r.right, pill_.right) - std::max(r.left, pill_.left)) /
                            std::max(1.f, r.right - r.left);
            const bool selected = int(i) == hi && overlap > 0.5f;
            if (item.label) {
                brush->SetColor(selected ? Rgba(1, 1, 1, 0.8f) : secondary_);
                dc_->DrawTextLayout(D2D1::Point2F(ox + item.labelAt.x, oy + item.labelAt.y), item.label.Get(), brush.Get());
            }
            if (item.text) {
                brush->SetColor(selected ? selectedText_ : text_);
                dc_->DrawTextLayout(D2D1::Point2F(ox + item.textAt.x, oy + item.textAt.y), item.text.Get(), brush.Get(),
                                    D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
            }
            if (item.comment) {
                brush->SetColor(selected ? Rgba(1, 1, 1, 0.75f) : secondary_);
                dc_->DrawTextLayout(D2D1::Point2F(ox + item.commentAt.x, oy + item.commentAt.y), item.comment.Get(),
                                    brush.Get());
            }
        }
    }

    HRESULT hr = dc_->EndDraw();
    dc_->SetTarget(nullptr);
    bitmap.Reset();
    surface.Reset();
    if (hr == HRESULT(D2DERR_RECREATE_TARGET)) {
        ReleaseDevice();
        CreateDevice();
        return;
    }
    if (backdrop_) {
        backdrop_->Update(margin_ * s, margin_ * s, card_.width * s, card_.height * s, radius * s, translucent_);
    }
    hr = swapChain_->Present(0, 0);
    if (hr == HRESULT(DXGI_ERROR_DEVICE_REMOVED) || hr == HRESULT(DXGI_ERROR_DEVICE_RESET)) {
        ReleaseDevice();
        CreateDevice();
        return;
    }
    if (dcomp_) dcomp_->Commit();
}

int CandidateWindow::HitTest(POINT p) const {
    if (modeTip_) return -1;
    const float s = Scale();
    const float x = p.x / s - margin_, y = p.y / s - margin_;
    for (size_t i = 0; i < items_.size(); ++i) {
        const auto& r = items_[i].rect;
        if (x >= r.left && x < r.right && y >= r.top && y < r.bottom) return int(i);
    }
    return -1;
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
        case WM_MOUSEACTIVATE:
            return MA_NOACTIVATE;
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
            if (hover_ != -1) {
                hover_ = -1;
                Render();
            }
            return 0;
        case WM_LBUTTONUP: {
            POINT p{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
            int i = HitTest(p);
            if (i >= 0 && onSelect) onSelect(i);
            return 0;
        }
        case WM_MOUSEWHEEL:
            if (onPage) onPage(GET_WHEEL_DELTA_WPARAM(wp) > 0);
            return 0;
        case WM_SETTINGCHANGE:
            if (lp && wcscmp(reinterpret_cast<const wchar_t*>(lp), L"ImmersiveColorSet") == 0) {
                ReadSystemColors();
                if (IsWindowVisible(hwnd_)) Render();
            }
            break;
        case WM_DWMCOLORIZATIONCOLORCHANGED:
            ReadSystemColors();
            break;
    }
    return DefWindowProcW(hwnd_, msg, wp, lp);
}

}  // namespace ayime
