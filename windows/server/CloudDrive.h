// The places where the personal dictionary and the configuration can be kept in the cloud (docs/CLOUD.md): a WebDAV
// server, Google Drive, or a folder that another program syncs (iCloud Drive, OneDrive…).
//
// Every call blocks and returns "" or what went wrong: "auth", "forbidden", "offline", "tls",
// "timeout", "insecure", "url", "path", "quota", "busy", "gone", "api", "waiting", "server".
#pragma once

#include <filesystem>
#include <memory>
#include <string>
#include <utility>
#include <vector>

namespace ayime::cloud {

struct Account {
    std::string kind;   // "" (off), "webdav", "icloud", "gdrive", "folder"
    std::string url, user, pass;           // webdav
    std::string client, refresh, email;    // gdrive: the client the sign-in belongs to
    std::string folder;                    // folder; icloud: only when it is not in its usual place
    bool operator==(const Account&) const = default;
};

struct Entry {
    std::string name;
    std::string tag;   // another one when the content changes
    std::string id;    // gdrive
};

class Drive {
public:
    virtual ~Drive() = default;
    // The files of the devices, and nothing else that may be there. Makes the folder if it is missing.
    virtual std::string List(std::vector<Entry>& out) = 0;
    virtual std::string Get(const Entry& entry, std::string& data) = 0;
    virtual std::string Put(const std::string& name, const std::string& data) = 0;
    virtual std::string Remove(const Entry& entry) = 0;
};

std::unique_ptr<Drive> OpenDrive(const Account& account);

// One of the files of a device: "<16 hex digits>.all.ayw" and ".new.ayw" with words, ".cfg.ayw"
// with its configuration.
bool IsOurFile(const std::string& name);
inline bool IsConfigFile(const std::string& name) { return name.size() == 24 && name.compare(16, 8, ".cfg.ayw") == 0; }

// Where iCloud for Windows keeps the folder of the iPhone app; empty when it is not there (yet).
std::filesystem::path ICloudFolder();
bool HasICloudDrive();

// The entries of a WebDAV PROPFIND answer: last part of the address and tag.
std::vector<Entry> ParsePropfind(const std::string& xml);

// Google sign-in
namespace google {
extern const char* const kDesktopClient;
extern const char* const kDesktopSecret;   // empty: this build cannot sign in
bool CanSignIn();   // this build has what Google asks a desktop program for
std::string AuthorizeUrl(const std::string& redirect, const std::string& state, const std::string& verifier);
// Trades the code for the lasting token; returns what went wrong, for the user.
std::string Exchange(const std::string& code, const std::string& redirect, const std::string& verifier, Account& account);
void Revoke(const std::string& refresh);   // tells Google to forget the sign-in
}  // namespace google

}  // namespace ayime::cloud
