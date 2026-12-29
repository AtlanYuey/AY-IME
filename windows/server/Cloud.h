// The personal dictionary and the whole configuration in the user's own cloud storage, in as many
// places as there are, for devices that never meet in one network. docs/CLOUD.md
//
// The accounts (address, login, sync password) are encrypted for the Windows user and go to the
// paired devices like the AI settings do: for each storage, whoever changed it last wins.
#pragma once

#include <atomic>
#include <condition_variable>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "CloudDrive.h"
#include "CloudWords.h"
#include "Json.h"

namespace ayime {

class SyncHost;

class Cloud {
public:
    explicit Cloud(SyncHost& host) : host_(host) {}
    ~Cloud() { Shutdown(); }
    Cloud(const Cloud&) = delete;
    Cloud& operator=(const Cloud&) = delete;

    std::function<void()> onAccount;                      // they changed here: tell the paired devices
    std::function<std::string()> deviceName;
    std::function<json::Value()> config;                  // what else this computer shares: settings, AI services, members
    std::function<void(const json::Value&)> onConfig;     // the same of another device

    void Start();
    void Shutdown();

    // For the settings window; all of them answer with JSON. A storage is named by its `id` in State().
    std::string State();
    // {"kind","url","user","pass","folder","password"}: tries it and keeps it if it works. Without
    // "kind", it goes on with the account that was waiting for the sync password.
    std::string Connect(const json::Value& request);
    std::string SignIn();                                 // Google, in the browser: {"ok","url"}
    void CancelSignIn();
    std::string Disconnect(const std::string& slot);      // on all devices; the files stay
    std::string StartAgain(const std::string& slot);      // deletes the files and takes a new password
    void SwitchOn(const std::string& slot, bool on);      // for this computer only
    void SyncNow();

    // Shared with the paired devices: "clouds", and "cloud" for those with an earlier version.
    void Export(json::Value& into);
    void Merge(const json::Value& remote);

    // Cheap.
    void KeyPressed();
    void WordsChanged();
    void ConfigChanged();

private:
    struct Account : cloud::Account {
        std::string password;
        double modified = 0;
        bool deleted = false;                     // disconnected: the other devices have to hear of it
        bool operator==(const Account&) const = default;
    };
    using Devices = std::map<std::string, std::pair<std::string, double>>;   // id -> name, time
    // What this computer knows about the files in one storage, kept in the folder `cloud\<slot>`.
    struct Memory {
        std::string account;                      // which storage and password it is about
        std::map<std::string, std::string> tags;  // of the files that were read
        Devices devices;
        std::map<std::string, std::string> strangers;   // same as tags, of files with another password
        cloud::Known known;
        cloud::Words mine;                        // the content of the own `.new`
        size_t count = 0;                         // own words at the last export
        bool uploaded = false;                    // the own `.all` was written
        double lastSync = 0;
        std::string told;                         // the own configuration as last written
    };
    // One storage and how it is doing.
    struct Place {
        Account account;
        bool on = true;                           // on this computer
        bool words = true, config = true, kicked = true;   // there is something to tell; look at once
        uint64_t looked = 0, retry = 0;
        bool busy = false;
        std::string error;
        int strangers = 0;                        // files with another password
        double lastSync = 0;
        size_t count = 0;
        Devices devices;
        bool Works() const { return on && !account.deleted; }
    };

    void Run();
    uint64_t Next(const Place& p, uint64_t now) const;   // requires mutex_
    std::string Round(const std::string& slot, const Account& account, bool words, bool& news);
    std::string ConfigRound(const std::string& slot, const Account& account, cloud::Drive& drive,
                            const std::vector<cloud::Entry>& files, Memory& memory);
    std::string TellConfig(const Account& account, cloud::Drive& drive, const json::Value& what);
    json::Value OwnConfig();
    cloud::Drive* DriveFor(const std::string& slot, const Account& account);   // requires roundMutex_
    std::string TryAccount(Account account, const std::string& typed);
    void Keep(Account account);
    void Take(Account account);                   // requires mutex_
    void SaveAccounts();                          // requires mutex_
    Memory LoadMemory(const std::string& slot) const;
    void SaveMemory(const std::string& slot, const Memory& memory, bool words) const;
    void Tidy();
    void Stop();                                  // a waiting sign-in
    static std::filesystem::path Folder();
    static json::Value ToJson(const Account& a);
    static bool FromJson(const json::Value& v, Account& a);
    static std::string Slot(const Account& a);    // the same storage, whatever its password is by now
    static std::string Fingerprint(const Account& a);

    SyncHost& host_;
    std::mutex mutex_;                            // places_, pending_ and what the settings show
    std::condition_variable wake_;
    std::string id_;                              // names the files of this computer
    std::map<std::string, Place> places_;         // by slot; also the disconnected ones
    Account pending_;
    std::string signInError_;
    uint64_t configAt_ = 0;                       // when a change of the settings is old enough to be told
    std::vector<std::pair<Account, bool>> leaving_;   // just disconnected; whether other devices use it
    bool untidy_ = false;                         // notes on a storage that is gone

    std::mutex roundMutex_;                       // the files, the engine's folder and the two below
    std::map<std::string, Memory> memories_;
    std::map<std::string, std::pair<Account, std::unique_ptr<cloud::Drive>>> drives_;   // they keep the pass Google gives for an hour
    std::atomic<bool> exported_{false};           // the own words lie there as they are now

    std::atomic<bool> running_{false};
    std::atomic<uint64_t> lastKey_{0}, dirtySince_{0};
    std::thread thread_;

    std::atomic<bool> waiting_{false}, cancel_{false};
    std::mutex signInMutex_;
    std::thread signIn_;
};

}  // namespace ayime
