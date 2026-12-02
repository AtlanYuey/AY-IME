// The 中/英 indicator next to the clock (Windows 8+ input indicator).
// Left click toggles the mode; right click opens a small menu.
#pragma once

#include "Globals.h"

namespace ayime::tsf {

class TextService;

class LangBarButton final : public ITfLangBarItemButton, public ITfSource {
public:
    explicit LangBarButton(TextService* service);

    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override;
    AYIME_DECLARE_REFCOUNT

    // ITfLangBarItem
    STDMETHODIMP GetInfo(TF_LANGBARITEMINFO* info) override;
    STDMETHODIMP GetStatus(DWORD* status) override;
    STDMETHODIMP Show(BOOL show) override;
    STDMETHODIMP GetTooltipString(BSTR* tip) override;
    // ITfLangBarItemButton
    STDMETHODIMP OnClick(TfLBIClick click, POINT pt, const RECT* area) override;
    STDMETHODIMP InitMenu(ITfMenu* menu) override;
    STDMETHODIMP OnMenuSelect(UINT id) override;
    STDMETHODIMP GetIcon(HICON* icon) override;
    STDMETHODIMP GetText(BSTR* text) override;
    // ITfSource
    STDMETHODIMP AdviseSink(REFIID riid, IUnknown* sink, DWORD* cookie) override;
    STDMETHODIMP UnadviseSink(DWORD cookie) override;

    void SetAscii(bool ascii);
    void Detach() { service_ = nullptr; }

private:
    ~LangBarButton();
    void ShowMenu(POINT pt);

    TextService* service_;
    ITfLangBarItemSink* sink_ = nullptr;
    bool ascii_ = false;
};

}  // namespace ayime::tsf
