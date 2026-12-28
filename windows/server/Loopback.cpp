#include "Loopback.h"

#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>

#include <algorithm>

#include "Crypto.h"
#include "Http.h"

namespace ayime::loopback {

namespace {
constexpr ULONGLONG kWaitMs = 5 * 60 * 1000;

bool SendAll(SOCKET s, const std::string& data) {
    size_t sent = 0;
    while (sent < data.size()) {
        const int n = send(s, data.data() + sent, int(data.size() - sent), 0);
        if (n <= 0) return false;
        sent += size_t(n);
    }
    return true;
}

std::string Page(const char* status, const std::string& title, const std::string& text) {
    std::string html =
        "<!doctype html><html lang=\"zh-CN\"><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width\">"
        "<title>月影输入法</title><style>:root{color-scheme:light dark}body{margin:0;min-height:100vh;display:grid;"
        "place-items:center;font-family:'Microsoft YaHei UI',system-ui,sans-serif;background:Canvas;color:CanvasText}"
        "main{text-align:center;padding:32px}h1{font-size:22px;margin:0 0 8px}p{margin:0;opacity:.65}</style><main><h1>" +
        title + "</h1><p>" + text + "</p></main></html>";
    return std::string("HTTP/1.1 ") + status + "\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: " +
           std::to_string(html.size()) + "\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n" + html;
}

Query Fields(const std::string& text) {
    Query query;
    for (size_t at = 0; at <= text.size();) {
        const size_t end = std::min(text.find('&', at), text.size());
        const std::string pair = text.substr(at, end - at);
        const size_t eq = pair.find('=');
        if (eq != std::string::npos) query[http::Unescape(pair.substr(0, eq))] = http::Unescape(pair.substr(eq + 1));
        at = end + 1;
    }
    return query;
}
}  // namespace

std::string RandomText(size_t bytes) { return crypto::Base64(crypto::Random(bytes), true); }

uintptr_t Open(std::string& redirect) {
    WSADATA wsa;
    WSAStartup(MAKEWORD(2, 2), &wsa);   // the process keeps winsock; the sync service uses it too
    const SOCKET listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    int size = sizeof(address);
    BOOL exclusive = TRUE;
    if (listener == INVALID_SOCKET ||
        setsockopt(listener, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, reinterpret_cast<const char*>(&exclusive), sizeof(exclusive)) ||
        bind(listener, reinterpret_cast<sockaddr*>(&address), sizeof(address)) || listen(listener, 4) ||
        getsockname(listener, reinterpret_cast<sockaddr*>(&address), &size)) {
        if (listener != INVALID_SOCKET) closesocket(listener);
        return kNone;
    }
    redirect = "http://127.0.0.1:" + std::to_string(ntohs(address.sin_port)) + "/auth/callback";
    return uintptr_t(listener);
}

std::string Await(uintptr_t opened, const std::string& state, const std::atomic<bool>& cancel, const std::string& done,
                  const std::function<std::string(const Query&)>& finish) {
    const SOCKET listener = SOCKET(opened);
    const ULONGLONG deadline = GetTickCount64() + kWaitMs;
    std::string problem = "等待登录超时";
    bool finished = false;
    while (!finished && !cancel && GetTickCount64() < deadline) {
        fd_set ready;
        FD_ZERO(&ready);
        FD_SET(listener, &ready);
        timeval quarter{0, 250 * 1000};
        if (select(0, &ready, nullptr, nullptr, &quarter) != 1) continue;
        const SOCKET s = accept(listener, nullptr, nullptr);
        if (s == INVALID_SOCKET) continue;
        const DWORD patience = 5000;
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&patience), sizeof(patience));
        setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, reinterpret_cast<const char*>(&patience), sizeof(patience));
        std::string request;
        char buffer[4096];
        while (request.size() < 32 * 1024 && request.find("\r\n\r\n") == std::string::npos) {
            const int n = recv(s, buffer, sizeof(buffer), 0);
            if (n <= 0) break;
            request.append(buffer, size_t(n));
        }
        const std::string line = request.substr(0, request.find("\r\n"));
        const std::string prefix = "GET /auth/callback?";
        if (line.rfind(prefix, 0) != 0) {
            SendAll(s, Page("404 Not Found", "没有这个页面", "请回到月影输入法重新登录。"));
        } else {
            Query query = Fields(line.substr(prefix.size(), line.find(' ', prefix.size()) - prefix.size()));
            if (!crypto::Equal(crypto::BytesOf(query["state"]), crypto::BytesOf(state))) {
                SendAll(s, Page("400 Bad Request", "登录信息不匹配", "请回到月影输入法重新登录。"));
            } else {
                finished = true;
                if (!query["error"].empty())
                    problem = query["error"] == "access_denied" ? "你没有同意登录" : "登录没有完成（" + query["error"].substr(0, 60) + "）";
                else problem = query["code"].empty() ? "登录没有完成" : finish(query);
                SendAll(s, problem.empty() ? Page("200 OK", done, "可以关闭这个页面，回到月影输入法了。")
                                           : Page("200 OK", "登录没有完成", problem.find('<') == std::string::npos ? problem : ""));
            }
        }
        shutdown(s, SD_SEND);
        while (recv(s, buffer, sizeof(buffer), 0) > 0) {
        }
        closesocket(s);
    }
    closesocket(listener);
    return cancel ? std::string() : problem;
}

}  // namespace ayime::loopback
