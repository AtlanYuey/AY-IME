// LAN sync. This computer is one device of a group in which every device talks to every other
// one: pairing, the encrypted TCP service, the connections to other computers, copied texts,
// personal dictionaries and AI settings. Protocol: docs/SYNC.md.
#pragma once

#include <windows.h>
#include <windns.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <filesystem>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <vector>

#include "Crypto.h"
#include "Group.h"
#include "Json.h"

namespace ayime {

// What the sync service needs from the rest of the server.
// The name of this computer's dictionary in the folder `sync`; empty while there is none.
std::string OwnInstallationId(const std::filesystem::path& userDir);

class SyncHost {
public:
    virtual ~SyncHost() = default;
    // Merges what the other devices sent and exports the own words (Snapshots.h), when nobody types.
    // Blocks.
    virtual bool SyncUserData(std::chrono::seconds timeout) = 0;
    // Same, in the background.
    virtual void RequestUserSync() = 0;
    virtual std::filesystem::path RimeUserDir() const = 0;
    // Puts text on the Windows clipboard (called from a network thread).
    virtual void SetClipboardText(const std::wstring& text, const std::string& fromName) = 0;
    // A new device finished pairing.
    virtual void OnPaired(const std::string& name) = 0;
    // Exchanges the settings, the AI services with their preferences and the cloud storages, and
    // translates for a device. JSON answers.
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
        bool settings = true;
    };

    explicit SyncService(SyncHost& host);
    ~SyncService();
    SyncService(const SyncService&) = delete;
    SyncService& operator=(const SyncService&) = delete;

    // Starts or stops the listener to match the settings.
    void Apply(const Options& options);
    Options Current() const;
    void Shutdown();

    // Text copied on this computer.
    void AddClip(const std::string& text);
    // Something else was copied: older texts of other devices must not replace it.
    void ClipboardTaken();
    std::string Name() const;   // of this computer, as the others see it
    // The settings, the AI services or the cloud storages of this computer changed.
    void AiChanged();
    // Who has the sync password of a cloud storage belongs to the same person: devices with a common
    // storage are one group, without a QR code.
    json::Value CloudMembers();
    void HearFromCloud(const json::Value& members);
    // Another computer of the group translates with its ChatGPT account. JSON as from
    // `ai.translate`; empty when there is none.
    std::string TranslateElsewhere(const std::string& text, const std::string& target);
    bool AccountElsewhere() const { return accountElsewhere_; }

    // Control channel (settings app). Each returns a JSON object.
    std::string StatusJson();
    std::string BeginPairing();
    std::string CancelPairing();
    std::string RemoveDevice(const std::string& id);
    // Any device can be renamed here, this computer too. An empty name: its own one again.
    std::string RenameDevice(const std::string& id, const std::string& name);

private:
    struct Device {
        group::Member m;
        crypto::Bytes pairKey;      // from the QR code; empty: another device introduced it
        std::string installation;   // Rime installation id of the device
        bool account = false;       // a computer that is signed in to ChatGPT
        double dictTried = 0;
        double lastSeen = 0;        // seconds since 1970, as below
        double dictTime = 0;        // when its personal words last arrived here
        double dictWords = 0;
    };
    struct Pairing {
        crypto::Bytes secret;
        std::chrono::steady_clock::time_point expires;
        std::string url;
        std::vector<std::string> joined;   // each code is for one device; the next one follows at once
    };
    // What a member gave this computer for another one that may never have heard of it.
    struct Ticket {
        std::string by;
        double joined = 0;
        std::string mac;   // base64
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
    std::string HandleClipSync(const json::Value& request, const std::string& deviceId);
    std::string HandleDictGet();
    std::string HandleDictPut(const std::string& deviceId, const json::Value& request, bool mergeNow);

    // The group. All of these require mutex_.
    Device* Find(const std::string& id);
    crypto::Bytes MemberKey(const group::Member& m) const;   // shared with any device whose public key we know
    void RefreshSelf();
    std::string ShareSettings(json::Value remote, const Options& options);
    std::string SelfName() const { return self_.given.empty() ? pcName_ : self_.given; }
    std::map<std::string, std::string> Labels() const;       // the names to show, this computer included
    std::string MembersJson();                               // "[…]", this computer included
    void Hear(const json::Value& members, const std::string& sender);
    bool Admit(const std::string& id, const json::Value& hello);   // a device that another one vouches for
    std::string Introductions(const std::string& id);        // ",\"intro\":{…}", what `id` can show to the others
    void Keep(const json::Value* intro, const std::string& by);
    void NewCode();                                          // for the next device that wants to join
    void Forget(Device& d);                                  // drops its keys and connections
    void StartPeers();
    bool TakeClips(const json::Value& items, group::Clip& forClipboard);

    void Deliver(const group::Clip& clip);                   // puts it on the Windows clipboard; mutex_ not held

    // Connections to the other computers.
    void PeerLoop(std::string id, uint64_t run);
    bool TalkTo(const std::string& id, uint64_t run);
    bool SyncWords(Session& session, const std::string& id);
    std::unique_ptr<Session> Open(const std::string& id, uint64_t run);
    void Close(Session& session);
    static bool Ask(Session& session, const std::string& request, json::Value& answer);
    std::string ActiveServiceName() const;   // requires mutex_

    void Register(uint16_t port);
    void Deregister();
    static void WINAPI OnRegistered(DWORD status, PVOID context, PDNS_SERVICE_INSTANCE instance);
    static void WINAPI OnDeregistered(DWORD status, PVOID context, PDNS_SERVICE_INSTANCE instance);


    SyncHost& host_;
    mutable std::mutex mutex_;
    std::condition_variable activeCv_;
    std::condition_variable changed_;    // copied texts, members, or the end of the service
    Options options_;
    std::string pcId_;
    std::string pcName_;
    crypto::Bytes privateKey_;
    group::Member self_;
    std::vector<Device> devices_;        // removed ones too, so that they stay out
    std::map<std::string, Ticket> tickets_;   // by the member they are for
    uint64_t membersVersion_ = 1;
    uint64_t aiVersion_ = 1;
    std::atomic<bool> accountElsewhere_{false};
    uint64_t run_ = 0;                   // another one since the service was last stopped
    std::set<std::string> peers_;        // computers that a PeerLoop looks after
    double ownWords_ = 0;        // personal words in the last snapshot of this computer
    Pairing pairing_;
    group::ClipLog clips_;
    double clipboardTime_ = 0;           // when the Windows clipboard got what it has, ms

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
