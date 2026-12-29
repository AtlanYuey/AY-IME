// Connection from one text-service instance to AYIMEServer.exe.
//
// Every call has a short timeout: if the server hangs or is gone, keys simply
// pass through to the application, which keeps typing English instead of freezing.
#pragma once

#include <windows.h>

#include <string>

#include "../common/Protocol.h"

namespace ayime::tsf {

class PipeClient {
public:
    PipeClient() = default;
    PipeClient(const PipeClient&) = delete;
    PipeClient& operator=(const PipeClient&) = delete;
    ~PipeClient() { Close(); }

    // Sends `req` and waits for the response. Returns false when the server
    // is unavailable (`resp` is then empty: nothing eaten, not composing).
    bool Call(proto::Command command, proto::Response& resp, uint32_t arg0 = 0, uint32_t arg1 = 0,
              const RECT* rect = nullptr, const std::wstring& text = {});
    bool Connected() const { return pipe_ != INVALID_HANDLE_VALUE; }
    uint64_t Generation() const { return generation_; }
    void Close();

private:
    bool Connect();
    void LaunchServer();

    HANDLE pipe_ = INVALID_HANDLE_VALUE;
    HANDLE event_ = nullptr;
    std::wstring name_;
    ULONGLONG lastFailure_ = 0;
    bool firstCall_ = false;   // nothing answered on this connection yet
    bool timedOut_ = false;    // the last call got no answer in time
    uint64_t generation_ = 0;
    uint8_t buffer_[proto::kMaxMessage];
};

}  // namespace ayime::tsf
