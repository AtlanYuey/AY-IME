// The personal dictionary in the user's own cloud storage, for devices that never meet in one
// network. docs/CLOUD.md
//
// The account (address, login, sync password) is encrypted for the Windows user and goes to the
// paired devices like the AI settings do: whoever changed it last wins.
#pragma once

#include <atomic>
#include <condition_variable>
#include <functional>
#include <map>
#include <mutex>
#include <string>
#include <thread>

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

    std::function<void()> onAccount;              // it changed here: tell the paired devices
    std::function<std::string()> deviceName;

    void Start();
    void Shutdown();

    // For the settings window; all of them answer with JSON.
    std::string State();
    // {"kind","url","user","pass","folder","password"}: tries it and keeps it if it works. Without
    // "kind", it goes on with the account that was waiting for the sync password.
    std::string Connect(const json::Value& request);
    std::string SignIn();                         // Google, in the browser: {"ok","url"}
    void CancelSignIn();
    std::string Disconnect();                     // on all paired devices; the files stay
    std::string StartAgain();                     // deletes the files and takes a new password
    void SwitchOn(bool on);                       // for this computer only
    void SyncNow();

    // Shared with the paired devices.
    json::Value Export();
    void Merge(const json::Value& remote);

    // From the typing side; cheap.
    void KeyPressed();
    void WordsChanged();

private:
    struct Account : cloud::Account {
        std::string password;
        double modified = 0;
        bool operator==(const Account&) const = default;
    };
    // What this computer knows about the files, kept in the folder `cloud`.
    struct Memory {
        std::string account;                      // which storage and password it is about
        std::map<std::string, std::string> tags;  // of the files that were read
        std::map<std::string, std::pair<std::string, double>> devices;   // id -> name, time
        std::map<std::string, std::string> strangers;   // same, of files with another password
        cloud::Known known;
        cloud::Words mine;                        // the content of the own `.new`
        size_t count = 0;                         // own words at the last export
        bool uploaded = false;                    // the own `.all` was written
        double lastSync = 0;
    };

    void Run();
    std::string Round(const Account& account, bool words);
    std::string TryAccount(Account account, const std::string& typed);
    void Take(Account account);                   // requires mutex_
    void SaveAccount();                           // requires mutex_
    void LoadMemory();
    void SaveMemory(bool words);
    void Stop();                                  // a waiting sign-in
    std::filesystem::path Folder() const;
    static json::Value ToJson(const Account& a);
    static bool FromJson(const json::Value& v, Account& a);
    static std::string Fingerprint(const Account& a);

    SyncHost& host_;
    std::mutex mutex_;                            // account_, pending_ and what the settings show
    std::condition_variable wake_;
    std::string id_;                              // names the files of this computer
    Account account_, pending_;
    bool on_ = true, kicked_ = false, busy_ = false;
    std::string error_, signInError_;
    int strangers_ = 0;                           // files with another password
    double lastSync_ = 0;
    size_t count_ = 0;
    std::map<std::string, std::pair<std::string, double>> devices_;

    std::mutex roundMutex_;                       // memory_ and the files
    Memory memory_;
    std::unique_ptr<cloud::Drive> drive_;
    Account driveFor_;

    std::atomic<bool> running_{false};
    std::atomic<uint64_t> lastKey_{0}, dirtySince_{0};
    std::thread thread_;

    std::atomic<bool> waiting_{false}, cancel_{false};
    std::mutex signInMutex_;
    std::thread signIn_;
};

}  // namespace ayime
