// COM entry points, class factory and registration of the text service.
#include <olectl.h>
#include <wrl/client.h>

#include <string>

#include "Globals.h"
#include "TextService.h"

using Microsoft::WRL::ComPtr;

namespace ayime::tsf {

HINSTANCE g_module = nullptr;
namespace {
std::atomic<long> g_refs{0};
wchar_t g_moduleDir[MAX_PATH * 2] = L"";

class ClassFactory final : public IClassFactory {
public:
    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == IID_IUnknown || riid == IID_IClassFactory) {
            *ppv = static_cast<IClassFactory*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    STDMETHODIMP_(ULONG) AddRef() override { DllAddRef(); return 2; }
    STDMETHODIMP_(ULONG) Release() override { DllRelease(); return 1; }

    STDMETHODIMP CreateInstance(IUnknown* outer, REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        *ppv = nullptr;
        if (outer) return CLASS_E_NOAGGREGATION;
        auto* service = new (std::nothrow) TextService();
        if (!service) return E_OUTOFMEMORY;
        HRESULT hr = service->QueryInterface(riid, ppv);
        service->Release();
        return hr;
    }
    STDMETHODIMP LockServer(BOOL lock) override {
        lock ? DllAddRef() : DllRelease();
        return S_OK;
    }
};
ClassFactory g_factory;

std::wstring GuidString(REFGUID g) {
    wchar_t buf[64];
    StringFromGUID2(g, buf, 64);
    return buf;
}

std::wstring ModulePath() {
    wchar_t path[MAX_PATH * 2];
    GetModuleFileNameW(g_module, path, DWORD(std::size(path)));
    return path;
}

// Categories this text service belongs to. COM-less activation lets it work in
// processes that never initialize COM; immersive/systray support enables it
// in Store apps and shows the 中/英 indicator in the taskbar.
const GUID* const kCategories[] = {
    &GUID_TFCAT_TIP_KEYBOARD,
    &GUID_TFCAT_DISPLAYATTRIBUTEPROVIDER,
    &GUID_TFCAT_TIPCAP_COMLESS,
    &GUID_TFCAT_TIPCAP_INPUTMODECOMPARTMENT,
    &GUID_TFCAT_TIPCAP_IMMERSIVESUPPORT,
    &GUID_TFCAT_TIPCAP_SYSTRAYSUPPORT,
};

HRESULT RegisterClsid() {
    const std::wstring key = L"Software\\Classes\\CLSID\\" + GuidString(kClsid);
    HKEY h = nullptr;
    if (RegCreateKeyExW(HKEY_LOCAL_MACHINE, key.c_str(), 0, nullptr, 0, KEY_WRITE, nullptr, &h, nullptr)) return SELFREG_E_CLASS;
    LSTATUS st = RegSetValueExW(h, nullptr, 0, REG_SZ, reinterpret_cast<const BYTE*>(kDisplayName), sizeof(kDisplayName));
    HKEY inproc = nullptr;
    if (!st) st = RegCreateKeyExW(h, L"InprocServer32", 0, nullptr, 0, KEY_WRITE, nullptr, &inproc, nullptr);
    if (!st) {
        const std::wstring path = ModulePath();
        st = RegSetValueExW(inproc, nullptr, 0, REG_SZ, reinterpret_cast<const BYTE*>(path.c_str()),
                            DWORD((path.size() + 1) * sizeof(wchar_t)));
        constexpr wchar_t model[] = L"Apartment";
        if (!st) st = RegSetValueExW(inproc, L"ThreadingModel", 0, REG_SZ, reinterpret_cast<const BYTE*>(model), sizeof(model));
        RegCloseKey(inproc);
    }
    RegCloseKey(h);
    return st ? SELFREG_E_CLASS : S_OK;
}

void UnregisterClsid() {
    const std::wstring key = L"Software\\Classes\\CLSID\\" + GuidString(kClsid);
    RegDeleteTreeW(HKEY_LOCAL_MACHINE, key.c_str());
}

HRESULT RegisterProfile() {
    ComPtr<ITfInputProcessorProfileMgr> mgr;
    HRESULT hr = CoCreateInstance(CLSID_TF_InputProcessorProfiles, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&mgr));
    if (FAILED(hr)) return hr;
    const std::wstring path = ModulePath();
    return mgr->RegisterProfile(kClsid, kLangId, kProfile, kDisplayName, ULONG(wcslen(kDisplayName)), path.c_str(),
                                ULONG(path.size()), ULONG(-kIconResource), nullptr, 0, TRUE, 0);
}

void UnregisterProfile() {
    ComPtr<ITfInputProcessorProfileMgr> mgr;
    if (SUCCEEDED(CoCreateInstance(CLSID_TF_InputProcessorProfiles, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&mgr))))
        mgr->UnregisterProfile(kClsid, kLangId, kProfile, 0);
}

HRESULT RegisterCategories(bool add) {
    ComPtr<ITfCategoryMgr> mgr;
    HRESULT hr = CoCreateInstance(CLSID_TF_CategoryMgr, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&mgr));
    if (FAILED(hr)) return hr;
    for (const GUID* cat : kCategories) {
        hr = add ? mgr->RegisterCategory(kClsid, *cat, kClsid) : mgr->UnregisterCategory(kClsid, *cat, kClsid);
        if (FAILED(hr) && add) return hr;
    }
    return S_OK;
}
}  // namespace

void DllAddRef() { ++g_refs; }
void DllRelease() { --g_refs; }
long DllRefCount() { return g_refs; }
const wchar_t* ModuleDirectory() { return g_moduleDir; }

std::wstring NewerModule() {
    const std::wstring key = L"Software\\Classes\\CLSID\\" + GuidString(kClsid) + L"\\InprocServer32";
    wchar_t path[MAX_PATH * 2]{};
    DWORD size = sizeof(path);
    if (RegGetValueW(HKEY_LOCAL_MACHINE, key.c_str(), nullptr, RRF_RT_REG_SZ, nullptr, path, &size) || !*path) return {};
    if (_wcsicmp(path, ModulePath().c_str()) == 0) return {};
    return path;
}

ComPtr<ITfTextInputProcessorEx> LoadTextService(const std::wstring& path) {
    ComPtr<ITfTextInputProcessorEx> service;
    const HMODULE module = LoadLibraryExW(path.c_str(), nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
    if (!module || module == g_module) return service;
    using GetClassObject = HRESULT(STDAPICALLTYPE*)(REFCLSID, REFIID, void**);
    auto get = reinterpret_cast<GetClassObject>(reinterpret_cast<void*>(GetProcAddress(module, "DllGetClassObject")));
    ComPtr<IClassFactory> factory;
    if (get && SUCCEEDED(get(kClsid, IID_PPV_ARGS(&factory))) && factory)
        factory->CreateInstance(nullptr, IID_PPV_ARGS(&service));
    return service;
}

}  // namespace ayime::tsf

using namespace ayime::tsf;

BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, LPVOID) {
    if (reason == DLL_PROCESS_ATTACH) {
        g_module = instance;
        DisableThreadLibraryCalls(instance);
        GetModuleFileNameW(instance, g_moduleDir, DWORD(std::size(g_moduleDir)));
        if (wchar_t* slash = wcsrchr(g_moduleDir, L'\\')) *slash = 0;
    }
    return TRUE;
}

STDAPI DllGetClassObject(REFCLSID clsid, REFIID riid, void** ppv) {
    if (!ppv) return E_POINTER;
    *ppv = nullptr;
    if (clsid != kClsid) return CLASS_E_CLASSNOTAVAILABLE;
    return g_factory.QueryInterface(riid, ppv);
}

STDAPI DllCanUnloadNow() { return DllRefCount() == 0 ? S_OK : S_FALSE; }

STDAPI DllRegisterServer() {
    const HRESULT coHr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    HRESULT hr = RegisterClsid();
    if (SUCCEEDED(hr)) hr = RegisterProfile();
    if (SUCCEEDED(hr)) hr = RegisterCategories(true);
    if (FAILED(hr)) {
        RegisterCategories(false);
        UnregisterProfile();
        UnregisterClsid();
    }
    if (SUCCEEDED(coHr)) CoUninitialize();
    return hr;
}

STDAPI DllUnregisterServer() {
    const HRESULT coHr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    RegisterCategories(false);
    UnregisterProfile();
    UnregisterClsid();
    if (SUCCEEDED(coHr)) CoUninitialize();
    return S_OK;
}
