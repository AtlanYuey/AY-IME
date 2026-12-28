// The menu of the input method, from the taskbar's input indicator and from the notification
// icon: the same frosted card as the candidate window. It does not take the focus away from the
// application when it is opened while typing.
#pragma once

#include <functional>
#include <string>
#include <vector>

#include "Panel.h"

namespace ayime {

struct MenuItem {
    enum class Kind { Command, Switch, Choice, Separator };
    Kind kind = Kind::Command;
    int command = 0;
    std::wstring text;
    std::wstring icon;       // a character of the Windows icon font, or a Chinese one
    std::wstring hint;       // the shortcut, at the right
    struct Option {
        std::wstring text;
        int command = 0;
    };
    std::vector<Option> options;   // Choice: side by side, at most three
    int chosen = 0;                // … the current one
    bool on = false;               // Switch: its state
    bool enabled = true;
};

class MenuWindow : private Panel {
public:
    std::function<void(int command)> onCommand;

    bool Create(HINSTANCE instance, const std::filesystem::path& fontsDir, const std::filesystem::path& userFontsDir);
    void Destroy();
    void ApplySettings(const Settings& settings);
    void ReloadFonts() { if (hwnd_) LoadFonts(); }
    // With `activate` it takes the focus and the keyboard works, like any menu; otherwise the
    // application keeps both. False when it cannot be drawn here.
    bool Show(std::vector<MenuItem> items, POINT at, bool activate);
    void Hide();
    bool Visible() const { return hwnd_ && IsWindowVisible(hwnd_); }

private:
    struct Row {
        MenuItem item;
        D2D1_RECT_F rect{}, part[3]{};   // DIPs, relative to the card
        ComPtr<IDWriteTextLayout> icon, text, hint, options[3];
        float knob = 0;                  // Switch: 0 off … 1 on
    };
    struct Hit {
        int row = -1;
        int part = 0;
        bool operator==(const Hit&) const = default;
    };

    static LRESULT CALLBACK WndProc(HWND, UINT, WPARAM, LPARAM);
    LRESULT Handle(UINT msg, WPARAM wp, LPARAM lp);
    void Layout();
    void Render();
    Hit HitTest(POINT client) const;
    bool Selectable(const Hit& hit) const;
    void Step(int direction);
    void Choose(Hit hit);
    void Watch();   // closes it after a click elsewhere
    ComPtr<IDWriteTextLayout> Text(const std::wstring& text, IDWriteTextFormat* format, float& width, float& height);

    std::vector<Row> rows_;
    D2D1_SIZE_F card_{};
    float choice_ = 0;          // where the highlight of the Choice is, 0 … 2
    float choiceFrom_ = 0;
    Hit hover_, pressed_;
    bool keyboard_ = false;     // the highlight follows the arrow keys
    bool chosen_ = false;       // something was chosen: it closes in a moment
    HWND foreground_ = nullptr;
    ULONGLONG opened_ = 0, chosenAt_ = 0;
    bool buttons_[3]{};
    bool active_ = false;
};

}  // namespace ayime
