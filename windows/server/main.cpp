// AYIMEServer.exe: runs librime for every application using the AY-IME text
// service, draws the candidate window and lives in the notification area.
#include <windows.h>
#include <objbase.h>
#include <shellapi.h>

#include <string>

#include "../common/Protocol.h"
#include "Server.h"

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR cmdLine, int) {
    const std::wstring args = cmdLine ? cmdLine : L"";
    // `/quit` and `/deploy` talk to a running instance (used by the installer).
    if (args.find(L"/quit") != std::wstring::npos || args.find(L"/deploy") != std::wstring::npos) {
        HWND running = FindWindowW(L"AYIME.Server", nullptr);
        if (running) {
            if (args.find(L"/quit") != std::wstring::npos) {
                DWORD pid = 0;
                GetWindowThreadProcessId(running, &pid);
                PostMessageW(running, WM_CLOSE, 0, 0);
                if (HANDLE p = OpenProcess(SYNCHRONIZE, FALSE, pid)) {
                    WaitForSingleObject(p, 5000);
                    CloseHandle(p);
                }
            } else {
                PostMessageW(running, WM_COMMAND, 2 /* kMenuDeploy */, 0);
            }
        }
        if (args.find(L"/quit") != std::wstring::npos) return 0;
        if (running) return 0;
    }

    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    HeapSetInformation(nullptr, HeapEnableTerminationOnCorruption, nullptr, 0);
    if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) return 1;
    int code = ayime::Server(instance).Run();
    CoUninitialize();
    return code;
}
