// The candidate window: a borderless, non-activating popup.
#pragma once

#include <windows.h>

#include <filesystem>
#include <functional>
#include <memory>
#include <string>
#include <vector>

#include "Panel.h"
#include "RimeHost.h"

namespace ayime {

class CandidateWindow : private Panel {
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

    void Layout();
    void LayoutCard();
    void Render();
    void DrawContent(ID2D1SolidColorBrush* brush, float ox, float oy);
    void Place(const RECT& caret);
    int HitTest(POINT client) const;
    bool InCard(POINT client) const;
    void RefreshHover();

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
    float cardRadius_ = 14;
    float pillRadius_ = 6;
    float textInset_ = 14;   // card edge to the first candidate's number
    int hover_ = kHitNone;
    int pressed_ = kHitNone;
    int wheelAccum_ = 0;
    int hwheelAccum_ = 0;

    // Highlight animation
    D2D1_RECT_F pillFrom_{}, pillTo_{}, pill_{};
    ULONGLONG animStart_ = 0;
    bool animating_ = false;
    int lastHighlighted_ = -1;
    int lastPage_ = -1;
};

}  // namespace ayime
