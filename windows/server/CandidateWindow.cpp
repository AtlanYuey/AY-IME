#include "CandidateWindow.h"

#include <shellscalingapi.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>

#include "../common/Utf.h"
#include "Log.h"

namespace ayime {
namespace fs = std::filesystem;

namespace {
constexpr wchar_t kClassName[] = L"AYIME.Candidates";
constexpr UINT_PTR kAnimTimer = 1;
constexpr UINT_PTR kTipTimer = 2;
constexpr ULONGLONG kAnimMs = 110;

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
    const bool ok = Prepare();
    log::Write(!backdrop_             ? "candidate window: no backdrop"
               : Backdrop::Enabled() ? "candidate window: frosted backdrop on"
                                     : "candidate window: frosted backdrop off (effects are disabled)");
    return ok;
}

void CandidateWindow::Destroy() {
    ReleaseDevice();
    backdrop_.reset();
    if (hwnd_) DestroyWindow(hwnd_);
    hwnd_ = nullptr;
}

void CandidateWindow::ReloadFonts() {
    LoadFonts();
    if (hwnd_ && IsWindowVisible(hwnd_)) {
        Layout();
        Place(caret_);
    }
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
    // Between two words there is room for the padding of both and a little more.
    const bool vertical = settings_.candidateLayout == "vertical";
    const float gap = vertical ? 2.f : std::round(size * 0.22f), labelGap = std::round(size * 0.24f);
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

void CandidateWindow::Render() {
    Paint(card_, cardRadius_, [&](ID2D1SolidColorBrush* brush, float ox, float oy) { DrawContent(brush, ox, oy); });
}

void CandidateWindow::DrawContent(ID2D1SolidColorBrush* brush, float ox, float oy) {
    const float s = Scale();
    const float radius = cardRadius_;
    const float pillRadius = pillRadius_;
    if (modeTip_) {
        if (!items_.empty() && items_[0].text) {
            if (!tipMuted_ && !highContrast_) {
                const float inset = 4.f;
                brush->SetColor(Rgba(accent_.r, accent_.g, accent_.b, dark_ ? 0.24f : 0.14f));
                const D2D1_RECT_F badge = D2D1::RectF(ox + inset, oy + inset, ox + card_.width - inset, oy + card_.height - inset);
                dc_->FillRoundedRectangle(D2D1::RoundedRect(badge, std::max(4.f, radius - inset), std::max(4.f, radius - inset)),
                                          brush);
            }
            brush->SetColor(tipMuted_ ? secondary_ : (highContrast_ ? text_ : accent_));
            dc_->DrawTextLayout(D2D1::Point2F(ox + items_[0].textAt.x, oy + items_[0].textAt.y), items_[0].text.Get(),
                                brush, D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
        }
    } else if (cardText_) {
        auto draw = [&](const D2D1_POINT_2F& at, IDWriteTextLayout* layout, const D2D1_COLOR_F& color) {
            if (!layout) return;
            brush->SetColor(color);
            dc_->DrawTextLayout(D2D1::Point2F(ox + at.x, oy + at.y), layout, brush, D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
        };
        draw(cardTextAt_, cardText_.Get(), state_.card.state == TranslationCard::State::Ready ? text_ : secondary_);
        draw(cardTitleAt_, cardTitle_.Get(), highContrast_ ? text_ : accent_);
        draw(cardHintAt_, cardHint_.Get(), secondary_);
    } else {
        if (preedit_) {
            brush->SetColor(secondary_);
            dc_->DrawTextLayout(D2D1::Point2F(ox + preeditAt_.x, oy + preeditAt_.y), preedit_.Get(), brush,
                                D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
            // Subtle caret bar inside the preedit row so Left/Right editing is visible.
            float cx = 0, cy = 0;
            DWRITE_HIT_TEST_METRICS hm{};
            if (SUCCEEDED(preedit_->HitTestTextPosition(UINT32(preeditDisplayCaret_), FALSE, &cx, &cy, &hm))) {
                brush->SetColor(accent_);
                const float x0 = Snap(ox + preeditAt_.x + cx, s);
                const float y0 = Snap(oy + preeditAt_.y + hm.top + 1.5f, s);
                const float y1 = Snap(oy + preeditAt_.y + hm.top + hm.height - 1.5f, s);
                dc_->FillRectangle(D2D1::RectF(x0, y0, x0 + std::max(1.5f, 1.5f / s), std::max(y0 + 2.f, y1)), brush);
            }
            if (preeditDividerY_ >= 0.f) {
                brush->SetColor(Rgba(text_.r, text_.g, text_.b, dark_ ? 0.08f : 0.07f));
                const float dy = oy + preeditDividerY_;
                dc_->DrawLine(D2D1::Point2F(ox + 8.f, dy), D2D1::Point2F(ox + card_.width - 8.f, dy), brush, 1.0f / s);
            }
        }
        const int hi = state_.highlighted;
        if (hover_ >= 0 && hover_ != hi && hover_ < int(items_.size())) {
            brush->SetColor(Rgba(text_.r, text_.g, text_.b, 0.07f));
            dc_->FillRoundedRectangle(D2D1::RoundedRect(Offset(items_[size_t(hover_)].rect, ox, oy), pillRadius, pillRadius),
                                      brush);
        }
        if (hi >= 0 && hi < int(items_.size())) {
            brush->SetColor(accent_);
            dc_->FillRoundedRectangle(D2D1::RoundedRect(Offset(pill_, ox, oy), pillRadius, pillRadius), brush);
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
                dc_->DrawTextLayout(D2D1::Point2F(ox + item.labelAt.x, oy + item.labelAt.y), item.label.Get(), brush);
            }
            if (item.text) {
                brush->SetColor(selected ? selectedText_ : text_);
                dc_->DrawTextLayout(D2D1::Point2F(ox + item.textAt.x, oy + item.textAt.y), item.text.Get(), brush,
                                    D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
            }
            if (item.comment) {
                brush->SetColor(selected ? selComment : secondary_);
                dc_->DrawTextLayout(D2D1::Point2F(ox + item.commentAt.x, oy + item.commentAt.y), item.comment.Get(),
                                    brush, D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
            }
        }
        if (hasPager_) {
            brush->SetColor(Rgba(text_.r, text_.g, text_.b, dark_ ? 0.08f : 0.07f));
            if (pagerDividerX_ >= 0.f) {
                const float dx = ox + pagerDividerX_;
                dc_->DrawLine(D2D1::Point2F(dx, oy + prevRect_.top + 5.f),
                              D2D1::Point2F(dx, oy + prevRect_.bottom - 5.f), brush, 1.0f / s);
            }
            if (pagerDividerY_ >= 0.f) {
                const float dy = oy + pagerDividerY_;
                dc_->DrawLine(D2D1::Point2F(ox + 8.f, dy), D2D1::Point2F(ox + card_.width - 8.f, dy), brush, 1.0f / s);
            }
            auto drawChevron = [&](const D2D1_RECT_F& rect, bool isPrev, bool enabled, bool hovered) {
                const D2D1_RECT_F r = Offset(rect, ox, oy);
                if (enabled && hovered) {
                    brush->SetColor(Rgba(text_.r, text_.g, text_.b, 0.08f));
                    dc_->FillRoundedRectangle(D2D1::RoundedRect(r, std::min(pillRadius, 6.f), std::min(pillRadius, 6.f)),
                                              brush);
                }
                const float cx = (r.left + r.right) * 0.5f;
                const float cy = (r.top + r.bottom) * 0.5f;
                const float d = 3.2f;
                const float stroke = std::max(1.25f, 1.25f / s);
                brush->SetColor(enabled ? secondary_ : Rgba(secondary_.r, secondary_.g, secondary_.b, 0.28f));
                if (isPrev) {
                    dc_->DrawLine(D2D1::Point2F(cx + d * 0.5f, cy - d), D2D1::Point2F(cx - d * 0.5f, cy), brush, stroke);
                    dc_->DrawLine(D2D1::Point2F(cx - d * 0.5f, cy), D2D1::Point2F(cx + d * 0.5f, cy + d), brush, stroke);
                } else {
                    dc_->DrawLine(D2D1::Point2F(cx - d * 0.5f, cy - d), D2D1::Point2F(cx + d * 0.5f, cy), brush, stroke);
                    dc_->DrawLine(D2D1::Point2F(cx + d * 0.5f, cy), D2D1::Point2F(cx - d * 0.5f, cy + d), brush, stroke);
                }
            };
            drawChevron(prevRect_, true, state_.pageNo > 0, hover_ == kHitPrev);
            drawChevron(nextRect_, false, !state_.lastPage, hover_ == kHitNext);
        }
    }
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
    const float half = settings_.candidateLayout == "vertical" ? 0.f : std::round(float(settings_.fontSize) * 0.22f) / 2;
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
