// The look of the composing text inside the application: a thin solid
// underline in the text colour, like marked text on macOS.
#pragma once

#include "Globals.h"

namespace ayime::tsf {

class DisplayAttributeInfo final : public ITfDisplayAttributeInfo {
public:
    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override;
    AYIME_DECLARE_REFCOUNT
    STDMETHODIMP GetGUID(GUID* guid) override;
    STDMETHODIMP GetDescription(BSTR* desc) override;
    STDMETHODIMP GetAttributeInfo(TF_DISPLAYATTRIBUTE* attr) override;
    STDMETHODIMP SetAttributeInfo(const TF_DISPLAYATTRIBUTE* attr) override;
    STDMETHODIMP Reset() override;

    DisplayAttributeInfo() { DllAddRef(); }
private:
    ~DisplayAttributeInfo() { DllRelease(); }
};

class EnumDisplayAttributeInfo final : public IEnumTfDisplayAttributeInfo {
public:
    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override;
    AYIME_DECLARE_REFCOUNT
    STDMETHODIMP Clone(IEnumTfDisplayAttributeInfo** out) override;
    STDMETHODIMP Next(ULONG count, ITfDisplayAttributeInfo** info, ULONG* fetched) override;
    STDMETHODIMP Reset() override;
    STDMETHODIMP Skip(ULONG count) override;

    EnumDisplayAttributeInfo() { DllAddRef(); }
private:
    ~EnumDisplayAttributeInfo() { DllRelease(); }
    ULONG index_ = 0;
};

}  // namespace ayime::tsf
