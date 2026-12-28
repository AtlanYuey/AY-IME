#include "Panel.h"

#include <algorithm>
#include <cmath>

#include "../common/Accent.h"
#include "../common/Utf.h"

namespace ayime {
namespace fs = std::filesystem;

namespace {
constexpr wchar_t kDefaultFamily[] = L"AtlanYuey Sans SC Variable";    // fontFamily "system"
constexpr wchar_t kRoundedFamily[] = L"AtlanYuey Sans R SC Variable";  // fontFamily "rounded"
constexpr wchar_t kWindowsFamily[] = L"Microsoft YaHei UI";            // fontFamily "os", and the fallback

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
}  // namespace

bool Panel::Prepare() {
    backdrop_ = Backdrop::Create(hwnd_);
    if (FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory5),
                                   reinterpret_cast<IUnknown**>(dwrite_.GetAddressOf()))))
        return false;
    LoadFonts();
    ReadSystemColors();
    return CreateDevice();
}

bool Panel::CreateDevice() {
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

void Panel::ReleaseDevice() {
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

bool Panel::EnsureSwapChain(UINT width, UINT height) {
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

void Panel::LoadFonts() {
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
Microsoft::WRL::ComPtr<IDWriteTextFormat> Panel::MakeVariableFormat(const std::wstring& family, float size,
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

void Panel::ReadSystemColors() {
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

Microsoft::WRL::ComPtr<IDWriteTextFormat> Panel::MakeFormat(float size, int weight) {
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

void Panel::Paint(D2D1_SIZE_F size, float radius, const Draw& draw, bool allowRetry) {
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

    const float ox = Snap(margin_, s), oy = Snap(margin_, s);
    const D2D1_ROUNDED_RECT card =
        D2D1::RoundedRect(D2D1::RectF(ox, oy, ox + size.width, oy + size.height), radius, radius);
    const float halfPx = 0.5f / s;
    const D2D1_ROUNDED_RECT borderRect =
        D2D1::RoundedRect(D2D1::RectF(ox + halfPx, oy + halfPx, ox + size.width - halfPx, oy + size.height - halfPx),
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

    draw(brush.Get(), ox, oy);

    HRESULT hr = dc_->EndDraw();
    dc_->SetTarget(nullptr);
    bitmap.Reset();
    surface.Reset();
    if (hr == HRESULT(D2DERR_RECREATE_TARGET)) {
        const UINT oldW = swapWidth_, oldH = swapHeight_;
        ReleaseDevice();
        if (allowRetry && CreateDevice() && oldW && oldH && EnsureSwapChain(oldW, oldH)) Paint(size, radius, draw, false);
        return;
    }
    if (backdrop_) {
        backdrop_->Update(ox * s, oy * s, size.width * s, size.height * s, radius * s, translucent_);
    }
    hr = swapChain_->Present(0, 0);
    if (hr == HRESULT(DXGI_ERROR_DEVICE_REMOVED) || hr == HRESULT(DXGI_ERROR_DEVICE_RESET)) {
        const UINT oldW = swapWidth_, oldH = swapHeight_;
        ReleaseDevice();
        if (allowRetry && CreateDevice() && oldW && oldH && EnsureSwapChain(oldW, oldH)) Paint(size, radius, draw, false);
        return;
    }
    if (dcomp_) dcomp_->Commit();
}

}  // namespace ayime
