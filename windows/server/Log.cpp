#include "Log.h"

#include <windows.h>
#include <dbghelp.h>

#include <cstdio>
#include <cstdlib>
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

std::string Narrow(const std::wstring& text) {
    if (text.empty()) return {};
    int size = WideCharToMultiByte(CP_UTF8, 0, text.data(), int(text.size()), nullptr, 0, nullptr, nullptr);
    std::string out(size, '\0');
    WideCharToMultiByte(CP_UTF8, 0, text.data(), int(text.size()), out.data(), size, nullptr, nullptr);
    return out;
}

void Append(const std::string& text) {
    if (g_file.empty()) return;
    HANDLE f = CreateFileW(g_file.c_str(), FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                           OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (f == INVALID_HANDLE_VALUE) return;
    DWORD written = 0;
    WriteFile(f, text.data(), DWORD(text.size()), &written, nullptr);
    CloseHandle(f);
}

std::string Stamp() {
    SYSTEMTIME t;
    GetLocalTime(&t);
    char buf[64];
    std::snprintf(buf, sizeof(buf), "%04u-%02u-%02u %02u:%02u:%02u.%03u [%lu] ", t.wYear, t.wMonth, t.wDay,
                  t.wHour, t.wMinute, t.wSecond, t.wMilliseconds, GetCurrentThreadId());
    return buf;
}

std::wstring ModuleOf(const void* address, uintptr_t& offset) {
    HMODULE module = nullptr;
    offset = 0;
    if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                            static_cast<LPCWSTR>(address), &module))
        return L"?";
    wchar_t name[MAX_PATH]{};
    GetModuleFileNameW(module, name, MAX_PATH);
    offset = reinterpret_cast<uintptr_t>(address) - reinterpret_cast<uintptr_t>(module);
    return fs::path(name).filename().wstring();
}

LONG WINAPI OnCrash(EXCEPTION_POINTERS* info) {
    const EXCEPTION_RECORD* rec = info->ExceptionRecord;
    uintptr_t offset = 0;
    const std::wstring module = ModuleOf(rec->ExceptionAddress, offset);
    char line[512];
    std::snprintf(line, sizeof(line), "CRASH: exception 0x%08lx at %s+0x%llx", rec->ExceptionCode,
                  Narrow(module).c_str(), static_cast<unsigned long long>(offset));
    Write(std::string(line));

    // A small dump is enough to see the stack; it stays on this computer.
    const fs::path dump = g_dir / L"AYIMEServer.dmp";
    HANDLE f = CreateFileW(dump.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (f != INVALID_HANDLE_VALUE) {
        MINIDUMP_EXCEPTION_INFORMATION mei{GetCurrentThreadId(), info, FALSE};
        MiniDumpWriteDump(GetCurrentProcess(), GetCurrentProcessId(), f,
                          MINIDUMP_TYPE(MiniDumpWithIndirectlyReferencedMemory | MiniDumpWithThreadInfo), &mei,
                          nullptr, nullptr);
        CloseHandle(f);
    }
    return EXCEPTION_CONTINUE_SEARCH;
}

void OnTerminate() {
    Write(std::string("CRASH: std::terminate (unhandled C++ exception)"));
    std::abort();
}

}  // namespace

void Init() {
    g_dir = Settings::Directory() / L"Logs";
    std::error_code ec;
    fs::create_directories(g_dir, ec);
    g_file = g_dir / L"AYIMEServer.log";
    // Keep the log small: start over once it passes 1 MB.
    if (fs::file_size(g_file, ec) > (1u << 20)) fs::remove(g_file, ec);
    SetUnhandledExceptionFilter(OnCrash);
    std::set_terminate(OnTerminate);
}

void Write(const std::string& line) {
    std::lock_guard lock(g_mutex);
    Append(Stamp() + line + "\r\n");
}

void Write(const std::wstring& line) { Write(Narrow(line)); }

}  // namespace ayime::log
