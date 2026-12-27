#include "DisplayAttribute.h"

#include <new>

namespace ayime::tsf {

STDMETHODIMP DisplayAttributeInfo::QueryInterface(REFIID riid, void** ppv) {
    if (!ppv) return E_POINTER;
    if (riid == IID_IUnknown || riid == __uuidof(ITfDisplayAttributeInfo)) {
        *ppv = static_cast<ITfDisplayAttributeInfo*>(this);
        AddRef();
        return S_OK;
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
}

STDMETHODIMP DisplayAttributeInfo::GetGUID(GUID* guid) {
    if (!guid) return E_INVALIDARG;
    *guid = kDisplayAttrInput;
    return S_OK;
}

STDMETHODIMP DisplayAttributeInfo::GetDescription(BSTR* desc) {
    if (!desc) return E_INVALIDARG;
    *desc = SysAllocString(L"月影输入法：正在输入");
    return *desc ? S_OK : E_OUTOFMEMORY;
}

STDMETHODIMP DisplayAttributeInfo::GetAttributeInfo(TF_DISPLAYATTRIBUTE* attr) {
    if (!attr) return E_INVALIDARG;
    *attr = TF_DISPLAYATTRIBUTE{};
    attr->crText.type = TF_CT_NONE;
    attr->crBk.type = TF_CT_NONE;
    attr->lsStyle = TF_LS_SOLID;
    attr->fBoldLine = FALSE;
    attr->crLine.type = TF_CT_NONE;
    attr->bAttr = TF_ATTR_INPUT;
    return S_OK;
}

STDMETHODIMP DisplayAttributeInfo::SetAttributeInfo(const TF_DISPLAYATTRIBUTE*) { return E_NOTIMPL; }
STDMETHODIMP DisplayAttributeInfo::Reset() { return S_OK; }

STDMETHODIMP EnumDisplayAttributeInfo::QueryInterface(REFIID riid, void** ppv) {
    if (!ppv) return E_POINTER;
    if (riid == IID_IUnknown || riid == __uuidof(IEnumTfDisplayAttributeInfo)) {
        *ppv = static_cast<IEnumTfDisplayAttributeInfo*>(this);
        AddRef();
        return S_OK;
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
}

STDMETHODIMP EnumDisplayAttributeInfo::Clone(IEnumTfDisplayAttributeInfo** out) {
    if (!out) return E_INVALIDARG;
    auto* e = new (std::nothrow) EnumDisplayAttributeInfo();
    if (!e) return E_OUTOFMEMORY;
    e->index_ = index_;
    *out = e;
    return S_OK;
}

STDMETHODIMP EnumDisplayAttributeInfo::Next(ULONG count, ITfDisplayAttributeInfo** info, ULONG* fetched) {
    if (!info || (count > 1 && !fetched)) return E_INVALIDARG;
    ULONG n = 0;
    if (count > 0 && index_ == 0) {
        info[0] = new (std::nothrow) DisplayAttributeInfo();
        if (!info[0]) return E_OUTOFMEMORY;
        n = 1;
        ++index_;
    }
    if (fetched) *fetched = n;
    return n == count ? S_OK : S_FALSE;
}

STDMETHODIMP EnumDisplayAttributeInfo::Reset() {
    index_ = 0;
    return S_OK;
}

STDMETHODIMP EnumDisplayAttributeInfo::Skip(ULONG count) {
    if (count > 0 && index_ == 0) {
        ++index_;
        return count == 1 ? S_OK : S_FALSE;
    }
    return count == 0 ? S_OK : S_FALSE;
}

}  // namespace ayime::tsf
