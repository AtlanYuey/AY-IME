// Windows virtual keys -> X11 keysyms and modifier masks for librime.
#pragma once

#include <windows.h>

#include <cstdint>

namespace ayime::tsf {

struct KeyInfo {
    uint32_t keysym = 0;   // 0: not something Rime understands
    uint32_t mask = 0;     // ShiftMask | ControlMask | AltMask | LockMask
    bool modifier = false; // Shift / Ctrl / Alt / Caps Lock themselves
};

KeyInfo TranslateKey(WPARAM vk, LPARAM lp);

}  // namespace ayime::tsf
