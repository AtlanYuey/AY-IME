// Loads the text service the way an application would and creates it.
//
//   AYIMELoadTest.<arch>.exe <path to AYIME.*.dll>   LoadLibrary + DllGetClassObject
//   AYIMELoadTest.<arch>.exe --com                   CoCreateInstance (registered DLL)
//
// CI runs it on Windows on ARM to check that ARM64, emulated x64 and x86
// programs can all load the text service.
#include <windows.h>
#include <objbase.h>
#include <msctf.h>

#include <cstdio>
#include <cwchar>

#include "../tsf/Globals.h"

namespace {

const char* ProcessArch() {
#if defined(_M_ARM64EC)
    return "arm64ec";
#elif defined(_M_ARM64)
    return "arm64";
#elif defined(_M_X64)
    return "x64";
#elif defined(_M_IX86)
    return "x86";
#else
    return "unknown";
#endif
}

int Fail(const char* what, unsigned long code) {
    std::printf("FAILED: %s (0x%08lx)\n", what, code);
    return 1;
}

}  // namespace

int wmain(int argc, wchar_t** argv) {
    if (argc < 2) {
        std::printf("usage: AYIMELoadTest <dll> | --com\n");
        return 2;
    }
    USHORT process = 0, native = 0;
    IsWow64Process2(GetCurrentProcess(), &process, &native);
    std::printf("test built for %s, native machine 0x%04x\n", ProcessArch(), native);

    if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) return Fail("CoInitializeEx", 0);

    IUnknown* object = nullptr;
    HRESULT hr = S_OK;
    if (std::wcscmp(argv[1], L"--com") == 0) {
        hr = CoCreateInstance(ayime::tsf::kClsid, nullptr, CLSCTX_INPROC_SERVER, IID_IUnknown,
                              reinterpret_cast<void**>(&object));
        if (FAILED(hr)) return Fail("CoCreateInstance", static_cast<unsigned long>(hr));
    } else {
        HMODULE module = LoadLibraryExW(argv[1], nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
        if (!module) return Fail("LoadLibraryExW", GetLastError());
        using GetClassObject = HRESULT(STDAPICALLTYPE*)(REFCLSID, REFIID, void**);
        auto get = reinterpret_cast<GetClassObject>(GetProcAddress(module, "DllGetClassObject"));
        if (!get) return Fail("GetProcAddress(DllGetClassObject)", GetLastError());
        IClassFactory* factory = nullptr;
        hr = get(ayime::tsf::kClsid, IID_IClassFactory, reinterpret_cast<void**>(&factory));
        if (FAILED(hr)) return Fail("DllGetClassObject", static_cast<unsigned long>(hr));
        hr = factory->CreateInstance(nullptr, IID_IUnknown, reinterpret_cast<void**>(&object));
        factory->Release();
        if (FAILED(hr)) return Fail("IClassFactory::CreateInstance", static_cast<unsigned long>(hr));
    }

    ITfTextInputProcessor* tip = nullptr;
    hr = object->QueryInterface(IID_ITfTextInputProcessor, reinterpret_cast<void**>(&tip));
    object->Release();
    if (FAILED(hr)) return Fail("QueryInterface(ITfTextInputProcessor)", static_cast<unsigned long>(hr));
    tip->Release();
    std::printf("OK: text service created\n");
    CoUninitialize();
    return 0;
}
