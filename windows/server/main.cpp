// AYIMEServer.exe: runs librime for every application using the AY-IME text
// service, draws the candidate window and lives in the notification area.
#include <windows.h>
#include <objbase.h>
#include <shellapi.h>

#include <cstdlib>
#include <string>

#include "../common/Protocol.h"
#include "Builder.h"
#include "Firewall.h"
#include "Log.h"
#include "Server.h"

// Every key waits for this program. Windows takes it for something in the background, since it has no
// window in front: behind a game that needs all processors, and slowed down on battery.
static void AnswerAtOnce() {
    SetPriorityClass(GetCurrentProcess(), ABOVE_NORMAL_PRIORITY_CLASS);
    PROCESS_POWER_THROTTLING_STATE speed{};
    speed.Version = PROCESS_POWER_THROTTLING_CURRENT_VERSION;
    speed.ControlMask = PROCESS_POWER_THROTTLING_EXECUTION_SPEED;   // StateMask 0: never
    SetProcessInformation(GetCurrentProcess(), ProcessPowerThrottling, &speed, sizeof(speed));
}

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR cmdLine, int) {
    SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_APPLICATION_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
    SetDllDirectoryW(L"");

    // A copy of this program compiles the dictionaries (Builder.h).
    if (ayime::builder::IsHelper(__argc, __wargv)) return ayime::builder::HelperMain(__wargv);

    const std::wstring args = cmdLine ? cmdLine : L"";
    auto has = [&](const wchar_t* flag) { return args.find(flag) != std::wstring::npos; };
    if (has(L"/firewall")) {   // started with administrator rights by the settings app
        if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) return 1;
        const bool ok = ayime::firewall::Allow(ayime::firewall::ProgramPath());
        CoUninitialize();
        return ok ? 0 : 1;
    }
    // Commands for a running instance (installer, settings app). Menu ids match Server.cpp.
    if (has(L"/quit") || has(L"/deploy") || has(L"/hotwords")) {
        HWND running = FindWindowW(L"AYIME.Server", nullptr);
        if (has(L"/quit")) {
            if (running) {
                DWORD pid = 0;
                GetWindowThreadProcessId(running, &pid);
                PostMessageW(running, WM_CLOSE, 0, 0);
                if (HANDLE p = OpenProcess(SYNCHRONIZE, FALSE, pid)) {
                    WaitForSingleObject(p, 15000);
                    CloseHandle(p);
                }
            }
            return 0;
        }
        if (running) {
            PostMessageW(running, WM_COMMAND, has(L"/deploy") ? 2 /* kMenuDeploy */ : 3 /* kMenuHotwords */, 0);
            return 0;
        }
        // Not running: start normally (it deploys and checks hot words on its own).
    }

    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    HeapSetInformation(nullptr, HeapEnableTerminationOnCorruption, nullptr, 0);
    if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) return 1;
    ayime::log::Init();
    ayime::log::Write(L"start: " + args);
    AnswerAtOnce();
    int code = ayime::Server(instance).Run();
    ayime::log::Write("exit: " + std::to_string(code));
    CoUninitialize();
    return code;
}
