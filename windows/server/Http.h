// HTTPS requests for the AI services and the ChatGPT sign-in, on top of WinHTTP.
//
// Redirects are never followed (a key must not travel to another host), and plain
// http is only allowed to this computer and the home network (Ollama, LM Studio…).
#pragma once

#include <functional>
#include <string>
#include <utility>
#include <vector>

namespace ayime::http {

struct Request {
    std::string method = "GET";
    std::string url;   // UTF-8
    std::vector<std::pair<std::string, std::string>> headers;
    std::string body;
    int timeoutSeconds = 30;   // for each wait on the network
    // Called with the pieces of a successful body as they arrive, instead of collecting
    // them in Response::body. Returning false ends the transfer.
    std::function<bool(const char* data, size_t size)> onData;
};

struct Response {
    int status = 0;      // 0: no answer, see `error`
    std::string body;
    std::string error;   // "url", "insecure", "offline", "timeout", "tls", "size"
    double retryAfter = 0;
};

Response Send(const Request& request);   // blocks
void End();   // the program is closing: ends what is under way and starts nothing new

// Parts of an http(s) URL; false when it is not one, or carries a user name or fragment.
struct Url {
    bool secure = true;
    std::string host;    // lower case
    unsigned short port = 443;
    std::string path;    // with the query, starts with "/"
};
bool Parse(const std::string& url, Url& out);
bool IsNearby(const std::string& host);   // this computer or a private address

std::string Escape(const std::string& text);     // application/x-www-form-urlencoded value
std::string Unescape(const std::string& text);

}  // namespace ayime::http
