#include "ChatGpt.h"

#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>

#include <algorithm>
#include <map>

#include "Crypto.h"
#include "Http.h"
#include "Log.h"
#include "Settings.h"

namespace ayime {

// A test build points these at a stand-in server.
#ifndef AYIME_OPENAI_AUTH
#define AYIME_OPENAI_AUTH "https://auth.openai.com"
#define AYIME_OPENAI_API "https://api.openai.com/v1"
#endif

namespace {
constexpr char kAuthorize[] = AYIME_OPENAI_AUTH "/api/accounts/authorize";
constexpr char kToken[] = AYIME_OPENAI_AUTH "/api/accounts/oauth/token";
constexpr char kRevoke[] = AYIME_OPENAI_AUTH "/api/accounts/oauth/revoke";
constexpr char kKeys[] = AYIME_OPENAI_AUTH "/.well-known/jwks.json";
constexpr char kIssuer[] = AYIME_OPENAI_AUTH;
constexpr char kApi[] = AYIME_OPENAI_API;
constexpr char kScope[] = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct";
constexpr char kNeededScope[] = "chatgpt.tokens.use.direct";
constexpr char kFirstClient[] = "dynamic_agent_client";
constexpr char kAppName[] = "AY-IME";
constexpr ULONGLONG kWaitMs = 5 * 60 * 1000;

std::string RandomText(size_t bytes) { return crypto::Base64(crypto::Random(bytes), true); }

std::string NewUrn() {
    crypto::Bytes b = crypto::Random(16);
    if (b.size() != 16) return {};
    b[6] = uint8_t((b[6] & 0x0F) | 0x40);
    b[8] = uint8_t((b[8] & 0x3F) | 0x80);
    std::string h = crypto::Hex(b);
    for (size_t at : {20, 16, 12, 8}) h.insert(at, "-");
    return "urn:uuid:" + h;
}

std::string Form(const std::vector<std::pair<std::string, std::string>>& fields) {
    std::string out;
    for (const auto& [name, value] : fields)
        if (!value.empty()) out += (out.empty() ? "" : "&") + name + "=" + http::Escape(value);
    return out;
}

http::Response PostForm(const char* url, const std::vector<std::pair<std::string, std::string>>& fields) {
    http::Request r;
    r.method = "POST";
    r.url = url;
    r.headers = {{"Content-Type", "application/x-www-form-urlencoded"}, {"Accept", "application/json"}};
    r.body = Form(fields);
    return http::Send(r);
}

// The error code of an answer: {"error":"invalid_grant"} or {"error":{"code":…}}.
std::string ErrorCode(const std::string& body) {
    json::Value v;
    if (!json::Parse(body, v)) return {};
    const json::Value* e = v.get("error");
    if (!e) return json::Text(v, "code");
    if (e->type == json::Value::Type::String) return e->string;
    const std::string code = json::Text(*e, "code");
    return code.empty() ? json::Text(*e, "type") : code;
}

std::string Problem(const http::Response& r) {
    const std::string code = ErrorCode(r.body);
    if (code == "subscription_sharing_usage_limit_exceeded") return "ChatGPT 套餐的用量已用完";
    if (code == "subscription_sharing_user_not_eligible") return "这个 ChatGPT 账号不能在其他应用里使用";
    if (code == "subscription_sharing_usage_unavailable") return "暂时查不到 ChatGPT 的用量，请稍后再试";
    if (r.status == 401) return "ChatGPT 登录已失效，请重新登录";
    return HttpProblem(r.status, r.error);
}

bool SignInAgain(const std::string& code) {
    static const char* codes[] = {"invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
                                  "refresh_token_invalidated", "refresh_token_reused"};
    return std::any_of(std::begin(codes), std::end(codes), [&](const char* c) { return code == c; });
}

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
}  // namespace

ChatGpt::~ChatGpt() { Stop(); }

void ChatGpt::Load() {
    json::Value v;
    if (!json::Parse(ReadSecret(Settings::Directory() / L"chatgpt.dat"), v)) return;
    std::lock_guard lock(mutex_);
    account_.hostId = json::Text(v, "hostId");
    account_.clientId = json::Text(v, "clientId");
    account_.refresh = json::Text(v, "refresh");
    account_.access = json::Text(v, "access");
    account_.idToken = json::Text(v, "idToken");
    account_.expires = v.get("expires") ? v.get("expires")->asNumber(0) : 0;
    account_.email = json::Text(v, "email");
    account_.model = json::Text(v, "model");
}

void ChatGpt::Save() {
    json::Value v = json::Obj();
    v.object["hostId"] = json::Str(account_.hostId);
    v.object["clientId"] = json::Str(account_.clientId);
    v.object["refresh"] = json::Str(account_.refresh);
    v.object["access"] = json::Str(account_.access);
    v.object["idToken"] = json::Str(account_.idToken);
    v.object["expires"] = json::Num(account_.expires);
    v.object["email"] = json::Str(account_.email);
    v.object["model"] = json::Str(account_.model);
    WriteSecret(Settings::Directory() / L"chatgpt.dat", json::Dump(v));
}

bool ChatGpt::SignedIn() {
    std::lock_guard lock(mutex_);
    return !account_.refresh.empty();
}

json::Value ChatGpt::State() {
    std::lock_guard lock(mutex_);
    json::Value v = json::Obj();
    v.object["state"] = json::Str(waiting_ ? "waiting" : account_.refresh.empty() ? "out" : "in");
    v.object["email"] = json::Str(account_.email);
    v.object["model"] = json::Str(account_.model);
    v.object["error"] = json::Str(error_);
    return v;
}

// ---------------------------------------------------------------- signing in

void ChatGpt::Stop() {
    std::lock_guard lock(attemptMutex_);
    cancel_ = true;
    if (thread_.joinable()) thread_.join();
    cancel_ = false;
}

void ChatGpt::Cancel() {
    Stop();
    std::lock_guard lock(mutex_);
    error_.clear();
}

std::string ChatGpt::Begin(std::string& error) {
    Stop();
    WSADATA wsa;
    WSAStartup(MAKEWORD(2, 2), &wsa);   // the process keeps winsock; the sync service uses it too
    SOCKET listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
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
        error = "无法在本机接收登录结果";
        return {};
    }

    Attempt a;
    a.listener = listener;
    a.redirect = "http://127.0.0.1:" + std::to_string(ntohs(address.sin_port)) + "/auth/callback";
    a.state = RandomText(24);
    a.nonce = RandomText(24);
    a.verifier = RandomText(48);
    std::string hostId, hint;
    {
        std::lock_guard lock(mutex_);
        if (account_.hostId.empty()) {
            account_.hostId = NewUrn();
            Save();   // before the first sign-in: OpenAI recognises this installation by it
        }
        hostId = account_.hostId;
        a.clientId = account_.clientId;
        hint = account_.idToken;
        error_.clear();
    }
    const bool first = a.clientId.empty() || hint.empty();
    if (first) a.clientId = kFirstClient;
    const std::string url = std::string(kAuthorize) + "?" +
                            Form({{"client_id", a.clientId},
                                  {"agent_name_hint", first ? kAppName : ""},
                                  {"ext_agent_host_id", hostId},
                                  {"id_token_hint", first ? "" : hint},
                                  {"response_type", "code"},
                                  {"redirect_uri", a.redirect},
                                  {"scope", kScope},
                                  {"resource", kApi},
                                  {"state", a.state},
                                  {"nonce", a.nonce},
                                  {"code_challenge_method", "S256"},
                                  {"code_challenge", crypto::Base64(crypto::Sha256(a.verifier), true)}});
    std::lock_guard lock(attemptMutex_);
    waiting_ = true;
    thread_ = std::thread([this, a] { Wait(a); });
    return url;
}

void ChatGpt::Wait(Attempt attempt) {
    const SOCKET listener = SOCKET(attempt.listener);
    const ULONGLONG deadline = GetTickCount64() + kWaitMs;
    std::string problem = "等待登录超时";
    bool finished = false;
    while (!finished && !cancel_ && GetTickCount64() < deadline) {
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
            std::map<std::string, std::string> query;
            const std::string text = line.substr(prefix.size(), line.find(' ', prefix.size()) - prefix.size());
            for (size_t at = 0; at <= text.size();) {
                const size_t end = std::min(text.find('&', at), text.size());
                const std::string pair = text.substr(at, end - at);
                const size_t eq = pair.find('=');
                if (eq != std::string::npos) query[http::Unescape(pair.substr(0, eq))] = http::Unescape(pair.substr(eq + 1));
                at = end + 1;
            }
            if (!crypto::Equal(crypto::BytesOf(query["state"]), crypto::BytesOf(attempt.state))) {
                SendAll(s, Page("400 Bad Request", "登录信息不匹配", "请回到月影输入法重新登录。"));
            } else {
                finished = true;
                if (!query["error"].empty()) {
                    problem = query["error"] == "access_denied" ? "你没有同意登录" : "登录没有完成（" + query["error"].substr(0, 60) + "）";
                } else {
                    const std::string issued = query["client_id"].empty() ? attempt.clientId : query["client_id"];
                    problem = query["code"].empty() || issued == kFirstClient ? "登录没有完成"
                                                                              : Exchange(attempt, query["code"], issued);
                }
                SendAll(s, problem.empty() ? Page("200 OK", "已登录 ChatGPT", "可以关闭这个页面，回到月影输入法了。")
                                           : Page("200 OK", "登录没有完成", problem.find('<') == std::string::npos ? problem : ""));
            }
        }
        shutdown(s, SD_SEND);
        while (recv(s, buffer, sizeof(buffer), 0) > 0) {
        }
        closesocket(s);
    }
    closesocket(listener);
    {
        std::lock_guard lock(mutex_);
        error_ = cancel_ ? std::string() : problem;
        waiting_ = false;
    }
    log::Write(problem.empty() ? "chatgpt: signed in" : "chatgpt: sign-in ended without an account");
    if (onChange) onChange();
}

bool ChatGpt::CheckIdToken(const std::string& token, const std::string& clientId, const std::string& nonce,
                           std::string& email) {
    const size_t a = token.find('.'), b = a == std::string::npos ? a : token.find('.', a + 1);
    if (b == std::string::npos) return false;
    crypto::Bytes header, claims, signature;
    json::Value h, c;
    if (!crypto::FromBase64(token.substr(0, a), header) || !crypto::FromBase64(token.substr(a + 1, b - a - 1), claims) ||
        !crypto::FromBase64(token.substr(b + 1), signature) || !json::Parse(std::string(header.begin(), header.end()), h) ||
        !json::Parse(std::string(claims.begin(), claims.end()), c) || json::Text(h, "alg") != "RS256")
        return false;

    if (json::Text(c, "iss") != kIssuer || json::Text(c, "nonce") != nonce) return false;
    const json::Value* aud = c.get("aud");
    if (!aud) return false;
    bool mine = aud->asString("") == clientId;
    for (const auto& one : aud->array) mine = mine || one.asString("") == clientId;
    if (!mine || !c.get("exp") || c.get("exp")->asNumber(0) * 1000 < NowMs() - 5 * 60 * 1000) return false;

    http::Request r;
    r.url = kKeys;
    r.headers = {{"Accept", "application/json"}};
    const http::Response keys = http::Send(r);
    json::Value set;
    if (keys.status != 200 || !json::Parse(keys.body, set) || !set.get("keys")) return false;
    const std::string kid = json::Text(h, "kid");
    for (const auto& key : set.get("keys")->array) {
        if (json::Text(key, "kty") != "RSA" || (!kid.empty() && json::Text(key, "kid") != kid)) continue;
        crypto::Bytes n, e;
        if (crypto::FromBase64(json::Text(key, "n"), n) && crypto::FromBase64(json::Text(key, "e"), e) &&
            crypto::VerifyRs256(n, e, std::string_view(token).substr(0, b), signature)) {
            email = json::Text(c, "email");
            return true;
        }
    }
    return false;
}

std::string ChatGpt::Exchange(const Attempt& attempt, const std::string& code, const std::string& clientId) {
    const http::Response r = PostForm(kToken, {{"grant_type", "authorization_code"},
                                               {"client_id", clientId},
                                               {"code", code},
                                               {"code_verifier", attempt.verifier},
                                               {"redirect_uri", attempt.redirect},
                                               {"resource", kApi}});
    json::Value v;
    if (r.status != 200 || !json::Parse(r.body, v)) return r.status ? "OpenAI 没有接受这次登录" : HttpProblem(0, r.error);
    Account next;
    next.clientId = clientId;
    next.access = json::Text(v, "access_token");
    next.refresh = json::Text(v, "refresh_token");
    next.idToken = json::Text(v, "id_token");
    next.expires = NowMs() + (v.get("expires_in") ? v.get("expires_in")->asNumber(3600) : 3600) * 1000;
    if (next.access.empty() || next.refresh.empty()) return "OpenAI 没有给出登录凭据";
    if (!CheckIdToken(next.idToken, clientId, attempt.nonce, next.email)) return "登录信息没有通过校验";
    const std::string scope = " " + json::Text(v, "scope") + " ";
    if (scope.find(std::string(" ") + kNeededScope + " ") == std::string::npos) return "没有允许使用 ChatGPT 套餐";
    std::lock_guard lock(mutex_);
    next.hostId = account_.hostId;
    next.model = account_.model;
    account_ = std::move(next);
    Save();
    return {};
}

void ChatGpt::SignOut() {
    Stop();
    std::string token, client;
    {
        std::lock_guard refreshing(refreshMutex_);
        std::lock_guard lock(mutex_);
        token = account_.refresh;
        client = account_.clientId;
        Account kept;
        kept.hostId = account_.hostId;
        account_ = kept;
        error_.clear();
        Save();
    }
    if (!token.empty()) PostForm(kRevoke, {{"token", token}, {"token_type_hint", "refresh_token"}, {"client_id", client}});
    if (onChange) onChange();
}

std::string ChatGpt::AccessToken(bool force, std::string& error) {
    std::lock_guard refreshing(refreshMutex_);
    std::string refresh, client;
    {
        std::lock_guard lock(mutex_);
        if (account_.refresh.empty()) {
            error = "还没有登录 ChatGPT";
            return {};
        }
        if (!force && !account_.access.empty() && account_.expires - NowMs() > 2 * 60 * 1000) return account_.access;
        refresh = account_.refresh;
        client = account_.clientId;
    }
    const http::Response r =
        PostForm(kToken, {{"grant_type", "refresh_token"}, {"client_id", client}, {"refresh_token", refresh}, {"resource", kApi}});
    json::Value v;
    if (r.status == 200 && json::Parse(r.body, v) && !json::Text(v, "access_token").empty()) {
        std::lock_guard lock(mutex_);
        account_.access = json::Text(v, "access_token");
        if (const std::string next = json::Text(v, "refresh_token"); !next.empty()) account_.refresh = next;
        account_.expires = NowMs() + (v.get("expires_in") ? v.get("expires_in")->asNumber(3600) : 3600) * 1000;
        Save();
        return account_.access;
    }
    if (SignInAgain(ErrorCode(r.body))) {
        {
            std::lock_guard lock(mutex_);
            account_.refresh.clear();
            account_.access.clear();
            error_ = "ChatGPT 登录已失效，请重新登录";
            error = error_;
            Save();
        }
        if (onChange) onChange();
        return {};
    }
    error = Problem(r);
    return {};
}

// ---------------------------------------------------------------- models and translation

void ChatGpt::SetModel(const std::string& id) {
    if (id.empty() || id.size() > 200) return;
    std::lock_guard lock(mutex_);
    account_.model = id;
    Save();
}

std::string ChatGpt::Models() {
    std::string error;
    const std::string token = AccessToken(false, error);
    json::Value out = json::Obj();
    json::Value list = json::Arr();
    if (!token.empty()) {
        http::Request r;
        r.url = std::string(kApi) + "/models";
        r.headers = {{"Accept", "application/json"}, {"Authorization", "Bearer " + token}};
        const http::Response answer = http::Send(r);
        json::Value v;
        if (answer.status == 200 && json::Parse(answer.body, v) && v.get("models")) {
            for (const auto& m : v.get("models")->array) {
                if (json::Text(m, "visibility") != "list" || json::Text(m, "slug").empty()) continue;
                json::Value one = json::Obj();
                one.object["id"] = json::Str(json::Text(m, "slug"));
                const std::string name = json::Text(m, "display_name");
                one.object["name"] = json::Str(name.empty() ? json::Text(m, "slug") : name);
                list.array.push_back(std::move(one));
            }
        }
        if (list.array.empty()) error = answer.status == 200 ? "OpenAI 没有给出可用的模型" : Problem(answer);
    }
    out.object["ok"] = json::Flag(!list.array.empty());
    out.object["message"] = json::Str(error);
    if (!list.array.empty()) {
        std::lock_guard lock(mutex_);
        const auto has = [&](const std::string& id) {
            return std::any_of(list.array.begin(), list.array.end(), [&](const json::Value& m) { return json::Text(m, "id") == id; });
        };
        if (!has(account_.model)) {
            // A short translation does not need the largest model: a small one answers faster.
            const auto lighter = std::find_if(list.array.begin(), list.array.end(), [](const json::Value& m) {
                const std::string id = json::Text(m, "id");
                return id.find("mini") != std::string::npos || id.find("nano") != std::string::npos;
            });
            account_.model = json::Text(lighter != list.array.end() ? *lighter : list.array.front(), "id");
            Save();
        }
        out.object["model"] = json::Str(account_.model);
    }
    out.object["models"] = std::move(list);
    return json::Dump(out);
}

AiResult ChatGpt::Ask(const std::string& instructions, const std::string& text) {
    AiResult result;
    std::string model;
    {
        std::lock_guard lock(mutex_);
        model = account_.model;
    }
    if (model.empty()) {
        Models();   // picks one
        std::lock_guard lock(mutex_);
        model = account_.model;
    }

    json::Value part = json::Obj();
    part.object["type"] = json::Str("input_text");
    part.object["text"] = json::Str(text);
    json::Value message = json::Obj();
    message.object["role"] = json::Str("user");
    message.object["content"] = json::Arr();
    message.object["content"].array.push_back(std::move(part));
    json::Value body = json::Obj();
    body.object["model"] = json::Str(model);
    body.object["instructions"] = json::Str(instructions);
    body.object["input"] = json::Arr();
    body.object["input"].array.push_back(std::move(message));
    body.object["store"] = json::Flag(false);
    body.object["stream"] = json::Flag(true);

    for (int attempt = 0; attempt < 2; ++attempt) {
        const std::string token = AccessToken(attempt > 0, result.error);
        if (token.empty()) return result;
        if (model.empty()) {
            result.error = "还没有选择模型";
            return result;
        }
        std::string pending, answer, failure;
        bool completed = false;
        http::Request r;
        r.method = "POST";
        r.url = std::string(kApi) + "/responses";
        r.headers = {{"Content-Type", "application/json"}, {"Accept", "text/event-stream"}, {"Authorization", "Bearer " + token}};
        r.body = json::Dump(body);
        r.timeoutSeconds = 40;
        r.onData = [&](const char* data, size_t size) {
            pending.append(data, size);
            if (pending.size() + answer.size() > 1024 * 1024) return false;
            for (size_t end; (end = pending.find('\n')) != std::string::npos;) {
                std::string line = pending.substr(0, end);
                pending.erase(0, end + 1);
                if (line.rfind("data:", 0) != 0) continue;
                json::Value event;
                if (!json::Parse(line.substr(5), event)) continue;   // "[DONE]"
                const std::string type = json::Text(event, "type");
                if (type == "response.output_text.delta") {
                    answer += json::Text(event, "delta");
                } else if (type == "response.completed") {
                    completed = true;
                } else if (type == "response.failed" || type == "response.incomplete" || type == "error") {
                    const json::Value* response = event.get("response");
                    failure = ServiceMessage(json::Dump(response ? *response : event));
                    if (failure.empty()) failure = type;
                }
            }
            return true;
        };
        const http::Response response = http::Send(r);
        if (response.status == 401 && attempt == 0) continue;   // the token was withdrawn early
        if (response.status != 200) {
            result.error = Problem(response);
            result.detail = ServiceMessage(response.body);
            return result;
        }
        answer = CleanAnswer(answer, text);
        if (!completed || answer.empty()) {
            result.error = failure.empty() ? "ChatGPT 没有给出完整的译文" : "ChatGPT 没有完成翻译";
            result.detail = failure;
            return result;
        }
        result.error.clear();
        result.ok = true;
        result.text = std::move(answer);
        return result;
    }
    return result;
}

}  // namespace ayime
