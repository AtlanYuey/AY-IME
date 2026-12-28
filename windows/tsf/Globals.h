// AYIME.dll: the TSF text service loaded into every application. It stays
// thin: keys go to AYIMEServer.exe over a named pipe, and this side only
// edits the document (composition, commits) and reports the caret position.
#pragma once

#include <windows.h>
#include <msctf.h>
#include <ctfutb.h>
#include <wrl/client.h>

#include <atomic>
#include <string>

namespace ayime::tsf {

extern HINSTANCE g_module;
void DllAddRef();
void DllRelease();
long DllRefCount();

// {EF5FF7C8-38F6-4EAC-8E1D-223132245FEA}
inline constexpr CLSID kClsid = {0xEF5FF7C8, 0x38F6, 0x4EAC, {0x8E, 0x1D, 0x22, 0x31, 0x32, 0x24, 0x5F, 0xEA}};
// {613ACB2B-0E8D-4C55-B276-7E02EBD15EBE}
inline constexpr GUID kProfile = {0x613ACB2B, 0x0E8D, 0x4C55, {0xB2, 0x76, 0x7E, 0x02, 0xEB, 0xD1, 0x5E, 0xBE}};
// {97B1530F-510C-4286-A0EF-49C2D55AE218}: display attribute of the composing text
inline constexpr GUID kDisplayAttrInput = {0x97B1530F, 0x510C, 0x4286, {0xA0, 0xEF, 0x49, 0xC2, 0xD5, 0x5A, 0xE2, 0x18}};

// GUID_LBI_INPUTMODE: the language-bar item Windows shows as the input
// indicator in the taskbar (not declared by the SDK headers).
inline constexpr GUID kGuidLbiInputMode = {0x2C77A81E, 0x41CC, 0x4178, {0xA3, 0xA7, 0x5F, 0x8A, 0x98, 0x75, 0x68, 0xE6}};

constexpr LANGID kLangId = MAKELANGID(LANG_CHINESE, SUBLANG_CHINESE_SIMPLIFIED);  // 0x0804
constexpr wchar_t kDisplayName[] = L"月影输入法";
constexpr int kIconResource = 101;  // IDI_AYIME in AYIME.rc

// Directory holding AYIME.<arch>.dll and AYIMEServer.exe.
const wchar_t* ModuleDirectory();
// The text service DLL registered now, if it is not this one: the program runs since before an update.
std::wstring NewerModule();
// The text service of that DLL, which stays loaded; null if it cannot be used here.
Microsoft::WRL::ComPtr<ITfTextInputProcessorEx> LoadTextService(const std::wstring& path);
// Window classes outlive a DLL unless removed explicitly.
void UnregisterRefreshClass();

// Minimal IUnknown helper for the classes below.
#define AYIME_DECLARE_REFCOUNT                                              \
    STDMETHODIMP_(ULONG) AddRef() override { return InterlockedIncrement(&ref_); } \
    STDMETHODIMP_(ULONG) Release() override {                               \
        const LONG r = InterlockedDecrement(&ref_);                         \
        if (r == 0) delete this;                                            \
        return r;                                                           \
    }                                                                       \
    LONG ref_ = 1;

}  // namespace ayime::tsf
