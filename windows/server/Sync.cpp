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
constexpr size_t kMaxClips = 20;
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
constexpr char kSessionInfo[] = "AY-IME session v1";

double Now() {
    using namespace std::chrono;
    return double(duration_cast<seconds>(system_clock::now().time_since_epoch()).count());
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
    Bytes c2s, s2c;
    uint64_t recvCounter = 0, sendCounter = 0;
    bool authFailed = false;

    ~Session() {
        if (!pairSecret.empty()) SecureZeroMemory(pairSecret.data(), pairSecret.size());
        if (!c2s.empty()) SecureZeroMemory(c2s.data(), c2s.size());
        if (!s2c.empty()) SecureZeroMemory(s2c.data(), s2c.size());
    }

    bool Read(std::string& plain) {
        Bytes frame, out;
        if (ReadFrame(socket, frame, kMaxFrame + crypto::kTagSize, std::chrono::seconds(120)) != ReadStatus::Ok)
            return false;
        uint8_t nonce[crypto::kNonceSize];
        CounterNonce(recvCounter++, nonce);
        if (!crypto::Open(c2s, nonce, frame.data(), frame.size(), out)) {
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
        if (!crypto::Seal(s2c, nonce, reinterpret_cast<const uint8_t*>(plain.data()), plain.size(), sealed)) return false;
        return WriteFrame(socket, sealed.data(), sealed.size());
    }
};

// ---------------------------------------------------------------- lifetime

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
            if (!d.key.empty()) SecureZeroMemory(d.key.data(), d.key.size());
        }
        devices_.clear();
        if (winsock_ && active_ == 0) {
            WSACleanup();
            winsock_ = false;
        }
    }
}

void SyncService::Apply(const Options& options) {
    std::unique_lock lock(mutex_);
    options_ = options;
    if (!options.clipboard || !options.enabled) clips_.clear();
    if (options.enabled) {
        if (listener_ == kNoSocket && StartListening()) {
            const uint16_t port = port_;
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
        if (auto v = root.get("pcId")) pcId_ = v->asString("");
        if (auto v = root.get("words")) ownWords_ = v->asNumber(0);
        if (auto list = root.get("devices"); list && list->type == json::Value::Type::Array) {
            for (const auto& item : list->array) {
                Device d;
                if (auto v = item.get("id")) d.id = v->asString("");
                if (auto v = item.get("name")) d.name = v->asString("");
                if (auto v = item.get("installation")) d.installation = v->asString("");
                if (auto v = item.get("lastSeen")) d.lastSeen = v->asNumber(0);
                if (auto v = item.get("dictTime")) d.dictTime = v->asNumber(0);
                if (auto v = item.get("dictWords")) d.dictWords = v->asNumber(0);
                Bytes blob;
                if (auto v = item.get("key"); v && crypto::FromBase64(v->asString(""), blob)) crypto::Unprotect(blob, d.key);
                if (ValidId(d.id) && d.key.size() == crypto::kKeySize) devices_.push_back(std::move(d));
            }
        }
    }
    if (!ValidId(pcId_)) {
        pcId_ = crypto::Hex(crypto::Random(16));
        Save();
    }
}

void SyncService::Save() {
    std::string out = "{\n  \"pcId\": " + json::Quote(pcId_) + ",\n  \"words\": " + Num(ownWords_) + ",\n  \"devices\": [";
    bool first = true;
    for (const auto& d : devices_) {
        Bytes blob;
        if (!crypto::Protect(d.key, blob)) continue;
        out += first ? "\n" : ",\n";
        first = false;
        out += "    {\"id\": " + json::Quote(d.id) + ", \"name\": " + json::Quote(d.name) +
               ", \"installation\": " + json::Quote(d.installation) + ", \"lastSeen\": " + Num(d.lastSeen) +
               ", \"dictTime\": " + Num(d.dictTime) + ", \"dictWords\": " + Num(d.dictWords) +
               ", \"key\": " + json::Quote(crypto::Base64(blob)) + "}";
    }
    out += first ? "]\n}\n" : "\n  ]\n}\n";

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
SOCKET Listen(int family, uint16_t& port) {
    SOCKET s = WSASocketW(family, SOCK_STREAM, IPPROTO_TCP, nullptr, 0, WSA_FLAG_OVERLAPPED | WSA_FLAG_NO_HANDLE_INHERIT);
    if (s == INVALID_SOCKET) return s;
    DWORD off = 0, on = 1;
    if (family == AF_INET6) setsockopt(s, IPPROTO_IPV6, IPV6_V6ONLY, reinterpret_cast<const char*>(&off), sizeof off);
    setsockopt(s, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, reinterpret_cast<const char*>(&on), sizeof on);

    sockaddr_storage addr{};   // all zero: any address
    addr.ss_family = ADDRESS_FAMILY(family);
    int len = family == AF_INET6 ? int(sizeof(sockaddr_in6)) : int(sizeof(sockaddr_in));
    auto* any = reinterpret_cast<sockaddr*>(&addr);
    SS_PORT(&addr) = htons(kDefaultPort);
    bool bound = bind(s, any, len) == 0;
    if (!bound) {
        SS_PORT(&addr) = 0;   // default port taken: let the system choose
        bound = bind(s, any, len) == 0;
    }
    if (!bound || listen(s, 16) != 0) {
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
    // Both IP versions on one socket; IPv4 alone where IPv6 is switched off.
    SOCKET s = Listen(AF_INET6, port_);
    if (s == INVALID_SOCKET) s = Listen(AF_INET, port_);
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
        // Sockets in the map are still open: Serve() removes them before closing.
        for (const auto& [sock, _] : connections_) shutdown(sock, SD_BOTH);
    }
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

    auto reject = [&](const char* code) {
        const std::string reply = std::string("{\"v\":1,\"error\":\"") + code + "\"}";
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
            auto it = std::find_if(devices_.begin(), devices_.end(), [&](const Device& d) { return d.id == id; });
            if (it == devices_.end()) return reject("unpaired");
            deviceKey = it->key;
            session.deviceName = it->name;
        }
    }
    if (deviceKey.size() != crypto::kKeySize) return HandshakeResult::Failed;

    const Bytes nonceS = crypto::Random(16);
    const std::string reply = "{\"v\":1,\"id\":" + json::Quote(pcId_) + ",\"nonce\":" + json::Quote(crypto::Base64(nonceS)) + "}";
    if (!WriteFrame(session.socket, reinterpret_cast<const uint8_t*>(reply.data()), reply.size())) {
        SecureZeroMemory(deviceKey.data(), deviceKey.size());
        return HandshakeResult::Failed;
    }

    Bytes salt = nonceC;
    salt.insert(salt.end(), nonceS.begin(), nonceS.end());
    Bytes keys = crypto::Hkdf(deviceKey, salt, kSessionInfo, 64);
    SecureZeroMemory(deviceKey.data(), deviceKey.size());
    if (keys.size() != 64) return HandshakeResult::Failed;
    session.c2s.assign(keys.begin(), keys.begin() + 32);
    session.s2c.assign(keys.begin() + 32, keys.end());
    SecureZeroMemory(keys.data(), keys.size());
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
        std::string serviceName;
        {
            std::lock_guard lock(mutex_);
            if (pairing_.secret.empty() || !crypto::Equal(pairing_.secret, session.pairSecret) ||
                std::chrono::steady_clock::now() > pairing_.expires)
                return Error("no-pairing");
            key = crypto::Hkdf(pairing_.secret, crypto::BytesOf(kPairSalt), pcId_ + "|" + session.deviceId, crypto::kKeySize);
            SecureZeroMemory(pairing_.secret.data(), pairing_.secret.size());
            pairing_.secret.clear();   // one use only
            pairing_.pairedName = name;
            devices_.erase(std::remove_if(devices_.begin(), devices_.end(),
                                          [&](Device& d) {
                                              if (d.id != session.deviceId) return false;
                                              if (!d.key.empty()) SecureZeroMemory(d.key.data(), d.key.size());
                                              return true;
                                          }),
                           devices_.end());
            Device d;
            d.id = session.deviceId;
            d.name = name;
            d.key = std::move(key);
            d.lastSeen = Now();
            devices_.push_back(std::move(d));
            port = port_;
            serviceName = ActiveServiceName();
            Save();
        }
        if (!session.pairSecret.empty()) {
            SecureZeroMemory(session.pairSecret.data(), session.pairSecret.size());
            session.pairSecret.clear();
        }
        session.pairing = false;
        session.deviceName = name;
        host_.OnPaired(name);
        std::string addresses;
        for (const auto& a : LanAddresses()) addresses += (addresses.empty() ? "" : ",") + json::Quote(a);
        return "{\"ok\":true,\"name\":" + json::Quote(pcName_) + ",\"port\":" + Num(port) +
               ",\"serviceName\":" + json::Quote(serviceName) + ",\"addresses\":[" + addresses + "]}";
    }

    Options options;
    uint16_t port = 0;
    std::string serviceName;
    {
        std::lock_guard lock(mutex_);
        auto it = std::find_if(devices_.begin(), devices_.end(),
                               [&](const Device& d) { return d.id == session.deviceId; });
        if (it == devices_.end()) return {};   // device was revoked while connected
        it->lastSeen = Now();
        options = options_;
        port = port_;
        serviceName = ActiveServiceName();
    }

    if (op == "ping") {
        std::string addresses;
        for (const auto& a : LanAddresses()) addresses += (addresses.empty() ? "" : ",") + json::Quote(a);
        return "{\"ok\":true,\"name\":" + json::Quote(pcName_) + ",\"port\":" + Num(port) +
               ",\"serviceName\":" + json::Quote(serviceName) + ",\"clipboard\":" + (options.clipboard ? "true" : "false") +
               ",\"dictionary\":" + (options.dictionary ? "true" : "false") + ",\"ai\":" + (options.ai ? "true" : "false") +
               ",\"addresses\":[" + addresses + "]}";
    }

    if (op == "clip.get") {
        if (!options.clipboard) return Error("disabled");
        const double after = req.get("after") ? req.get("after")->asNumber(0) : 0;
        std::lock_guard lock(mutex_);
        std::string items;
        for (const auto& c : clips_) {   // newest first
            if (double(c.seq) <= after) break;
            items += (items.empty() ? "" : ",");
            items += "{\"seq\":" + Num(double(c.seq)) + ",\"text\":" + json::Quote(c.text) + ",\"time\":" + Num(c.time) +
                     ",\"from\":" + json::Quote(c.from) + "}";
        }
        return "{\"ok\":true,\"seq\":" + Num(double(clipSeq_)) + ",\"items\":[" + items + "]}";
    }

    if (op == "clip.put") {
        if (!options.clipboard) return Error("disabled");
        const std::string clip = req.get("text") ? req.get("text")->asString("") : "";
        if (clip.empty() || clip.size() > kMaxClipBytes) return Error("bad-request");
        host_.SetClipboardText(Utf8ToWide(clip), session.deviceId, session.deviceName);
        return "{\"ok\":true}";
    }

    if (op == "dict.get") {
        if (!options.dictionary) return Error("disabled");
        return HandleDictGet();
    }

    if (op == "dict.put") {
        if (!options.dictionary) return Error("disabled");
        const std::string installation = req.get("installation") ? req.get("installation")->asString("") : "";
        std::vector<std::pair<std::string, Bytes>> files;
        auto list = req.get("files");
        if (!list || list->type != json::Value::Type::Array || list->array.size() > kMaxDictFiles) return Error("bad-request");
        uintmax_t totalBytes = 0;
        for (const auto& f : list->array) {
            const std::string name = f.get("name") ? f.get("name")->asString("") : "";
            Bytes data;
            if (!ValidDictFileName(name) || !f.get("data") || !crypto::FromBase64(f.get("data")->asString(""), data) ||
                data.size() > kMaxDictFileBytes || totalBytes + data.size() > kMaxDictTotalBytes)
                return Error("bad-request");
            totalBytes += data.size();
            files.emplace_back(name, std::move(data));
        }
        return HandleDictPut(session, installation, files);
    }

    if (op == "ai.sync" || op == "ai.translate") {
        if (!options.ai) return Error("disabled");
        return op == "ai.sync" ? host_.AiSync(req) : host_.AiTranslate(req);
    }

    return Error("unknown");
}

std::string SyncService::OwnInstallationId() const {
    std::ifstream file(host_.RimeUserDir() / L"installation.yaml");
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

std::string SyncService::HandleDictGet() {
    // Merge whatever devices sent earlier and export a fresh snapshot of our own.
    if (!host_.SyncUserData(std::chrono::seconds(90))) return Error("busy");
    const std::string installation = OwnInstallationId();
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

std::string SyncService::HandleDictPut(Session& session, const std::string& installation,
                                       const std::vector<std::pair<std::string, Bytes>>& files) {
    if (!ValidId(installation) || installation == OwnInstallationId()) return Error("bad-request");
    {
        std::lock_guard lock(mutex_);
        for (const auto& d : devices_) {
            if (d.id != session.deviceId && !d.installation.empty() && d.installation == installation)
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
        for (auto& d : devices_) {
            if (d.id != session.deviceId) continue;
            d.installation = installation;
            d.dictTime = Now();
            d.dictWords = words;
        }
        Save();
    }
    host_.RequestUserSync();
    return "{\"ok\":true}";
}

// ---------------------------------------------------------------- clipboard

void SyncService::AddClip(const std::string& text, const std::string& fromId) {
    if (text.empty() || text.size() > kMaxClipBytes) return;
    std::lock_guard lock(mutex_);
    if (!options_.enabled || !options_.clipboard) return;
    if (!clips_.empty() && clips_.front().text == text) return;
    clips_.push_front(Clip{++clipSeq_, text, Now(), fromId});
    while (clips_.size() > kMaxClips) clips_.pop_back();
}

// ---------------------------------------------------------------- control channel

std::string SyncService::StatusJson() {
    std::lock_guard lock(mutex_);
    std::string devices;
    for (const auto& d : devices_) {
        devices += (devices.empty() ? "" : ",");
        devices += "{\"id\":" + json::Quote(d.id) + ",\"name\":" + json::Quote(d.name) + ",\"lastSeen\":" + Num(d.lastSeen) +
                   ",\"dictTime\":" + Num(d.dictTime) + ",\"dictWords\":" + Num(d.dictWords) + "}";
    }
    std::string addresses;
    for (const auto& a : LanAddresses()) addresses += (addresses.empty() ? "" : ",") + json::Quote(a);

    std::string pairing = "{\"active\":false";
    const auto now = std::chrono::steady_clock::now();
    if (!pairing_.secret.empty() && now < pairing_.expires) {
        const auto left = std::chrono::duration_cast<std::chrono::seconds>(pairing_.expires - now).count();
        pairing = "{\"active\":true,\"url\":" + json::Quote(pairing_.url) + ",\"expiresIn\":" + Num(double(left));
    }
    if (!pairing_.pairedName.empty()) pairing += ",\"paired\":" + json::Quote(pairing_.pairedName);
    pairing += "}";

    return std::string("{\"ok\":true,\"enabled\":") + (options_.enabled ? "true" : "false") +
           ",\"listening\":" + (listener_ != kNoSocket ? "true" : "false") + ",\"port\":" + Num(port_) +
           ",\"name\":" + json::Quote(pcName_) + ",\"addresses\":[" + addresses + "],\"words\":" + Num(ownWords_) + ",\"devices\":[" + devices +
           "],\"pairing\":" + pairing + "}";
}

std::string SyncService::BeginPairing() {
    {
        std::lock_guard lock(mutex_);
        if (listener_ == kNoSocket) return Error("disabled");
        if (!pairing_.secret.empty()) SecureZeroMemory(pairing_.secret.data(), pairing_.secret.size());
        pairing_ = Pairing();
        pairing_.secret = crypto::Random(32);
        pairing_.expires = std::chrono::steady_clock::now() + kPairingLifetime;
        std::string addresses;
        for (const auto& a : LanAddresses()) addresses += (addresses.empty() ? "" : ",") + a;
        pairing_.url = "ayime://pair?v=1&id=" + pcId_ + "&n=" + PercentEncode(pcName_) +
                       "&sn=" + PercentEncode(ActiveServiceName()) +
                       "&a=" + addresses + "&p=" + Num(port_) + "&s=" + crypto::Base64(pairing_.secret, true);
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
        auto it = std::find_if(devices_.begin(), devices_.end(), [&](const Device& d) { return d.id == id; });
        if (it != devices_.end()) {
            if (!it->key.empty()) SecureZeroMemory(it->key.data(), it->key.size());
            devices_.erase(it);
            Save();
        }
        // Immediately terminate any live sockets belonging to the revoked device.
        for (const auto& [sock, devId] : connections_) {
            if (devId == id) shutdown(sock, SD_BOTH);
        }
    }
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
