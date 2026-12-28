#include "Ai.h"

#include <windows.h>

#include <algorithm>
#include <chrono>
#include <fstream>
#include <regex>
#include <sstream>
#include <thread>

#include "ChatGpt.h"
#include "Crypto.h"
#include "Http.h"
#include "Settings.h"

namespace ayime {
namespace fs = std::filesystem;

namespace {
constexpr size_t kMaxServices = 64;
constexpr size_t kMaxText = 12000;   // UTF-8 bytes in one request
constexpr double kForgetDeletedMs = 365.0 * 24 * 3600 * 1000;

std::string Trim(const std::string& s) {
    const size_t a = s.find_first_not_of(" \t\r\n");
    if (a == std::string::npos) return {};
    return s.substr(a, s.find_last_not_of(" \t\r\n") - a + 1);
}

std::string Lower(std::string s) {
    std::transform(s.begin(), s.end(), s.begin(), [](unsigned char c) { return char(std::tolower(c)); });
    return s;
}

std::string ErrorJson(const std::string& code, const std::string& message = {}) {
    json::Value v = json::Obj();
    v.object["ok"] = json::Flag(false);
    v.object["error"] = json::Str(code);
    if (!message.empty()) v.object["message"] = json::Str(message);
    return json::Dump(v);
}

// The base URL people paste may already point at the chat endpoint.
std::string BaseUrl(std::string url) {
    url = Trim(url);
    while (!url.empty() && url.back() == '/') url.pop_back();
    for (const char* tail : {"/chat/completions", "/models"}) {
        const std::string t = tail;
        if (url.size() > t.size() && Lower(url.substr(url.size() - t.size())) == t) url.resize(url.size() - t.size());
    }
    while (!url.empty() && url.back() == '/') url.pop_back();
    return url;
}

std::string CleanKey(std::string key) {
    key = Trim(key);
    if (Lower(key.substr(0, 7)) == "bearer ") key = Trim(key.substr(7));
    return key;
}

std::string ModelId(const std::string& host, std::string model) {
    model = Trim(model);
    if (host == "generativelanguage.googleapis.com" && model.rfind("models/", 0) == 0) model.erase(0, 7);
    return model;
}

std::string NewId() { return crypto::Hex(crypto::Random(16)); }

json::Value ToJson(const AiService& s) {
    json::Value v = json::Obj();
    v.object["id"] = json::Str(s.id);
    v.object["modified"] = json::Num(s.modified);
    if (s.deleted) {
        v.object["deleted"] = json::Flag(true);
        return v;
    }
    v.object["provider"] = json::Str(s.provider);
    v.object["name"] = json::Str(s.name);
    v.object["url"] = json::Str(s.url);
    v.object["model"] = json::Str(s.model);
    v.object["key"] = json::Str(s.key);
    return v;
}

bool FromJson(const json::Value& v, AiService& s) {
    s.id = json::Text(v, "id");
    if (s.id.empty() || s.id.size() > 64) return false;
    s.modified = v.get("modified") ? v.get("modified")->asNumber(0) : 0;
    s.deleted = v.get("deleted") && v.get("deleted")->asBool(false);
    if (s.deleted) return true;
    s.provider = json::Text(v, "provider");
    s.name = json::Text(v, "name");
    s.url = BaseUrl(json::Text(v, "url"));
    s.model = json::Text(v, "model");
    s.key = CleanKey(json::Text(v, "key"));
    http::Url url;
    return http::Parse(s.url, url) && (url.secure || http::IsNearby(url.host)) && s.key.size() < 4096 &&
           s.name.size() < 512 && s.model.size() < 512;
}
}  // namespace

double NowMs() {
    using namespace std::chrono;
    return double(duration_cast<milliseconds>(system_clock::now().time_since_epoch()).count());
}

bool WriteSecret(const fs::path& file, const std::string& text) {
    crypto::Bytes sealed;
    if (!crypto::Protect(crypto::BytesOf(text), sealed)) return false;
    std::error_code ec;
    fs::create_directories(file.parent_path(), ec);
    fs::path temp = file;
    temp += L".tmp";
    {
        std::ofstream out(temp, std::ios::binary | std::ios::trunc);
        out.write(reinterpret_cast<const char*>(sealed.data()), std::streamsize(sealed.size()));
        out.flush();
        if (!out) return false;
    }
    return MoveFileExW(temp.c_str(), file.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != FALSE;
}

std::string ReadSecret(const fs::path& file) {
    std::ifstream in(file, std::ios::binary);
    if (!in) return {};
    const std::string sealed((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    crypto::Bytes plain;
    if (!crypto::Unprotect(crypto::BytesOf(sealed), plain)) return {};
    std::string text(plain.begin(), plain.end());
    if (!plain.empty()) SecureZeroMemory(plain.data(), plain.size());
    return text;
}

std::string HttpProblem(int status, const std::string& error) {
    if (!status) {
        if (error == "timeout") return "等待超时";
        if (error == "tls") return "无法建立安全连接";
        if (error == "url") return "地址不正确";
        if (error == "insecure") return "地址要以 https:// 开头";
        return "连接不上，请检查网络";
    }
    if (status == 401) return "密钥不正确";
    if (status == 402) return "账户余额不足";
    if (status == 403) return "没有使用权限";
    if (status == 404) return "地址或模型不存在";
    if (status == 413) return "内容太长";
    if (status == 429) return "请求太频繁，或额度已用完";
    if (status >= 500) return "服务暂时不可用";
    if (status >= 300 && status < 400) return "地址不正确";
    return "服务返回错误 " + std::to_string(status);
}

std::string ServiceMessage(const std::string& body) {
    json::Value v;
    if (!json::Parse(body, v)) return {};
    if (v.type == json::Value::Type::Array && !v.array.empty()) {   // Gemini wraps errors in an array
        json::Value first = v.array[0];
        v = std::move(first);
    }
    std::string text;
    if (const json::Value* e = v.get("error")) text = e->type == json::Value::Type::String ? e->string : json::Text(*e, "message");
    for (const char* key : {"message", "error_msg", "detail"})
        if (text.empty()) text = json::Text(v, key);
    text = Trim(text);
    size_t end = std::min<size_t>(text.size(), 300);
    while (end < text.size() && end > 0 && (static_cast<unsigned char>(text[end]) & 0xC0) == 0x80) --end;
    text.resize(end);
    return text;
}

std::string CleanAnswer(const std::string& answer, const std::string& source) {
    std::string text = Trim(answer);
    // Some reasoning models put their thoughts in front of the answer.
    if (text.rfind("<think>", 0) == 0) {
        const size_t end = text.find("</think>");
        text = end == std::string::npos ? std::string() : Trim(text.substr(end + 8));
    }
    // Quotation marks around everything, although the text had none.
    struct Pair { const char* open; const char* close; };
    for (const Pair p : {Pair{"\"", "\""}, Pair{"“", "”"}, Pair{"「", "」"}}) {
        const std::string open = p.open, close = p.close;
        if (text.size() > open.size() + close.size() && text.rfind(open, 0) == 0 &&
            text.compare(text.size() - close.size(), close.size(), close) == 0 &&
            text.find(open, open.size()) >= text.size() - close.size() && source.rfind("\"", 0) != 0 &&
            source.rfind("“", 0) != 0 && source.rfind("「", 0) != 0) {
            text = Trim(text.substr(open.size(), text.size() - open.size() - close.size()));
            break;
        }
    }
    return text;
}

Ai::Ai(fs::path catalog) : catalogFile_(std::move(catalog)), chatgpt_(std::make_unique<ChatGpt>()) {
    chatgpt_->onChange = [this] { Changed(); };
}

Ai::~Ai() = default;

void Ai::Changed() {
    if (onChange) onChange();
}

void Ai::Load() {
    std::ifstream in(catalogFile_, std::ios::binary);
    const std::string text((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    json::Parse(text, catalog_);
    chatgpt_->Load();

    json::Value saved;
    if (!json::Parse(ReadSecret(Settings::Directory() / L"ai.dat"), saved)) return;
    std::lock_guard lock(mutex_);
    services_.clear();
    if (const json::Value* list = saved.get("services")) {
        for (const auto& item : list->array) {
            AiService s;
            if (FromJson(item, s) && services_.size() < kMaxServices) services_.push_back(std::move(s));
        }
    }
    if (const json::Value* p = saved.get("prefs")) {
        prefs_.service = json::Text(*p, "service");
        if (const std::string target = json::Text(*p, "target"); !target.empty()) prefs_.target = target;
        prefs_.modified = p->get("modified") ? p->get("modified")->asNumber(0) : 0;
    }
}

json::Value Ai::Export() {
    std::lock_guard lock(mutex_);
    json::Value out = json::Obj();
    json::Value list = json::Arr();
    for (const auto& s : services_) list.array.push_back(ToJson(s));
    out.object["services"] = std::move(list);
    json::Value p = json::Obj();
    p.object["service"] = json::Str(prefs_.service);
    p.object["target"] = json::Str(prefs_.target);
    p.object["modified"] = json::Num(prefs_.modified);
    out.object["prefs"] = std::move(p);
    // Whether this PC can translate with a ChatGPT account on behalf of the other device.
    out.object["account"] = json::Flag(chatgpt_->SignedIn());
    return out;
}

void Ai::Save() {
    json::Value out = json::Obj();
    json::Value list = json::Arr();
    const double now = NowMs();
    std::erase_if(services_, [&](const AiService& s) { return s.deleted && now - s.modified > kForgetDeletedMs; });
    for (const auto& s : services_) list.array.push_back(ToJson(s));
    out.object["version"] = json::Num(1);
    out.object["services"] = std::move(list);
    json::Value p = json::Obj();
    p.object["service"] = json::Str(prefs_.service);
    p.object["target"] = json::Str(prefs_.target);
    p.object["modified"] = json::Num(prefs_.modified);
    out.object["prefs"] = std::move(p);
    WriteSecret(Settings::Directory() / L"ai.dat", json::Dump(out));
}

void Ai::Merge(const json::Value& remote) {
    bool changed = false;
    {
        std::lock_guard lock(mutex_);
        const double latest = NowMs() + 24 * 3600 * 1000;   // a clock far ahead must not win forever
        if (const json::Value* list = remote.get("services")) {
            for (const auto& item : list->array) {
                AiService s;
                if (!FromJson(item, s) || s.modified > latest) continue;
                auto it = std::find_if(services_.begin(), services_.end(), [&](const AiService& o) { return o.id == s.id; });
                if (it == services_.end()) {
                    if (services_.size() >= kMaxServices) continue;
                    services_.push_back(std::move(s));
                    changed = true;
                } else if (s.modified > it->modified) {
                    *it = std::move(s);
                    changed = true;
                }
            }
        }
        if (const json::Value* p = remote.get("prefs")) {
            const double modified = p->get("modified") ? p->get("modified")->asNumber(0) : 0;
            const std::string target = json::Text(*p, "target");
            if (modified > prefs_.modified && modified <= latest && !target.empty() && target.size() < 32) {
                prefs_.service = json::Text(*p, "service").substr(0, 64);
                prefs_.target = target;
                prefs_.modified = modified;
                changed = true;
            }
        }
        if (changed) Save();
    }
    if (changed) Changed();
}

AiService* Ai::Find(const std::string& id) {
    for (auto& s : services_)
        if (!s.deleted && s.id == id) return &s;
    return nullptr;
}

bool Ai::HasChatGpt() const { return chatgpt_->SignedIn() || (accountElsewhere && accountElsewhere()); }

std::string Ai::ActiveId() {
    if (prefs_.service == "chatgpt" && HasChatGpt()) return "chatgpt";
    if (Find(prefs_.service)) return prefs_.service;
    for (const auto& s : services_)
        if (!s.deleted) return s.id;
    return HasChatGpt() ? "chatgpt" : "";
}

bool Ai::Ready() {
    std::lock_guard lock(mutex_);
    return !ActiveId().empty();
}

std::string Ai::LanguageText(const std::string& id, const char* field) const {
    if (const json::Value* list = catalog_.get("languages"))
        for (const auto& l : list->array)
            if (json::Text(l, "id") == id) return json::Text(l, field);
    return id;
}

std::string Ai::Label() {
    std::lock_guard lock(mutex_);
    const std::string id = ActiveId();
    std::string name = "未设置";
    if (id == "chatgpt") name = "ChatGPT";
    else if (const AiService* s = Find(id)) name = s->name;
    return LanguageText(prefs_.target, "name") + " · " + name;
}

json::Value Ai::LightOptions(const std::string& host, const std::string& model) const {
    std::string id = Lower(model);
    if (const size_t slash = id.rfind('/'); slash != std::string::npos) id.erase(0, slash + 1);
    if (const json::Value* list = catalog_.get("light")) {
        for (const auto& rule : list->array) {
            if (json::Text(rule, "host") != host || !rule.get("body")) continue;
            const std::string pattern = json::Text(rule, "model");
            try {
                if (pattern.empty() || std::regex_search(id, std::regex(pattern))) return *rule.get("body");
            } catch (const std::regex_error&) {
            }
        }
    }
    return json::Obj();
}

AiResult Ai::Chat(const AiService& service, const std::string& system, const std::string& text) {
    AiResult result;
    http::Url url;
    if (!http::Parse(service.url, url)) {
        result.error = HttpProblem(0, "url");
        return result;
    }
    const std::string model = ModelId(url.host, service.model);
    if (model.empty()) {
        result.error = "还没有选择模型";
        return result;
    }

    json::Value messages = json::Arr();
    for (const auto& [role, content] : {std::pair{"system", &system}, std::pair{"user", &text}}) {
        json::Value m = json::Obj();
        m.object["role"] = json::Str(role);
        m.object["content"] = json::Str(*content);
        messages.array.push_back(std::move(m));
    }
    json::Value body = json::Obj();
    body.object["model"] = json::Str(model);
    body.object["messages"] = std::move(messages);
    body.object["stream"] = json::Flag(false);
    if (url.host == "api.anthropic.com") body.object["max_tokens"] = json::Num(4096);   // required there

    // Current models think before they answer unless told otherwise, which makes a short
    // translation slow and expensive. A model that refuses the switch is asked without it.
    const std::string identity = service.url + "\n" + model;
    json::Value light = json::Obj();
    {
        std::lock_guard lock(mutex_);
        if (!plain_.count(identity)) light = LightOptions(url.host, model);
    }
    for (const auto& [key, value] : light.object) body.object[key] = value;

    http::Request request;
    request.method = "POST";
    request.url = service.url + "/chat/completions";
    request.headers = {{"Content-Type", "application/json"}, {"Accept", "application/json"}};
    if (!service.key.empty()) request.headers.emplace_back("Authorization", "Bearer " + service.key);
    request.body = json::Dump(body);
    request.timeoutSeconds = 40;

    http::Response response;
    bool retried = false, withdrew = false;
    for (;;) {
        response = http::Send(request);
        if (!light.object.empty() && !withdrew && (response.status == 400 || response.status == 422)) {
            withdrew = true;
            for (const auto& [key, value] : light.object) body.object.erase(key);
            request.body = json::Dump(body);
            continue;
        }
        const bool busy = response.status == 429 || (response.status >= 500 && response.status <= 504);
        if (retried || !busy) break;
        retried = true;   // usually momentary
        const double wait = std::clamp(response.retryAfter > 0 ? response.retryAfter : 0.8, 0.3, 3.0);
        std::this_thread::sleep_for(std::chrono::milliseconds(int(wait * 1000)));
    }
    if (response.status < 200 || response.status >= 300) {
        result.error = HttpProblem(response.status, response.error);
        result.detail = ServiceMessage(response.body);
        return result;
    }
    if (withdrew) {
        std::lock_guard lock(mutex_);
        plain_.insert(identity);
    }

    json::Value answer;
    const json::Value* choices = json::Parse(response.body, answer) ? answer.get("choices") : nullptr;
    if (!choices || choices->array.empty()) {
        result.error = "看不懂服务的回答";
        result.detail = ServiceMessage(response.body);
        return result;
    }
    const json::Value& choice = choices->array[0];
    const std::string reason = json::Text(choice, "finish_reason");
    std::string content;
    if (const json::Value* message = choice.get("message")) {
        if (const json::Value* c = message->get("content")) {
            content = c->asString("");
            for (const auto& part : c->array) content += json::Text(part, "text");
        }
    }
    content = CleanAnswer(content, text);
    if (reason == "content_filter") result.error = "服务拒绝翻译这段内容";
    else if (reason == "length") result.error = "译文太长，没有写完";
    else if (content.empty()) result.error = "服务没有给出译文";
    if (!result.error.empty()) return result;
    result.ok = true;
    result.text = std::move(content);
    return result;
}

AiResult Ai::Translate(const std::string& text, const std::string& service, const std::string& target) {
    AiResult result;
    if (text.empty() || text.size() > kMaxText) {
        result.error = text.empty() ? "没有要翻译的内容" : "内容太长";
        return result;
    }
    AiService chosen;
    std::string id, language;
    {
        std::lock_guard lock(mutex_);
        id = service.empty() ? ActiveId() : service;
        if (const AiService* s = Find(id)) chosen = *s;
        language = LanguageText(target.empty() ? prefs_.target : target, "prompt");
    }
    std::string system = json::Text(catalog_, "prompt");
    if (system.empty()) system = "Translate the user's message into {language}. Reply with the translation alone.";
    for (size_t at = 0; (at = system.find("{language}", at)) != std::string::npos; at += language.size())
        system.replace(at, 10, language);

    if (id == "chatgpt") {
        if (chatgpt_->SignedIn() || !translateElsewhere) return chatgpt_->Ask(system, text);
        std::string wanted;
        {
            std::lock_guard lock(mutex_);
            wanted = target.empty() ? prefs_.target : target;
        }
        json::Value answer;
        const std::string elsewhere = translateElsewhere(text, wanted);
        if (elsewhere.empty() || !json::Parse(elsewhere, answer)) return chatgpt_->Ask(system, text);   // says what is missing
        result.text = json::Text(answer, "text");
        result.ok = !result.text.empty();
        if (!result.ok) result.error = json::Text(answer, "message").empty() ? "登录了 ChatGPT 的电脑没有给出译文" : json::Text(answer, "message");
        return result;
    }
    if (chosen.id.empty()) {
        result.error = "还没有添加 AI 服务";
        return result;
    }
    return Chat(chosen, system, text);
}

// ---------------------------------------------------------------- settings app

std::string Ai::State() {
    json::Value out = json::Obj();
    json::Value account = chatgpt_->State();
    std::lock_guard lock(mutex_);
    json::Value list = json::Arr();
    for (const auto& s : services_) {
        if (s.deleted) continue;
        json::Value v = ToJson(s);
        v.object.erase("key");   // the page never needs it back
        v.object["hasKey"] = json::Flag(!s.key.empty());
        list.array.push_back(std::move(v));
    }
    out.object["ok"] = json::Flag(true);
    out.object["services"] = std::move(list);
    out.object["service"] = json::Str(ActiveId());
    out.object["target"] = json::Str(prefs_.target);
    out.object["chatgpt"] = std::move(account);
    return json::Dump(out);
}

std::string Ai::SaveService(const json::Value& s) {
    {
        std::lock_guard lock(mutex_);
        AiService* old = Find(json::Text(s, "id"));
        AiService next = old ? *old : AiService();
        if (!old) next.id = NewId();
        next.provider = json::Text(s, "provider");
        next.name = Trim(json::Text(s, "name"));
        next.url = BaseUrl(json::Text(s, "url"));
        next.model = Trim(json::Text(s, "model"));
        http::Url url, before;
        if (!http::Parse(next.url, url)) return ErrorJson("url", HttpProblem(0, "url"));
        // Left out: unchanged. But a key only goes to the host it was saved for.
        if (s.get("key")) next.key = CleanKey(json::Text(s, "key"));
        else if (old && http::Parse(old->url, before) && before.host != url.host) next.key.clear();
        if (!url.secure && !http::IsNearby(url.host)) return ErrorJson("url", HttpProblem(0, "insecure"));
        if (next.name.empty()) next.name = url.host;
        if (next.name.size() >= 512 || next.model.size() >= 512 || next.key.size() >= 4096) return ErrorJson("size");
        next.modified = std::max(NowMs(), next.modified + 1);
        if (old) {
            *old = next;
        } else {
            if (services_.size() >= kMaxServices) return ErrorJson("size", "服务太多了，请先删除不用的");
            services_.push_back(next);
            if (prefs_.service.empty() || !(Find(prefs_.service) || (prefs_.service == "chatgpt" && chatgpt_->SignedIn()))) {
                prefs_.service = next.id;
                prefs_.modified = std::max(NowMs(), prefs_.modified + 1);
            }
        }
        Save();
    }
    Changed();
    return State();
}

std::string Ai::Models(const json::Value& s) {
    std::string base = BaseUrl(json::Text(s, "url")), key = CleanKey(json::Text(s, "key"));
    if (!s.get("key")) {   // an existing service whose key the page does not have
        std::lock_guard lock(mutex_);
        if (const AiService* old = Find(json::Text(s, "id"))) {
            http::Url a, b;
            // The saved key only goes to the host it was saved for.
            if (http::Parse(old->url, a) && http::Parse(base, b) && a.host == b.host) key = old->key;
        }
    }
    http::Url url;
    if (!http::Parse(base, url)) return ErrorJson("url", HttpProblem(0, "url"));
    http::Request request;
    request.url = base + "/models";
    request.headers = {{"Accept", "application/json"}};
    if (url.host == "api.anthropic.com") {
        request.url += "?limit=1000";
        request.headers.emplace_back("anthropic-version", "2023-06-01");
        if (!key.empty()) request.headers.emplace_back("x-api-key", key);
    } else if (!key.empty()) {
        request.headers.emplace_back("Authorization", "Bearer " + key);
    }
    request.timeoutSeconds = 20;
    const http::Response response = http::Send(request);
    if (response.status < 200 || response.status >= 300) {
        json::Value v = json::Obj();
        v.object["ok"] = json::Flag(false);
        v.object["error"] = json::Str("http");
        v.object["status"] = json::Num(response.status);
        v.object["message"] = json::Str(HttpProblem(response.status, response.error));
        v.object["detail"] = json::Str(ServiceMessage(response.body));
        return json::Dump(v);
    }
    json::Value answer;
    if (!json::Parse(response.body, answer)) return ErrorJson("format", "这个服务没有提供模型列表");
    const json::Value* list = answer.type == json::Value::Type::Array ? &answer : answer.get("data");
    if (!list || list->type != json::Value::Type::Array) list = answer.get("models");
    std::vector<std::string> ids;
    size_t bytes = 0;
    if (list) {
        for (const auto& item : list->array) {
            std::string id = item.type == json::Value::Type::String ? item.string : json::Text(item, "id");
            if (id.empty()) id = json::Text(item, "name");
            if (id.rfind("models/", 0) == 0) id.erase(0, 7);
            if (id.empty() || id.size() > 200) continue;
            // Things that cannot translate text.
            const std::string low = Lower(id);
            bool other = false;
            for (const char* word : {"embed", "rerank", "whisper", "tts", "dall-e", "image", "moderation", "transcribe",
                                     "realtime", "audio", "video", "sora", "veo", "imagen", "speech", "-asr", "bge-"})
                other = other || low.find(word) != std::string::npos;
            if (other) continue;
            bytes += id.size() + 4;
            if (bytes > 48 * 1024) break;   // one control message
            ids.push_back(std::move(id));
        }
    }
    std::sort(ids.begin(), ids.end(), [](const std::string& a, const std::string& b) { return Lower(a) < Lower(b); });
    ids.erase(std::unique(ids.begin(), ids.end()), ids.end());
    json::Value out = json::Obj();
    json::Value models = json::Arr();
    for (auto& id : ids) models.array.push_back(json::Str(std::move(id)));
    out.object["ok"] = json::Flag(true);
    out.object["models"] = std::move(models);
    return json::Dump(out);
}

std::string Ai::HandleControl(const std::string& cmd, const json::Value& request) {
    static const json::Value empty = json::Obj();
    const json::Value& service = request.get("service") ? *request.get("service") : empty;
    const std::string id = json::Text(request, "id");
    if (cmd == "ai.get") return State();
    if (cmd == "ai.save") return SaveService(service);
    if (cmd == "ai.models") return Models(service);
    if (cmd == "ai.remove") {
        {
            std::lock_guard lock(mutex_);
            if (AiService* s = Find(id)) {
                const double when = std::max(NowMs(), s->modified + 1);
                *s = AiService();
                s->id = id;
                s->deleted = true;
                s->modified = when;
                Save();
            }
        }
        Changed();
        return State();
    }
    if (cmd == "ai.use" || cmd == "ai.target") {
        {
            std::lock_guard lock(mutex_);
            if (cmd == "ai.use") {
                if (id != "chatgpt" && !Find(id)) return ErrorJson("missing");
                prefs_.service = id;
            } else {
                if (id.empty() || id.size() >= 32) return ErrorJson("bad-request");
                prefs_.target = id;
            }
            prefs_.modified = std::max(NowMs(), prefs_.modified + 1);
            Save();
        }
        Changed();
        return State();
    }
    if (cmd == "ai.test") {
        const double started = NowMs();
        const AiResult r = Translate("你好，很高兴认识你！", id);
        json::Value v = json::Obj();
        v.object["ok"] = json::Flag(r.ok);
        v.object["text"] = json::Str(r.text);
        v.object["message"] = json::Str(r.error);
        v.object["detail"] = json::Str(r.detail);
        v.object["ms"] = json::Num(NowMs() - started);
        return json::Dump(v);
    }
    if (cmd == "ai.signin") {
        std::string error;
        const std::string url = chatgpt_->Begin(error);
        if (url.empty()) return ErrorJson("signin", error);
        json::Value v = json::Obj();
        v.object["ok"] = json::Flag(true);
        v.object["open"] = json::Str(url);
        return json::Dump(v);
    }
    if (cmd == "ai.signinCancel") {
        chatgpt_->Cancel();
        return State();
    }
    if (cmd == "ai.signout") {
        chatgpt_->SignOut();
        return State();
    }
    if (cmd == "ai.accountModels") return chatgpt_->Models();
    if (cmd == "ai.accountModel") {
        chatgpt_->SetModel(json::Text(request, "id"));
        return State();
    }
    return ErrorJson("unknown");
}

}  // namespace ayime
