// Talks to a running AYIMEServer.exe the way the text service does and types
// "nihao" + space. CI uses it to check that an installed copy really produces
// Chinese text, not only that it builds.
//
//   AYIMEPipeTest.exe [timeout seconds]   exit code 0 when the commit is 你好
#include <windows.h>

#include <algorithm>
#include <cstdio>
#include <string>
#include <vector>

#include "../common/Pipe.h"
#include "../common/Protocol.h"

namespace {

using namespace ayime;

std::string Utf8(const std::wstring& text) {
    if (text.empty()) return {};
    int size = WideCharToMultiByte(CP_UTF8, 0, text.data(), int(text.size()), nullptr, 0, nullptr, nullptr);
    std::string out(size, '\0');
    WideCharToMultiByte(CP_UTF8, 0, text.data(), int(text.size()), out.data(), size, nullptr, nullptr);
    return out;
}

class Connection {
public:
    ~Connection() {
        if (pipe_ != INVALID_HANDLE_VALUE) CloseHandle(pipe_);
    }

    bool Open(DWORD timeoutMs) {
        const std::wstring name = PipeName();
        const ULONGLONG deadline = GetTickCount64() + timeoutMs;
        while (GetTickCount64() < deadline) {
            pipe_ = CreateFileW(name.c_str(), GENERIC_READ | GENERIC_WRITE, 0, nullptr, OPEN_EXISTING, 0, nullptr);
            if (pipe_ != INVALID_HANDLE_VALUE) {
                DWORD mode = PIPE_READMODE_MESSAGE;
                SetNamedPipeHandleState(pipe_, &mode, nullptr, nullptr);
                return true;
            }
            if (GetLastError() == ERROR_PIPE_BUSY) WaitNamedPipeW(name.c_str(), 1000);
            else Sleep(500);
        }
        std::printf("FAILED: pipe %s did not open (error %lu)\n", Utf8(name).c_str(), GetLastError());
        return false;
    }

    bool Send(proto::Command command, uint32_t arg0, uint32_t arg1, proto::Response& response) {
        proto::Request req;
        req.command = command;
        req.session = session_;
        req.arg0 = arg0;
        req.arg1 = arg1;
        std::vector<uint8_t> buffer(proto::kMaxMessage);
        DWORD read = 0;
        if (!TransactNamedPipe(pipe_, &req, sizeof(req), buffer.data(), DWORD(buffer.size()), &read, nullptr)) {
            std::printf("FAILED: pipe transaction (error %lu)\n", GetLastError());
            return false;
        }
        if (!proto::Decode(buffer.data(), read, response)) {
            std::printf("FAILED: malformed response (%lu bytes)\n", read);
            return false;
        }
        if (response.session) session_ = response.session;
        return true;
    }

private:
    HANDLE pipe_ = INVALID_HANDLE_VALUE;
    uint64_t session_ = 0;
};

}  // namespace

int wmain(int argc, wchar_t** argv) {
    SetConsoleOutputCP(CP_UTF8);
    setvbuf(stdout, nullptr, _IONBF, 0);
    const DWORD timeoutMs = (argc > 1 ? _wtoi(argv[1]) : 300) * 1000;
    const ULONGLONG deadline = GetTickCount64() + timeoutMs;

    // The pipe opens as soon as the server is up (before the schema is deployed).
    Connection pipe;
    if (!pipe.Open(std::min<DWORD>(timeoutMs, 60 * 1000))) return 1;
    proto::Response r;
    if (!pipe.Send(proto::Command::Hello, proto::kVersion, 0, r)) return 1;
    std::printf("connected, flags 0x%08x\n", r.flags);
    if (!pipe.Send(proto::Command::FocusIn, 0, 0, r)) return 1;

    // The first start deploys the schema; until then keys are not eaten.
    for (;;) {
        if (!pipe.Send(proto::Command::ProcessKey, 'n', 0, r)) return 1;
        if (r.eaten()) break;
        if (GetTickCount64() > deadline) {
            std::printf("FAILED: engine never became ready (flags 0x%08x)\n", r.flags);
            return 1;
        }
        std::printf("waiting for the engine (flags 0x%08x)\n", r.flags);
        Sleep(3000);
    }

    for (char c : std::string("ihao")) {
        if (!pipe.Send(proto::Command::ProcessKey, uint32_t(c), 0, r)) return 1;
    }
    std::printf("preedit: %s\n", Utf8(r.preedit).c_str());
    if (!pipe.Send(proto::Command::ProcessKey, proto::key::Space, 0, r)) return 1;
    std::printf("commit: %s\n", Utf8(r.commit).c_str());
    pipe.Send(proto::Command::EndSession, 0, 0, r);

    if (r.commit != L"你好") {
        std::printf("FAILED: expected 你好\n");
        return 1;
    }
    std::printf("OK: typed 你好\n");
    return 0;
}
