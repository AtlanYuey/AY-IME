#include "Builder.h"

#include <rime_api.h>

#include <cwchar>
#include <set>

#include "../../shared/words/words.h"
#include "../common/Utf.h"
#include "Log.h"

namespace ayime::builder {
namespace fs = std::filesystem;

namespace {
constexpr wchar_t kFlag[] = L"/build";
constexpr int kExitOk = 0, kExitPartial = 2, kExitFailed = 3;
constexpr DWORD kMaxBuildMs = 15 * 60 * 1000;
}  // namespace

bool Usable(const fs::path& staging) {
    std::error_code ec;
    return fs::exists(staging / L"wanxiang.schema.yaml", ec) && fs::exists(staging / L"wanxiang.table.bin", ec);
}

void Prepare(const fs::path& from, const fs::path& to, bool newWords) {
    std::error_code ec;
    fs::create_directories(to, ec);
    std::set<std::wstring> keep;
    for (const auto& entry : fs::directory_iterator(from, ec)) {
        if (!entry.is_regular_file(ec)) continue;   // 万象 keeps two databases of its own there
        const fs::path name = entry.path().filename();
        if (name.wstring().starts_with(L"ay_hotwords")) continue;   // not used since 0.1.71
        // librime still has the old table open while it writes the new one.
        if (newWords && (name == L"ay_hot.table.bin" || name == L"ay_topics.table.bin")) continue;
        keep.insert(name.wstring());
        const fs::path target = to / name;
        std::error_code e1, e2, e3, e4;
        if (fs::file_size(target, e1) == entry.file_size(e2) && !e1 && !e2 &&
            fs::last_write_time(target, e3) == entry.last_write_time(e4) && !e3 && !e4)
            continue;
        std::error_code copyError;
        fs::copy_file(entry.path(), target, fs::copy_options::overwrite_existing, copyError);
        if (copyError) fs::remove(target, copyError);   // gets compiled instead
    }
    for (const auto& entry : fs::directory_iterator(to, ec)) {
        std::error_code e;
        if (entry.is_regular_file(e) && !keep.contains(entry.path().filename().wstring())) fs::remove(entry.path(), e);
    }
}

void Clear(const fs::path& staging) {
    std::error_code ec;
    for (const auto& entry : fs::directory_iterator(staging, ec)) {
        std::error_code e;
        if (entry.is_regular_file(e)) fs::remove(entry.path(), e);
    }
}

Result Run(const Paths& paths, HANDLE cancel) {
    std::error_code ec;
    fs::create_directories(paths.staging, ec);
    wchar_t exe[MAX_PATH * 2]{};
    GetModuleFileNameW(nullptr, exe, DWORD(std::size(exe)));
    std::wstring cmd = L"\"" + std::wstring(exe) + L"\" " + kFlag;
    for (const fs::path* p : {&paths.shared, &paths.user, &paths.staging, &paths.logs})
        cmd += L" \"" + p->wstring() + L"\"";

    // Ends together with the server.
    HANDLE job = CreateJobObjectW(nullptr, nullptr);
    if (job) {
        JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
        limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, sizeof(limits));
    }
    STARTUPINFOW si{sizeof(si)};
    PROCESS_INFORMATION pi{};
    if (!CreateProcessW(exe, cmd.data(), nullptr, nullptr, FALSE,
                        CREATE_SUSPENDED | CREATE_NO_WINDOW | BELOW_NORMAL_PRIORITY_CLASS, nullptr, nullptr, &si, &pi)) {
        log::Write("build: the helper did not start (" + std::to_string(GetLastError()) + ")");
        if (job) CloseHandle(job);
        return Result::Failed;
    }
    if (job) AssignProcessToJobObject(job, pi.hProcess);
    ResumeThread(pi.hThread);
    CloseHandle(pi.hThread);

    HANDLE waits[] = {pi.hProcess, cancel};
    const DWORD waited = WaitForMultipleObjects(2, waits, FALSE, kMaxBuildMs);
    Result result = waited == WAIT_OBJECT_0 + 1 ? Result::Cancelled : Result::Failed;
    if (waited == WAIT_OBJECT_0) {
        DWORD code = 0;
        GetExitCodeProcess(pi.hProcess, &code);
        if (code == DWORD(kExitOk)) result = Result::Ok;
        else if (code == DWORD(kExitPartial)) result = Result::Partial;
        else log::Write("build: the helper ended with code " + std::to_string(code));
    } else {
        TerminateProcess(pi.hProcess, 1);
        WaitForSingleObject(pi.hProcess, 5000);
    }
    CloseHandle(pi.hProcess);
    if (job) CloseHandle(job);
    if ((result == Result::Ok || result == Result::Partial) && !Usable(paths.staging)) result = Result::Failed;
    return result;
}

bool IsHelper(int argc, wchar_t** argv) { return argc == 6 && std::wcscmp(argv[1], kFlag) == 0; }

int HelperMain(wchar_t** argv) {
    RimeApi* api = rime_get_api();
    int code = kExitFailed;
    if (api) {
        const std::string shared = WideToUtf8(argv[2]), user = WideToUtf8(argv[3]), staging = WideToUtf8(argv[4]),
                          logs = WideToUtf8(argv[5]);
        const std::string prebuilt = WideToUtf8((fs::path(argv[2]) / L"build").wstring());
        RIME_STRUCT(RimeTraits, traits);
        traits.shared_data_dir = shared.c_str();
        traits.user_data_dir = user.c_str();
        traits.log_dir = logs.c_str();
        traits.staging_dir = staging.c_str();
        traits.prebuilt_data_dir = prebuilt.c_str();
        traits.distribution_name = "AY-IME";
        traits.distribution_code_name = "ayime";
        traits.distribution_version = "0.1.0";
        traits.app_name = "rime.ayime.build";
        traits.min_log_level = 2;
        api->setup(&traits);
        ay_words_apply(shared.c_str(), user.c_str());   // what 万象 has changed since the installer was made
        api->deployer_initialize(&traits);
        // Schemas and dictionaries only: nothing here opens the user's own word databases,
        // which belong to the running engine.
        code = api->run_task("workspace_update") ? kExitOk : kExitPartial;
    }
    // Everything is written; skip the teardown of librime and its plugins.
    TerminateProcess(GetCurrentProcess(), UINT(code));
    return code;
}

}  // namespace ayime::builder
