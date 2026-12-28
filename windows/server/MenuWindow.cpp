#include "MenuWindow.h"

#include <shellscalingapi.h>
#include <windowsx.h>

#include <algorithm>
#include <array>
#include <cmath>

namespace ayime {

namespace {
constexpr wchar_t kClassName[] = L"AYIME.Menu";
constexpr UINT_PTR kWatchTimer = 1;
constexpr UINT_PTR kChosenTimer = 2;
constexpr ULONGLONG kSwitchMs = 120;   // a switch moves before the menu closes
constexpr ULONGLONG kCloseMs = 200;

constexpr float kFont = 13.5f;
constexpr float kPadding = 5;       // card edge to the rows
constexpr float kRow = 34;
constexpr float kRowRadius = 6;
constexpr float kRadius = kRowRadius + kPadding;   // concentric with the rows
constexpr float kIcon = 16;
constexpr float kInset = 11;        // row edge to its icon
constexpr float kIconGap = 12;
constexpr float kSwitchWidth = 32, kSwitchHeight = 17;
constexpr float kMinWidth = 212;

bool Inside(const D2D1_RECT_F& r, float x, float y) { return x >= r.left && x < r.right && y >= r.top && y < r.bottom; }

D2D1_RECT_F Move(const D2D1_RECT_F& r, float dx, float dy) {
    return D2D1::RectF(r.left + dx, r.top + dy, r.right + dx, r.bottom + dy);
}

float Ease(float t) {
    t = std::clamp(t, 0.f, 1.f);
    return 1 - (1 - t) * (1 - t) * (1 - t);
}

D2D1_COLOR_F Mix(const D2D1_COLOR_F& a, const D2D1_COLOR_F& b, float t) {
    return Rgba(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, a.a + (b.a - a.a) * t);
}

D2D1_COLOR_F Alpha(const D2D1_COLOR_F& c, float a) { return Rgba(c.r, c.g, c.b, c.a * a); }
}  // namespace

bool MenuWindow::Create(HINSTANCE instance, const std::filesystem::path& fontsDir,
                        const std::filesystem::path& userFontsDir) {
    instance_ = instance;
    fontsDir_ = fontsDir;
    userFontsDir_ = userFontsDir;
    WNDCLASSEXW wc{sizeof(wc)};
    wc.lpfnWndProc = WndProc;
    wc.hInstance = instance;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.lpszClassName = kClassName;
    RegisterClassExW(&wc);
    hwnd_ = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOREDIRECTIONBITMAP, kClassName, L"月影输入法",
                            WS_POPUP, 0, 0, 1, 1, nullptr, nullptr, instance, this);
    return hwnd_ && Prepare();
}

void MenuWindow::Destroy() {
    ReleaseDevice();
    backdrop_.reset();
    if (hwnd_) DestroyWindow(hwnd_);
    hwnd_ = nullptr;
}

void MenuWindow::ApplySettings(const Settings& settings) {
    settings_ = settings;
    if (!hwnd_) return;
    LoadFonts();
    ReadSystemColors();
}

bool MenuWindow::Show(std::vector<MenuItem> items, POINT at, bool activate) {
    // A screen reader knows the menus of Windows, not this one.
    BOOL reader = FALSE;
    if (!hwnd_ || (SystemParametersInfoW(SPI_GETSCREENREADER, 0, &reader, 0) && reader)) return false;
    Hide();
    rows_.clear();
    for (auto& item : items) {
        Row row;
        row.knob = item.on ? 1.f : 0.f;
        if (item.options.size() > 3) item.options.resize(3);
        if (item.kind == MenuItem::Kind::Choice) choice_ = choiceFrom_ = float(item.chosen);
        row.item = std::move(item);
        rows_.push_back(std::move(row));
    }
    ReadSystemColors();

    const HMONITOR monitor = MonitorFromPoint(at, MONITOR_DEFAULTTONEAREST);
    UINT dx = 96, dy = 96;
    if (FAILED(GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &dx, &dy))) dx = 96;
    dpi_ = dx;
    Layout();
    MONITORINFO mi{sizeof(mi)};
    if (!GetMonitorInfoW(monitor, &mi)) return false;
    const float s = Scale();
    const int m = int(std::lround(margin_ * s));
    const int w = int(std::ceil((card_.width + 2 * margin_) * s));
    const int h = int(std::ceil((card_.height + 2 * margin_) * s));
    // Above the pointer; clear of the taskbar and of the edges of the screen.
    const int gap = int(std::lround(8 * s));
    const RECT& work = mi.rcWork;
    const int cardW = w - 2 * m, cardH = h - 2 * m;
    int x = at.x + cardW + gap > work.right ? at.x - cardW : at.x;
    int y = at.y - cardH - gap / 2 < work.top ? at.y : at.y - cardH;
    x = std::clamp(x, int(work.left) + gap, std::max(int(work.left) + gap, int(work.right) - gap - cardW));
    y = std::clamp(y, int(work.top) + gap, std::max(int(work.top) + gap, int(work.bottom) - gap - cardH));

    if (!EnsureSwapChain(UINT(w), UINT(h))) return false;
    hover_ = pressed_ = Hit();
    keyboard_ = chosen_ = active_ = false;
    Render();
    if (!swapChain_) return false;   // the graphics device is gone

    const LONG_PTR style = GetWindowLongPtrW(hwnd_, GWL_EXSTYLE);
    SetWindowLongPtrW(hwnd_, GWL_EXSTYLE, activate ? style & ~LONG_PTR(WS_EX_NOACTIVATE) : style | WS_EX_NOACTIVATE);
    SetWindowPos(hwnd_, HWND_TOPMOST, x - m, y - m, w, h, SWP_NOACTIVATE | SWP_SHOWWINDOW);
    if (activate) active_ = SetForegroundWindow(hwnd_) && GetForegroundWindow() == hwnd_;
    foreground_ = GetForegroundWindow();
    opened_ = GetTickCount64();
    const int keys[] = {VK_LBUTTON, VK_RBUTTON, VK_MBUTTON};
    for (int i = 0; i < 3; ++i) buttons_[i] = (GetAsyncKeyState(keys[i]) & 0x8000) != 0;
    SetTimer(hwnd_, kWatchTimer, 25, nullptr);
    return true;
}

void MenuWindow::Hide() {
    if (!hwnd_) return;
    KillTimer(hwnd_, kWatchTimer);
    KillTimer(hwnd_, kChosenTimer);
    active_ = false;
    if (IsWindowVisible(hwnd_)) ShowWindow(hwnd_, SW_HIDE);
}

Microsoft::WRL::ComPtr<IDWriteTextLayout> MenuWindow::Text(const std::wstring& text, IDWriteTextFormat* format,
                                                           float& width, float& height) {
    ComPtr<IDWriteTextLayout> layout;
    width = height = 0;
    if (text.empty() || !format ||
        FAILED(dwrite_->CreateTextLayout(text.c_str(), UINT32(text.size()), format, 1000, 100, &layout)))
        return nullptr;
    DWRITE_TEXT_METRICS m{};
    layout->GetMetrics(&m);
    width = m.widthIncludingTrailingWhitespace;
    height = m.height;
    return layout;
}

void MenuWindow::Layout() {
    auto text = MakeFormat(kFont, 450);
    auto hint = MakeFormat(12, 400);
    auto character = MakeFormat(kIcon - 1, 500);
    ComPtr<IDWriteTextFormat> symbol;
    {
        // Windows 11 draws its icons with the first, Windows 10 with the second.
        ComPtr<IDWriteFontCollection1> system;
        dwrite_->GetSystemFontCollection(FALSE, &system, FALSE);
        for (const wchar_t* family : {L"Segoe Fluent Icons", L"Segoe MDL2 Assets"}) {
            UINT32 index = 0;
            BOOL exists = FALSE;
            if (system && SUCCEEDED(system->FindFamilyName(family, &index, &exists)) && exists) {
                dwrite_->CreateTextFormat(family, nullptr, DWRITE_FONT_WEIGHT_NORMAL, DWRITE_FONT_STYLE_NORMAL,
                                          DWRITE_FONT_STRETCH_NORMAL, kIcon, L"", &symbol);
                break;
            }
        }
    }

    float width = kMinWidth;
    float y = kPadding;
    struct Size { float w = 0, h = 0; };
    std::vector<std::array<Size, 4>> sizes(rows_.size());
    for (size_t i = 0; i < rows_.size(); ++i) {
        Row& row = rows_[i];
        const MenuItem& item = row.item;
        auto& z = sizes[i];
        const bool isSymbol = !item.icon.empty() && item.icon[0] >= 0xE000 && item.icon[0] < 0xF900;
        row.icon = Text(item.icon, isSymbol ? symbol.Get() : character.Get(), z[0].w, z[0].h);
        row.text = Text(item.text, text.Get(), z[1].w, z[1].h);
        float choices = 0;
        for (size_t j = 0; j < item.options.size(); ++j) {
            row.options[j] = Text(item.options[j].text, text.Get(), z[2].w, z[2].h);
            choices = std::max(choices, z[2].w + 2 * kInset);
        }
        width = std::max(width, 2 * kPadding + 6 + choices * float(item.options.size()));
        row.hint = Text(item.hint, hint.Get(), z[3].w, z[3].h);
        float right = z[3].w > 0 ? 24 + z[3].w : 0;
        if (item.kind == MenuItem::Kind::Switch) right += 24 + kSwitchWidth;
        width = std::max(width, 2 * kPadding + 2 * kInset + kIcon + kIconGap + z[1].w + right);
    }
    width = std::ceil(width);
    for (Row& row : rows_) {
        const float height = row.item.kind == MenuItem::Kind::Separator ? 9.f
                             : row.item.kind == MenuItem::Kind::Choice  ? kRow + 2
                                                                        : kRow;
        row.rect = D2D1::RectF(kPadding, y, width - kPadding, y + height);
        if (row.item.kind == MenuItem::Kind::Choice) {
            const size_t count = std::max<size_t>(1, row.item.options.size());
            const float part = (row.rect.right - row.rect.left - 6) / float(count);
            for (size_t j = 0; j < count; ++j) {
                const float left = row.rect.left + 3 + part * float(j);
                row.part[j] = D2D1::RectF(left, y + 3, left + part, y + height - 3);
            }
            y += 4;
        }
        y += height;
    }
    card_ = D2D1::SizeF(width, y + kPadding);
}

void MenuWindow::Render() {
    const float s = Scale();
    Paint(card_, kRadius, [&](ID2D1SolidColorBrush* brush, float ox, float oy) {
        auto draw = [&](IDWriteTextLayout* layout, const D2D1_RECT_F& r, float align, const D2D1_COLOR_F& color) {
            if (!layout) return;
            DWRITE_TEXT_METRICS m{};
            layout->GetMetrics(&m);
            brush->SetColor(color);
            const float x = r.left + (r.right - r.left - m.widthIncludingTrailingWhitespace) * align;
            dc_->DrawTextLayout(D2D1::Point2F(Snap(x, s), Snap((r.top + r.bottom - m.height) / 2, s)), layout, brush);
        };
        auto fill = [&](const D2D1_RECT_F& r, float radius, const D2D1_COLOR_F& color) {
            brush->SetColor(color);
            dc_->FillRoundedRectangle(D2D1::RoundedRect(r, radius, radius), brush);
        };
        for (size_t i = 0; i < rows_.size(); ++i) {
            const Row& row = rows_[i];
            const D2D1_RECT_F r = Move(row.rect, ox, oy);
            if (row.item.kind == MenuItem::Kind::Separator) {
                brush->SetColor(Alpha(text_, dark_ ? 0.10f : 0.09f));
                const float y = Snap((r.top + r.bottom) / 2, s) + 0.5f / s;
                dc_->DrawLine(D2D1::Point2F(r.left + kInset, y), D2D1::Point2F(r.right - kInset, y), brush, 1 / s);
                continue;
            }
            const bool hot = hover_.row == int(i) && row.item.enabled;
            if (row.item.kind == MenuItem::Kind::Choice) {
                // All of them, the current one raised, as in the segmented controls of the settings.
                fill(r, kRowRadius + 2, Alpha(text_, dark_ ? 0.09f : 0.06f));
                if (hot && hover_.part != row.item.chosen) fill(Move(row.part[hover_.part], ox, oy), kRowRadius, Alpha(text_, 0.06f));
                const D2D1_RECT_F first = Move(row.part[0], ox, oy);
                const float moved = (first.right - first.left) * choice_;
                fill(D2D1::RectF(first.left + moved, first.top, first.right + moved, first.bottom), kRowRadius, accent_);
                for (size_t j = 0; j < row.item.options.size(); ++j) {
                    const float closeness = std::max(0.f, 1 - std::abs(choice_ - float(j)));
                    draw(row.options[j].Get(), Move(row.part[j], ox, oy), 0.5f, Mix(text_, selectedText_, closeness));
                }
                continue;
            }
            const bool down = hot && pressed_.row == int(i);
            if (hot) fill(r, kRowRadius, highContrast_ ? accent_ : Alpha(text_, down ? 0.05f : dark_ ? 0.10f : 0.07f));
            const D2D1_COLOR_F main = !row.item.enabled ? Alpha(text_, 0.4f) : hot && highContrast_ ? selectedText_ : text_;
            const D2D1_COLOR_F quiet = !row.item.enabled ? Alpha(secondary_, 0.5f) : hot && highContrast_ ? selectedText_ : secondary_;
            const float left = r.left + kInset;
            draw(row.icon.Get(), D2D1::RectF(left, r.top, left + kIcon, r.bottom), 0.5f, Alpha(main, 0.86f));
            draw(row.text.Get(), D2D1::RectF(left + kIcon + kIconGap, r.top, r.right, r.bottom), 0, main);
            float right = r.right - kInset;
            if (row.item.kind == MenuItem::Kind::Switch) {
                const float top = Snap((r.top + r.bottom - kSwitchHeight) / 2, s);
                const D2D1_RECT_F track = D2D1::RectF(right - kSwitchWidth, top, right, top + kSwitchHeight);
                const float t = row.knob, radius = kSwitchHeight / 2;
                if (t < 1) {
                    brush->SetColor(Alpha(main, 0.5f * (1 - t)));
                    const float half = 0.5f / s;
                    dc_->DrawRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(track.left + half, track.top + half, track.right - half, track.bottom - half),
                                                                radius - half, radius - half), brush, 1 / s);
                }
                if (t > 0) fill(track, radius, Alpha(accent_, t));
                const float knob = 4.75f + 1.25f * t;
                const float x = track.left + radius + (kSwitchWidth - kSwitchHeight) * t;
                brush->SetColor(Mix(Alpha(main, 0.65f), selectedText_, t));
                dc_->FillEllipse(D2D1::Ellipse(D2D1::Point2F(x, top + radius), knob, knob), brush);
                right = track.left - 12;
            }
            draw(row.hint.Get(), D2D1::RectF(r.left, r.top, right, r.bottom), 1, quiet);
        }
    });
}

MenuWindow::Hit MenuWindow::HitTest(POINT client) const {
    const float x = client.x / Scale() - margin_, y = client.y / Scale() - margin_;
    for (size_t i = 0; i < rows_.size(); ++i) {
        if (rows_[i].item.kind == MenuItem::Kind::Separator || !Inside(rows_[i].rect, x, y)) continue;
        Hit hit{int(i), 0};
        for (size_t j = 1; j < rows_[i].item.options.size(); ++j)
            if (x >= rows_[i].part[j].left) hit.part = int(j);
        return hit;
    }
    return {};
}

bool MenuWindow::Selectable(const Hit& hit) const {
    return hit.row >= 0 && hit.row < int(rows_.size()) && rows_[size_t(hit.row)].item.enabled &&
           rows_[size_t(hit.row)].item.kind != MenuItem::Kind::Separator;
}

void MenuWindow::Step(int direction) {
    const int count = int(rows_.size());
    int row = hover_.row >= 0 ? hover_.row : direction > 0 ? -1 : count;
    for (int i = 0; i < count; ++i) {
        row = (row + direction + count) % count;
        const Hit next{row, rows_[size_t(row)].item.chosen};
        if (!Selectable(next)) continue;
        hover_ = next;
        break;
    }
    keyboard_ = true;
    Render();
}

void MenuWindow::Choose(Hit hit) {
    if (chosen_ || !Selectable(hit)) return;
    MenuItem& item = rows_[size_t(hit.row)].item;
    int command = item.command;
    if (item.kind == MenuItem::Kind::Choice) {
        if (hit.part == item.chosen || hit.part >= int(item.options.size())) {   // that is how it is already
            Hide();
            return;
        }
        command = item.options[size_t(hit.part)].command;
        choiceFrom_ = float(item.chosen);
        item.chosen = hit.part;
    } else if (item.kind == MenuItem::Kind::Switch) {
        item.on = !item.on;
    } else {
        Hide();
        if (onCommand) onCommand(command);
        return;
    }
    // Show the new state for a moment.
    chosen_ = true;
    chosenAt_ = GetTickCount64();
    SetTimer(hwnd_, kChosenTimer, USER_TIMER_MINIMUM, nullptr);
    if (onCommand) onCommand(command);
}

void MenuWindow::Watch() {
    if (chosen_) return;
    const HWND foreground = GetForegroundWindow();
    if (foreground && foreground != foreground_ && foreground != hwnd_) {
        // The taskbar and the application may still be passing the focus on.
        if (GetTickCount64() - opened_ > 400) {
            Hide();
            return;
        }
        foreground_ = foreground;
    }
    if (!active_ && (GetAsyncKeyState(VK_ESCAPE) & 0x8000)) {   // the application has the keyboard
        Hide();
        return;
    }
    const int keys[] = {VK_LBUTTON, VK_RBUTTON, VK_MBUTTON};
    POINT p{};
    GetCursorPos(&p);
    ScreenToClient(hwnd_, &p);
    const float x = p.x / Scale() - margin_, y = p.y / Scale() - margin_;
    const bool inside = Inside(D2D1::RectF(0, 0, card_.width, card_.height), x, y);
    for (int i = 0; i < 3; ++i) {
        const bool down = (GetAsyncKeyState(keys[i]) & 0x8000) != 0;
        if (down && !buttons_[i] && !inside) {
            Hide();
            return;
        }
        buttons_[i] = down;
    }
}

LRESULT CALLBACK MenuWindow::WndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_NCCREATE) {
        auto cs = reinterpret_cast<CREATESTRUCTW*>(lp);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(cs->lpCreateParams));
    }
    auto self = reinterpret_cast<MenuWindow*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (self && self->hwnd_ == hwnd) return self->Handle(msg, wp, lp);
    return DefWindowProcW(hwnd, msg, wp, lp);
}

LRESULT MenuWindow::Handle(UINT msg, WPARAM wp, LPARAM lp) {
    switch (msg) {
        case WM_NCHITTEST: {
            POINT p{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
            ScreenToClient(hwnd_, &p);
            const float x = p.x / Scale() - margin_, y = p.y / Scale() - margin_;
            return Inside(D2D1::RectF(0, 0, card_.width, card_.height), x, y) ? HTCLIENT : HTTRANSPARENT;
        }
        case WM_MOUSEACTIVATE:
            return active_ ? MA_ACTIVATE : MA_NOACTIVATE;
        case WM_ACTIVATE:
            if (LOWORD(wp) == WA_INACTIVE && active_ && !chosen_) Hide();
            return 0;
        case WM_MOUSEMOVE: {
            const Hit hit = HitTest({GET_X_LPARAM(lp), GET_Y_LPARAM(lp)});
            if (!(hit == hover_)) {
                hover_ = hit;
                keyboard_ = false;
                Render();
            }
            TRACKMOUSEEVENT tme{sizeof(tme), TME_LEAVE, hwnd_, 0};
            TrackMouseEvent(&tme);
            return 0;
        }
        case WM_MOUSELEAVE:
            pressed_ = Hit();
            if (hover_.row >= 0 && !keyboard_) {
                hover_ = Hit();
                Render();
            }
            return 0;
        case WM_LBUTTONDOWN:
        case WM_RBUTTONDOWN:
            pressed_ = HitTest({GET_X_LPARAM(lp), GET_Y_LPARAM(lp)});
            Render();
            return 0;
        case WM_LBUTTONUP:
        case WM_RBUTTONUP: {
            const Hit hit = HitTest({GET_X_LPARAM(lp), GET_Y_LPARAM(lp)});
            const Hit down = pressed_;
            pressed_ = Hit();
            if (hit == down) Choose(hit);
            if (Visible()) Render();
            return 0;
        }
        case WM_KEYDOWN:
            switch (wp) {
                case VK_ESCAPE: Hide(); break;
                case VK_DOWN: Step(1); break;
                case VK_UP: Step(-1); break;
                case VK_TAB: Step(GetKeyState(VK_SHIFT) < 0 ? -1 : 1); break;
                case VK_LEFT:
                case VK_RIGHT:
                    if (hover_.row >= 0 && rows_[size_t(hover_.row)].item.kind == MenuItem::Kind::Choice) {
                        const int last = int(rows_[size_t(hover_.row)].item.options.size()) - 1;
                        hover_.part = std::clamp(hover_.part + (wp == VK_RIGHT ? 1 : -1), 0, last);
                        Render();
                    }
                    break;
                case VK_RETURN:
                case VK_SPACE: Choose(hover_); break;
            }
            return 0;
        case WM_TIMER:
            if (wp == kWatchTimer) {
                Watch();
            } else if (wp == kChosenTimer) {
                const ULONGLONG passed = GetTickCount64() - chosenAt_;
                const float t = Ease(float(passed) / kSwitchMs);
                bool moved = false;
                for (Row& row : rows_) {
                    const bool choice = row.item.kind == MenuItem::Kind::Choice;
                    float& value = choice ? choice_ : row.knob;
                    const float next = choice        ? choiceFrom_ + (float(row.item.chosen) - choiceFrom_) * t
                                       : row.item.on ? std::max(value, t)
                                                     : std::min(value, 1 - t);
                    moved = moved || next != value;
                    value = next;
                }
                if (moved) Render();
                if (passed >= kCloseMs) Hide();
            }
            return 0;
        case WM_CLOSE:
            Hide();
            return 0;
    }
    return DefWindowProcW(hwnd_, msg, wp, lp);
}

}  // namespace ayime
