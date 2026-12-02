#include "KeyMap.h"

#include <cstring>

#include "../common/Protocol.h"

namespace ayime::tsf {
namespace k = proto::key;

KeyInfo TranslateKey(WPARAM vk, LPARAM lp) {
    KeyInfo info;
    BYTE state[256];
    if (!GetKeyboardState(state)) std::memset(state, 0, sizeof(state));
    if (state[VK_SHIFT] & 0x80) info.mask |= k::ShiftMask;
    if (state[VK_CONTROL] & 0x80) info.mask |= k::ControlMask;
    if (state[VK_MENU] & 0x80) info.mask |= k::AltMask;
    if (state[VK_CAPITAL] & 0x01) info.mask |= k::LockMask;

    const bool extended = (lp >> 24) & 1;
    const UINT scan = UINT((lp >> 16) & 0xff);
    auto special = [&](uint32_t sym) { info.keysym = sym; return info; };
    auto modifier = [&](uint32_t sym) { info.keysym = sym; info.modifier = true; return info; };

    switch (vk) {
        case VK_BACK: return special(k::BackSpace);
        case VK_TAB: return special(k::Tab);
        case VK_RETURN: return special(extended ? k::KP_Enter : k::Return);
        case VK_ESCAPE: return special(k::Escape);
        case VK_SPACE: return special(k::Space);
        case VK_PRIOR: return special(k::PageUp);
        case VK_NEXT: return special(k::PageDown);
        case VK_END: return special(k::End);
        case VK_HOME: return special(k::Home);
        case VK_LEFT: return special(k::Left);
        case VK_UP: return special(k::Up);
        case VK_RIGHT: return special(k::Right);
        case VK_DOWN: return special(k::Down);
        case VK_INSERT: return special(0xff63);
        case VK_DELETE: return special(k::Delete);
        case VK_SHIFT: return modifier(MapVirtualKeyW(scan, MAPVK_VSC_TO_VK_EX) == VK_RSHIFT ? k::Shift_R : k::Shift_L);
        case VK_LSHIFT: return modifier(k::Shift_L);
        case VK_RSHIFT: return modifier(k::Shift_R);
        case VK_CONTROL: return modifier(extended ? k::Control_R : k::Control_L);
        case VK_LCONTROL: return modifier(k::Control_L);
        case VK_RCONTROL: return modifier(k::Control_R);
        case VK_MENU: return modifier(extended ? k::Alt_R : k::Alt_L);
        case VK_LMENU: return modifier(k::Alt_L);
        case VK_RMENU: return modifier(k::Alt_R);
        case VK_CAPITAL: return modifier(k::Caps_Lock);
        case VK_MULTIPLY: return special(0xffaa);
        case VK_ADD: return special(0xffab);
        case VK_SEPARATOR: return special(0xffac);
        case VK_SUBTRACT: return special(0xffad);
        case VK_DECIMAL: return special(0xffae);
        case VK_DIVIDE: return special(0xffaf);
        default: break;
    }
    if (vk >= VK_F1 && vk <= VK_F24) return special(k::F1 + uint32_t(vk - VK_F1));
    if (vk >= VK_NUMPAD0 && vk <= VK_NUMPAD9) return special(k::KP_0 + uint32_t(vk - VK_NUMPAD0));
    if (vk == VK_LWIN || vk == VK_RWIN || vk == VK_APPS || vk == VK_PROCESSKEY || vk == VK_PACKET) return info;

    // Printable keys: ask the active keyboard layout which character this is,
    // ignoring Ctrl/Alt (they travel in the mask instead).
    BYTE plain[256];
    std::memcpy(plain, state, sizeof(plain));
    plain[VK_CONTROL] = plain[VK_LCONTROL] = plain[VK_RCONTROL] = 0;
    plain[VK_MENU] = plain[VK_LMENU] = plain[VK_RMENU] = 0;
    wchar_t buf[4] = {};
    // Flag 0x4: do not change the keyboard state (keeps dead keys intact).
    const int n = ToUnicodeEx(UINT(vk), scan, plain, buf, 4, 0x4, GetKeyboardLayout(0));
    if (n == 1 && buf[0] >= 0x20 && buf[0] != 0x7f) {
        info.keysym = buf[0] < 0x100 ? buf[0] : (0x01000000u | buf[0]);
        // Shift is already reflected in the character for letters and symbols.
    }
    return info;
}

}  // namespace ayime::tsf
