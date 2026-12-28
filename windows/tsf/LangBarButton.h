// The 中/英 indicator next to the clock (Windows 8+ input indicator).
// Left click toggles the mode; right click opens a small menu.
#pragma once

#include <wrl/client.h>

#include <utility>
#include <vector>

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
    void SetTraditional(bool traditional);
    void SetTranslate(bool translate);
    void SetSpanish(bool spanish);
    void Detach() { service_ = nullptr; }

private:
    ~LangBarButton();
    void NotifySinks(DWORD flags);
    const wchar_t* Glyph() const;
    void ShowMenu(POINT pt);

    TextService* service_;
    std::vector<std::pair<DWORD, Microsoft::WRL::ComPtr<ITfLangBarItemSink>>> sinks_;
    DWORD nextCookie_ = 1;
    bool ascii_ = false;
    bool spanish_ = false;   // ascii_ is set as well
    bool traditional_ = false;
    bool translate_ = false;
};

}  // namespace ayime::tsf
