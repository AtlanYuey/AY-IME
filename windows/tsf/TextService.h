// The text service: one instance per UI thread of every application.
#pragma once

#include <wrl/client.h>

#include "../common/Protocol.h"
#include "Globals.h"
#include "PipeClient.h"

namespace ayime::tsf {

class LangBarButton;

class TextService final : public ITfTextInputProcessorEx,
                          public ITfThreadMgrEventSink,
                          public ITfThreadFocusSink,
                          public ITfKeyEventSink,
                          public ITfCompositionSink,
                          public ITfTextLayoutSink,
                          public ITfCompartmentEventSink,
                          public ITfDisplayAttributeProvider {
public:
    TextService();

    // IUnknown
    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override;
    AYIME_DECLARE_REFCOUNT

    // ITfTextInputProcessor(Ex)
    STDMETHODIMP Activate(ITfThreadMgr* tm, TfClientId id) override;
    STDMETHODIMP ActivateEx(ITfThreadMgr* tm, TfClientId id, DWORD flags) override;
    STDMETHODIMP Deactivate() override;

    // ITfThreadMgrEventSink
    STDMETHODIMP OnInitDocumentMgr(ITfDocumentMgr*) override { return S_OK; }
    STDMETHODIMP OnUninitDocumentMgr(ITfDocumentMgr*) override { return S_OK; }
    STDMETHODIMP OnSetFocus(ITfDocumentMgr* focus, ITfDocumentMgr* previous) override;
    STDMETHODIMP OnPushContext(ITfContext*) override { return S_OK; }
    STDMETHODIMP OnPopContext(ITfContext*) override { return S_OK; }

    // ITfThreadFocusSink
    STDMETHODIMP OnSetThreadFocus() override;
    STDMETHODIMP OnKillThreadFocus() override;

    // ITfKeyEventSink
    STDMETHODIMP OnSetFocus(BOOL foreground) override;
    STDMETHODIMP OnTestKeyDown(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) override;
    STDMETHODIMP OnKeyDown(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) override;
    STDMETHODIMP OnTestKeyUp(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) override;
    STDMETHODIMP OnKeyUp(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) override;
    STDMETHODIMP OnPreservedKey(ITfContext*, REFGUID, BOOL* eaten) override {
        if (eaten) *eaten = FALSE;
        return S_OK;
    }

    // ITfCompositionSink
    STDMETHODIMP OnCompositionTerminated(TfEditCookie ec, ITfComposition* composition) override;

    // ITfTextLayoutSink
    STDMETHODIMP OnLayoutChange(ITfContext* ctx, TfLayoutCode code, ITfContextView* view) override;

    // ITfCompartmentEventSink
    STDMETHODIMP OnChange(REFGUID guid) override;

    // ITfDisplayAttributeProvider
    STDMETHODIMP EnumDisplayAttributeInfo(IEnumTfDisplayAttributeInfo** out) override;
    STDMETHODIMP GetDisplayAttributeInfo(REFGUID guid, ITfDisplayAttributeInfo** out) override;

    // Language bar
    void ToggleAsciiMode();
    void ToggleTraditional();
    void ToggleTranslate();
    void OpenSettings();

    // Edit-session bodies
    void ApplyResponse(TfEditCookie ec, ITfContext* ctx, const proto::Response& r);
    void ReportCaret(TfEditCookie ec, ITfContext* ctx);

    // Drops a half-typed word before the application sees a click or loses the focus.
    // Finished text that was waiting for its translation stays.
    void CancelComposition();

    // Called by the refresh window after a mouse selection in the candidate window.
    void OnRefresh();

private:
    template <class T> using ComPtr = Microsoft::WRL::ComPtr<T>;

    struct PendingKey {
        bool valid = false;
        bool ok = false;     // the server answered
        bool up = false;
        WPARAM vk = 0;
        ULONGLONG at = 0;    // GetTickCount64() when the key was first seen
        bool eaten = false;
        proto::Response response;
    };

    ~TextService();

    bool Enabled(ITfContext* ctx);
    bool TestKey(WPARAM vk, LPARAM lp, bool up);
    void HandleKey(ITfContext* ctx, WPARAM vk, LPARAM lp, bool up, BOOL* eaten);
    void RequestApply(ITfContext* ctx, const proto::Response& r);
    void RequestCaret(ITfContext* ctx);
    ComPtr<ITfContext> FocusContext();
    void FocusIn();
    void FocusOut();
    void SetAscii(bool ascii);
    void SetTraditional(bool traditional);
    void SetModes(const proto::Response& r);
    // Ends what the server is composing; returns the finished text to keep.
    std::wstring ClearServerComposition();

    void CommitText(TfEditCookie ec, ITfContext* ctx, const std::wstring& text);
    void ShowPreedit(TfEditCookie ec, ITfContext* ctx, const std::wstring& preedit, uint32_t caret);
    void EndComposition(TfEditCookie ec, const std::wstring& keep = {});   // replaces the text with `keep`
    void SetInputAttribute(TfEditCookie ec, ITfContext* ctx, ITfRange* range);
    void WatchClicks(bool on);
    static LRESULT CALLBACK MouseHook(int code, WPARAM wp, LPARAM lp);
    static LRESULT CALLBACK CallHook(int code, WPARAM wp, LPARAM lp);
    void AdviseLayout(ITfContext* ctx);
    void UnadviseLayout();

    bool AdviseCompartment(const GUID& guid, DWORD& cookie);
    void UnadviseCompartment(const GUID& guid, DWORD& cookie);
    DWORD ReadCompartment(const GUID& guid);
    void WriteCompartment(const GUID& guid, DWORD value);

    void CreateRefreshWindow();
    static LRESULT CALLBACK RefreshProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp);

    ComPtr<ITfThreadMgr> threadMgr_;
    TfClientId clientId_ = TF_CLIENTID_NULL;
    DWORD threadMgrCookie_ = TF_INVALID_COOKIE;
    DWORD threadFocusCookie_ = TF_INVALID_COOKIE;
    DWORD openCloseCookie_ = TF_INVALID_COOKIE;
    DWORD conversionCookie_ = TF_INVALID_COOKIE;
    bool keySinkAdvised_ = false;
    bool secureMode_ = false;

    ComPtr<ITfComposition> composition_;
    ComPtr<ITfContext> compositionContext_;
    ComPtr<ITfContext> layoutContext_;
    DWORD layoutCookie_ = TF_INVALID_COOKIE;
    TfGuidAtom inputAtom_ = TF_INVALID_GUIDATOM;

    HHOOK mouseHook_ = nullptr;   // both only while something is being composed
    HHOOK callHook_ = nullptr;

    LangBarButton* langBar_ = nullptr;
    HWND refreshWindow_ = nullptr;
    UINT refreshMessage_ = 0;

    PipeClient pipe_;
    uint64_t focusedGeneration_ = 0;
    bool focused_ = false;
    PendingKey pending_;
    bool modTapDirty_ = false;   // a non-modifier or second modifier was pressed during Shift/Ctrl hold
    bool composing_ = false;
    bool ascii_ = false;
    bool traditional_ = false;
    uint32_t anchor_ = 0;        // the character of the composition that candidates line up under
    bool translateKeyEaten_ = false;
    std::wstring kept_;          // of a composition that could not be ended at once
    bool updatingConversion_ = false;   // ignore our own compartment writes
};

}  // namespace ayime::tsf
