#include "Log.h"

#include <windows.h>
#include <dbghelp.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <filesystem>
#include <mutex>

#include "Settings.h"

namespace fs = std::filesystem;

namespace ayime::log {
namespace {

std::mutex g_mutex;
fs::path g_dir;
fs::path g_file;
// Pre-allocated static paths used inside OnCrash (lock-free, allocation-free).
wchar_t g_logPath[MAX_PATH * 4]{};
wchar_t g_dumpPath[MAX_PATH * 4]{};
int g_writeCount = 0;

std::string Narrow(const std::wstring& text) {
    if (text.empty()) return {};
    int size = WideCharToMultiByte(CP_UTF8, 0, text.data(), int(text.size()), nullptr, 0, nullptr, nullptr);
    if (size <= 0) return {};
    std::string out(size_t(size), '\0');
    WideCharToMultiByte(CP_UTF8, 0, text.data(), int(text.size()), out.data(), size, nullptr, nullptr);
    return out;
}

void AppendRaw(const wchar_t* path, const char* data, size_t len) {
    if (!path || !path[0] || !data || !len) return;
    HANDLE f = CreateFileW(path, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                           OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (f == INVALID_HANDLE_VALUE) return;
    DWORD written = 0;
    WriteFile(f, data, DWORD(len), &written, nullptr);
    CloseHandle(f);
}

void RotateIfNeeded() {
    if (g_file.empty()) return;
    std::error_code ec;
    if (fs::file_size(g_file, ec) > (1u << 20) && !ec) {
        fs::path backup = g_dir / L"AYIMEServer.log.1";
        MoveFileExW(g_file.c_str(), backup.c_str(), MOVEFILE_REPLACE_EXISTING);
    }
}

std::string Stamp() {
    SYSTEMTIME t;
    GetLocalTime(&t);
    char buf[64];
    std::snprintf(buf, sizeof(buf), "%04u-%02u-%02u %02u:%02u:%02u.%03u [%lu] ", t.wYear, t.wMonth, t.wDay,
                  t.wHour, t.wMinute, t.wSecond, t.wMilliseconds, GetCurrentThreadId());
    return buf;
}

void ModuleOfNoAlloc(const void* address, char* outName, size_t outCap, uintptr_t& offset) {
    HMODULE module = nullptr;
    offset = 0;
    outName[0] = '?';
    outName[1] = '\0';
    if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                            static_cast<LPCWSTR>(address), &module))
        return;
    wchar_t wide[MAX_PATH]{};
    DWORD len = GetModuleFileNameW(module, wide, MAX_PATH);
    if (!len || len >= MAX_PATH) return;
    offset = reinterpret_cast<uintptr_t>(address) - reinterpret_cast<uintptr_t>(module);
    const wchar_t* base = wcsrchr(wide, L'\\');
    base = base ? base + 1 : wide;
    int n = WideCharToMultiByte(CP_UTF8, 0, base, -1, outName, int(outCap), nullptr, nullptr);
    if (n <= 0) {
        outName[0] = '?';
        outName[1] = '\0';
    }
}

LONG WINAPI OnCrash(EXCEPTION_POINTERS* info) {
    // Lock-free and heap-allocation-free to avoid deadlocking on g_mutex or corrupted heap.
    const EXCEPTION_RECORD* rec = info ? info->ExceptionRecord : nullptr;
    char mod[MAX_PATH]{};
    uintptr_t offset = 0;
    if (rec) ModuleOfNoAlloc(rec->ExceptionAddress, mod, sizeof(mod), offset);
    SYSTEMTIME t{};
    GetLocalTime(&t);
    char line[512];
    const int n = std::snprintf(line, sizeof(line),
                                "%04u-%02u-%02u %02u:%02u:%02u.%03u [%lu] CRASH: exception 0x%08lx at %s+0x%llx\r\n",
                                t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond, t.wMilliseconds,
                                GetCurrentThreadId(), rec ? rec->ExceptionCode : 0ul, mod,
                                static_cast<unsigned long long>(offset));
    if (n > 0) AppendRaw(g_logPath, line, size_t(n));

    // Only capture stack & thread info (never indirect heap memory that could hold clipboard or sync keys).
    if (g_dumpPath[0]) {
        HANDLE f = CreateFileW(g_dumpPath, GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
        if (f != INVALID_HANDLE_VALUE) {
            MINIDUMP_EXCEPTION_INFORMATION mei{GetCurrentThreadId(), info, FALSE};
            MiniDumpWriteDump(GetCurrentProcess(), GetCurrentProcessId(), f,
                              MINIDUMP_TYPE(MiniDumpNormal | MiniDumpWithThreadInfo), info ? &mei : nullptr,
                              nullptr, nullptr);
            CloseHandle(f);
        }
    }
    return EXCEPTION_CONTINUE_SEARCH;
}

void OnTerminate() {
    static const char msg[] = "CRASH: std::terminate (unhandled C++ exception)\r\n";
    AppendRaw(g_logPath, msg, sizeof(msg) - 1);
    std::abort();
}

}  // namespace

void Init() {
    g_dir = Settings::Directory() / L"Logs";
    std::error_code ec;
    fs::create_directories(g_dir, ec);
    g_file = g_dir / L"AYIMEServer.log";
    wcsncpy_s(g_logPath, g_file.c_str(), _TRUNCATE);
    wcsncpy_s(g_dumpPath, (g_dir / L"AYIMEServer.dmp").c_str(), _TRUNCATE);
    RotateIfNeeded();
    SetUnhandledExceptionFilter(OnCrash);
    std::set_terminate(OnTerminate);
}

void Write(const std::string& line) {
    std::lock_guard lock(g_mutex);
    if (++g_writeCount >= 200) {
        g_writeCount = 0;
        RotateIfNeeded();
    }
    const std::string full = Stamp() + line + "\r\n";
    AppendRaw(g_logPath, full.data(), full.size());
}

void Write(const std::wstring& line) { Write(Narrow(line)); }

}  // namespace ayime::log
