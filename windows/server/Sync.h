// LAN sync hub: pairing, encrypted TCP service, clipboard history and
// user-dictionary exchange with the iOS edition. Protocol: docs/SYNC.md.
#pragma once

#include <windows.h>
#include <windns.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <filesystem>
#include <map>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "Crypto.h"
#include "Json.h"

namespace ayime {

// What the sync service needs from the rest of the server.
class SyncHost {
public:
    virtual ~SyncHost() = default;
    // Runs librime's sync_user_data (export own snapshot, merge the others). Blocks.
    virtual bool SyncUserData(std::chrono::seconds timeout) = 0;
    // Same, in the background.
    virtual void RequestUserSync() = 0;
    virtual std::filesystem::path RimeUserDir() const = 0;
    // Puts text on the Windows clipboard (called from a network thread).
    virtual void SetClipboardText(const std::wstring& text, const std::string& fromId, const std::string& fromName) = 0;
    // A new device finished pairing.
    virtual void OnPaired(const std::string& name) = 0;
    // AI translation: exchanges services and preferences, and translates for a device. JSON answers.
    virtual std::string AiSync(const json::Value& remote) = 0;
    virtual std::string AiTranslate(const json::Value& request) = 0;
};

class SyncService {
public:
    struct Options {
        bool enabled = false;
        bool clipboard = true;
        bool dictionary = true;
        bool ai = true;
    };

    explicit SyncService(SyncHost& host);
    ~SyncService();
    SyncService(const SyncService&) = delete;
    SyncService& operator=(const SyncService&) = delete;

    // Starts or stops the listener to match the settings.
    void Apply(const Options& options);
    Options Current() const;
    void Shutdown();

    // A new clipboard text on this PC (fromId: device that sent it, empty for local copies).
    void AddClip(const std::string& text, const std::string& fromId);

    // Control channel (settings app). Each returns a JSON object.
    std::string StatusJson();
    std::string BeginPairing();
    std::string CancelPairing();
    std::string RemoveDevice(const std::string& id);

private:
    struct Device {
        std::string id;
        std::string name;
        crypto::Bytes key;
        std::string installation;   // Rime installation id of the device
        double lastSeen = 0;
        double dictTime = 0;        // when its personal words last arrived here
        double dictWords = 0;
    };
    struct Pairing {
        crypto::Bytes secret;
        std::chrono::steady_clock::time_point expires;
        std::string url;
        std::string pairedName;   // set once a device used it
    };
    struct Clip {
        uint64_t seq = 0;
        std::string text;
        double time = 0;
        std::string from;
    };
    struct PeerFailures {
        int count = 0;
        std::chrono::steady_clock::time_point window{};
    };
    struct Session;
    enum class HandshakeResult { Ok, ClosedEmpty, Failed };

    void Load();
    void Save();   // requires mutex_
    bool StartListening();   // requires mutex_
    void StopListening();    // requires mutex_ not held
    // Sockets are SOCKET values; the header stays free of winsock2.h.
    using Socket = uintptr_t;
    static constexpr Socket kNoSocket = ~Socket(0);
    void AcceptLoop(Socket listener);
    void Serve(Socket s, std::string peer);
    HandshakeResult Handshake(Session& session);
    std::string HandleRequest(Session& session, const std::string& request);
    std::string HandleDictGet();
    std::string HandleDictPut(Session& session, const std::string& installation, const std::vector<std::pair<std::string, crypto::Bytes>>& files);
    std::string ActiveServiceName() const;   // requires mutex_

    void Register(uint16_t port);
    void Deregister();
    static void WINAPI OnRegistered(DWORD status, PVOID context, PDNS_SERVICE_INSTANCE instance);
    static void WINAPI OnDeregistered(DWORD status, PVOID context, PDNS_SERVICE_INSTANCE instance);

    std::string OwnInstallationId() const;

    SyncHost& host_;
    mutable std::mutex mutex_;
    std::condition_variable activeCv_;
    Options options_;
    std::string pcId_;
    std::string pcName_;
    std::vector<Device> devices_;
    double ownWords_ = 0;        // personal words in the last snapshot of this computer
    Pairing pairing_;
    std::deque<Clip> clips_;
    uint64_t clipSeq_ = 0;

    Socket listener_ = kNoSocket;
    uint16_t port_ = 0;
    std::thread acceptThread_;
    std::map<Socket, std::string> connections_;  // socket -> authenticated deviceId (empty before auth)
    std::map<std::string, int> unauthByPeer_;
    std::map<std::string, PeerFailures> failuresByPeer_;
    std::atomic<int> active_{0};
    bool winsock_ = false;

    std::wstring serviceName_;
    std::wstring registeredName_;
    PDNS_SERVICE_INSTANCE instance_ = nullptr;
    DNS_SERVICE_REGISTER_REQUEST registerRequest_{};
    DNS_SERVICE_CANCEL registerCancel_{};
    bool registered_ = false;
};

}  // namespace ayime
