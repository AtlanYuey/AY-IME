// Messages exchanged between the TSF text service (AYIME.dll, inside every
// application) and AYIMEServer.exe (runs librime and draws the candidate window).
//
// Transport: a message-mode named pipe, one connection per text-service
// instance. Every request gets exactly one response. All integers are
// little-endian; strings are UTF-16 without terminator.
#pragma once

#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

namespace ayime::proto {

constexpr uint32_t kVersion = 1;
constexpr wchar_t kPipePrefix[] = L"\\\\.\\pipe\\AYIME.";   // + user SID
// Settings app <-> server: one UTF-8 JSON request and one JSON response per connection.
constexpr wchar_t kControlSuffix[] = L".control";
constexpr wchar_t kServerMutex[] = L"Local\\AYIME.Server";
constexpr wchar_t kRefreshMessage[] = L"AYIME.Refresh";     // RegisterWindowMessage
constexpr uint32_t kMaxMessage = 64 * 1024;

enum class Command : uint32_t {
    Hello = 1,          // arg0 = protocol version          -> response.session = new session
    EndSession,         //
    ProcessKey,         // arg0 = keysym, arg1 = modifier mask; when a word begins and the program says
                        // what is in front of the caret: rect.left = 1, and that text behind the request
    Fetch,              // returns pending commit / preedit (after a mouse selection)
    FocusIn,            // arg0 = client refresh HWND (as uint32)
    FocusOut,
    SetCaretRect,       // rect = caret / composition rectangle in screen pixels
    ClearComposition,
    SetAsciiMode,       // arg0 = 0 / 1
    OpenSettings,       // asks the server to open the settings app (works from sandboxed apps)
    Deploy,             // redeploy (language-bar menu)
    ToggleTraditional,  // toggles simplified / traditional output
    ToggleTranslate,    // AI translation: arg0 = 1 when it comes from the keyboard shortcut
    ShowMenu,           // rect.left/top = screen position       -> kEaten when the server shows its menu
};

// ProcessKey, key down: rect[0] = 1 when the text in front of the caret comes with it, rect[1]:
enum KeyContext : int32_t {
    kCaretMoved = 1,      // by a click or a shortcut since the last key
    kTypesets = 2,        // the text service knows the marks of common/Typeset.h, and the field takes sentences
    kTakesBack = 4,       // it can delete what is in front of the caret
    kSpaceBehind = 8,     // a space is right behind the caret
};

#pragma pack(push, 4)
struct Request {
    uint32_t size = sizeof(Request);
    Command command = Command::Hello;
    uint64_t session = 0;
    uint32_t arg0 = 0;
    uint32_t arg1 = 0;
    int32_t rect[4] = {0, 0, 0, 0};   // left, top, right, bottom
};

enum ResponseFlags : uint32_t {
    kEaten = 1u << 0,       // the key was consumed
    kComposing = 1u << 1,   // a composition is in progress
    kAsciiMode = 1u << 2,   // English mode
    kHasCommit = 1u << 3,
    kTraditional = 1u << 4, // Traditional Chinese output
    kTranslate = 1u << 5,   // AI translation is on
    kSymbol = 1u << 6,      // the commit ends with a quote or bracket: look at the text around it
    kPairSymbol = 1u << 7,  // and type its partner as well (common/Pairs.h)
    kSpanish = 1u << 24,    // Spanish; comes with kAsciiMode, for text services that do not know it
    // Bits 8–23: how much of the preedit is finished text waiting for its translation (UTF-16
    // units). In the flags because text services of an older version stay loaded after an update.
    kDraftShift = 8,
    kDraftMask = 0xFFFFu << 8,
    kError = 1u << 31,
};

struct ResponseHeader {
    uint32_t size = sizeof(ResponseHeader);
    uint32_t flags = 0;
    uint64_t session = 0;
    uint32_t caret = 0;        // caret position inside the preedit (UTF-16 units)
    uint32_t commitLength = 0; // UTF-16 units that follow the header
    uint32_t preeditLength = 0;
};
#pragma pack(pop)

struct Response {
    uint32_t flags = 0;
    uint64_t session = 0;
    uint32_t caret = 0;
    std::wstring commit;
    std::wstring preedit;

    bool eaten() const { return (flags & kEaten) != 0; }
    bool composing() const { return (flags & kComposing) != 0; }
    bool asciiMode() const { return (flags & kAsciiMode) != 0; }
    bool spanish() const { return (flags & kSpanish) != 0; }
    bool traditional() const { return (flags & kTraditional) != 0; }
    bool translate() const { return (flags & kTranslate) != 0; }
    uint32_t draftLength() const { return (flags & kDraftMask) >> kDraftShift; }
};

inline size_t SafeTruncateUtf16(const std::wstring& s, size_t maxUnits) {
    if (s.size() <= maxUnits) return s.size();
    size_t len = maxUnits;
    if (len > 0 && s[len - 1] >= 0xD800 && s[len - 1] <= 0xDBFF) --len;
    return len;
}

inline std::vector<uint8_t> Encode(const Response& r) {
    constexpr size_t kMaxChars = (kMaxMessage - sizeof(ResponseHeader)) / sizeof(wchar_t);
    const size_t commitLen = SafeTruncateUtf16(r.commit, kMaxChars);
    const size_t preeditLen = SafeTruncateUtf16(r.preedit, kMaxChars - commitLen);

    ResponseHeader h;
    h.flags = r.flags | (commitLen == 0 ? 0u : kHasCommit);
    h.session = r.session;
    h.caret = r.caret <= preeditLen ? r.caret : static_cast<uint32_t>(preeditLen);
    h.commitLength = static_cast<uint32_t>(commitLen);
    h.preeditLength = static_cast<uint32_t>(preeditLen);
    const size_t total = sizeof(h) + (commitLen + preeditLen) * sizeof(wchar_t);
    h.size = static_cast<uint32_t>(total);
    std::vector<uint8_t> out(total);
    std::memcpy(out.data(), &h, sizeof(h));
    if (commitLen) std::memcpy(out.data() + sizeof(h), r.commit.data(), commitLen * sizeof(wchar_t));
    if (preeditLen) {
        std::memcpy(out.data() + sizeof(h) + commitLen * sizeof(wchar_t), r.preedit.data(),
                    preeditLen * sizeof(wchar_t));
    }
    return out;
}

inline bool Decode(const uint8_t* data, size_t size, Response& r) {
    if (!data || size < sizeof(ResponseHeader) || size > kMaxMessage) return false;
    ResponseHeader h;
    std::memcpy(&h, data, sizeof(h));
    if (h.size != size) return false;
    const uint64_t totalChars = uint64_t(h.commitLength) + uint64_t(h.preeditLength);
    const uint64_t maxChars = (size - sizeof(h)) / sizeof(wchar_t);
    if (totalChars > maxChars) return false;
    if (sizeof(h) + totalChars * sizeof(wchar_t) != size) return false;
    if (h.caret > h.preeditLength) return false;
    r.flags = h.flags;
    r.session = h.session;
    r.caret = h.caret;
    const auto* text = reinterpret_cast<const wchar_t*>(data + sizeof(h));
    r.commit.assign(text, h.commitLength);
    r.preedit.assign(text + h.commitLength, h.preeditLength);
    return true;
}

// X11 keysyms and modifier masks understood by librime.
namespace key {
constexpr uint32_t BackSpace = 0xff08, Tab = 0xff09, Return = 0xff0d, Escape = 0xff1b;
constexpr uint32_t Home = 0xff50, Left = 0xff51, Up = 0xff52, Right = 0xff53, Down = 0xff54;
constexpr uint32_t PageUp = 0xff55, PageDown = 0xff56, End = 0xff57, Delete = 0xffff;
constexpr uint32_t KP_Enter = 0xff8d, KP_0 = 0xffb0;
constexpr uint32_t F1 = 0xffbe;
constexpr uint32_t Shift_L = 0xffe1, Shift_R = 0xffe2, Control_L = 0xffe3, Control_R = 0xffe4;
constexpr uint32_t Caps_Lock = 0xffe5, Alt_L = 0xffe9, Alt_R = 0xffea;
constexpr uint32_t Space = 0x20;

constexpr uint32_t ShiftMask = 1u << 0, LockMask = 1u << 1, ControlMask = 1u << 2;
constexpr uint32_t AltMask = 1u << 3, SuperMask = 1u << 26, ReleaseMask = 1u << 30;
}  // namespace key

}  // namespace ayime::proto
