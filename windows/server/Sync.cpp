// winsock2.h must come before windows.h (pulled in by Sync.h).
#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>

#include "Sync.h"

#include <algorithm>
#include <iterator>
#include <cstring>
#include <string_view>
#include <fstream>
#include <sstream>

#include "../common/Utf.h"
#include "Hotwords.h"
#include "Json.h"
#include "Settings.h"

namespace ayime {
namespace fs = std::filesystem;
using crypto::Bytes;

namespace {

constexpr uint16_t kDefaultPort = 47321;
constexpr size_t kMaxHandshakeFrame = 4 * 1024;
constexpr size_t kMaxFrame = 64u * 1024 * 1024;
constexpr size_t kMaxClipBytes = 1024 * 1024;
constexpr size_t kMaxDictFiles = 16;
constexpr uintmax_t kMaxDictFileBytes = 40u * 1024 * 1024;
constexpr uintmax_t kMaxDictTotalBytes = 44u * 1024 * 1024;  // keeps base64 JSON strictly < kMaxFrame
constexpr size_t kMaxAddresses = 8;
// A phone tries every address of this PC at once; several of them can lead here.
constexpr int kMaxConnections = 24;
constexpr int kMaxUnauthPerPeer = 12;
constexpr int kMaxFailuresPerMinute = 20;
constexpr size_t kMaxTrackedPeers = 256;
constexpr auto kPairingLifetime = std::chrono::minutes(5);
constexpr char kPairSalt[] = "AY-IME pair v1";
constexpr char kMemberSalt[] = "AY-IME member v1";
constexpr char kSessionInfo[] = "AY-IME session v1";
constexpr auto kDeviceWait = std::chrono::seconds(30);      // the longest a device may wait for news
constexpr auto kPeerWait = std::chrono::seconds(8);         // another computer may only be reachable from here
constexpr double kWordsEvery = 30 * 60, kWordsRetry = 5 * 60;

double Now() {
    using namespace std::chrono;
    return double(duration_cast<seconds>(system_clock::now().time_since_epoch()).count());
}

double NowMs() {
    using namespace std::chrono;
    return double(duration_cast<milliseconds>(system_clock::now().time_since_epoch()).count());
}

std::string Num(double v) {
    char buf[32];
    snprintf(buf, sizeof buf, "%.0f", v);
    return buf;
}

std::string Error(const char* code) { return std::string("{\"ok\":false,\"error\":\"") + code + "\"}"; }

bool IsWindowsReservedName(const std::string& raw) {
    std::string stem = raw;
    const size_t dot = stem.find('.');
    if (dot != std::string::npos) stem.resize(dot);
    std::string upper;
    upper.reserve(stem.size());
    for (char c : stem) upper += (c >= 'a' && c <= 'z') ? char(c - 'a' + 'A') : c;
    if (upper == "CON" || upper == "PRN" || upper == "AUX" || upper == "NUL") return true;
    if (upper.size() == 4 && (upper.rfind("COM", 0) == 0 || upper.rfind("LPT", 0) == 0) &&
        upper[3] >= '1' && upper[3] <= '9')
        return true;
    return false;
}

bool ValidId(const std::string& s) {
    if (s.empty() || s.size() > 64 || IsWindowsReservedName(s)) return false;
    return std::all_of(s.begin(), s.end(), [](char c) {
        return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_';
    });
}

bool ValidDictFileName(const std::string& s) {
    static const std::string suffix = ".userdb.txt";
    if (s.size() <= suffix.size() || s.size() > 128) return false;
    if (s.compare(s.size() - suffix.size(), suffix.size(), suffix) != 0) return false;
    if (s[0] == '.' || s.find("..") != std::string::npos || IsWindowsReservedName(s)) return false;
    return std::all_of(s.begin(), s.end(), [](char c) {
        return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' ||
               c == '.';
    });
}

// Personal words in a snapshot: "code \tword\tc=<commits> d=… t=…"; removed ones have c <= 0.
double CountWords(const char* data, size_t size) {
    double words = 0;
    for (size_t at = 0; at < size;) {
        const char* end = static_cast<const char*>(std::memchr(data + at, '\n', size - at));
        const std::string_view line(data + at, end ? size_t(end - data) - at : size - at);
        at += line.size() + 1;
        const size_t commits = line.empty() || line[0] == '#' ? std::string_view::npos : line.find("\tc=");
        if (commits != std::string_view::npos && commits + 3 < line.size() && line[commits + 3] >= '1' && line[commits + 3] <= '9')
            ++words;
    }
    return words;
}

// Device names come from the other side: keep them short and printable.
std::string CleanName(const std::string& name) {
    std::wstring w = Utf8ToWide(name);
    std::wstring out;
    for (wchar_t c : w) {
        if (c < 0x20 || c == 0x7f || (c >= 0x200b && c <= 0x200f) || (c >= 0x202a && c <= 0x202e)) continue;
        out += c;
        if (out.size() >= 40) break;
    }
    if (!out.empty() && out.back() >= 0xd800 && out.back() < 0xdc00) out.pop_back();
    if (out.empty()) out = L"iPhone";
    return WideToUtf8(out);
}

std::wstring TruncateUtf8Bytes(const std::wstring& input, size_t maxBytes) {
    std::string utf8 = WideToUtf8(input);
    if (utf8.size() <= maxBytes) return input;
    size_t n = maxBytes;
    while (n > 0 && (static_cast<unsigned char>(utf8[n]) & 0xC0) == 0x80) --n;
    utf8.resize(n);
    return Utf8ToWide(utf8);
}

std::string PercentEncode(const std::string& s) {
    static const char hex[] = "0123456789ABCDEF";
    std::string out;
    for (unsigned char c : s) {
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' ||
            c == '.' || c == '~') {
            out += char(c);
        } else {
            out += '%';
            out += hex[c >> 4];
            out += hex[c & 15];
        }
    }
    return out;
}

bool IsLanV4(const uint8_t* a) {
    return a[0] == 10 || a[0] == 127 || (a[0] == 172 && (a[1] & 0xf0) == 16) || (a[0] == 192 && a[1] == 168) ||
           (a[0] == 169 && a[1] == 254) || (a[0] == 100 && (a[1] & 0xc0) == 64);
}

// Only devices on the local network may talk to us.
bool IsLanPeer(const sockaddr_storage& addr) {
    if (addr.ss_family == AF_INET) {
        auto in = reinterpret_cast<const sockaddr_in*>(&addr);
        return IsLanV4(reinterpret_cast<const uint8_t*>(&in->sin_addr));
    }
    if (addr.ss_family == AF_INET6) {
        auto in = reinterpret_cast<const sockaddr_in6*>(&addr);
        const uint8_t* a = in->sin6_addr.s6_addr;
        static const uint8_t mapped[12] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff};
        if (std::memcmp(a, mapped, 12) == 0) return IsLanV4(a + 12);
        static const uint8_t loopback[16] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1};
        if (std::memcmp(a, loopback, 16) == 0) return true;
        if (a[0] == 0xfe && (a[1] & 0xc0) == 0x80) return true;   // fe80::/10 link-local
        if ((a[0] & 0xfe) == 0xfc) return true;                    // fc00::/7 unique local
    }
    return false;
}

std::string AddressText(const sockaddr_storage& addr) {
    char text[INET6_ADDRSTRLEN] = {};
    if (addr.ss_family == AF_INET)
        inet_ntop(AF_INET, &reinterpret_cast<const sockaddr_in*>(&addr)->sin_addr, text, sizeof text);
    else if (addr.ss_family == AF_INET6)
        inet_ntop(AF_INET6, &reinterpret_cast<const sockaddr_in6*>(&addr)->sin6_addr, text, sizeof text);
    return text;
}

// IPv4 addresses of this PC on every network it is connected to: the phone tries them all.
// Real Wi-Fi and Ethernet adapters come before the ones of VPNs and virtual machines.
std::vector<std::string> LanAddresses() {
    ULONG size = 16 * 1024;
    std::vector<uint8_t> buffer;
    ULONG rc = ERROR_BUFFER_OVERFLOW;
    const ULONG flags = GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER |
                        GAA_FLAG_INCLUDE_GATEWAYS;
    for (int i = 0; i < 3 && rc == ERROR_BUFFER_OVERFLOW; ++i) {
        buffer.resize(size);
        rc = GetAdaptersAddresses(AF_INET, flags, nullptr, reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data()), &size);
    }
    std::vector<std::pair<int, std::string>> found;
    if (rc != NO_ERROR) return {};
    for (auto a = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data()); a; a = a->Next) {
        if (a->OperStatus != IfOperStatusUp || a->IfType == IF_TYPE_SOFTWARE_LOOPBACK) continue;
        MIB_IF_ROW2 row{};
        row.InterfaceLuid = a->Luid;
        const bool real = GetIfEntry2(&row) == NO_ERROR && row.InterfaceAndOperStatusFlags.HardwareInterface;
        const int rank = (real ? 0 : 2) + (a->FirstGatewayAddress ? 0 : 1);
        for (auto u = a->FirstUnicastAddress; u; u = u->Next) {
            auto in = reinterpret_cast<const sockaddr_in*>(u->Address.lpSockaddr);
            if (!in || in->sin_family != AF_INET) continue;
            const auto* b = reinterpret_cast<const uint8_t*>(&in->sin_addr);
            if (!IsLanV4(b) || b[0] == 127 || (b[0] == 169 && b[1] == 254)) continue;
            char text[INET_ADDRSTRLEN] = {};
            inet_ntop(AF_INET, &in->sin_addr, text, sizeof text);
            found.emplace_back(rank, text);
        }
    }
    std::stable_sort(found.begin(), found.end(), [](const auto& a, const auto& b) { return a.first < b.first; });
    if (found.size() > kMaxAddresses) found.resize(kMaxAddresses);
    std::vector<std::string> addresses;
    for (auto& [rank, text] : found) addresses.push_back(std::move(text));
    return addresses;
}

std::string AddressList() {
    std::string out;
    for (const auto& a : LanAddresses()) out += (out.empty() ? "" : ",") + json::Quote(a);
    return "[" + out + "]";
}

std::string ClipJson(const group::Clip& c) {
    return "{\"id\":" + json::Quote(c.id) + ",\"text\":" + json::Quote(c.text) + ",\"time\":" + Num(c.time) +
           ",\"from\":" + json::Quote(c.from) + "}";
}

// Connects to another computer of the local network.
SOCKET Connect(const std::string& address, uint16_t port, int milliseconds) {
    sockaddr_in to{};
    to.sin_family = AF_INET;
    to.sin_port = htons(port);
    if (!port || inet_pton(AF_INET, address.c_str(), &to.sin_addr) != 1 ||
        !IsLanV4(reinterpret_cast<const uint8_t*>(&to.sin_addr)))
        return INVALID_SOCKET;
    SOCKET s = WSASocketW(AF_INET, SOCK_STREAM, IPPROTO_TCP, nullptr, 0, WSA_FLAG_OVERLAPPED | WSA_FLAG_NO_HANDLE_INHERIT);
    if (s == INVALID_SOCKET) return s;
    u_long nonBlocking = 1;
    ioctlsocket(s, FIONBIO, &nonBlocking);
    connect(s, reinterpret_cast<const sockaddr*>(&to), sizeof to);
    fd_set writable, failed;
    FD_ZERO(&writable);
    FD_ZERO(&failed);
    FD_SET(s, &writable);
    FD_SET(s, &failed);
    timeval timeout{milliseconds / 1000, (milliseconds % 1000) * 1000};
    if (select(0, nullptr, &writable, &failed, &timeout) != 1 || !FD_ISSET(s, &writable)) {
        closesocket(s);
        return INVALID_SOCKET;
    }
    nonBlocking = 0;
    ioctlsocket(s, FIONBIO, &nonBlocking);
    return s;
}

std::string HostName() {
    wchar_t name[256];
    DWORD size = DWORD(std::size(name));
    if (!GetComputerNameExW(ComputerNameDnsHostname, name, &size) || !size) return "PC";
    return WideToUtf8(std::wstring(name, size));
}

// ---------------------------------------------------------------- framing

bool SendAll(SOCKET s, const uint8_t* data, size_t size) {
    while (size) {
        const int chunk = int(std::min<size_t>(size, 1 << 20));
        const int n = send(s, reinterpret_cast<const char*>(data), chunk, 0);
        if (n <= 0) return false;
        data += n;
        size -= size_t(n);
    }
    return true;
}

enum class ReadStatus { Ok, ClosedEmpty, Error };

ReadStatus RecvAllDeadline(SOCKET s, uint8_t* data, size_t size, std::chrono::milliseconds budget,
                           bool allowEmptyEof = false) {
    const auto deadline = std::chrono::steady_clock::now() + budget;
    size_t received = 0;
    while (received < size) {
        if (std::chrono::steady_clock::now() > deadline) return ReadStatus::Error;
        const int chunk = int(std::min<size_t>(size - received, 1 << 20));
        const int n = recv(s, reinterpret_cast<char*>(data + received), chunk, 0);
        if (n == 0) return (allowEmptyEof && received == 0) ? ReadStatus::ClosedEmpty : ReadStatus::Error;
        if (n < 0) return ReadStatus::Error;
        received += size_t(n);
    }
    return ReadStatus::Ok;
}

bool WriteFrame(SOCKET s, const uint8_t* data, size_t size) {
    if (size == 0 || size > kMaxFrame + crypto::kTagSize) return false;
    const uint8_t header[4] = {uint8_t(size >> 24), uint8_t(size >> 16), uint8_t(size >> 8), uint8_t(size)};
    if (size <= 64 * 1024) {
        std::vector<uint8_t> combined;
        combined.reserve(4 + size);
        combined.insert(combined.end(), header, header + 4);
        combined.insert(combined.end(), data, data + size);
        return SendAll(s, combined.data(), combined.size());
    }
    return SendAll(s, header, 4) && SendAll(s, data, size);
}

ReadStatus ReadFrame(SOCKET s, Bytes& out, size_t max, std::chrono::milliseconds budget, bool allowEmptyEof = false) {
    uint8_t header[4];
    const ReadStatus hdr = RecvAllDeadline(s, header, 4, budget, allowEmptyEof);
    if (hdr != ReadStatus::Ok) return hdr;
    const size_t size = (size_t(header[0]) << 24) | (size_t(header[1]) << 16) | (size_t(header[2]) << 8) | header[3];
    if (size == 0 || size > max) return ReadStatus::Error;
    out.resize(size);
    return RecvAllDeadline(s, out.data(), size, budget, false);
}

void CounterNonce(uint64_t counter, uint8_t (&nonce)[crypto::kNonceSize]) {
    std::memset(nonce, 0, sizeof nonce);
    for (int i = 0; i < 8; ++i) nonce[4 + i] = uint8_t(counter >> (56 - 8 * i));
}

struct DeregisterContext {
    HANDLE event = nullptr;
    PDNS_SERVICE_INSTANCE instance = nullptr;
    DNS_SERVICE_REGISTER_REQUEST request{};
    std::atomic<int> refs{2};

    void Release() {
        if (refs.fetch_sub(1) == 1) {
            if (instance) DnsServiceFreeInstance(instance);
            if (event) CloseHandle(event);
            delete this;
        }
    }
};

}  // namespace

struct SyncService::Session {
    SOCKET socket = INVALID_SOCKET;
    std::string peer;
    std::string deviceId;
    std::string deviceName;
    bool pairing = false;
    bool authenticated = false;   // first encrypted frame verified
    Bytes pairSecret;
    Bytes incoming, outgoing;     // keys
    uint64_t recvCounter = 0, sendCounter = 0;
    bool authFailed = false;

    ~Session() {
        if (!pairSecret.empty()) SecureZeroMemory(pairSecret.data(), pairSecret.size());
        if (!incoming.empty()) SecureZeroMemory(incoming.data(), incoming.size());
        if (!outgoing.empty()) SecureZeroMemory(outgoing.data(), outgoing.size());
    }

    // The first half of the keys is for what the device that connected sends.
    bool SetKeys(const Bytes& linkKey, const Bytes& clientNonce, const Bytes& serverNonce, bool client) {
        Bytes salt = clientNonce;
        salt.insert(salt.end(), serverNonce.begin(), serverNonce.end());
        Bytes keys = crypto::Hkdf(linkKey, salt, kSessionInfo, 64);
        if (keys.size() != 64) return false;
        Bytes& first = client ? outgoing : incoming;
        Bytes& second = client ? incoming : outgoing;
        first.assign(keys.begin(), keys.begin() + 32);
        second.assign(keys.begin() + 32, keys.end());
        SecureZeroMemory(keys.data(), keys.size());
        return true;
    }

    bool Read(std::string& plain) {
        Bytes frame, out;
        if (ReadFrame(socket, frame, kMaxFrame + crypto::kTagSize, std::chrono::seconds(120)) != ReadStatus::Ok)
            return false;
        uint8_t nonce[crypto::kNonceSize];
        CounterNonce(recvCounter++, nonce);
        if (!crypto::Open(incoming, nonce, frame.data(), frame.size(), out)) {
            authFailed = !authenticated;
            return false;
        }
        authenticated = true;
        plain.assign(out.begin(), out.end());
        return true;
    }

    bool Write(const std::string& plain) {
        Bytes sealed;
        uint8_t nonce[crypto::kNonceSize];
        CounterNonce(sendCounter++, nonce);
        if (!crypto::Seal(outgoing, nonce, reinterpret_cast<const uint8_t*>(plain.data()), plain.size(), sealed)) return false;
        return WriteFrame(socket, sealed.data(), sealed.size());
    }
};

namespace {

std::string ClipId(const std::string& text) { return crypto::Hex(crypto::Sha256(text)).substr(0, 16); }

struct ResolveContext {
    std::wstring name;
    DNS_SERVICE_RESOLVE_REQUEST request{};
    DNS_SERVICE_CANCEL cancel{};
    HANDLE done = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    std::vector<std::pair<std::string, uint16_t>> found;
    std::atomic<int> refs{2};
    void Release() {
        if (refs.fetch_sub(1) != 1) return;
        if (done) CloseHandle(done);
        delete this;
    }
};

void WINAPI OnResolved(DWORD status, PVOID context, PDNS_SERVICE_INSTANCE instance) {
    auto* c = static_cast<ResolveContext*>(context);
    if (status == ERROR_SUCCESS && instance && instance->ip4Address) {
        char text[INET_ADDRSTRLEN] = {};
        inet_ntop(AF_INET, instance->ip4Address, text, sizeof text);
        c->found.emplace_back(text, instance->wPort);
    }
    if (instance) DnsServiceFreeInstance(instance);
    if (c->done) SetEvent(c->done);
    c->Release();
}

// Where a computer is now, from its name in the local network.
std::vector<std::pair<std::string, uint16_t>> Resolve(std::wstring name) {
    auto* context = new ResolveContext();
    context->name = std::move(name);
    context->request.Version = DNS_QUERY_REQUEST_VERSION1;
    context->request.QueryName = context->name.data();
    context->request.pResolveCompletionCallback = OnResolved;
    context->request.pQueryContext = context;
    if (!context->done || DnsServiceResolve(&context->request, &context->cancel) != DNS_REQUEST_PENDING) {
        context->refs = 1;
        context->Release();
        return {};
    }
    std::vector<std::pair<std::string, uint16_t>> found;
    if (WaitForSingleObject(context->done, 3000) != WAIT_OBJECT_0) DnsServiceResolveCancel(&context->cancel);
    if (WaitForSingleObject(context->done, 1000) == WAIT_OBJECT_0) found = context->found;
    context->Release();
    return found;
}

}  // namespace

// ---------------------------------------------------------------- lifetime

std::string OwnInstallationId(const fs::path& userDir) {
    std::ifstream file(userDir / L"installation.yaml");
    std::string line;
    bool firstLine = true;
    while (std::getline(file, line)) {
        if (firstLine && line.size() >= 3 && static_cast<unsigned char>(line[0]) == 0xEF &&
            static_cast<unsigned char>(line[1]) == 0xBB && static_cast<unsigned char>(line[2]) == 0xBF) {
            line.erase(0, 3);
        }
        firstLine = false;
        const size_t start = line.find_first_not_of(" \t");
        if (start == std::string::npos || line.compare(start, 16, "installation_id:") != 0) continue;
        std::string v = line.substr(start + 16);
        const size_t hash = v.find('#');
        if (hash != std::string::npos) v.resize(hash);
        v.erase(std::remove_if(v.begin(), v.end(),
                               [](char c) { return c == ' ' || c == '\t' || c == '"' || c == '\'' || c == '\r'; }),
                v.end());
        return ValidId(v) ? v : std::string();
    }
    return {};
}

SyncService::SyncService(SyncHost& host) : host_(host) {
    pcName_ = HostName();
    Load();
}

SyncService::~SyncService() { Shutdown(); }

void SyncService::Shutdown() {
    StopListening();
    {
        std::unique_lock lock(mutex_);
        activeCv_.wait_for(lock, std::chrono::seconds(5), [&] { return active_.load() == 0; });
        if (!pairing_.secret.empty()) SecureZeroMemory(pairing_.secret.data(), pairing_.secret.size());
        pairing_ = Pairing();
        for (auto& d : devices_) {
            if (!d.pairKey.empty()) SecureZeroMemory(d.pairKey.data(), d.pairKey.size());
        }
        devices_.clear();
        if (!privateKey_.empty()) SecureZeroMemory(privateKey_.data(), privateKey_.size());
        if (winsock_ && active_ == 0) {
            WSACleanup();
            winsock_ = false;
        }
    }
}

void SyncService::Apply(const Options& options) {
    std::unique_lock lock(mutex_);
    options_ = options;
    if (!options.clipboard || !options.enabled) clips_.Clear();
    if (options.enabled) {
        if (listener_ == kNoSocket && StartListening()) {
            const uint16_t port = port_;
            StartPeers();
            lock.unlock();
            Register(port);   // outside the lock: the completion callback takes it
        }
        return;
    }
    if (!pairing_.secret.empty()) SecureZeroMemory(pairing_.secret.data(), pairing_.secret.size());
    pairing_ = Pairing();
    lock.unlock();
    StopListening();
}

SyncService::Options SyncService::Current() const {
    std::lock_guard lock(mutex_);
    return options_;
}

std::string SyncService::ActiveServiceName() const {
    return WideToUtf8(registeredName_.empty() ? serviceName_ : registeredName_);
}

// ---------------------------------------------------------------- storage

void SyncService::Load() {
    std::lock_guard lock(mutex_);
    json::Value root;
    const fs::path file = Settings::Directory() / L"sync" / L"devices.json";
    if (json::Parse(ReadTextFile(file), root)) {
        pcId_ = json::Text(root, "pcId");
        if (auto v = root.get("words")) ownWords_ = v->asNumber(0);
        self_.joined = group::Time(root, "joined");
        self_.removed = group::Time(root, "removed");
        if (auto list = root.get("tickets"))
            for (const auto& [id, t] : list->object) tickets_[id] = {json::Text(t, "by"), group::Time(t, "joined"), json::Text(t, "mac")};
        self_.given = json::Text(root, "given");
        self_.named = group::Time(root, "named");
        Bytes blob;
        if (crypto::FromBase64(json::Text(root, "private"), blob)) crypto::Unprotect(blob, privateKey_);
        if (auto list = root.get("devices")) {
            for (const auto& item : list->array) {
                Device d;
                if (!group::FromJson(item, d.m) || !ValidId(d.m.id)) continue;
                d.installation = json::Text(item, "installation");
                if (auto v = item.get("lastSeen")) d.lastSeen = v->asNumber(0);
                if (auto v = item.get("dictTime")) d.dictTime = v->asNumber(0);
                if (auto v = item.get("dictWords")) d.dictWords = v->asNumber(0);
                const bool earlier = !item.get("joined");   // written by a version that only knew phones
                const std::string secret = json::Text(item, earlier ? "key" : "secret");
                if (!secret.empty() && crypto::FromBase64(secret, blob)) crypto::Unprotect(blob, d.pairKey);
                if (d.pairKey.size() != crypto::kKeySize) d.pairKey.clear();
                if (earlier) {
                    if (d.pairKey.empty()) continue;
                    d.m.kind = "phone";
                    d.m.joined = 1;
                }
                devices_.push_back(std::move(d));
            }
        }
    }
    bool save = false;
    if (!ValidId(pcId_)) {
        pcId_ = crypto::Hex(crypto::Random(16));
        privateKey_.clear();
        save = true;
    }
    if (crypto::PublicKey(privateKey_).empty()) {
        privateKey_ = crypto::NewPrivateKey();
        save = true;
    }
    self_.id = pcId_;
    self_.name = SelfName();
    self_.kind = "pc";
    if (const Bytes key = crypto::PublicKey(privateKey_); !key.empty()) self_.key = crypto::Base64(key);
    if (self_.joined == 0 && !devices_.empty()) self_.joined = 1;
    clipboardTime_ = NowMs();
    if (save) Save();
}

void SyncService::Save() {
    Bytes blob;
    if (!crypto::Protect(privateKey_, blob)) blob.clear();
    std::string out = "{\n  \"pcId\": " + json::Quote(pcId_) + ",\n  \"private\": " + json::Quote(crypto::Base64(blob)) +
                      ",\n  \"joined\": " + Num(self_.joined) + ",\n  \"removed\": " + Num(self_.removed) + ",\n  \"given\": " + json::Quote(self_.given) +
                      ",\n  \"named\": " + Num(self_.named) + ",\n  \"words\": " + Num(ownWords_) + ",\n  \"devices\": [";
    bool first = true;
    for (const auto& d : devices_) {
        json::Value v = group::ToJson(d.m);
        v.object["installation"] = json::Str(d.installation);
        v.object["lastSeen"] = json::Num(d.lastSeen);
        v.object["dictTime"] = json::Num(d.dictTime);
        v.object["dictWords"] = json::Num(d.dictWords);
        if (!d.pairKey.empty()) {
            if (!crypto::Protect(d.pairKey, blob)) continue;
            v.object["secret"] = json::Str(crypto::Base64(blob));
        }
        out += (first ? "\n    " : ",\n    ") + json::Dump(v);
        first = false;
    }
    out += first ? "]" : "\n  ]";
    json::Value tickets = json::Obj();
    for (const auto& [id, t] : tickets_) {
        json::Value& v = tickets.object[id] = json::Obj();
        v.object["by"] = json::Str(t.by);
        v.object["joined"] = json::Num(t.joined);
        v.object["mac"] = json::Str(t.mac);
    }
    out += ",\n  \"tickets\": " + json::Dump(tickets) + "\n}\n";

    const fs::path dir = Settings::Directory() / L"sync";
    std::error_code ec;
    fs::create_directories(dir, ec);
    const fs::path tmp = dir / (L"devices." + std::to_wstring(GetCurrentThreadId()) + L".json.tmp");
    {
        std::ofstream file(tmp, std::ios::binary | std::ios::trunc);
        file << out;
        file.flush();
        if (!file) {
            fs::remove(tmp, ec);
            return;
        }
    }
    if (!MoveFileExW(tmp.c_str(), (dir / L"devices.json").c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        fs::remove(tmp, ec);
    }
}

// ---------------------------------------------------------------- listening

namespace {
SOCKET Listen(int family, uint16_t wanted, uint16_t& port) {
    SOCKET s = WSASocketW(family, SOCK_STREAM, IPPROTO_TCP, nullptr, 0, WSA_FLAG_OVERLAPPED | WSA_FLAG_NO_HANDLE_INHERIT);
    if (s == INVALID_SOCKET) return s;
    DWORD off = 0, on = 1;
    if (family == AF_INET6) setsockopt(s, IPPROTO_IPV6, IPV6_V6ONLY, reinterpret_cast<const char*>(&off), sizeof off);
    setsockopt(s, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, reinterpret_cast<const char*>(&on), sizeof on);

    sockaddr_storage addr{};   // all zero: any address
    addr.ss_family = ADDRESS_FAMILY(family);
    int len = family == AF_INET6 ? int(sizeof(sockaddr_in6)) : int(sizeof(sockaddr_in));
    auto* any = reinterpret_cast<sockaddr*>(&addr);
    SS_PORT(&addr) = htons(wanted);
    if (bind(s, any, len) != 0 || listen(s, 16) != 0) {
        closesocket(s);
        return INVALID_SOCKET;
    }
    getsockname(s, any, &len);
    port = ntohs(SS_PORT(&addr));
    return s;
}
}  // namespace

bool SyncService::StartListening() {
    if (!winsock_) {
        WSADATA data;
        if (WSAStartup(MAKEWORD(2, 2), &data) != 0) return false;
        winsock_ = true;
    }
    // Both IP versions on one socket; IPv4 alone where IPv6 is switched off. Any port when ours is taken.
    SOCKET s = INVALID_SOCKET;
    for (uint16_t port : {kDefaultPort, uint16_t(0)})
        for (int family : {AF_INET6, AF_INET})
            if (s == INVALID_SOCKET) s = Listen(family, port, port_);
    if (s == INVALID_SOCKET) return false;
    listener_ = s;
    acceptThread_ = std::thread([this, s] { AcceptLoop(s); });
    return true;
}

void SyncService::StopListening() {
    Socket listener;
    std::thread thread;
    {
        std::lock_guard lock(mutex_);
        listener = listener_;
        listener_ = kNoSocket;
        thread = std::move(acceptThread_);
        ++run_;
        peers_.clear();
        // Sockets in the map are still open: they leave it before they are closed.
        for (const auto& [sock, _] : connections_) shutdown(sock, SD_BOTH);
    }
    changed_.notify_all();
    Deregister();
    if (listener != kNoSocket) closesocket(listener);
    if (thread.joinable()) thread.join();
}

void SyncService::AcceptLoop(Socket listener) {
    for (;;) {
        sockaddr_storage addr{};
        int len = int(sizeof addr);
        SOCKET s = accept(listener, reinterpret_cast<sockaddr*>(&addr), &len);
        if (s == INVALID_SOCKET) {
            {
                std::lock_guard lock(mutex_);
                if (listener_ != listener) return;
            }
            Sleep(100);
            continue;
        }
        const std::string peer = AddressText(addr);
        if (!IsLanPeer(addr) || active_ >= kMaxConnections) {
            closesocket(s);
            continue;
        }
        {
            std::lock_guard lock(mutex_);
            if (listener_ != listener || unauthByPeer_[peer] >= kMaxUnauthPerPeer) {
                closesocket(s);
                if (listener_ != listener) return;
                continue;
            }
            connections_[s] = {};
            ++unauthByPeer_[peer];
        }
        ++active_;
        std::thread([this, s, peer] { Serve(s, peer); }).detach();
    }
}

void SyncService::Serve(Socket s, std::string peer) {
    DWORD hsTimeout = 5000, on = 1;
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&hsTimeout), sizeof hsTimeout);
    setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, reinterpret_cast<const char*>(&hsTimeout), sizeof hsTimeout);
    setsockopt(s, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&on), sizeof on);

    Session session;
    session.socket = s;
    session.peer = peer;
    const HandshakeResult hs = Handshake(session);
    bool countedUnauth = true;
    auto releaseUnauth = [&] {
        if (!countedUnauth) return;
        countedUnauth = false;
        auto it = unauthByPeer_.find(peer);
        if (it != unauthByPeer_.end()) {
            if (--it->second <= 0) unauthByPeer_.erase(it);
        }
    };

    bool failed = (hs == HandshakeResult::Failed);
    if (hs == HandshakeResult::Ok) {
        // Post-handshake: allow up to 120 s so dict.get waiting for SyncUserData does not time out.
        DWORD ioTimeout = 120000;
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&ioTimeout), sizeof ioTimeout);
        setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, reinterpret_cast<const char*>(&ioTimeout), sizeof ioTimeout);
        {
            std::lock_guard lock(mutex_);
            releaseUnauth();
            auto it = connections_.find(s);
            if (it != connections_.end()) it->second = session.deviceId;
        }
        std::string request;
        while (session.Read(request)) {
            std::string response = HandleRequest(session, request);
            if (response.empty() || !session.Write(response)) break;
        }
        failed = session.authFailed;
    }
    {
        std::lock_guard lock(mutex_);
        releaseUnauth();
        if (failed) {
            const auto now = std::chrono::steady_clock::now();
            if (failuresByPeer_.size() >= kMaxTrackedPeers) {
                for (auto it = failuresByPeer_.begin(); it != failuresByPeer_.end();) {
                    if (now - it->second.window > std::chrono::minutes(1)) it = failuresByPeer_.erase(it);
                    else ++it;
                }
            }
            if (failuresByPeer_.size() < kMaxTrackedPeers || failuresByPeer_.count(peer)) {
                auto& entry = failuresByPeer_[peer];
                if (now - entry.window > std::chrono::minutes(1)) {
                    entry.window = now;
                    entry.count = 0;
                }
                ++entry.count;
            }
        }
        connections_.erase(s);
    }
    closesocket(s);
    if (active_.fetch_sub(1) == 1) activeCv_.notify_all();
}

// ---------------------------------------------------------------- protocol

SyncService::HandshakeResult SyncService::Handshake(Session& session) {
    Bytes frame;
    const ReadStatus status = ReadFrame(session.socket, frame, kMaxHandshakeFrame, std::chrono::seconds(5), true);
    if (status == ReadStatus::ClosedEmpty) return HandshakeResult::ClosedEmpty;
    if (status != ReadStatus::Ok) return HandshakeResult::Failed;

    json::Value hello;
    if (!json::Parse(std::string(frame.begin(), frame.end()), hello)) return HandshakeResult::Failed;
    auto field = [&](const char* k) { return hello.get(k); };
    const std::string op = field("op") ? field("op")->asString("") : "";
    const int version = field("v") ? int(field("v")->asNumber(0)) : 0;
    const std::string id = field("id") ? field("id")->asString("") : "";
    const bool pair = field("pair") && field("pair")->asBool(false);
    Bytes nonceC;
    if (op != "hello" || version != 1 || !ValidId(id) || !field("nonce") ||
        !crypto::FromBase64(field("nonce")->asString(""), nonceC) || nonceC.size() != 16)
        return HandshakeResult::Failed;

    auto reject = [&](const char* code, bool removed = false) {
        const std::string reply = std::string("{\"v\":1,\"error\":\"") + code + (removed ? "\",\"removed\":true}" : "\"}");
        WriteFrame(session.socket, reinterpret_cast<const uint8_t*>(reply.data()), reply.size());
        return HandshakeResult::Failed;
    };

    Bytes deviceKey;
    {
        std::lock_guard lock(mutex_);
        auto failIt = failuresByPeer_.find(session.peer);
        if (failIt != failuresByPeer_.end() && failIt->second.count >= kMaxFailuresPerMinute &&
            std::chrono::steady_clock::now() - failIt->second.window < std::chrono::minutes(1))
            return reject("busy");
        if (pair) {
            if (pairing_.secret.empty() || std::chrono::steady_clock::now() > pairing_.expires) return reject("no-pairing");
            session.pairSecret = pairing_.secret;
            deviceKey = crypto::Hkdf(pairing_.secret, crypto::BytesOf(kPairSalt), pcId_ + "|" + id, crypto::kKeySize);
        } else {
            const Device* d = Find(id);
            if ((!d || !d->m.Active()) && field("m") && Admit(id, hello)) d = Find(id);
            if (!d || !d->m.Active()) return reject("unpaired", d && d->m.removed > 0);
            deviceKey = field("m") ? MemberKey(d->m) : d->pairKey;
            if (deviceKey.empty()) return reject("unpaired");
            session.deviceName = d->m.name;
        }
    }
    if (deviceKey.size() != crypto::kKeySize) return HandshakeResult::Failed;

    const Bytes nonceS = crypto::Random(16);
    const std::string reply = "{\"v\":1,\"id\":" + json::Quote(pcId_) + ",\"nonce\":" + json::Quote(crypto::Base64(nonceS)) + "}";
    if (!WriteFrame(session.socket, reinterpret_cast<const uint8_t*>(reply.data()), reply.size())) {
        SecureZeroMemory(deviceKey.data(), deviceKey.size());
        return HandshakeResult::Failed;
    }

    const bool keyed = session.SetKeys(deviceKey, nonceC, nonceS, false);
    SecureZeroMemory(deviceKey.data(), deviceKey.size());
    if (!keyed) return HandshakeResult::Failed;
    session.deviceId = id;
    session.pairing = pair;
    return HandshakeResult::Ok;
}

std::string SyncService::HandleRequest(Session& session, const std::string& text) {
    json::Value req;
    if (!json::Parse(text, req)) return Error("bad-request");
    const std::string op = req.get("op") ? req.get("op")->asString("") : "";

    if (session.pairing) {
        // The only thing a pairing connection may do first is finish pairing.
        if (op != "pair") return {};
        const std::string name = CleanName(req.get("name") ? req.get("name")->asString("") : "");
        Bytes key;
        uint16_t port = 0;
        std::string serviceName, members, ownName, intro;
        {
            std::lock_guard lock(mutex_);
            if (pairing_.secret.empty() || !crypto::Equal(pairing_.secret, session.pairSecret) ||
                std::chrono::steady_clock::now() > pairing_.expires)
                return Error("no-pairing");
            key = crypto::Hkdf(pairing_.secret, crypto::BytesOf(kPairSalt), pcId_ + "|" + session.deviceId, crypto::kKeySize);
            NewCode();   // one use only
            Device* d = Find(session.deviceId);
            if (!d) d = &devices_.emplace_back();
            group::Member theirs;   // devices with protocol 1 only tell their name
            if (!req.get("member") || !group::FromJson(*req.get("member"), theirs)) theirs.kind = "phone";
            const double joined = std::max(NowMs(), d->m.removed + 1);
            if (!theirs.given.empty()) theirs.given = CleanName(theirs.given);
            group::MergeName(theirs, d->m);   // it had a name here before
            d->m = theirs;
            d->m.id = session.deviceId;
            d->m.name = name;
            d->m.joined = joined;
            d->m.removed = 0;
            d->pairKey = std::move(key);
            d->lastSeen = Now();
            if (self_.joined <= self_.removed || self_.joined <= 1) self_.joined = std::max(NowMs(), self_.removed + 1);
            port = port_;
            serviceName = ActiveServiceName();
            ++membersVersion_;
            if (req.get("members")) Hear(*req.get("members"), session.deviceId);
            members = MembersJson();
            intro = Introductions(session.deviceId);
            pairing_.joined.push_back(Labels()[session.deviceId]);
            ownName = SelfName();
            StartPeers();
            Save();
        }
        changed_.notify_all();
        if (!session.pairSecret.empty()) {
            SecureZeroMemory(session.pairSecret.data(), session.pairSecret.size());
            session.pairSecret.clear();
        }
        session.pairing = false;
        session.deviceName = name;
        host_.OnPaired(name);
        return "{\"ok\":true,\"name\":" + json::Quote(ownName) + ",\"port\":" + Num(port) + ",\"serviceName\":" +
               json::Quote(serviceName) + ",\"addresses\":" + AddressList() + ",\"members\":" + members + intro + "}";
    }

    Options options;
    uint16_t port = 0;
    std::string serviceName, ownName;
    {
        std::lock_guard lock(mutex_);
        Device* d = Find(session.deviceId);
        if (!d || !d->m.Active()) return {};   // removed while connected
        ownName = SelfName();
        d->lastSeen = Now();
        options = options_;
        port = port_;
        serviceName = ActiveServiceName();
    }

    if (op == "ping") {
        std::string members;
        if (req.get("members")) {
            {
                std::lock_guard lock(mutex_);
                Hear(*req.get("members"), session.deviceId);
                members = ",\"members\":" + MembersJson() + ",\"mv\":" + Num(double(membersVersion_));
                if (req.get("strange") && req.get("strange")->asBool(false)) members += Introductions(session.deviceId);
            }
            changed_.notify_all();
        }
        return "{\"ok\":true,\"name\":" + json::Quote(ownName) + ",\"port\":" + Num(port) + members +
               ",\"serviceName\":" + json::Quote(serviceName) + ",\"clipboard\":" + (options.clipboard ? "true" : "false") +
               ",\"dictionary\":" + (options.dictionary ? "true" : "false") + ",\"ai\":" + (options.ai ? "true" : "false") +
               ",\"sharesSettings\":" + (options.settings ? "true" : "false") + ",\"addresses\":" + AddressList() + "}";
    }

    if (op == "clip.get") {
        if (!options.clipboard) return Error("disabled");
        const double after = req.get("after") ? req.get("after")->asNumber(0) : 0;
        std::lock_guard lock(mutex_);
        std::string items;
        for (const auto& c : clips_.items()) {   // newest first
            if (double(c.seq) <= after) continue;
            items += (items.empty() ? "" : ",");
            items += "{\"seq\":" + Num(double(c.seq)) + ",\"text\":" + json::Quote(c.text) + ",\"time\":" + Num(c.time / 1000) +
                     ",\"from\":" + json::Quote(c.from == pcId_ ? "" : c.from) + "}";
        }
        return "{\"ok\":true,\"seq\":" + Num(double(clips_.seq())) + ",\"items\":[" + items + "]}";
    }

    if (op == "clip.sync") return options.clipboard ? HandleClipSync(req, session.deviceId) : Error("disabled");

    if (op == "clip.put") {
        if (!options.clipboard) return Error("disabled");
        const std::string clip = req.get("text") ? req.get("text")->asString("") : "";
        if (clip.empty() || clip.size() > kMaxClipBytes) return Error("bad-request");
        json::Value item = json::Obj();
        item.object["text"] = json::Str(clip);
        item.object["from"] = json::Str(session.deviceId);
        json::Value items = json::Arr();
        group::Clip forClipboard;
        {
            std::lock_guard lock(mutex_);
            item.object["time"] = json::Num(clips_.Next(std::max(NowMs(), clipboardTime_ + 1)));
            items.array.push_back(std::move(item));
            TakeClips(items, forClipboard);
        }
        changed_.notify_all();
        if (!forClipboard.text.empty()) Deliver(forClipboard);
        return "{\"ok\":true}";
    }

    if (op == "dict.get") {
        if (!options.dictionary) return Error("disabled");
        return HandleDictGet();
    }

    if (op == "dict.put") {
        if (!options.dictionary) return Error("disabled");
        return HandleDictPut(session.deviceId, req, true);
    }

    if (op == "ai.sync" || op == "ai.translate") {
        if (!options.ai && (op == "ai.translate" || (!options.dictionary && !options.settings))) return Error("disabled");
        if (op == "ai.translate") return host_.AiTranslate(req);
        {
            std::lock_guard lock(mutex_);
            if (Device* d = Find(session.deviceId); d && d->m.kind == "pc" && req.get("account")) {
                d->account = req.get("account")->asBool(false);
                accountElsewhere_ = std::any_of(devices_.begin(), devices_.end(), [](const Device& o) { return o.account && o.m.Active(); });
            }
        }
        std::string answer = ShareSettings(req, options);
        std::lock_guard lock(mutex_);
        return "{\"av\":" + Num(double(aiVersion_)) + "," + answer.substr(1);
    }

    return Error("unknown");
}

std::string SyncService::HandleDictGet() {
    // Merge whatever devices sent earlier and export a fresh snapshot of our own.
    if (!host_.SyncUserData(std::chrono::seconds(90))) return Error("busy");
    const std::string installation = OwnInstallationId(host_.RimeUserDir());
    if (installation.empty()) return Error("engine");

    std::string files;
    size_t count = 0;
    double words = 0;
    uintmax_t totalBytes = 0;
    std::error_code ec;
    const fs::path dir = host_.RimeUserDir() / L"sync" / Utf8ToWide(installation);
    for (const auto& entry : fs::directory_iterator(dir, ec)) {
        if (count >= kMaxDictFiles) break;
        const std::string name = WideToUtf8(entry.path().filename().wstring());
        const uintmax_t fsize = entry.file_size(ec);
        if (ec || !entry.is_regular_file(ec) || !ValidDictFileName(name) || fsize > kMaxDictFileBytes ||
            totalBytes + fsize > kMaxDictTotalBytes)
            continue;
        std::ifstream in(entry.path(), std::ios::binary);
        if (!in) continue;
        std::stringstream ss;
        ss << in.rdbuf();
        if (in.bad()) continue;
        const std::string data = ss.str();
        totalBytes += data.size();
        words += CountWords(data.data(), data.size());
        ++count;
        files += (files.empty() ? "" : ",");
        files += "{\"name\":" + json::Quote(name) + ",\"data\":\"" +
                 crypto::Base64(reinterpret_cast<const uint8_t*>(data.data()), data.size()) + "\"}";
    }
    {
        std::lock_guard lock(mutex_);
        ownWords_ = words;
        Save();
    }
    return "{\"ok\":true,\"installation\":" + json::Quote(installation) + ",\"files\":[" + files + "]}";
}

std::string SyncService::HandleDictPut(const std::string& deviceId, const json::Value& request, bool mergeNow) {
    const std::string installation = json::Text(request, "installation");
    std::vector<std::pair<std::string, Bytes>> files;
    auto list = request.get("files");
    if (!list || list->type != json::Value::Type::Array || list->array.size() > kMaxDictFiles) return Error("bad-request");
    uintmax_t totalBytes = 0;
    for (const auto& f : list->array) {
        const std::string name = json::Text(f, "name");
        Bytes data;
        if (!ValidDictFileName(name) || !f.get("data") || !crypto::FromBase64(f.get("data")->asString(""), data) ||
            data.size() > kMaxDictFileBytes || totalBytes + data.size() > kMaxDictTotalBytes)
            return Error("bad-request");
        totalBytes += data.size();
        files.emplace_back(name, std::move(data));
    }
    if (!ValidId(installation) || installation == OwnInstallationId(host_.RimeUserDir())) return Error("bad-request");
    {
        std::lock_guard lock(mutex_);
        for (const auto& d : devices_) {
            if (d.m.id != deviceId && d.m.Active() && !d.installation.empty() && d.installation == installation)
                return Error("bad-request");
        }
    }
    const fs::path dir = host_.RimeUserDir() / L"sync" / Utf8ToWide(installation);
    std::error_code ec;
    fs::create_directories(dir, ec);
    for (const auto& [name, data] : files) {
        const fs::path target = dir / Utf8ToWide(name);
        const fs::path tmp = dir / Utf8ToWide(name + "." + std::to_string(GetCurrentThreadId()) + ".incoming");
        {
            std::ofstream out(tmp, std::ios::binary | std::ios::trunc);
            out.write(reinterpret_cast<const char*>(data.data()), std::streamsize(data.size()));
            out.flush();
            if (!out) {
                fs::remove(tmp, ec);
                return Error("io");
            }
        }
        if (!MoveFileExW(tmp.c_str(), target.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
            fs::remove(tmp, ec);
            return Error("io");
        }
    }
    double words = 0;
    for (const auto& file : files) words += CountWords(reinterpret_cast<const char*>(file.second.data()), file.second.size());
    {
        std::lock_guard lock(mutex_);
        if (Device* d = Find(deviceId)) {
            d->installation = installation;
            d->dictTime = Now();
            d->dictWords = words;
        }
        Save();
    }
    if (mergeNow) host_.RequestUserSync();
    return "{\"ok\":true}";
}

// ---------------------------------------------------------------- clipboard

void SyncService::AddClip(const std::string& text) {
    if (text.empty() || text.size() > kMaxClipBytes) return;
    {
        std::lock_guard lock(mutex_);
        if (!options_.enabled || !options_.clipboard) return;
        const double now = NowMs();
        // Programs often set the clipboard several times for one copy.
        if (!clips_.items().empty() && clips_.items().front().text == text && now - clipboardTime_ < 2000) return;
        clipboardTime_ = clips_.Next(now);
        clips_.Put({ClipId(text), text, pcId_, clipboardTime_, 0});
    }
    changed_.notify_all();
}

void SyncService::ClipboardTaken() {
    std::lock_guard lock(mutex_);
    clipboardTime_ = clips_.Next(NowMs());
}

// Requires mutex_. `forClipboard`: a text from elsewhere that is newer than what the Windows clipboard has.
bool SyncService::TakeClips(const json::Value& items, group::Clip& forClipboard) {
    bool news = false;
    for (const auto& item : items.array) {
        group::Clip c;
        c.text = json::Text(item, "text");
        c.from = json::Text(item, "from");
        c.time = group::Time(item, "time");
        if (c.text.empty() || c.text.size() > kMaxClipBytes || !ValidId(c.from) || c.time <= 0) continue;
        c.id = ClipId(c.text);
        news = clips_.Put(std::move(c)) || news;
    }
    if (!news) return false;
    const group::Clip& newest = clips_.items().front();
    if (newest.from != pcId_ && newest.time > clipboardTime_) {
        clipboardTime_ = newest.time;
        forClipboard = newest;
    }
    return true;
}

void SyncService::Deliver(const group::Clip& clip) {
    std::string name;
    {
        std::lock_guard lock(mutex_);
        if (Find(clip.from)) name = Labels()[clip.from];
    }
    host_.SetClipboardText(Utf8ToWide(clip.text), name);
}

// Both sides tell what they have, give what the other lacks, and wait for something new.
std::string SyncService::HandleClipSync(const json::Value& request, const std::string& deviceId) {
    group::Have have, seen;   // seen: known there, but not to be had
    for (auto [field, list] : {std::pair{"have", &have}, std::pair{"seen", &seen}}) {
        const json::Value* v = request.get(field);
        if (!v) continue;
        for (const auto& [id, time] : v->object)
            if (list->size() < 2 * group::kMaxShared && time.asNumber(0) > 0) (*list)[id] = time.asNumber(0);
    }
    const auto wait = std::min<std::chrono::milliseconds>(
        std::chrono::milliseconds(int64_t(1000 * std::clamp(request.get("wait") ? request.get("wait")->asNumber(0) : 0, 0.0, 60.0))), kDeviceWait);

    group::Clip forClipboard;
    std::unique_lock lock(mutex_);
    if (request.get("items") && TakeClips(*request.get("items"), forClipboard)) changed_.notify_all();
    if (!forClipboard.text.empty()) {
        lock.unlock();
        Deliver(forClipboard);
        lock.lock();
    }
    group::Have known = have;
    known.insert(seen.begin(), seen.end());
    const uint64_t run = run_;
    // What it knows of the members and the settings here; it asks for them when that is old.
    auto version = [&](const char* field) { return request.get(field) ? uint64_t(std::max(0.0, request.get(field)->asNumber(0))) : 0; };
    const uint64_t mv = version("mv"), av = version("av");
    std::string items, wanted;
    auto answer = [&] {
        items.clear();
        wanted.clear();
        for (const group::Clip* c : clips_.News(known)) items += (items.empty() ? "" : ",") + ClipJson(*c);
        for (const std::string& id : clips_.Wanted(have)) wanted += (wanted.empty() ? "" : ",") + json::Quote(id);
        const Device* d = Find(deviceId);
        return !items.empty() || !wanted.empty() || run_ != run || !options_.clipboard || !d || !d->m.Active() ||
               (mv && mv != membersVersion_) || (av && av != aiVersion_);
    };
    if (!answer() && wait.count() > 0) changed_.wait_for(lock, wait, answer);
    return "{\"ok\":true,\"items\":[" + items + "],\"want\":[" + wanted + "],\"mv\":" + Num(double(membersVersion_)) +
           ",\"av\":" + Num(double(aiVersion_)) + "}";
}

// ---------------------------------------------------------------- the group

SyncService::Device* SyncService::Find(const std::string& id) {
    auto it = std::find_if(devices_.begin(), devices_.end(), [&](const Device& d) { return d.m.id == id; });
    return it == devices_.end() ? nullptr : &*it;
}

Bytes SyncService::MemberKey(const group::Member& m) const {
    Bytes theirs;
    if (m.key.empty() || !crypto::FromBase64(m.key, theirs)) return {};
    Bytes secret = crypto::Agree(privateKey_, theirs);
    if (secret.empty()) return {};
    const std::string ids = std::min(pcId_, m.id) + "|" + std::max(pcId_, m.id);
    Bytes key = crypto::Hkdf(secret, crypto::BytesOf(kMemberSalt), ids, crypto::kKeySize);
    SecureZeroMemory(secret.data(), secret.size());
    return key;
}

void SyncService::RefreshSelf() {
    const std::vector<std::string> addresses = LanAddresses();
    const std::string service = ActiveServiceName();
    if (self_.updated > 0 && self_.name == SelfName() && self_.addresses == addresses && self_.port == port_ && self_.service == service)
        return;
    self_.name = SelfName();
    self_.addresses = addresses;
    self_.port = port_;
    self_.service = service;
    self_.updated = std::max(NowMs(), self_.updated + 1);
}

std::map<std::string, std::string> SyncService::Labels() const {
    std::vector<const group::Member*> members{&self_};
    for (const auto& d : devices_)
        if (d.m.Active()) members.push_back(&d.m);
    return group::Labels(std::move(members));
}

std::string SyncService::MembersJson() {
    RefreshSelf();
    std::string out = "[" + json::Dump(group::ToJson(self_));
    for (const auto& d : devices_)
        if (!d.m.key.empty() || !d.m.Active()) out += "," + json::Dump(group::ToJson(d.m));
    return out + "]";
}

void SyncService::Hear(const json::Value& members, const std::string& sender) {
    bool changed = false;
    for (const auto& item : members.array) {
        group::Member heard;
        if (!group::FromJson(item, heard)) continue;
        if (!heard.name.empty()) heard.name = CleanName(heard.name);
        if (!heard.given.empty()) heard.given = CleanName(heard.given);
        if (heard.id == pcId_) {
            if (heard.joined > self_.joined || heard.removed > self_.removed) {
                self_.joined = std::max(self_.joined, heard.joined);
                self_.removed = std::max(self_.removed, heard.removed);
                changed = true;
            }
            changed = group::MergeName(self_, heard) || changed;
            continue;
        }
        Device* d = Find(heard.id);
        if (!d) {
            if (devices_.size() >= group::kMaxMembers || (heard.key.empty() && heard.Active())) continue;
            d = &devices_.emplace_back();
            d->m = heard;
            changed = true;
            continue;
        }
        const bool was = d->m.Active();
        changed = group::Merge(d->m, heard, heard.id == sender) || changed;
        if (was && !d->m.Active()) Forget(*d);
    }
    if (!changed) return;
    ++membersVersion_;
    Save();
    StartPeers();
}

bool SyncService::Admit(const std::string& id, const json::Value& hello) {
    const json::Value *member = hello.get("member"), *ticket = hello.get("intro");
    group::Member m;
    if (!member || !ticket || !group::FromJson(*member, m) || m.id != id || m.key.empty()) return false;
    const Device* by = Find(json::Text(*ticket, "by"));
    const double joined = group::Time(*ticket, "joined");
    Bytes mac;
    if (!by || !by->m.Active() || joined <= 0 || !crypto::FromBase64(json::Text(*ticket, "mac"), mac)) return false;
    Bytes key = MemberKey(by->m);
    const bool valid = !key.empty() && crypto::Equal(mac, crypto::HmacSha256(key, group::Introduced(m, joined)));
    SecureZeroMemory(key.data(), key.size());
    if (!valid) return false;
    m.joined = joined;   // it stays out if it was removed after that
    m.removed = 0;
    json::Value members = json::Arr();
    members.array.push_back(group::ToJson(m));
    Hear(members, "");
    changed_.notify_all();
    return true;
}

std::string SyncService::Introductions(const std::string& id) {
    const Device* d = Find(id);
    if (!d || !d->m.Active() || d->m.key.empty()) return {};
    std::string macs;
    for (const Device& other : devices_) {
        if (other.m.id == id || !other.m.Active() || other.m.key.empty()) continue;
        Bytes key = MemberKey(other.m);
        if (key.empty()) continue;
        macs += (macs.empty() ? "" : ",") + json::Quote(other.m.id) + ":" + json::Quote(crypto::Base64(crypto::HmacSha256(key, group::Introduced(d->m, d->m.joined))));
        SecureZeroMemory(key.data(), key.size());
    }
    return macs.empty() ? std::string() : ",\"intro\":{\"joined\":" + Num(d->m.joined) + ",\"macs\":{" + macs + "}}";
}

void SyncService::Keep(const json::Value* intro, const std::string& by) {
    const json::Value* macs = intro ? intro->get("macs") : nullptr;
    if (!macs) return;
    for (const auto& [id, mac] : macs->object)
        if (const Device* d = Find(id); d && d->lastSeen == 0 && mac.string.size() == 44) tickets_[id] = {by, group::Time(*intro, "joined"), mac.string};
    Save();
}

json::Value SyncService::CloudMembers() {
    std::lock_guard lock(mutex_);
    if (self_.joined == 0 && self_.removed == 0) {
        self_.joined = NowMs();
        ++membersVersion_;
        Save();
    }
    json::Value members;
    json::Parse(MembersJson(), members);
    return members;
}

void SyncService::HearFromCloud(const json::Value& members) {
    {
        std::lock_guard lock(mutex_);
        Hear(members, "");
    }
    changed_.notify_all();
}

void SyncService::Forget(Device& d) {
    if (!d.pairKey.empty()) SecureZeroMemory(d.pairKey.data(), d.pairKey.size());
    d.pairKey.clear();
    d.account = false;
    for (const auto& [sock, id] : connections_)
        if (id == d.m.id) shutdown(sock, SD_BOTH);
}

// ---------------------------------------------------------------- other computers

// Phones come to us; the other computers are always there, so we go to them.
void SyncService::StartPeers() {
    if (listener_ == kNoSocket) return;
    for (const auto& d : devices_) {
        if (d.m.kind != "pc" || !d.m.Active() || d.m.key.empty() || peers_.count(d.m.id)) continue;
        peers_.insert(d.m.id);
        ++active_;
        std::thread([this, id = d.m.id, run = run_] {
            PeerLoop(id, run);
            if (active_.fetch_sub(1) == 1) activeCv_.notify_all();
        }).detach();
    }
}

void SyncService::PeerLoop(std::string id, uint64_t run) {
    int failures = 0;
    std::unique_lock lock(mutex_);
    while (run_ == run) {
        const Device* d = Find(id);
        if (d && d->m.Active()) {
            lock.unlock();
            const bool talked = TalkTo(id, run);
            lock.lock();
            failures = talked ? 0 : std::min(failures + 1, 5);
        }
        const uint64_t version = membersVersion_;
        const auto pause = failures ? std::chrono::seconds(10 << (failures - 1)) : std::chrono::seconds(3);
        changed_.wait_for(lock, pause, [&] { return run_ != run || membersVersion_ != version; });
    }
}

bool SyncService::Ask(Session& session, const std::string& request, json::Value& answer) {
    std::string text;
    return session.Write(request) && session.Read(text) && json::Parse(text, answer) && answer.get("ok") &&
           answer.get("ok")->type == json::Value::Type::Boolean;
}

std::unique_ptr<SyncService::Session> SyncService::Open(const std::string& id, uint64_t run) {
    std::vector<std::string> addresses;
    uint16_t port = 0;
    std::wstring service;
    std::string ticket;
    Bytes key;
    {
        std::lock_guard lock(mutex_);
        const Device* d = Find(id);
        if (run_ != run || !d || !d->m.Active()) return nullptr;
        addresses = d->m.addresses;
        port = d->m.port;
        service = Utf8ToWide(d->m.service);
        key = MemberKey(d->m);
        if (const auto t = tickets_.find(id); t != tickets_.end())
            ticket = ",\"member\":" + json::Dump(group::ToJson(self_)) + ",\"intro\":{\"by\":" + json::Quote(t->second.by) + ",\"joined\":" +
                     Num(t->second.joined) + ",\"mac\":" + json::Quote(t->second.mac) + "}";
    }
    if (key.empty()) return nullptr;
    auto attempt = [&](const std::string& address, uint16_t at) -> std::unique_ptr<Session> {
        const SOCKET s = Connect(address, at, 1500);
        if (s == INVALID_SOCKET) return nullptr;
        auto session = std::make_unique<Session>();
        session->socket = s;
        session->peer = address;
        session->deviceId = id;
        {
            std::lock_guard lock(mutex_);
            if (run_ != run) {
                closesocket(s);
                return nullptr;
            }
            connections_[s] = id;
        }
        ++active_;
        DWORD timeout = 5000, on = 1;
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&timeout), sizeof timeout);
        setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, reinterpret_cast<const char*>(&timeout), sizeof timeout);
        setsockopt(s, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&on), sizeof on);
        const Bytes nonce = crypto::Random(16);
        const std::string hello = "{\"v\":1,\"op\":\"hello\",\"id\":" + json::Quote(pcId_) + ",\"nonce\":" +
                                  json::Quote(crypto::Base64(nonce)) + ",\"pair\":false,\"m\":1" + ticket + "}";
        Bytes frame, theirs;
        json::Value reply;
        if (WriteFrame(s, reinterpret_cast<const uint8_t*>(hello.data()), hello.size()) &&
            ReadFrame(s, frame, kMaxHandshakeFrame, std::chrono::seconds(5)) == ReadStatus::Ok &&
            json::Parse(std::string(frame.begin(), frame.end()), reply) && json::Text(reply, "id") == id &&
            crypto::FromBase64(json::Text(reply, "nonce"), theirs) && theirs.size() == 16 &&
            session->SetKeys(key, nonce, theirs, true)) {
            timeout = 120000;
            setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&timeout), sizeof timeout);
            if (!ticket.empty()) {   // from now on it knows this computer
                std::lock_guard lock(mutex_);
                tickets_.erase(id);
                Save();
            }
            return session;
        }
        Close(*session);
        return nullptr;
    };
    std::unique_ptr<Session> session;
    for (const auto& address : addresses)
        if (!session) session = attempt(address, port);
    // It moved: the network knows its name.
    if (!session && !service.empty()) {
        for (const auto& [address, at] : Resolve(service + L"._ayime._tcp.local"))
            if (!session) session = attempt(address, at);
    }
    SecureZeroMemory(key.data(), key.size());
    return session;
}

void SyncService::Close(Session& session) {
    if (session.socket == INVALID_SOCKET) return;
    {
        std::lock_guard lock(mutex_);
        connections_.erase(session.socket);
    }
    closesocket(session.socket);
    session.socket = INVALID_SOCKET;
    if (active_.fetch_sub(1) == 1) activeCv_.notify_all();
}

// Everything there is to exchange with another computer, for as long as the connection holds.
bool SyncService::TalkTo(const std::string& id, uint64_t run) {
    std::unique_ptr<Session> session = Open(id, run);
    if (!session) return false;
    uint64_t toldMembers = 0, toldAi = 0;
    double theirMembers = 0, theirAi = 0;   // versions there
    auto number = [](const json::Value& v, const char* field) { return v.get(field) ? v.get(field)->asNumber(0) : 0; };
    bool clipboard = false, dictionary = false, ai = false, settings = false, talked = false, strange = false;
    for (;;) {
        json::Value answer;
        uint64_t aiVersion = 0;
        std::string members, clips;
        Options options;
        bool wordsDue = false;
        {
            std::lock_guard lock(mutex_);
            Device* d = Find(id);
            if (run_ != run || !d || !d->m.Active()) break;
            options = options_;
            if (toldMembers != membersVersion_) {
                toldMembers = membersVersion_;
                members = MembersJson();
            }
            aiVersion = aiVersion_;
            if (talked) d->lastSeen = Now();
            strange = std::any_of(devices_.begin(), devices_.end(), [&](const Device& o) { return o.m.id != id && o.m.kind == "pc" && o.m.Active() && o.lastSeen == 0; });
            wordsDue = Now() - d->dictTime > kWordsEvery && Now() - d->dictTried > kWordsRetry;
        }
        if (!members.empty()) {
            if (!Ask(*session, "{\"op\":\"ping\",\"members\":" + members + (strange ? ",\"strange\":true}" : "}"), answer)) break;
            auto flag = [&](const char* name) { return answer.get(name) && answer.get(name)->asBool(false); };
            clipboard = flag("clipboard");
            dictionary = flag("dictionary");
            ai = flag("ai");
            settings = flag("sharesSettings");
            theirMembers = number(answer, "mv");
            talked = true;
            if (answer.get("members")) {
                std::lock_guard lock(mutex_);
                const bool settled = toldMembers == membersVersion_;
                Hear(*answer.get("members"), id);
                Keep(answer.get("intro"), id);
                if (settled) toldMembers = membersVersion_;   // it already knows what it told
            }
            changed_.notify_all();
        }
        if (((options.ai && ai) || (options.dictionary && dictionary) || (options.settings && settings)) && toldAi != aiVersion) {
            toldAi = aiVersion;
            json::Value mine;
            json::Parse(ShareSettings(json::Obj(), options), mine);
            mine.object["op"] = json::Str("ai.sync");
            if (!Ask(*session, json::Dump(mine), answer)) break;
            theirAi = number(answer, "av");
            ShareSettings(answer, options);
            std::lock_guard lock(mutex_);
            if (Device* d = Find(id)) d->account = answer.get("account") && answer.get("account")->asBool(false);
            accountElsewhere_ = std::any_of(devices_.begin(), devices_.end(), [](const Device& o) { return o.account && o.m.Active(); });
        }
        if (options.dictionary && dictionary && wordsDue && !SyncWords(*session, id)) break;

        if (!options.clipboard || !clipboard) {
            std::unique_lock lock(mutex_);
            changed_.wait_for(lock, std::chrono::seconds(20), [&] { return run_ != run || membersVersion_ != toldMembers || aiVersion_ != aiVersion; });
            if (membersVersion_ == toldMembers) toldMembers = 0;   // also tells whether it is still there
            continue;
        }
        json::Value wanted;
        group::Clip forClipboard;
        for (int round = 0; round < 2; ++round) {
            std::string have, items;
            {
                std::lock_guard lock(mutex_);
                for (const auto& c : clips_.items()) {
                    have += (have.empty() ? "" : ",") + json::Quote(c.id) + ":" + Num(c.time);
                    for (const auto& want : wanted.array)
                        if (want.string == c.id) items += (items.empty() ? "" : ",") + ClipJson(c);
                }
            }
            if (round && items.empty()) break;
            const double wait = round ? 0 : double(kPeerWait.count());
            if (!Ask(*session, "{\"op\":\"clip.sync\",\"have\":{" + have + "},\"items\":[" + items + "],\"wait\":" + Num(wait) + ",\"mv\":" + Num(theirMembers) + ",\"av\":" + Num(theirAi) + "}", answer)) {
                Close(*session);
                return talked;
            }
            if (answer.get("items")) {
                std::lock_guard lock(mutex_);
                TakeClips(*answer.get("items"), forClipboard);
            }
            changed_.notify_all();
            wanted = answer.get("want") ? *answer.get("want") : json::Arr();
            if (number(answer, "mv") != theirMembers) toldMembers = 0;
            if (theirAi && number(answer, "av") != theirAi) toldAi = 0;
        }
        if (!forClipboard.text.empty()) Deliver(forClipboard);
        if (answer.get("error")) clipboard = false;   // switched off there; asked again later
    }
    Close(*session);
    return talked;
}

bool SyncService::SyncWords(Session& session, const std::string& id) {
    {
        std::lock_guard lock(mutex_);
        if (Device* d = Find(id)) d->dictTried = Now();
    }
    json::Value answer;
    if (!Ask(session, "{\"op\":\"dict.get\"}", answer)) return false;
    if (answer.get("error") || HandleDictPut(id, answer, false) != "{\"ok\":true}") return true;
    std::string mine = HandleDictGet();   // merges and exports
    const std::string start = "{\"ok\":true,";
    if (mine.compare(0, start.size(), start) != 0) return true;
    mine.replace(0, start.size(), "{\"op\":\"dict.put\",");
    return Ask(session, mine, answer);
}

// Only what this computer is willing to share, in both directions.
std::string SyncService::ShareSettings(json::Value remote, const Options& options) {
    const auto keep = [&](json::Value& v) {
        if (!options.ai)
            for (const char* field : {"services", "prefs", "account"}) v.object.erase(field);
        if (!options.dictionary)
            for (const char* field : {"cloud", "clouds"}) v.object.erase(field);
        if (!options.settings) v.object.erase("settings");
    };
    keep(remote);
    json::Value mine;
    json::Parse(host_.AiSync(remote), mine);
    keep(mine);
    return json::Dump(mine);
}

std::string SyncService::Name() const {
    std::lock_guard lock(mutex_);
    return SelfName();
}

void SyncService::AiChanged() {
    {
        std::lock_guard lock(mutex_);
        ++aiVersion_;
    }
    changed_.notify_all();
}

std::string SyncService::TranslateElsewhere(const std::string& text, const std::string& target) {
    std::vector<std::string> ids;
    uint64_t run = 0;
    {
        std::lock_guard lock(mutex_);
        run = run_;
        for (const auto& d : devices_)
            if (d.account && d.m.Active()) ids.push_back(d.m.id);
    }
    for (const auto& id : ids) {
        std::unique_ptr<Session> session = Open(id, run);
        if (!session) continue;
        json::Value answer;
        const bool answered = Ask(*session, "{\"op\":\"ai.translate\",\"service\":\"chatgpt\",\"target\":" + json::Quote(target) +
                                                ",\"text\":" + json::Quote(text) + "}", answer);
        Close(*session);
        if (answered) return json::Dump(answer);
    }
    return {};
}

// ---------------------------------------------------------------- control channel

std::string SyncService::StatusJson() {
    std::lock_guard lock(mutex_);
    auto labels = Labels();
    std::string devices;
    for (const auto& d : devices_) {
        if (!d.m.Active()) continue;
        devices += (devices.empty() ? "" : ",");
        const bool online = std::any_of(connections_.begin(), connections_.end(), [&](const auto& c) { return c.second == d.m.id; });
        devices += "{\"id\":" + json::Quote(d.m.id) + ",\"name\":" + json::Quote(labels[d.m.id]) + ",\"given\":" + json::Quote(d.m.given) +
                   ",\"auto\":" + json::Quote(d.m.name) + ",\"kind\":" + json::Quote(d.m.kind) +
                   ",\"online\":" + (online ? "true" : "false") + ",\"lastSeen\":" + Num(d.lastSeen) + ",\"dictTime\":" + Num(d.dictTime) + ",\"dictWords\":" + Num(d.dictWords) + "}";
    }
    std::string addresses;
    for (const auto& a : LanAddresses()) addresses += (addresses.empty() ? "" : ",") + json::Quote(a);

    std::string pairing = "{\"active\":false";
    const auto now = std::chrono::steady_clock::now();
    if (!pairing_.secret.empty() && now < pairing_.expires) {
        const auto left = std::chrono::duration_cast<std::chrono::seconds>(pairing_.expires - now).count();
        pairing = "{\"active\":true,\"url\":" + json::Quote(pairing_.url) + ",\"expiresIn\":" + Num(double(left));
    }
    std::string joined;
    for (const auto& name : pairing_.joined) joined += (joined.empty() ? "" : ",") + json::Quote(name);
    pairing += ",\"joined\":[" + joined + "]}";
    const bool removed = !self_.Active() && !devices.empty();   // on another device

    return std::string("{\"ok\":true,\"enabled\":") + (options_.enabled ? "true" : "false") +
           ",\"listening\":" + (listener_ != kNoSocket ? "true" : "false") + ",\"port\":" + Num(port_) +
           ",\"name\":" + json::Quote(SelfName()) + ",\"given\":" + json::Quote(self_.given) + ",\"auto\":" + json::Quote(pcName_) + ",\"addresses\":[" + addresses + "],\"words\":" + Num(ownWords_) + ",\"devices\":[" + devices +
           "],\"removed\":" + (removed ? "true" : "false") + ",\"pairing\":" + pairing + "}";
}

void SyncService::NewCode() {
    if (!pairing_.secret.empty()) SecureZeroMemory(pairing_.secret.data(), pairing_.secret.size());
    pairing_.secret = crypto::Random(32);
    pairing_.expires = std::chrono::steady_clock::now() + kPairingLifetime;
    std::string addresses;
    for (const auto& a : LanAddresses()) addresses += (addresses.empty() ? "" : ",") + a;
    pairing_.url = "ayime://pair?v=1&id=" + pcId_ + "&n=" + PercentEncode(SelfName()) +
                   "&sn=" + PercentEncode(ActiveServiceName()) +
                   "&a=" + addresses + "&p=" + Num(port_) + "&s=" + crypto::Base64(pairing_.secret, true);
}

std::string SyncService::BeginPairing() {
    {
        std::lock_guard lock(mutex_);
        if (listener_ == kNoSocket) return Error("disabled");
        const bool goesOn = !pairing_.secret.empty();   // the window is still open, its code was too old
        const std::vector<std::string> joined = goesOn ? pairing_.joined : std::vector<std::string>();
        NewCode();
        pairing_.joined = joined;
    }
    return StatusJson();
}

std::string SyncService::CancelPairing() {
    {
        std::lock_guard lock(mutex_);
        if (!pairing_.secret.empty()) SecureZeroMemory(pairing_.secret.data(), pairing_.secret.size());
        pairing_ = Pairing();
    }
    return StatusJson();
}

std::string SyncService::RemoveDevice(const std::string& id) {
    {
        std::lock_guard lock(mutex_);
        if (Device* d = Find(id); d && d->m.Active()) {
            d->m.removed = std::max(NowMs(), d->m.joined + 1);   // the others hear of it
            Forget(*d);
            ++membersVersion_;
            Save();
        }
    }
    changed_.notify_all();
    return StatusJson();
}

std::string SyncService::RenameDevice(const std::string& id, const std::string& name) {
    const size_t first = name.find_first_not_of(" \t\r\n"), last = name.find_last_not_of(" \t\r\n");
    const std::string given = first == std::string::npos ? "" : CleanName(name.substr(first, last - first + 1));
    {
        std::lock_guard lock(mutex_);
        Device* d = Find(id);
        group::Member* m = id.empty() || id == pcId_ ? &self_ : d && d->m.Active() ? &d->m : nullptr;
        if (m && m->given != given) {
            m->given = given;
            m->named = std::max(NowMs(), m->named + 1);   // the others take it over, the device itself too
            ++membersVersion_;
            Save();
        }
    }
    changed_.notify_all();
    return StatusJson();
}

// ---------------------------------------------------------------- DNS-SD

void SyncService::Register(uint16_t port) {
    const std::wstring host = Utf8ToWide(pcName_);
    const std::wstring label = TruncateUtf8Bytes(L"AY-IME " + host, 63);
    {
        std::lock_guard lock(mutex_);
        serviceName_ = label;
        registeredName_.clear();
    }
    const std::wstring full = label + L"._ayime._tcp.local";
    const std::wstring hostFqdn = host + L".local";
    const std::wstring id = Utf8ToWide(pcId_);
    PCWSTR keys[] = {L"id", L"v"};
    PCWSTR values[] = {id.c_str(), L"1"};
    PDNS_SERVICE_INSTANCE instance = DnsServiceConstructInstance(full.c_str(), hostFqdn.c_str(), nullptr, nullptr, port,
                                                                 0, 0, 2, const_cast<PCWSTR*>(keys),
                                                                 const_cast<PCWSTR*>(values));
    if (!instance) return;
    registerRequest_ = DNS_SERVICE_REGISTER_REQUEST{};
    registerRequest_.Version = DNS_QUERY_REQUEST_VERSION1;
    registerRequest_.InterfaceIndex = 0;
    registerRequest_.pServiceInstance = instance;
    registerRequest_.pRegisterCompletionCallback = &SyncService::OnRegistered;
    registerRequest_.pQueryContext = this;
    registerRequest_.unicastEnabled = FALSE;
    registerCancel_ = DNS_SERVICE_CANCEL{};
    const bool pending = DnsServiceRegister(&registerRequest_, &registerCancel_) == DNS_REQUEST_PENDING;
    if (!pending) {
        DnsServiceFreeInstance(instance);
        return;
    }
    std::lock_guard lock(mutex_);
    instance_ = instance;
    registered_ = true;
}

void WINAPI SyncService::OnRegistered(DWORD status, PVOID context, PDNS_SERVICE_INSTANCE instance) {
    auto self = static_cast<SyncService*>(context);
    if (status == ERROR_SUCCESS && instance && instance->pszInstanceName) {
        std::wstring name = instance->pszInstanceName;
        const size_t dot = name.find(L"._ayime.");
        if (dot != std::wstring::npos) name.resize(dot);
        std::lock_guard lock(self->mutex_);
        self->registeredName_ = name;
    }
}

void WINAPI SyncService::OnDeregistered(DWORD, PVOID context, PDNS_SERVICE_INSTANCE) {
    auto* ctx = static_cast<DeregisterContext*>(context);
    if (!ctx) return;
    if (ctx->event) SetEvent(ctx->event);
    ctx->Release();
}

void SyncService::Deregister() {
    PDNS_SERVICE_INSTANCE instance = nullptr;
    bool registered = false;
    {
        std::lock_guard lock(mutex_);
        instance = instance_;
        registered = registered_;
        instance_ = nullptr;
        registered_ = false;
    }
    if (!instance) return;
    if (!registered) {
        DnsServiceFreeInstance(instance);
        return;
    }
    DnsServiceRegisterCancel(&registerCancel_);
    auto* ctx = new DeregisterContext();
    ctx->event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    ctx->instance = instance;
    ctx->request.Version = DNS_QUERY_REQUEST_VERSION1;
    ctx->request.InterfaceIndex = 0;
    ctx->request.pServiceInstance = instance;
    ctx->request.pRegisterCompletionCallback = &SyncService::OnDeregistered;
    ctx->request.pQueryContext = ctx;
    ctx->request.unicastEnabled = FALSE;
    if (DnsServiceDeRegister(&ctx->request, nullptr) == DNS_REQUEST_PENDING) {
        if (ctx->event) WaitForSingleObject(ctx->event, 2000);
        ctx->Release();   // callback holds the second ref and frees when done
    } else {
        // Callback will not fire; drop both refs immediately.
        ctx->refs.store(1);
        ctx->Release();
    }
}

}  // namespace ayime
