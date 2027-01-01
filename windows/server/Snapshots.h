// The files that librime's dictionary merge reads and writes, in the user folder.
//
// librime merges everything that lies in `sync`, its own export included, with every key waiting
// until it is done. So only what is new gets there, and only until it was merged:
//
//   received/<device>/   what a device sent last, to tell what is new the next time
//   inbox/<device>/      what is new and was not merged yet
//   sync/<device>/       the same while librime merges it (cloud-…: put there by Cloud.cpp)
//   sync/woken/          own words that it has stopped offering
//   export/              our own words, as of the last merge
#pragma once

#include <filesystem>
#include <string>

namespace ayime::snapshots {

inline std::filesystem::path Exported(const std::filesystem::path& user) { return user / L"export"; }

// Keeps the words in `data` that `device` has not sent before. False if they cannot be written.
bool Receive(const std::filesystem::path& user, const std::string& device, const std::string& name, const std::string& data);

// Whether a merge would bring anything.
bool Waiting(const std::filesystem::path& user, const std::string& own);

// Own words that librime stopped offering go into the next merge (CloudWords.h, Woken).
void Wake(const std::filesystem::path& user);

// Right before and after the merge. `own`: the folder in `sync` that librime exports to.
void Before(const std::filesystem::path& user, const std::string& own);
void After(const std::filesystem::path& user, const std::string& own, bool merged);

// The dictionary is gone: what the devices send counts as new again.
void Forget(const std::filesystem::path& user);

}  // namespace ayime::snapshots
