// The candidate window: a borderless, non-activating popup rendered with
// Direct2D into a DirectComposition swap chain, so it can have true rounded
// corners, a soft shadow and smooth animations on Windows 10 and 11.
#pragma once

#include <windows.h>
#include <d2d1_1.h>
#include <d2d1effects.h>
#include <d3d11.h>
#include <dcomp.h>
#include <dwrite_3.h>
#include <dxgi1_3.h>
#include <wrl/client.h>

#include <filesystem>
#include <functional>
#include <memory>
#include <string>
#include <vector>

#include "Backdrop.h"
#include "RimeHost.h"
#include "Settings.h"

namespace ayime {

class CandidateWindow {
public:
    std::function<void(int index)> onSelect;      // mouse click on a candidate
    std::function<void(bool backward)> onPage;    // wheel or page arrows

    bool Create(HINSTANCE instance, const std::filesystem::path& fontsDir,
                const std::filesystem::path& userFontsDir);
    void Destroy();
    void ApplySettings(const Settings& settings);
    void ReloadFonts();
    // Shows `state` near `caret` (screen pixels); hides when there is nothing to show.
    void Update(const CandidateState& state, const RECT& caret);
    // Briefly shows one character (中 / 英 / 译) near the caret after switching modes.
    void ShowModeTip(const wchar_t* glyph, bool muted, const RECT& caret);
    void Hide();
    HWND hwnd() const { return hwnd_; }

private:
    template <class T> using ComPtr = Microsoft::WRL::ComPtr<T>;

    struct Item {
        D2D1_RECT_F rect{};       // highlight area, in DIPs relative to the card
        ComPtr<IDWriteTextLayout> label, text, comment;
        D2D1_POINT_2F labelAt{}, textAt{}, commentAt{};
    };

    static constexpr int kHitNone = -1;
    static constexpr int kHitPrev = -2;
    static constexpr int kHitNext = -3;

    static LRESULT CALLBACK WndProc(HWND, UINT, WPARAM, LPARAM);
    LRESULT Handle(UINT msg, WPARAM wp, LPARAM lp);

    bool CreateDevice();
    void ReleaseDevice();
    bool EnsureSwapChain(UINT width, UINT height);
    void LoadFonts();
    void ReadSystemColors();
    void Layout();
    void LayoutCard();
    void Render(bool allowRetry = true);
    void Place(const RECT& caret);
    int HitTest(POINT client) const;
    bool InCard(POINT client) const;
    void RefreshHover();
    float Scale() const { return dpi_ / 96.0f; }
    ComPtr<IDWriteTextFormat> MakeFormat(float size, int weight);
    ComPtr<IDWriteTextFormat> MakeVariableFormat(const std::wstring& family, float size, int weight);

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
    CandidateState state_;
    bool modeTip_ = false;
    std::wstring tipGlyph_;
    bool tipMuted_ = false;
    RECT caret_{};

    // Layout results (DIPs)
    std::vector<Item> items_;
    ComPtr<IDWriteTextLayout> preedit_;
    D2D1_POINT_2F preeditAt_{};
    float preeditDividerY_ = -1.f;
    ComPtr<IDWriteTextLayout> cardText_, cardTitle_, cardHint_;   // the translation
    D2D1_POINT_2F cardTextAt_{}, cardTitleAt_{}, cardHintAt_{};
    size_t preeditDisplayCaret_ = 0;
    bool hasPager_ = false;
    D2D1_RECT_F prevRect_{}, nextRect_{};
    float pagerDividerX_ = -1.f;
    float pagerDividerY_ = -1.f;
    D2D1_SIZE_F card_{};
    float margin_ = 22;   // room for the shadow (3*stdDev + offsetY = 21 DIP) around the card
    float cardRadius_ = 14;
    float pillRadius_ = 6;
    float textInset_ = 14;   // card edge to the first candidate's number
    int hover_ = kHitNone;
    int pressed_ = kHitNone;
    int wheelAccum_ = 0;
    int hwheelAccum_ = 0;

    // Colours
    bool dark_ = false;
    bool highContrast_ = false;
    bool translucent_ = false;   // backdrop available and transparency effects on
    D2D1_COLOR_F accent_{}, background_{}, border_{}, text_{}, secondary_{}, selectedText_{};

    // Highlight animation
    D2D1_RECT_F pillFrom_{}, pillTo_{}, pill_{};
    ULONGLONG animStart_ = 0;
    bool animating_ = false;
    int lastHighlighted_ = -1;
    int lastPage_ = -1;
};

}  // namespace ayime
