#include "TextService.h"

#include <InputScope.h>

#include <algorithm>
#include <functional>
#include <new>
#include <utility>

#include "../common/Pairs.h"
#include "../common/Typeset.h"
#include "DisplayAttribute.h"
#include "KeyMap.h"
#include "LangBarButton.h"

namespace ayime::tsf {
using Microsoft::WRL::ComPtr;
namespace k = proto::key;

namespace {
constexpr wchar_t kRefreshClass[] = L"AYIME.TextService.Refresh";
constexpr UINT kCheckCaret = WM_APP + 1;
constexpr UINT kHandOver = WM_APP + 2;
constexpr LONG kAround = 200;   // characters read before and after the caret
constexpr GUID kPropInputScope = {0x1713dd5a, 0x68e7, 0x4a5b, {0x9a, 0xf6, 0x59, 0x2a, 0x59, 0x5c, 0x77, 0x8d}};

class EditSession final : public ITfEditSession {
public:
    explicit EditSession(std::function<void(TfEditCookie)> fn) : fn_(std::move(fn)) { DllAddRef(); }
    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == IID_IUnknown || riid == __uuidof(ITfEditSession)) {
            *ppv = static_cast<ITfEditSession*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    AYIME_DECLARE_REFCOUNT
    STDMETHODIMP DoEditSession(TfEditCookie ec) override {
        fn_(ec);
        return S_OK;
    }

private:
    ~EditSession() { DllRelease(); }
    std::function<void(TfEditCookie)> fn_;
};

HRESULT RunEditSession(ITfContext* ctx, TfClientId id, DWORD flags, std::function<void(TfEditCookie)> fn) {
    if (!ctx) return E_INVALIDARG;
    auto* session = new (std::nothrow) EditSession(std::move(fn));
    if (!session) return E_OUTOFMEMORY;
    HRESULT result = E_FAIL;
    HRESULT hr = ctx->RequestEditSession(id, session, flags, &result);
    session->Release();
    return FAILED(hr) ? hr : result;
}

// COM-less activation: msctf.dll (already loaded) creates the category manager.
TfGuidAtom RegisterAtom(const GUID& guid) {
    using CreateFn = HRESULT(WINAPI*)(ITfCategoryMgr**);
    HMODULE msctf = GetModuleHandleW(L"msctf.dll");
    if (!msctf) return TF_INVALID_GUIDATOM;
    auto create = reinterpret_cast<CreateFn>(reinterpret_cast<void*>(GetProcAddress(msctf, "TF_CreateCategoryMgr")));
    ComPtr<ITfCategoryMgr> mgr;
    if (!create || FAILED(create(&mgr)) || !mgr) return TF_INVALID_GUIDATOM;
    TfGuidAtom atom = TF_INVALID_GUIDATOM;
    if (FAILED(mgr->RegisterGUID(guid, &atom))) return TF_INVALID_GUIDATOM;
    return atom;
}

void SetSelection(TfEditCookie ec, ITfContext* ctx, ITfRange* range) {
    TF_SELECTION sel{};
    sel.range = range;
    sel.style.ase = TF_AE_NONE;
    sel.style.fInterimChar = FALSE;
    ctx->SetSelection(ec, 1, &sel);
}

std::wstring TextOf(TfEditCookie ec, ITfRange* range) {
    wchar_t text[kAround];
    ULONG got = 0;
    if (FAILED(range->GetText(ec, 0, text, kAround, &got))) return {};
    return std::wstring(text, std::min<ULONG>(got, kAround));
}

// Old edit boxes know nothing of TSF, but they are windows of this very thread: ask them.
bool ReadEditBox(std::wstring& before, std::wstring& after, bool& selected) {
    const HWND box = GetFocus();
    wchar_t name[64]{};
    if (!box || !GetClassNameW(box, name, 64) || (_wcsicmp(name, L"Edit") != 0 && !wcsstr(name, L".EDIT."))) return false;
    if (GetWindowLongPtrW(box, GWL_STYLE) & ES_PASSWORD) return false;
    DWORD start = 0, end = 0;
    SendMessageW(box, EM_GETSEL, WPARAM(&start), LPARAM(&end));
    const LRESULT line = SendMessageW(box, EM_LINEFROMCHAR, end, 0);
    const LRESULT lineStart = SendMessageW(box, EM_LINEINDEX, WPARAM(line), 0);
    wchar_t text[1024]{};
    text[0] = 1023;   // its size, as EM_GETLINE wants it
    const size_t size = size_t(std::max<LRESULT>(0, SendMessageW(box, EM_GETLINE, WPARAM(line), LPARAM(text))));
    if (lineStart < 0 || size >= 1023 || end < DWORD(lineStart) || end - DWORD(lineStart) > size) return false;
    before.assign(text, start > DWORD(lineStart) ? start - DWORD(lineStart) : 0);
    after.assign(text + (end - DWORD(lineStart)), size - (end - DWORD(lineStart)));
    selected = start != end;
    return true;
}

// Selects the characters in front of the caret in such a box, for the next text to replace.
void SelectBackInEditBox(size_t count) {
    DWORD start = 0, end = 0;
    SendMessageW(GetFocus(), EM_GETSEL, WPARAM(&start), LPARAM(&end));
    if (start >= count) SendMessageW(GetFocus(), EM_SETSEL, start - count, LPARAM(end));
}

// 自动排版 is for sentences: addresses, names of accounts, commands and what is looked for stay as
// they are typed.
bool TakesSentences(TfEditCookie ec, ITfContext* ctx) {
    static const bool program = [] {
        wchar_t path[MAX_PATH]{};
        GetModuleFileNameW(nullptr, path, MAX_PATH);
        const wchar_t* slash = wcsrchr(path, L'\\');
        const wchar_t* name = slash ? slash + 1 : path;
        for (const wchar_t* other : {L"WindowsTerminal.exe", L"OpenConsole.exe", L"conhost.exe", L"cmd.exe", L"powershell.exe",
                                     L"pwsh.exe", L"putty.exe", L"mintty.exe", L"alacritty.exe", L"wezterm-gui.exe",
                                     L"SearchHost.exe", L"SearchApp.exe", L"SearchUI.exe", L"Everything.exe"})
            if (_wcsicmp(name, other) == 0) return false;
        return true;
    }();
    if (!program) return false;
    ComPtr<ITfReadOnlyProperty> prop;
    TF_SELECTION sel{};
    ULONG fetched = 0;
    if (FAILED(ctx->GetAppProperty(kPropInputScope, &prop)) || !prop ||
        FAILED(ctx->GetSelection(ec, TF_DEFAULT_SELECTION, 1, &sel, &fetched)) || !fetched || !sel.range)
        return true;
    ComPtr<ITfRange> range;
    range.Attach(sel.range);
    VARIANT v;
    VariantInit(&v);
    if (FAILED(prop->GetValue(ec, range.Get(), &v))) return true;
    bool sentences = true;
    ComPtr<ITfInputScope> scope;
    if (v.vt == VT_UNKNOWN && v.punkVal && SUCCEEDED(v.punkVal->QueryInterface(__uuidof(ITfInputScope), &scope)) && scope) {
        InputScope* list = nullptr;
        UINT count = 0;
        if (SUCCEEDED(scope->GetInputScopes(&list, &count)) && list) {
            for (UINT i = 0; i < count; ++i) {
                switch (int(list[i])) {
                    case IS_URL: case IS_FILE_FULLFILEPATH: case IS_FILE_FILENAME: case IS_EMAIL_USERNAME:
                    case IS_EMAIL_SMTPEMAILADDRESS: case IS_LOGINNAME: case IS_PASSWORD: case IS_SEARCH:
                    case IS_SEARCH_INCREMENTAL: case IS_EMAILNAME_OR_ADDRESS:
                        sentences = false;
                }
            }
            CoTaskMemFree(list);
        }
    }
    VariantClear(&v);
    return sentences;
}

void MoveCaret(TfEditCookie ec, ITfContext* ctx, int by) {
    TF_SELECTION sel{};
    ULONG fetched = 0;
    if (FAILED(ctx->GetSelection(ec, TF_DEFAULT_SELECTION, 1, &sel, &fetched)) || !fetched || !sel.range) return;
    ComPtr<ITfRange> range;
    range.Attach(sel.range);
    LONG moved = 0;
    range->Collapse(ec, by < 0 ? TF_ANCHOR_START : TF_ANCHOR_END);
    if (by < 0) range->ShiftStart(ec, by, &moved, nullptr);
    else range->ShiftEnd(ec, by, &moved, nullptr);
    range->Collapse(ec, by < 0 ? TF_ANCHOR_START : TF_ANCHOR_END);
    SetSelection(ec, ctx, range.Get());
}

void ClearAttribute(TfEditCookie ec, ITfContext* ctx, ITfRange* range) {
    ComPtr<ITfProperty> prop;
    if (SUCCEEDED(ctx->GetProperty(GUID_PROP_ATTRIBUTE, &prop)) && prop) prop->Clear(ec, range);
}

DWORD ReadCompartmentOf(IUnknown* owner, const GUID& guid, DWORD fallback) {
    ComPtr<ITfCompartmentMgr> mgr;
    ComPtr<ITfCompartment> compartment;
    if (!owner || FAILED(owner->QueryInterface(IID_PPV_ARGS(&mgr))) || FAILED(mgr->GetCompartment(guid, &compartment)))
        return fallback;
    VARIANT v;
    VariantInit(&v);
    if (compartment->GetValue(&v) != S_OK) return fallback;
    const DWORD value = v.vt == VT_I4 ? DWORD(v.lVal) : fallback;
    VariantClear(&v);
    return value;
}

bool IsReleaseRelevant(uint32_t keysym) {
    // Shift / Ctrl / CapsLock toggle 中/英 when tapped alone. 万象's backspace guard eats
    // Backspace after a held Backspace has emptied the input, until it sees the key released;
    // without the release it kept eating every later Backspace, so committed text
    // could no longer be deleted.
    return keysym == k::Shift_L || keysym == k::Shift_R || keysym == k::Control_L || keysym == k::Control_R ||
           keysym == k::Caps_Lock || keysym == k::BackSpace;
}

bool IsModeToggleModifier(uint32_t keysym) {
    return keysym == k::Shift_L || keysym == k::Shift_R || keysym == k::Control_L || keysym == k::Control_R;
}
}  // namespace

TextService::TextService() { DllAddRef(); }
TextService::~TextService() { DllRelease(); }

STDMETHODIMP TextService::QueryInterface(REFIID riid, void** ppv) {
    if (!ppv) return E_POINTER;
    *ppv = nullptr;
    if (riid == IID_IUnknown || riid == __uuidof(ITfTextInputProcessor) || riid == __uuidof(ITfTextInputProcessorEx))
        *ppv = static_cast<ITfTextInputProcessorEx*>(this);
    else if (riid == __uuidof(ITfThreadMgrEventSink))
        *ppv = static_cast<ITfThreadMgrEventSink*>(this);
    else if (riid == __uuidof(ITfThreadFocusSink))
        *ppv = static_cast<ITfThreadFocusSink*>(this);
    else if (riid == __uuidof(ITfKeyEventSink))
        *ppv = static_cast<ITfKeyEventSink*>(this);
    else if (riid == __uuidof(ITfCompositionSink))
        *ppv = static_cast<ITfCompositionSink*>(this);
    else if (riid == __uuidof(ITfTextLayoutSink))
        *ppv = static_cast<ITfTextLayoutSink*>(this);
    else if (riid == __uuidof(ITfCompartmentEventSink))
        *ppv = static_cast<ITfCompartmentEventSink*>(this);
    else if (riid == __uuidof(ITfDisplayAttributeProvider))
        *ppv = static_cast<ITfDisplayAttributeProvider*>(this);
    if (!*ppv) return E_NOINTERFACE;
    AddRef();
    return S_OK;
}

// ---------------------------------------------------------------- activation

STDMETHODIMP TextService::Activate(ITfThreadMgr* tm, TfClientId id) { return ActivateEx(tm, id, 0); }

STDMETHODIMP TextService::ActivateEx(ITfThreadMgr* tm, TfClientId id, DWORD flags) {
    if (!tm) return E_INVALIDARG;
    // Another window of a program that was open during an update.
    if (const std::wstring path = NewerModule(); !path.empty() && path != refused_ && !(flags & TF_TMAE_SECUREMODE)) {
        if (auto newer = LoadTextService(path); newer && SUCCEEDED(newer->ActivateEx(tm, id, flags))) {
            newer_ = newer;
            return S_OK;
        }
        refused_ = path;
    }
    threadMgr_ = tm;
    clientId_ = id;
    activateFlags_ = flags;
    secureMode_ = (flags & TF_TMAE_SECUREMODE) != 0;
    if (secureMode_) return S_OK;   // stay strictly pass-through on UAC / lock screen / secure desktop

    ComPtr<ITfSource> source;
    if (SUCCEEDED(tm->QueryInterface(IID_PPV_ARGS(&source)))) {
        source->AdviseSink(__uuidof(ITfThreadMgrEventSink), static_cast<ITfThreadMgrEventSink*>(this), &threadMgrCookie_);
        source->AdviseSink(__uuidof(ITfThreadFocusSink), static_cast<ITfThreadFocusSink*>(this), &threadFocusCookie_);
    }
    ComPtr<ITfKeystrokeMgr> keys;
    if (SUCCEEDED(tm->QueryInterface(IID_PPV_ARGS(&keys))))
        keySinkAdvised_ = SUCCEEDED(keys->AdviseKeyEventSink(id, static_cast<ITfKeyEventSink*>(this), TRUE));

    AdviseCompartment(GUID_COMPARTMENT_KEYBOARD_OPENCLOSE, openCloseCookie_);
    AdviseCompartment(GUID_COMPARTMENT_KEYBOARD_INPUTMODE_CONVERSION, conversionCookie_);
    // Always open: another IME may have left the thread closed, and then nothing could be typed.
    WriteCompartment(GUID_COMPARTMENT_KEYBOARD_OPENCLOSE, 1);

    inputAtom_ = RegisterAtom(kDisplayAttrInput);
    CreateRefreshWindow();

    langBar_ = new (std::nothrow) LangBarButton(this);
    ComPtr<ITfLangBarItemMgr> items;
    if (langBar_ && SUCCEEDED(tm->QueryInterface(IID_PPV_ARGS(&items)))) items->AddItem(langBar_);

    ComPtr<ITfDocumentMgr> focus;
    if (SUCCEEDED(tm->GetFocus(&focus)) && focus) FocusIn();
    return S_OK;
}

STDMETHODIMP TextService::Deactivate() {
    if (newer_) {
        ComPtr<ITfTextInputProcessorEx> newer;
        newer.Swap(newer_);
        return newer->Deactivate();
    }
    if (composition_ && compositionContext_) {
        ComPtr<ITfTextInputProcessorEx> self(this);
        ComPtr<ITfContext> ctx = compositionContext_;
        const std::wstring keep = ClearServerComposition();
        RunEditSession(ctx.Get(), clientId_, TF_ES_SYNC | TF_ES_READWRITE,
                       [this, self, keep](TfEditCookie ec) { EndComposition(ec, keep); });
    }
    composition_.Reset();
    compositionContext_.Reset();
    UnadviseLayout();
    ClearServerComposition();
    FocusOut();
    pipe_.Close();
    focusedGeneration_ = 0;
    focused_ = false;
    pending_ = PendingKey();
    modTapDirty_ = false;
    secureMode_ = false;

    if (langBar_) {
        ComPtr<ITfLangBarItemMgr> items;
        if (threadMgr_ && SUCCEEDED(threadMgr_->QueryInterface(IID_PPV_ARGS(&items)))) items->RemoveItem(langBar_);
        langBar_->Detach();
        langBar_->Release();
        langBar_ = nullptr;
    }
    if (threadMgr_) {
        ComPtr<ITfKeystrokeMgr> keys;
        if (keySinkAdvised_ && SUCCEEDED(threadMgr_->QueryInterface(IID_PPV_ARGS(&keys))))
            keys->UnadviseKeyEventSink(clientId_);
        keySinkAdvised_ = false;
        ComPtr<ITfSource> source;
        if (SUCCEEDED(threadMgr_->QueryInterface(IID_PPV_ARGS(&source)))) {
            if (threadMgrCookie_ != TF_INVALID_COOKIE) source->UnadviseSink(threadMgrCookie_);
            if (threadFocusCookie_ != TF_INVALID_COOKIE) source->UnadviseSink(threadFocusCookie_);
        }
        threadMgrCookie_ = threadFocusCookie_ = TF_INVALID_COOKIE;
        UnadviseCompartment(GUID_COMPARTMENT_KEYBOARD_OPENCLOSE, openCloseCookie_);
        UnadviseCompartment(GUID_COMPARTMENT_KEYBOARD_INPUTMODE_CONVERSION, conversionCookie_);
    }
    if (refreshWindow_) DestroyWindow(refreshWindow_);
    refreshWindow_ = nullptr;
    threadMgr_.Reset();
    clientId_ = TF_CLIENTID_NULL;
    return S_OK;
}

// ---------------------------------------------------------------- updates

// Every version has its own DLL. A program that is open during an update keeps the old one, so the
// old service starts the new one in its place, on the same thread and with the same client id, and
// from then on only passes the end of it on. Not while a word is half typed, and not inside a call
// from Windows about the focus: the sinks change.
void TextService::LookForNewer() {
    if (newer_ || !threadMgr_ || !refreshWindow_ || composition_ || composing_) return;
    const std::wstring path = NewerModule();
    if (!path.empty() && path != refused_) PostMessageW(refreshWindow_, kHandOver, 0, 0);
}

void TextService::HandOver() {
    if (newer_ || !threadMgr_ || composition_ || composing_) return;
    const std::wstring path = NewerModule();
    if (path.empty() || path == refused_) return;
    ComPtr<ITfTextInputProcessorEx> self(this), newer = LoadTextService(path);
    if (!newer) {
        refused_ = path;
        return;
    }
    ComPtr<ITfThreadMgr> tm = threadMgr_;
    const TfClientId id = clientId_;
    const DWORD flags = activateFlags_;
    Deactivate();
    if (SUCCEEDED(newer->ActivateEx(tm.Get(), id, flags))) {
        newer_ = newer;
    } else {
        refused_ = path;
        ActivateEx(tm.Get(), id, flags);
    }
}

// ---------------------------------------------------------------- focus

STDMETHODIMP TextService::OnSetFocus(ITfDocumentMgr* focus, ITfDocumentMgr*) {
    if (composition_ && compositionContext_) {
        ComPtr<ITfContext> nextCtx;
        if (focus) focus->GetTop(&nextCtx);
        if (nextCtx.Get() != compositionContext_.Get()) {
            ComPtr<ITfTextInputProcessorEx> self(this);
            ComPtr<ITfContext> oldCtx = compositionContext_;
            const std::wstring keep = ClearServerComposition();
            RunEditSession(oldCtx.Get(), clientId_, TF_ES_SYNC | TF_ES_READWRITE,
                           [this, self, keep](TfEditCookie ec) { EndComposition(ec, keep); });
        }
    }
    if (focus) FocusIn();
    else FocusOut();
    LookForNewer();
    return S_OK;
}

STDMETHODIMP TextService::OnSetThreadFocus() {
    ComPtr<ITfDocumentMgr> focus;
    if (threadMgr_ && SUCCEEDED(threadMgr_->GetFocus(&focus)) && focus) FocusIn();
    LookForNewer();
    return S_OK;
}

STDMETHODIMP TextService::OnKillThreadFocus() {
    FocusOut();
    return S_OK;
}

STDMETHODIMP TextService::OnSetFocus(BOOL) { return S_OK; }

void TextService::FocusIn() {
    if (secureMode_ || !threadMgr_) return;
    ForgetPairs();
    focused_ = true;
    scopeRead_ = typesets_ = false;
    latinAt_ = 0;
    pending_ = PendingKey();
    modTapDirty_ = false;
    proto::Response r;
    const uint32_t refresh = uint32_t(reinterpret_cast<uintptr_t>(refreshWindow_));
    if (!pipe_.Call(proto::Command::FocusIn, r, refresh)) return;
    focusedGeneration_ = pipe_.Generation();
    SetModes(r);
    if (r.composing() && !composition_) {
        // Rime still holds input from before, but the document no longer shows it.
        proto::Response cleared;
        pipe_.Call(proto::Command::ClearComposition, cleared);
        composing_ = false;
    } else {
        composing_ = r.composing();
    }
    if (!r.commit.empty()) {
        if (auto ctx = FocusContext()) {
            r.flags &= ~uint32_t(proto::kComposing);
            RequestApply(ctx.Get(), r);
        }
    } else if (composition_ && compositionContext_) {
        RequestCaret(compositionContext_.Get());
    } else if (auto ctx = FocusContext()) {
        RequestCaret(ctx.Get());
    }
}

void TextService::FocusOut() {
    ForgetPairs();
    focused_ = false;
    blind_ = false;
    UpdateHooks();
    pending_ = PendingKey();
    modTapDirty_ = false;
    if (!pipe_.Connected()) return;
    proto::Response r;
    pipe_.Call(proto::Command::FocusOut, r);
}

ComPtr<ITfContext> TextService::FocusContext() {
    ComPtr<ITfDocumentMgr> doc;
    ComPtr<ITfContext> ctx;
    if (threadMgr_ && SUCCEEDED(threadMgr_->GetFocus(&doc)) && doc) doc->GetTop(&ctx);
    return ctx;
}

// ---------------------------------------------------------------- keys

bool TextService::Enabled(ITfContext* ctx) {
    if (!threadMgr_ || secureMode_) return false;
    if (ReadCompartment(GUID_COMPARTMENT_KEYBOARD_OPENCLOSE) == 0) return false;
    if (ctx) {
        // Password boxes and read-only views mark their context as disabled or empty.
        if (ReadCompartmentOf(ctx, GUID_COMPARTMENT_KEYBOARD_DISABLED, 0)) return false;
        if (ReadCompartmentOf(ctx, GUID_COMPARTMENT_EMPTYCONTEXT, 0)) return false;
    }
    return true;
}

bool TextService::TestKey(WPARAM vk, LPARAM lp, bool up) {
    // TSF asks "test" and then "do" for the same key event: send it to Rime only once.
    // The two calls can come from different message contexts (Windows 11 Notepad tests
    // while peeking at the queue and handles the key later), so lParam and
    // GetMessageTime() differ between them and cannot pair them. Instead the answer is
    // kept until OnKeyDown/OnKeyUp takes it; any other key, or a stale answer, starts
    // over. Pairing on the message time sent every letter to Rime twice.
    // An eaten key is always followed by OnKeyDown/Up; one Rime let through may not be,
    // so that answer is only trusted for a moment.
    const ULONGLONG now = GetTickCount64();
    const ULONGLONG keep = pending_.eaten ? 1500 : 300;
    if (pending_.valid && pending_.vk == vk && pending_.up == up && now - pending_.at < keep)
        return pending_.eaten;
    pending_ = PendingKey();

    if (vk == injected_ && now < injectedUntil_) {
        // Our own arrow key. Should the next word have been started before it got here, it
        // must not reach the application: it would end the composition.
        if (up) injected_ = 0;
        return composing_ && !up;
    }
    const KeyInfo key = TranslateKey(vk, lp);
    if (!up && (vk == VK_LWIN || vk == VK_RWIN)) {
        modTapDirty_ = true;
        return false;
    }
    if (!key.keysym) {
        if (!up) modTapDirty_ = true;
        return false;
    }

    // Track single-modifier tap vs multi-key chords so Ctrl+C / Ctrl+Shift+P / Win+Shift+S
    // never accidentally trigger Shift/Ctrl 中/英 toggle on key release.
    if (!up) {
        if (IsModeToggleModifier(key.keysym)) {
            const uint32_t selfBit =
                (key.keysym == k::Shift_L || key.keysym == k::Shift_R) ? k::ShiftMask : k::ControlMask;
            const uint32_t otherMods = key.mask & (k::ShiftMask | k::ControlMask | k::AltMask | k::SuperMask) & ~selfBit;
            if (otherMods != 0) modTapDirty_ = true;
            else if (!(lp & (1 << 30))) {
                // PressKey() let go of a held Shift and pressed it again: that is no tap.
                modTapDirty_ = restoredShift_;
                restoredShift_ = false;
            }
        } else {
            modTapDirty_ = true;
        }
    } else {
        if (!IsReleaseRelevant(key.keysym)) return false;
        if (IsModeToggleModifier(key.keysym) && modTapDirty_) return false;
    }

    if (!up && !key.modifier) WatchPairs(key.keysym, key.mask);

    // Ctrl+Alt+T turns AI translation on and off (not AltGr+T, which types a character).
    if (!up && vk == 'T' && (key.mask & k::ControlMask) && (key.mask & k::AltMask) &&
        !(key.mask & (k::ShiftMask | k::SuperMask)) && !(GetKeyState(VK_RMENU) & 0x8000)) {
        PendingKey p;
        p.valid = true;
        p.vk = vk;
        p.at = now;
        if (lp & (1 << 30)) {   // held down: once is enough
            p.eaten = translateKeyEaten_;
        } else {
            if (focused_ && (!pipe_.Connected() || pipe_.Generation() != focusedGeneration_)) FocusIn();
            p.ok = pipe_.Call(proto::Command::ToggleTranslate, p.response, 1);
            p.eaten = translateKeyEaten_ = p.ok && p.response.eaten();
            if (p.eaten) SetModes(p.response);
            else p.ok = false;
        }
        pending_ = std::move(p);
        return pending_.eaten;
    }

    // Shortcuts (Ctrl+C, Ctrl+., Alt+Tab, Win+V) go straight to the app unless we're composing.
    // Rime's own ones (Ctrl+`, Ctrl+Shift+4...) are used by editors and Excel, so they only
    // work while composing; 繁体 also has a switch in the tray menu and the settings.
    if (!up && !composing_ && !key.modifier && (key.mask & (k::ControlMask | k::AltMask | k::SuperMask))) {
        moved_ = true;   // pasted, undone, …
        latinAt_ = 0;
        return false;
    }

    // If the pipe disconnected (e.g. server restarted), re-register our refresh window first.
    if (focused_ && (!pipe_.Connected() || pipe_.Generation() != focusedGeneration_)) FocusIn();

    if (!up && key.keysym == k::BackSpace && !(lp & (1 << 30))) {
        // A fresh press (not auto-repeat), so the key was released since the last one even
        // if that release never reached us (focus moved, another window took it): tell Rime,
        // so its backspace guard does not keep eating presses.
        proto::Response ignored;
        pipe_.Call(proto::Command::ProcessKey, ignored, key.keysym, key.mask | k::ReleaseMask);
    }

    if (!up && IsModeToggleModifier(key.keysym) && !modTapDirty_ && !(lp & (1 << 30))) {
        // Rime only starts timing a Shift / Ctrl tap when it believes no modifier is down.
        // The release of a chord (Ctrl+C) is kept from it above, and one may get lost with the
        // focus, so clear its state first: a release with Alt held resets it without toggling.
        // Otherwise the first tap after a shortcut only ended the old chord and did nothing.
        proto::Response ignored;
        pipe_.Call(proto::Command::ProcessKey, ignored, key.keysym, k::AltMask | k::ReleaseMask);
    }

    PendingKey p;
    p.valid = true;
    p.up = up;
    p.vk = vk;
    p.at = now;
    // The text in front of the caret says which word is likely, and whether a space belongs there.
    std::wstring before;
    RECT about{};
    const bool digit = (key.keysym >= '0' && key.keysym <= '9') || (key.keysym >= k::KP_0 && key.keysym <= k::KP_0 + 9);
    const bool lower = key.keysym >= 'a' && key.keysym <= 'z';   // pinyin, unless English is on
    const bool latin = digit || (key.keysym >= 'A' && key.keysym <= 'Z') || (lower && ascii_);
    if (!up && !composing_) {
        const bool deletes = key.keysym == k::BackSpace || key.keysym == k::Delete;
        const bool writes = digit || deletes || (key.keysym >= 0x20 && key.keysym < 0x7f);
        // Nothing to learn behind each letter of an English word.
        ComPtr<ITfContext> ctx = writes && !(latin && latinAt_ && now - latinAt_ < 1000) ? FocusContext() : nullptr;
        if (ctx) {
            bool known = false;
            RunEditSession(ctx.Get(), clientId_, TF_ES_SYNC | TF_ES_READ, [&](TfEditCookie ec) {
                if (!scopeRead_) typesets_ = TakesSentences(ec, ctx.Get());
                scopeRead_ = true;
                Around around = ReadAround(ec, ctx.Get());
                known = around.known;
                if (around.selected && deletes) {   // the selection goes, nothing in front of it
                    moved_ = true;
                    return;
                }
                about.left = known ? 1 : 0;
                if (known && (!around.byKeys || around.editBox) && !around.selected) about.top |= proto::kTakesBack;
                if (!around.after.empty() && around.after.front() == L' ') about.top |= proto::kSpaceBehind;
                before = std::move(around.before);
            });
            if (blind_ == known) {
                blind_ = !known;
                UpdateHooks();
            }
        }
        if (moved_) about.top |= proto::kCaretMoved;
        moved_ = false;
    }
    if (typesets_) about.top |= proto::kTypesets;
    p.ok = pipe_.Call(proto::Command::ProcessKey, p.response, key.keysym, key.mask | (up ? k::ReleaseMask : 0), &about, before);
    if (!up) latinAt_ = latin && p.ok && !p.response.composing() ? now : 0;
    if (p.ok) {
        if (focused_ && pipe_.Generation() != focusedGeneration_) {
            proto::Response syncResp;
            const uint32_t refresh = uint32_t(reinterpret_cast<uintptr_t>(refreshWindow_));
            if (pipe_.Call(proto::Command::FocusIn, syncResp, refresh)) focusedGeneration_ = pipe_.Generation();
        }
        // Always sync mode indicators here: non-eaten key-ups (Shift/Ctrl/CapsLock toggles)
        // may never receive a matching OnKeyUp call from TSF.
        SetModes(p.response);
    }
    p.eaten = p.ok && p.response.eaten();
    pending_ = std::move(p);
    return pending_.eaten;
}

void TextService::HandleKey(ITfContext* ctx, WPARAM vk, LPARAM lp, bool up, BOOL* eaten) {
    *eaten = FALSE;
    if (!Enabled(ctx)) {
        pending_ = PendingKey();
        return;
    }
    const bool eatenAnyway = TestKey(vk, lp, up);
    if (!pending_.valid) {
        *eaten = eatenAnyway;
        return;
    }
    PendingKey key = std::move(pending_);
    pending_ = PendingKey();
    *eaten = key.eaten;

    if (!key.ok) {
        // Server gone: drop a half-typed composition rather than leave it stuck.
        if (composition_ && ctx) RequestApply(ctx, proto::Response());
        composing_ = false;
        return;
    }
    const proto::Response& r = key.response;
    SetModes(r);
    const bool needsEdit = !r.commit.empty() || r.composing() || composing_ || composition_;
    composing_ = r.composing();
    if (needsEdit && ctx) RequestApply(ctx, r);
}

STDMETHODIMP TextService::OnTestKeyDown(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) {
    if (!eaten) return E_INVALIDARG;
    *eaten = Enabled(ctx) && TestKey(wp, lp, false);
    return S_OK;
}

STDMETHODIMP TextService::OnKeyDown(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) {
    if (!eaten) return E_INVALIDARG;
    HandleKey(ctx, wp, lp, false, eaten);
    return S_OK;
}

STDMETHODIMP TextService::OnTestKeyUp(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) {
    if (!eaten) return E_INVALIDARG;
    *eaten = Enabled(ctx) && TestKey(wp, lp, true);
    return S_OK;
}

STDMETHODIMP TextService::OnKeyUp(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) {
    if (!eaten) return E_INVALIDARG;
    HandleKey(ctx, wp, lp, true, eaten);
    return S_OK;
}

// ---------------------------------------------------------------- document edits

void TextService::RequestApply(ITfContext* ctx, const proto::Response& r) {
    if (!threadMgr_ || !ctx) return;
    ComPtr<ITfTextInputProcessorEx> self(this);
    ComPtr<ITfContext> keep(ctx);
    RunEditSession(ctx, clientId_, TF_ES_ASYNCDONTCARE | TF_ES_READWRITE,
                   [this, self, keep, r](TfEditCookie ec) { ApplyResponse(ec, keep.Get(), r); });
}

void TextService::RequestCaret(ITfContext* ctx) {
    if (!threadMgr_ || !ctx) return;
    ComPtr<ITfTextInputProcessorEx> self(this);
    ComPtr<ITfContext> keep(ctx);
    RunEditSession(ctx, clientId_, TF_ES_ASYNCDONTCARE | TF_ES_READ,
                   [this, self, keep](TfEditCookie ec) { ReportCaret(ec, keep.Get()); });
}

void TextService::ApplyResponse(TfEditCookie ec, ITfContext* ctx, const proto::Response& r) {
    if (!threadMgr_ || !ctx) return;
    if (composition_ && compositionContext_.Get() != ctx) {
        // Focus moved to another document; that application ends the old composition.
        composition_.Reset();
        compositionContext_.Reset();
        UnadviseLayout();
    }
    size_t back = kept_.empty() ? typeset::Backs(r.commit) : 0;
    const std::wstring commit = std::move(kept_) + typeset::Plain(r.commit);
    kept_.clear();
    if (back) {   // only what the server has seen there
        const Around around = ReadAround(ec, ctx);
        const std::wstring& before = around.before;
        const std::wstring_view end = std::wstring_view(before).substr(before.size() - std::min(back, before.size()));
        const bool right = commit.empty() ? !end.empty() && end.front() == L' ' : end.find_first_not_of(L" 。.-") == std::wstring_view::npos;
        if (composition_ || (around.byKeys && !around.editBox) || around.selected || end.size() < back || !right) back = 0;
        if (back && around.editBox) {
            SelectBackInEditBox(back);
            if (commit.empty()) SendMessageW(GetFocus(), EM_REPLACESEL, TRUE, LPARAM(L""));
            else CommitText(ec, ctx, commit);
            return;
        }
        if (back || commit.empty()) {
            CommitText(ec, ctx, commit, commit.empty() && !back && !end.empty() ? 1 : back);
            return;
        }
    }
    if ((r.flags & proto::kSymbol) && pairs::EndsWithSymbol(commit))
        CommitSymbol(ec, ctx, commit, (r.flags & proto::kPairSymbol) != 0);
    else if ((r.flags & proto::kSymbol) && r.spanish() && commit.size() == 1) {   // ¿ or ?
        const Around around = ReadAround(ec, ctx);
        CommitText(ec, ctx, std::wstring(1, pairs::SpanishMark(around.before, around.known, commit[0])));
    }
    else if (!commit.empty()) CommitText(ec, ctx, commit);
    if (r.composing() && !r.preedit.empty()) ShowPreedit(ec, ctx, r.preedit, r.caret);
    else if (composition_) EndComposition(ec);
    if (r.composing()) ReportCaret(ec, ctx);
}

void TextService::CommitText(TfEditCookie ec, ITfContext* ctx, const std::wstring& text, size_t back) {
    // Commit through a composition: some applications only accept IME text that way.
    if (!composition_) {
        ComPtr<ITfInsertAtSelection> insert;
        ComPtr<ITfContextComposition> compose;
        ComPtr<ITfRange> at;
        ComPtr<ITfComposition> temp;
        LONG moved = 0;
        if (SUCCEEDED(ctx->QueryInterface(IID_PPV_ARGS(&insert))) &&
            SUCCEEDED(ctx->QueryInterface(IID_PPV_ARGS(&compose))) &&
            SUCCEEDED(insert->InsertTextAtSelection(ec, TF_IAS_QUERYONLY, nullptr, 0, &at)) && at &&
            (!back || SUCCEEDED(at->ShiftStart(ec, -LONG(back), &moved, nullptr))) &&
            SUCCEEDED(compose->StartComposition(ec, at.Get(), static_cast<ITfCompositionSink*>(this), &temp)) && temp) {
            ComPtr<ITfRange> range;
            if (SUCCEEDED(temp->GetRange(&range))) {
                range->SetText(ec, 0, text.c_str(), LONG(text.size()));
                range->Collapse(ec, TF_ANCHOR_END);
                SetSelection(ec, ctx, range.Get());
            }
            temp->EndComposition(ec);
            return;
        }
        ComPtr<ITfRange> range;
        if (back && at && SUCCEEDED(at->SetText(ec, 0, text.c_str(), LONG(text.size())))) {
            at->Collapse(ec, TF_ANCHOR_END);
            SetSelection(ec, ctx, at.Get());
            return;
        }
        if (insert && SUCCEEDED(insert->InsertTextAtSelection(ec, 0, text.c_str(), LONG(text.size()), &range)) && range) {
            range->Collapse(ec, TF_ANCHOR_END);
            SetSelection(ec, ctx, range.Get());
        }
        return;
    }
    ComPtr<ITfRange> range;
    if (SUCCEEDED(composition_->GetRange(&range))) {
        ClearAttribute(ec, ctx, range.Get());
        range->SetText(ec, 0, text.c_str(), LONG(text.size()));
        range->Collapse(ec, TF_ANCHOR_END);
        SetSelection(ec, ctx, range.Get());
    }
    composition_->EndComposition(ec);
    composition_.Reset();
    compositionContext_.Reset();
    UnadviseLayout();
}

void TextService::ShowPreedit(TfEditCookie ec, ITfContext* ctx, const std::wstring& preedit, uint32_t caret) {
    if (!composition_) {
        ComPtr<ITfInsertAtSelection> insert;
        ComPtr<ITfContextComposition> compose;
        ComPtr<ITfRange> at;
        if (FAILED(ctx->QueryInterface(IID_PPV_ARGS(&insert))) || FAILED(ctx->QueryInterface(IID_PPV_ARGS(&compose))))
            return;
        if (FAILED(insert->InsertTextAtSelection(ec, TF_IAS_QUERYONLY, nullptr, 0, &at)) || !at) return;
        ComPtr<ITfComposition> started;
        if (FAILED(compose->StartComposition(ec, at.Get(), static_cast<ITfCompositionSink*>(this), &started)) || !started)
            return;   // the candidate window still works without inline text
        composition_ = started;
        compositionContext_ = ctx;
        AdviseLayout(ctx);
    }
    ComPtr<ITfRange> range;
    if (FAILED(composition_->GetRange(&range))) return;
    range->SetText(ec, 0, preedit.c_str(), LONG(preedit.size()));
    SetInputAttribute(ec, ctx, range.Get());

    ComPtr<ITfRange> cursor;
    if (FAILED(range->Clone(&cursor))) return;
    cursor->Collapse(ec, TF_ANCHOR_START);
    const LONG pos = LONG(std::min<size_t>(caret, preedit.size()));
    LONG moved = 0;
    cursor->ShiftEnd(ec, pos, &moved, nullptr);
    cursor->Collapse(ec, TF_ANCHOR_END);
    SetSelection(ec, ctx, cursor.Get());
}

void TextService::EndComposition(TfEditCookie ec, const std::wstring& keep) {
    if (!composition_) return;
    ComPtr<ITfRange> range;
    if (SUCCEEDED(composition_->GetRange(&range)) && compositionContext_) {
        ClearAttribute(ec, compositionContext_.Get(), range.Get());
        range->SetText(ec, 0, keep.c_str(), LONG(keep.size()));
        range->Collapse(ec, TF_ANCHOR_END);
        SetSelection(ec, compositionContext_.Get(), range.Get());
    }
    composition_->EndComposition(ec);
    composition_.Reset();
    compositionContext_.Reset();
    UnadviseLayout();
}

void TextService::SetInputAttribute(TfEditCookie ec, ITfContext* ctx, ITfRange* range) {
    if (inputAtom_ == TF_INVALID_GUIDATOM) return;
    ComPtr<ITfProperty> prop;
    if (FAILED(ctx->GetProperty(GUID_PROP_ATTRIBUTE, &prop)) || !prop) return;
    VARIANT v;
    VariantInit(&v);
    v.vt = VT_I4;
    v.lVal = LONG(inputAtom_);
    prop->SetValue(ec, range, &v);
}

void TextService::ReportCaret(TfEditCookie ec, ITfContext* ctx) {
    if (!threadMgr_ || !ctx) return;
    ComPtr<ITfRange> range;
    if (composition_ && compositionContext_.Get() == ctx) {
        // The first character of the composition: candidates line up under it.
        ComPtr<ITfRange> whole;
        if (SUCCEEDED(composition_->GetRange(&whole)) && SUCCEEDED(whole->Clone(&range))) {
            range->Collapse(ec, TF_ANCHOR_START);
            LONG moved = 0;
            if (anchor_ && SUCCEEDED(range->ShiftEnd(ec, LONG(anchor_), &moved, nullptr)))
                range->Collapse(ec, TF_ANCHOR_END);
            range->ShiftEnd(ec, 1, &moved, nullptr);
            if (moved == 1) {
                wchar_t ch = 0;
                ULONG got = 0;
                if (SUCCEEDED(range->GetText(ec, 0, &ch, 1, &got)) && got == 1 && ch >= 0xD800 && ch <= 0xDBFF)
                    range->ShiftEnd(ec, 1, &moved, nullptr);   // include low surrogate
            }
        }
    } else {
        TF_SELECTION sel{};
        ULONG fetched = 0;
        if (SUCCEEDED(ctx->GetSelection(ec, TF_DEFAULT_SELECTION, 1, &sel, &fetched)) && fetched && sel.range)
            range.Attach(sel.range);
    }

    ComPtr<ITfContextView> view;
    HWND hwnd = nullptr;
    RECT rc{};
    bool haveRect = false;
    HRESULT extHr = E_FAIL;

    if (SUCCEEDED(ctx->GetActiveView(&view)) && view) {
        view->GetWnd(&hwnd);
        if (range) {
            BOOL clipped = FALSE;
            extHr = view->GetTextExt(ec, range.Get(), &rc, &clipped);
            if (extHr == S_OK && !(rc.left == 0 && rc.top == 0 && rc.right == 0 && rc.bottom == 0)) {
                haveRect = true;
            } else if (extHr != TS_E_NOLAYOUT) {
                // Retry with a collapsed selection range (some Chromium / custom editors need it).
                TF_SELECTION sel{};
                ULONG fetched = 0;
                if (SUCCEEDED(ctx->GetSelection(ec, TF_DEFAULT_SELECTION, 1, &sel, &fetched)) && fetched && sel.range) {
                    ComPtr<ITfRange> collapsed;
                    collapsed.Attach(sel.range);
                    collapsed->Collapse(ec, TF_ANCHOR_START);
                    if (view->GetTextExt(ec, collapsed.Get(), &rc, &clipped) == S_OK &&
                        !(rc.left == 0 && rc.top == 0 && rc.right == 0 && rc.bottom == 0)) {
                        haveRect = true;
                    }
                }
            }
        }
    }
    if (extHr == TS_E_NOLAYOUT) return;   // wait for OnLayoutChange

    if (!hwnd) hwnd = GetFocus();
    if (haveRect) {
        // DPI-unaware applications report logical coordinates; the server works in physical pixels.
        if (hwnd) {
            POINT a{rc.left, rc.top}, b{rc.right, rc.bottom};
            if (LogicalToPhysicalPointForPerMonitorDPI(hwnd, &a) && LogicalToPhysicalPointForPerMonitorDPI(hwnd, &b))
                rc = RECT{a.x, a.y, b.x, b.y};
        }
    } else {
        // Fallback for apps whose TSF TextStore omits GetTextExt (terminals, Win32 controls, etc.).
        GUITHREADINFO gti{sizeof(gti)};
        if (GetGUIThreadInfo(GetCurrentThreadId(), &gti) && gti.hwndCaret && !IsRectEmpty(&gti.rcCaret)) {
            POINT a{gti.rcCaret.left, gti.rcCaret.top}, b{gti.rcCaret.right, gti.rcCaret.bottom};
            if (ClientToScreen(gti.hwndCaret, &a) && ClientToScreen(gti.hwndCaret, &b)) {
                LogicalToPhysicalPointForPerMonitorDPI(gti.hwndCaret, &a);
                LogicalToPhysicalPointForPerMonitorDPI(gti.hwndCaret, &b);
                rc = RECT{a.x, a.y, b.x, b.y};
                haveRect = true;
            }
        } else if (hwnd) {
            POINT pt{};
            if (GetCaretPos(&pt) && (pt.x != 0 || pt.y != 0) && ClientToScreen(hwnd, &pt)) {
                POINT b{pt.x + 2, pt.y + 20};
                LogicalToPhysicalPointForPerMonitorDPI(hwnd, &pt);
                LogicalToPhysicalPointForPerMonitorDPI(hwnd, &b);
                rc = RECT{pt.x, pt.y, b.x, b.y};
                haveRect = true;
            }
        }
    }
    if (!haveRect) return;

    proto::Response ignored;
    pipe_.Call(proto::Command::SetCaretRect, ignored, 0, 0, &rc);
}

STDMETHODIMP TextService::OnLayoutChange(ITfContext* ctx, TfLayoutCode code, ITfContextView*) {
    if (code == TF_LC_CHANGE && composition_ && ctx == compositionContext_.Get()) RequestCaret(ctx);
    return S_OK;
}

void TextService::AdviseLayout(ITfContext* ctx) {
    if (layoutContext_.Get() == ctx) return;
    UnadviseLayout();
    ComPtr<ITfSource> source;
    if (SUCCEEDED(ctx->QueryInterface(IID_PPV_ARGS(&source))) &&
        SUCCEEDED(source->AdviseSink(__uuidof(ITfTextLayoutSink), static_cast<ITfTextLayoutSink*>(this), &layoutCookie_)))
        layoutContext_ = ctx;
    watching_ = true;
    UpdateHooks();
}

void TextService::UnadviseLayout() {
    watching_ = false;
    UpdateHooks();
    if (layoutContext_ && layoutCookie_ != TF_INVALID_COOKIE) {
        ComPtr<ITfSource> source;
        if (SUCCEEDED(layoutContext_->QueryInterface(IID_PPV_ARGS(&source)))) source->UnadviseSink(layoutCookie_);
    }
    layoutContext_.Reset();
    layoutCookie_ = TF_INVALID_COOKIE;
}

// ---------------------------------------------------------------- paired symbols

TextService::Around TextService::ReadAround(TfEditCookie ec, ITfContext* ctx) {
    Around around;
    // Chromium and programs without TSF support give a "transitory" context: a caret set by an
    // input method is ignored there.
    TF_STATUS status{};
    around.byKeys = SUCCEEDED(ctx->GetStatus(&status)) && (status.dwStaticFlags & TF_SS_TRANSITORY);
    ComPtr<ITfRange> here;
    if (composition_ && compositionContext_.Get() == ctx) {
        composition_->GetRange(&here);
    } else {
        TF_SELECTION sel{};
        ULONG fetched = 0;
        if (SUCCEEDED(ctx->GetSelection(ec, TF_DEFAULT_SELECTION, 1, &sel, &fetched)) && fetched && sel.range)
            here.Attach(sel.range);
        BOOL empty = TRUE;
        around.selected = here && SUCCEEDED(here->IsEmpty(ec, &empty)) && !empty;
    }
    ComPtr<ITfRange> range;
    LONG moved = 0;
    if (here && SUCCEEDED(here->Clone(&range))) {
        range->Collapse(ec, TF_ANCHOR_START);
        range->ShiftStart(ec, -kAround, &moved, nullptr);
        around.before = TextOf(ec, range.Get());
    }
    if (here && SUCCEEDED(here->Clone(range.ReleaseAndGetAddressOf()))) {
        range->Collapse(ec, TF_ANCHOR_END);
        range->ShiftEnd(ec, kAround, &moved, nullptr);
        around.after = TextOf(ec, range.Get());
    }
    around.known = !around.byKeys || !around.before.empty() || !around.after.empty();
    if (!around.known && !composition_)
        around.known = around.editBox = ReadEditBox(around.before, around.after, around.selected);
    return around;
}

void TextService::CommitSymbol(TfEditCookie ec, ITfContext* ctx, const std::wstring& commit, bool pair) {
    Around around = ReadAround(ec, ctx);
    if (nextToPair_ && !pairs_.empty() && commit.size() == 1) {
        // Typed right after our pair: browsers may not have told us yet where the caret is.
        around.before = pairs::Find(pairs_.back())->open;
        around.after = pairs_.back();
        around.known = true;
    }
    const pairs::Edit edit = pairs::Plan(commit, {around.before, around.after, around.known, pairs_}, pair);
    if (!edit.text.empty()) CommitText(ec, ctx, edit.text);
    else if (composition_) EndComposition(ec);
    if (edit.stepped && !pairs_.empty()) pairs_.pop_back();
    if (edit.opened) {
        if (pairs_.size() >= 16) pairs_.erase(0, 1);
        pairs_ += edit.opened;
    }
    freshPair_ = edit.opened != 0;
    pairTime_ = GetTickCount64();
    UpdateHooks();
    if (!edit.caret) return;
    if (around.byKeys) {
        PressKey(edit.caret < 0 ? VK_LEFT : VK_RIGHT);
        return;
    }
    MoveCaret(ec, ctx, edit.caret);
    if (edit.caret < 0 && refreshWindow_) PostMessageW(refreshWindow_, kCheckCaret, 0, 0);
}

// Did the application really put the caret into the pair?
void TextService::CheckCaret() {
    if (!threadMgr_ || !freshPair_ || pairs_.empty()) return;
    ComPtr<ITfContext> ctx = FocusContext();
    if (!ctx) return;
    ComPtr<ITfTextInputProcessorEx> self(this);
    RunEditSession(ctx.Get(), clientId_, TF_ES_ASYNCDONTCARE | TF_ES_READ, [this, self, ctx](TfEditCookie ec) {
        if (!freshPair_ || pairs_.empty()) return;
        const std::wstring before = ReadAround(ec, ctx.Get()).before;
        const pairs::Pair* p = pairs::Find(pairs_.back());
        if (pairs::EndsWithPair(before, p->close)) PressKey(VK_LEFT);
    });
}

// A key the user pressed, before it is handled.
void TextService::WatchPairs(uint32_t keysym, uint32_t mask) {
    nextToPair_ = freshPair_;
    freshPair_ = false;
    if (pairs_.empty() || composing_) return;
    if (keysym == k::BackSpace && !(mask & (k::ControlMask | k::AltMask))) {
        // Backspace in an empty pair takes both halves: the application deletes the one in
        // front, we the one behind. Behind the pair it is an ordinary Backspace.
        bool empty = nextToPair_;
        ComPtr<ITfContext> ctx = empty && GetTickCount64() - pairTime_ < 300 ? nullptr : FocusContext();
        if (ctx) {
            RunEditSession(ctx.Get(), clientId_, TF_ES_SYNC | TF_ES_READ, [&](TfEditCookie ec) {
                const Around around = ReadAround(ec, ctx.Get());
                if (nextToPair_) empty = !pairs::EndsWithPair(around.before, pairs_.back());
                else empty = pairs::Empty(around.before, around.after) && around.after.front() == pairs_.back();
            });
        }
        if (!empty) {
            if (nextToPair_) ForgetPairs();   // a finger or another program moved the caret
            return;
        }
        const wchar_t close = pairs_.back();
        pairs_.pop_back();
        UpdateHooks();
        // A key of ours comes after those the user has typed already, and deletes something else then.
        if (!DeleteBehind(close)) PressKey(VK_DELETE);
        return;
    }
    const bool moves = (keysym >= k::Home && keysym <= k::End) || keysym == k::Delete || keysym == k::Return ||
                       keysym == k::KP_Enter || keysym == k::Tab || keysym == k::Escape;
    if (moves || (mask & (k::ControlMask | k::AltMask | k::SuperMask))) ForgetPairs();
}

// Deletes this character right behind the caret. False: it is not there, or the program does not
// let us write.
bool TextService::DeleteBehind(wchar_t c) {
    ComPtr<ITfContext> ctx = FocusContext();
    if (!ctx) return false;
    bool done = false;
    RunEditSession(ctx.Get(), clientId_, TF_ES_SYNC | TF_ES_READWRITE, [&](TfEditCookie ec) {
        const Around around = ReadAround(ec, ctx.Get());
        if (around.selected || around.after.empty() || around.after.front() != c) return;
        if (around.editBox) {
            DWORD start = 0, end = 0;
            SendMessageW(GetFocus(), EM_GETSEL, WPARAM(&start), LPARAM(&end));
            SendMessageW(GetFocus(), EM_SETSEL, end, LPARAM(end) + 1);
            SendMessageW(GetFocus(), EM_REPLACESEL, TRUE, LPARAM(L""));
            done = true;
            return;
        }
        TF_SELECTION sel{};
        ULONG fetched = 0;
        LONG moved = 0;
        if (around.byKeys || FAILED(ctx->GetSelection(ec, TF_DEFAULT_SELECTION, 1, &sel, &fetched)) || !fetched || !sel.range)
            return;
        ComPtr<ITfRange> range;
        range.Attach(sel.range);
        range->Collapse(ec, TF_ANCHOR_END);
        done = SUCCEEDED(range->ShiftEnd(ec, 1, &moved, nullptr)) && moved == 1 &&
               SUCCEEDED(range->SetText(ec, 0, L"", 0)) && TextOf(ec, range.Get()).empty();
    });
    return done;
}

void TextService::ForgetPairs() {
    freshPair_ = nextToPair_ = false;
    if (pairs_.empty()) return;
    pairs_.clear();
    UpdateHooks();
}

void TextService::PressKey(WORD vk) {
    INPUT input[6]{};
    UINT count = 0;
    auto add = [&](WORD key, DWORD flags) {
        INPUT& in = input[count++];
        in.type = INPUT_KEYBOARD;
        in.ki.wVk = key;
        in.ki.wScan = WORD(MapVirtualKeyW(key, MAPVK_VK_TO_VSC));
        in.ki.dwFlags = flags;
    };
    // 《 is typed with Shift, and Shift with an arrow key would select.
    const WORD shifts[] = {VK_LSHIFT, VK_RSHIFT};
    bool held[2]{};
    for (int i = 0; i < 2; ++i) {
        held[i] = GetAsyncKeyState(shifts[i]) < 0;
        if (held[i]) add(shifts[i], KEYEVENTF_KEYUP);
    }
    add(vk, KEYEVENTF_EXTENDEDKEY);
    add(vk, KEYEVENTF_EXTENDEDKEY | KEYEVENTF_KEYUP);
    for (int i = 0; i < 2; ++i)
        if (held[i]) add(shifts[i], 0);
    restoredShift_ = held[0] || held[1];
    injected_ = vk;
    injectedUntil_ = GetTickCount64() + 500;
    SendInput(count, input, sizeof(INPUT));
}

// ---------------------------------------------------------------- clicking elsewhere

// Browsers and other applications turn a composition into plain text themselves as soon as they
// see a click or lose the focus, before TSF tells us. These hooks (this thread only, and only
// while composing) come first.
namespace {
thread_local TextService* t_watching = nullptr;
}

void TextService::UpdateHooks() {
    const bool mouse = watching_ || !pairs_.empty() || blind_;   // a click also takes the caret out of a pair
    if (mouse) t_watching = this;
    else if (t_watching == this) t_watching = nullptr;
    auto set = [](HHOOK& hook, bool on, int kind, HOOKPROC proc) {
        if (on && !hook) hook = SetWindowsHookExW(kind, proc, nullptr, GetCurrentThreadId());
        if (on || !hook) return;
        UnhookWindowsHookEx(hook);
        hook = nullptr;
    };
    set(mouseHook_, mouse, WH_MOUSE, MouseHook);
    set(callHook_, watching_, WH_CALLWNDPROC, CallHook);
}

LRESULT CALLBACK TextService::MouseHook(int code, WPARAM wp, LPARAM lp) {
    if (code == HC_ACTION && t_watching &&
        (wp == WM_LBUTTONDOWN || wp == WM_RBUTTONDOWN || wp == WM_MBUTTONDOWN || wp == WM_LBUTTONDBLCLK)) {
        TextService* self = t_watching;
        self->CancelComposition();
        self->ForgetPairs();
        self->moved_ = true;
        self->latinAt_ = 0;
    }
    return CallNextHookEx(nullptr, code, wp, lp);
}

LRESULT CALLBACK TextService::CallHook(int code, WPARAM wp, LPARAM lp) {
    if (code == HC_ACTION && t_watching) {
        const auto* msg = reinterpret_cast<const CWPSTRUCT*>(lp);
        if ((msg->message == WM_ACTIVATE && LOWORD(msg->wParam) == WA_INACTIVE) ||
            (msg->message == WM_ACTIVATEAPP && !msg->wParam) || msg->message == WM_KILLFOCUS)
            t_watching->CancelComposition();
    }
    return CallNextHookEx(nullptr, code, wp, lp);
}

void TextService::CancelComposition() {
    if (!threadMgr_ || !composition_ || !compositionContext_) return;
    ComPtr<ITfTextInputProcessorEx> self(this);
    ComPtr<ITfContext> ctx = compositionContext_;
    pending_ = PendingKey();
    const std::wstring keep = ClearServerComposition();
    RunEditSession(ctx.Get(), clientId_, TF_ES_SYNC | TF_ES_READWRITE,
                   [this, self, keep](TfEditCookie ec) { EndComposition(ec, keep); });
    if (composition_) kept_ = keep;   // no lock now: OnCompositionTerminated ends it
}

std::wstring TextService::ClearServerComposition() {
    std::wstring keep = std::move(kept_);
    kept_.clear();
    if (!composing_) return keep;
    composing_ = false;
    proto::Response r;
    if (pipe_.Call(proto::Command::ClearComposition, r)) {
        SetModes(r);
        keep += r.commit;
    }
    return keep;
}

STDMETHODIMP TextService::OnCompositionTerminated(TfEditCookie ec, ITfComposition* composition) {
    pending_ = PendingKey();
    const std::wstring keep = ClearServerComposition();
    if (composition_ && composition == composition_.Get()) {
        // The application ended it (click elsewhere, focus change): the half-typed pinyin goes,
        // it is not text the user meant to keep. Finished words are.
        ComPtr<ITfRange> range;
        if (compositionContext_ && SUCCEEDED(composition_->GetRange(&range))) {
            ClearAttribute(ec, compositionContext_.Get(), range.Get());
            range->SetText(ec, 0, keep.c_str(), LONG(keep.size()));
        }
        composition_.Reset();
        compositionContext_.Reset();
        UnadviseLayout();
    }
    return S_OK;
}

// ---------------------------------------------------------------- 中/英 & 简/繁

void TextService::SetAscii(bool ascii) {
    ascii_ = ascii;
    if (langBar_) langBar_->SetAscii(ascii);
    const DWORD mode = ascii ? TF_CONVERSIONMODE_ALPHANUMERIC : (TF_CONVERSIONMODE_NATIVE | TF_CONVERSIONMODE_SYMBOL);
    if (ReadCompartment(GUID_COMPARTMENT_KEYBOARD_INPUTMODE_CONVERSION) != mode) {
        updatingConversion_ = true;
        WriteCompartment(GUID_COMPARTMENT_KEYBOARD_INPUTMODE_CONVERSION, mode);
        updatingConversion_ = false;
    }
}

void TextService::SetTraditional(bool traditional) {
    traditional_ = traditional;
    if (langBar_) langBar_->SetTraditional(traditional);
}

void TextService::ToggleAsciiMode() {
    pending_ = PendingKey();
    proto::Response r;
    if (!pipe_.Call(proto::Command::SetAsciiMode, r, ascii_ ? 0 : 1)) return;
    SetModes(r);
    if (!r.commit.empty() || r.composing() != composing_) {
        composing_ = r.composing();
        ComPtr<ITfContext> ctx = compositionContext_ ? compositionContext_ : FocusContext();
        if (ctx) RequestApply(ctx.Get(), r);
    }
}

// What every answer says about the current modes.
void TextService::SetModes(const proto::Response& r) {
    SetAscii(r.asciiMode());
    SetTraditional(r.traditional());
    if (langBar_) langBar_->SetTranslate(r.translate());
    if (langBar_) langBar_->SetSpanish(r.spanish());
    // Candidates belong to the pinyin; the finished text in front of it can be lines long.
    anchor_ = r.draftLength();
    if (anchor_ && anchor_ >= r.preedit.size()) {
        anchor_ = uint32_t(r.preedit.size() ? r.preedit.size() - 1 : 0);
        if (anchor_ && IS_LOW_SURROGATE(r.preedit[anchor_])) --anchor_;
    }
}

void TextService::ToggleTranslate() {
    pending_ = PendingKey();
    proto::Response r;
    if (!pipe_.Call(proto::Command::ToggleTranslate, r)) return;
    SetModes(r);
    if (!r.commit.empty() || r.composing() != composing_) {
        composing_ = r.composing();
        ComPtr<ITfContext> ctx = compositionContext_ ? compositionContext_ : FocusContext();
        if (ctx) RequestApply(ctx.Get(), r);
    }
}

void TextService::ToggleTraditional() {
    pending_ = PendingKey();
    proto::Response r;
    if (!pipe_.Call(proto::Command::ToggleTraditional, r)) return;
    SetModes(r);
}

void TextService::OpenSettings() {
    proto::Response r;
    pipe_.Call(proto::Command::OpenSettings, r);
}

bool TextService::ShowMenu(POINT at) {
    // The indicator belongs to whoever types: the menu acts on the program in use.
    if (focused_ && (!pipe_.Connected() || pipe_.Generation() != focusedGeneration_)) FocusIn();
    const RECT rect{at.x, at.y, at.x, at.y};
    proto::Response r;
    return pipe_.Call(proto::Command::ShowMenu, r, 0, 0, &rect) && r.eaten();
}

STDMETHODIMP TextService::OnChange(REFGUID guid) {
    if (guid == GUID_COMPARTMENT_KEYBOARD_OPENCLOSE) {
        if (ReadCompartment(guid) == 0 && (composing_ || composition_)) {
            proto::Response r;
            r.commit = ClearServerComposition();
            if (compositionContext_) RequestApply(compositionContext_.Get(), r);
        }
    } else if (guid == GUID_COMPARTMENT_KEYBOARD_INPUTMODE_CONVERSION && !updatingConversion_) {
        // An application (or the touch keyboard) asked for a different input mode.
        const DWORD mode = ReadCompartment(guid);
        if (mode == DWORD(-1)) return S_OK;
        const bool ascii = !(mode & TF_CONVERSIONMODE_NATIVE);
        if (ascii != ascii_) {
            proto::Response r;
            if (pipe_.Call(proto::Command::SetAsciiMode, r, ascii ? 1 : 0)) {
                ascii_ = r.asciiMode();
                if (langBar_) langBar_->SetAscii(ascii_);
                if (langBar_) langBar_->SetSpanish(r.spanish());
                if (!r.commit.empty() || r.composing() != composing_) {
                    composing_ = r.composing();
                    ComPtr<ITfContext> ctx = compositionContext_ ? compositionContext_ : FocusContext();
                    if (ctx) RequestApply(ctx.Get(), r);
                }
            }
        }
    }
    return S_OK;
}

DWORD TextService::ReadCompartment(const GUID& guid) {
    return ReadCompartmentOf(threadMgr_.Get(), guid, DWORD(-1));
}

void TextService::WriteCompartment(const GUID& guid, DWORD value) {
    ComPtr<ITfCompartmentMgr> mgr;
    ComPtr<ITfCompartment> compartment;
    if (!threadMgr_ || FAILED(threadMgr_->QueryInterface(IID_PPV_ARGS(&mgr))) ||
        FAILED(mgr->GetCompartment(guid, &compartment)))
        return;
    VARIANT v;
    VariantInit(&v);
    v.vt = VT_I4;
    v.lVal = LONG(value);
    compartment->SetValue(clientId_, &v);
}

bool TextService::AdviseCompartment(const GUID& guid, DWORD& cookie) {
    ComPtr<ITfCompartmentMgr> mgr;
    ComPtr<ITfCompartment> compartment;
    ComPtr<ITfSource> source;
    if (!threadMgr_ || FAILED(threadMgr_->QueryInterface(IID_PPV_ARGS(&mgr))) ||
        FAILED(mgr->GetCompartment(guid, &compartment)) || FAILED(compartment->QueryInterface(IID_PPV_ARGS(&source))))
        return false;
    return SUCCEEDED(source->AdviseSink(__uuidof(ITfCompartmentEventSink), static_cast<ITfCompartmentEventSink*>(this),
                                        &cookie));
}

void TextService::UnadviseCompartment(const GUID& guid, DWORD& cookie) {
    if (cookie == TF_INVALID_COOKIE) return;
    ComPtr<ITfCompartmentMgr> mgr;
    ComPtr<ITfCompartment> compartment;
    ComPtr<ITfSource> source;
    if (threadMgr_ && SUCCEEDED(threadMgr_->QueryInterface(IID_PPV_ARGS(&mgr))) &&
        SUCCEEDED(mgr->GetCompartment(guid, &compartment)) && SUCCEEDED(compartment->QueryInterface(IID_PPV_ARGS(&source))))
        source->UnadviseSink(cookie);
    cookie = TF_INVALID_COOKIE;
}

// ---------------------------------------------------------------- display attributes

STDMETHODIMP TextService::EnumDisplayAttributeInfo(IEnumTfDisplayAttributeInfo** out) {
    if (!out) return E_INVALIDARG;
    *out = new (std::nothrow) ::ayime::tsf::EnumDisplayAttributeInfo();
    return *out ? S_OK : E_OUTOFMEMORY;
}

STDMETHODIMP TextService::GetDisplayAttributeInfo(REFGUID guid, ITfDisplayAttributeInfo** out) {
    if (!out) return E_INVALIDARG;
    *out = nullptr;
    if (guid != kDisplayAttrInput) return E_INVALIDARG;
    *out = new (std::nothrow) DisplayAttributeInfo();
    return *out ? S_OK : E_OUTOFMEMORY;
}

// ---------------------------------------------------------------- refresh window

void TextService::CreateRefreshWindow() {
    refreshMessage_ = RegisterWindowMessageW(proto::kRefreshMessage);
    WNDCLASSEXW wc{sizeof(wc)};
    wc.lpfnWndProc = RefreshProc;
    wc.hInstance = g_module;
    wc.lpszClassName = kRefreshClass;
    RegisterClassExW(&wc);   // fails harmlessly when another thread registered it
    refreshWindow_ = CreateWindowExW(0, kRefreshClass, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, g_module, nullptr);
    if (!refreshWindow_) return;
    SetWindowLongPtrW(refreshWindow_, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));
    // Elevated applications must still accept the refresh from the (non-elevated) server.
    ChangeWindowMessageFilterEx(refreshWindow_, refreshMessage_, MSGFLT_ALLOW, nullptr);
}

LRESULT CALLBACK TextService::RefreshProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    auto* self = reinterpret_cast<TextService*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (self && msg == self->refreshMessage_ && msg != 0) {
        self->OnRefresh();
        return 0;
    }
    if (self && msg == kCheckCaret) {
        self->CheckCaret();
        return 0;
    }
    if (self && msg == kHandOver) {
        self->HandOver();   // destroys this window
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

void TextService::OnRefresh() {
    pending_ = PendingKey();
    proto::Response r;
    if (!pipe_.Call(proto::Command::Fetch, r)) return;
    SetModes(r);
    composing_ = r.composing();
    ComPtr<ITfContext> ctx = compositionContext_ ? compositionContext_ : FocusContext();
    if (ctx) RequestApply(ctx.Get(), r);
}

void UnregisterRefreshClass() { UnregisterClassW(kRefreshClass, g_module); }

}  // namespace ayime::tsf
