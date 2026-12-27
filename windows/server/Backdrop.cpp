#include "Backdrop.h"

#include <unknwn.h>
#include <dxgi.h>
#include <dwmapi.h>
#include <DispatcherQueue.h>
#include <windows.ui.composition.interop.h>

#include <algorithm>
#include <cmath>

#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Numerics.h>
#include <winrt/Windows.System.h>
#include <winrt/Windows.UI.Composition.Desktop.h>
#include <winrt/Windows.UI.Composition.h>

namespace ayime {

namespace wuc = winrt::Windows::UI::Composition;
namespace abi = ABI::Windows::UI::Composition;

struct Backdrop::Impl {
    winrt::Windows::System::DispatcherQueueController queue{nullptr};
    wuc::Compositor compositor{nullptr};
    wuc::Desktop::DesktopWindowTarget target{nullptr};
    wuc::ContainerVisual root{nullptr};
    wuc::SpriteVisual glass{nullptr};
    wuc::SpriteVisual content{nullptr};
    wuc::CompositionRoundedRectangleGeometry shape{nullptr};
};

Backdrop::Backdrop(std::unique_ptr<Impl> impl) : impl_(std::move(impl)) {}

Backdrop::~Backdrop() {
    if (!impl_) return;
    try {
        impl_->target = nullptr;
        impl_->content = nullptr;
        impl_->glass = nullptr;
        impl_->root = nullptr;
        if (impl_->compositor) impl_->compositor.Close();
        impl_->compositor = nullptr;
    } catch (...) {
    }
}

std::unique_ptr<Backdrop> Backdrop::Create(HWND hwnd) { return Make(hwnd, false); }
std::unique_ptr<Backdrop> Backdrop::CreateBehindChildren(HWND hwnd) { return Make(hwnd, true); }

bool Backdrop::Enabled() {
    // Without a graphics driver DWM draws in software and leaves the blur out.
    static const bool hardware = [] {
        IDXGIFactory1* factory = nullptr;
        if (FAILED(CreateDXGIFactory1(IID_PPV_ARGS(&factory)))) return false;
        bool found = false;
        IDXGIAdapter1* adapter = nullptr;
        for (UINT i = 0; !found && SUCCEEDED(factory->EnumAdapters1(i, &adapter)); ++i) {
            DXGI_ADAPTER_DESC1 desc{};
            const bool basic = FAILED(adapter->GetDesc1(&desc)) || (desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) ||
                               (desc.VendorId == 0x1414 && desc.DeviceId == 0x8C);   // Microsoft Basic Render Driver
            found = !basic;
            adapter->Release();
        }
        factory->Release();
        return found;
    }();
    if (!hardware || GetSystemMetrics(SM_REMOTESESSION)) return false;
    SYSTEM_POWER_STATUS power{};
    if (GetSystemPowerStatus(&power) && power.SystemStatusFlag == 1) return false;   // battery saver
    DWORD value = 1, size = sizeof(value);
    RegGetValueW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
                 L"EnableTransparency", RRF_RT_REG_DWORD, nullptr, &value, &size);
    return value != 0;
}

std::unique_ptr<Backdrop> Backdrop::Make(HWND hwnd, bool behindChildren) {
    // Lets a desktop (non-UWP) window sample what is behind it. Windows 11 only.
    const BOOL on = TRUE;
    if (FAILED(DwmSetWindowAttribute(hwnd, 17 /* DWMWA_USE_HOSTBACKDROPBRUSH */, &on, sizeof(on)))) return nullptr;
    try {
        auto impl = std::make_unique<Impl>();
        // Windows.UI.Composition needs a dispatcher queue on this (UI) thread.
        if (!winrt::Windows::System::DispatcherQueue::GetForCurrentThread()) {
            // The thread is already an STA (main.cpp), so no apartment is set up here.
            DispatcherQueueOptions options{sizeof(options), DQTYPE_THREAD_CURRENT, DQTAT_COM_NONE};
            winrt::check_hresult(CreateDispatcherQueueController(
                options, reinterpret_cast<ABI::Windows::System::IDispatcherQueueController**>(
                             winrt::put_abi(impl->queue))));
        }
        impl->compositor = wuc::Compositor();
        auto desktop = impl->compositor.as<abi::Desktop::ICompositorDesktopInterop>();
        winrt::check_hresult(desktop->CreateDesktopWindowTarget(
            hwnd, !behindChildren, reinterpret_cast<abi::Desktop::IDesktopWindowTarget**>(winrt::put_abi(impl->target))));

        impl->root = impl->compositor.CreateContainerVisual();
        impl->root.RelativeSizeAdjustment({1.0f, 1.0f});
        impl->target.Root(impl->root);

        impl->glass = impl->compositor.CreateSpriteVisual();
        impl->glass.Brush(impl->compositor.CreateHostBackdropBrush());
        if (behindChildren) {
            impl->glass.RelativeSizeAdjustment({1.0f, 1.0f});
            impl->root.Children().InsertAtBottom(impl->glass);
            return std::unique_ptr<Backdrop>(new Backdrop(std::move(impl)));
        }
        impl->shape = impl->compositor.CreateRoundedRectangleGeometry();
        impl->glass.Clip(impl->compositor.CreateGeometricClip(impl->shape));
        impl->glass.IsVisible(false);
        impl->root.Children().InsertAtBottom(impl->glass);

        impl->content = impl->compositor.CreateSpriteVisual();
        impl->content.RelativeSizeAdjustment({1.0f, 1.0f});
        impl->root.Children().InsertAtTop(impl->content);
        return std::unique_ptr<Backdrop>(new Backdrop(std::move(impl)));
    } catch (...) {
    }
    const BOOL off = FALSE;
    DwmSetWindowAttribute(hwnd, 17, &off, sizeof(off));
    return nullptr;
}

void Backdrop::SetSwapChain(IDXGISwapChain1* swapChain) {
    try {
        if (!swapChain) {
            impl_->content.Brush(nullptr);
            return;
        }
        auto interop = impl_->compositor.as<abi::ICompositorInterop>();
        wuc::ICompositionSurface surface{nullptr};
        winrt::check_hresult(interop->CreateCompositionSurfaceForSwapChain(
            swapChain, reinterpret_cast<abi::ICompositionSurface**>(winrt::put_abi(surface))));
        auto brush = impl_->compositor.CreateSurfaceBrush(surface);
        // One swap-chain pixel per window pixel, anchored top-left.
        brush.Stretch(wuc::CompositionStretch::None);
        brush.HorizontalAlignmentRatio(0.0f);
        brush.VerticalAlignmentRatio(0.0f);
        impl_->content.Brush(brush);
    } catch (...) {
    }
}

void Backdrop::Update(float left, float top, float width, float height, float radius, bool glass) {
    try {
        const float l = std::round(left);
        const float t = std::round(top);
        const float w = std::max(0.0f, std::round(width));
        const float h = std::max(0.0f, std::round(height));
        const float r = std::max(0.0f, std::round(radius));
        impl_->glass.IsVisible(glass);
        impl_->glass.Offset({l, t, 0.0f});
        impl_->glass.Size({w, h});
        impl_->shape.Size({w, h});
        impl_->shape.CornerRadius({r, r});
    } catch (...) {
    }
}

}  // namespace ayime
