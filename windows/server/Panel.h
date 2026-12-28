// What the floating windows of the input method (candidates, menu) have in common: a card with
// rounded corners, a soft shadow and frosted glass, drawn with Direct2D into a DirectComposition
// swap chain; the bundled fonts, and the colours of the system and the settings.
#pragma once

#include <windows.h>
#include <d2d1_1.h>
#include <d2d1effects.h>
#include <d3d11.h>
#include <dcomp.h>
#include <dwrite_3.h>
#include <dxgi1_3.h>
#include <wrl/client.h>

#include <cmath>
#include <filesystem>
#include <functional>
#include <memory>
#include <string>

#include "Backdrop.h"
#include "Settings.h"

namespace ayime {

inline D2D1_COLOR_F Rgba(float r, float g, float b, float a = 1) { return D2D1::ColorF(r, g, b, a); }
inline float Snap(float v, float scale) { return std::round(v * scale) / scale; }

class Panel {
protected:
    template <class T> using ComPtr = Microsoft::WRL::ComPtr<T>;
    using Draw = std::function<void(ID2D1SolidColorBrush* brush, float ox, float oy)>;

    bool Prepare();   // once hwnd_ exists
    bool CreateDevice();
    void ReleaseDevice();
    bool EnsureSwapChain(UINT width, UINT height);
    void LoadFonts();
    void ReadSystemColors();
    float Scale() const { return dpi_ / 96.0f; }
    ComPtr<IDWriteTextFormat> MakeFormat(float size, int weight);
    ComPtr<IDWriteTextFormat> MakeVariableFormat(const std::wstring& family, float size, int weight);
    // Shows a card of `size` with what `draw` puts on it; its top left corner is at (ox, oy).
    void Paint(D2D1_SIZE_F size, float radius, const Draw& draw, bool allowRetry = true);

    HWND hwnd_ = nullptr;
    HINSTANCE instance_ = nullptr;
    UINT dpi_ = 96;

    ComPtr<ID3D11Device> d3d_;
    ComPtr<IDXGIDevice> dxgiDevice_;
    ComPtr<IDXGIFactory2> dxgiFactory_;
    ComPtr<IDXGISwapChain1> swapChain_;
    ComPtr<ID2D1Factory1> d2dFactory_;
    ComPtr<ID2D1Device> d2dDevice_;
    ComPtr<ID2D1DeviceContext> dc_;
    ComPtr<IDCompositionDevice> dcomp_;
    ComPtr<IDCompositionTarget> target_;
    ComPtr<IDCompositionVisual> visual_;
    ComPtr<IDWriteFactory5> dwrite_;
    std::unique_ptr<Backdrop> backdrop_;   // frosted glass (Windows 11); null: plain DirectComposition
    ComPtr<IDWriteFontCollection1> fonts_;           // bundled and imported fonts
    ComPtr<IDWriteFontCollection2> variableFonts_;   // the same, by typographic family
    UINT swapWidth_ = 0, swapHeight_ = 0;

    std::filesystem::path fontsDir_, userFontsDir_;
    Settings settings_;

    float margin_ = 22;   // room for the shadow (3*stdDev + offsetY = 21 DIP) around the card

    // Colours
    bool dark_ = false;
    bool highContrast_ = false;
    bool translucent_ = false;   // backdrop available and transparency effects on
    D2D1_COLOR_F accent_{}, background_{}, border_{}, text_{}, secondary_{}, selectedText_{};
};

}  // namespace ayime
