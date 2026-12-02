// The Windows accent colour palette (Settings > Personalization > Colors).
#pragma once

#include <windows.h>

#include <cstdint>

namespace ayime {

struct AccentPalette {
    // 0xRRGGBB. Defaults are the Windows 11 blue.
    uint32_t light2 = 0x4CC2FF;  // text and controls on dark backgrounds
    uint32_t light1 = 0x0091F8;
    uint32_t base = 0x0078D4;
    uint32_t dark1 = 0x0067C0;   // text and controls on light backgrounds
};

// AccentPalette holds 8 RGBA entries: light3, light2, light1, base, dark1, dark2, dark3, unused.
inline AccentPalette ReadAccentPalette() {
    AccentPalette p;
    BYTE data[32]{};
    DWORD size = sizeof(data);
    if (RegGetValueW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Accent",
                     L"AccentPalette", RRF_RT_REG_BINARY, nullptr, data, &size) != ERROR_SUCCESS ||
        size < 28)
        return p;
    auto at = [&](int i) { return uint32_t(data[i * 4]) << 16 | uint32_t(data[i * 4 + 1]) << 8 | data[i * 4 + 2]; };
    p.light2 = at(1);
    p.light1 = at(2);
    p.base = at(3);
    p.dark1 = at(4);
    return p;
}

}  // namespace ayime
