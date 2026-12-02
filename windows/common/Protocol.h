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
    ProcessKey,         // arg0 = keysym, arg1 = modifier mask
    Fetch,              // returns pending commit / preedit (after a mouse selection)
    FocusIn,            // arg0 = client refresh HWND (as uint32)
    FocusOut,
    SetCaretRect,       // rect = caret / composition rectangle in screen pixels
    ClearComposition,
    SetAsciiMode,       // arg0 = 0 / 1
    OpenSettings,       // asks the server to open the settings app (works from sandboxed apps)
    Deploy,             // redeploy (language-bar menu)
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

    bool eaten() const { return flags & kEaten; }
    bool composing() const { return flags & kComposing; }
    bool asciiMode() const { return flags & kAsciiMode; }
};

inline std::vector<uint8_t> Encode(const Response& r) {
    ResponseHeader h;
    h.flags = r.flags | (r.commit.empty() ? 0u : kHasCommit);
    h.session = r.session;
    h.caret = r.caret;
    h.commitLength = static_cast<uint32_t>(r.commit.size());
    h.preeditLength = static_cast<uint32_t>(r.preedit.size());
    const size_t total = sizeof(h) + (r.commit.size() + r.preedit.size()) * sizeof(wchar_t);
    h.size = static_cast<uint32_t>(total);
    std::vector<uint8_t> out(total);
    std::memcpy(out.data(), &h, sizeof(h));
    std::memcpy(out.data() + sizeof(h), r.commit.data(), r.commit.size() * sizeof(wchar_t));
    std::memcpy(out.data() + sizeof(h) + r.commit.size() * sizeof(wchar_t), r.preedit.data(),
                r.preedit.size() * sizeof(wchar_t));
    return out;
}

inline bool Decode(const uint8_t* data, size_t size, Response& r) {
    if (size < sizeof(ResponseHeader)) return false;
    ResponseHeader h;
    std::memcpy(&h, data, sizeof(h));
    const size_t needed = sizeof(h) + (size_t(h.commitLength) + h.preeditLength) * sizeof(wchar_t);
    if (h.size != size || needed != size) return false;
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
constexpr uint32_t AltMask = 1u << 3, ReleaseMask = 1u << 30;
}  // namespace key

}  // namespace ayime::proto
