// Frosted glass behind the candidate card: what is behind the window, blurred
// by DWM (the host backdrop that system acrylic uses), clipped to the card's
// rounded rectangle, with the Direct2D swap chain drawn on top.
//
// Windows 11 only (DWMWA_USE_HOSTBACKDROPBRUSH); Create() returns nullptr
// elsewhere and the candidate window keeps its opaque DirectComposition path.
#pragma once

#include <windows.h>
#include <dxgi1_2.h>

#include <memory>

namespace ayime {

class Backdrop {
public:
    ~Backdrop();
    static std::unique_ptr<Backdrop> Create(HWND hwnd);
    // The same glass filling a whole window, behind its child windows (the settings window).
    static std::unique_ptr<Backdrop> CreateBehindChildren(HWND hwnd);
    // Whether Windows blurs what is behind a window right now. Otherwise (transparency effects
    // off, battery saver, a remote session, no graphics driver) the blur comes out black, and
    // the caller paints a solid colour instead.
    static bool Enabled();

    // The swap chain fills the window, pixel for pixel. nullptr detaches it.
    void SetSwapChain(IDXGISwapChain1* swapChain);
    // Card rectangle and corner radius in window pixels; `glass` shows the blur.
    void Update(float left, float top, float width, float height, float radius, bool glass);

private:
    struct Impl;
    explicit Backdrop(std::unique_ptr<Impl> impl);
    static std::unique_ptr<Backdrop> Make(HWND hwnd, bool behindChildren);
    std::unique_ptr<Impl> impl_;
};

}  // namespace ayime
