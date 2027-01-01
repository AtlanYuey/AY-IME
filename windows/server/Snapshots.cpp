#include "Snapshots.h"

#include <windows.h>

#include <fstream>
#include <mutex>
#include <sstream>
#include <string_view>
#include <unordered_set>
#include <vector>

#include "../common/Utf.h"
#include "CloudWords.h"

namespace ayime::snapshots {
namespace fs = std::filesystem;
namespace {

std::mutex g_mutex;   // several devices send at the same time

std::string Read(const fs::path& file) {
    std::ifstream in(file, std::ios::binary);
    std::stringstream s;
    s << in.rdbuf();
    return s.str();
}

bool Write(const fs::path& file, const std::string& data) {
    std::error_code ec;
    fs::create_directories(file.parent_path(), ec);
    fs::path temp = file;
    temp += L".tmp";
    {
        std::ofstream out(temp, std::ios::binary | std::ios::trunc);
        out.write(data.data(), std::streamsize(data.size()));
        out.flush();
        if (!out) return false;
    }
    return MoveFileExW(temp.c_str(), file.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != FALSE;
}

template <typename Each>
void Lines(std::string_view text, Each each) {
    while (!text.empty()) {
        const size_t end = text.find('\n');
        std::string_view line = text.substr(0, end);
        text = end == std::string_view::npos ? std::string_view() : text.substr(end + 1);
        if (!line.empty() && line.back() == '\r') line.remove_suffix(1);
        if (!line.empty()) each(line);
    }
}

std::vector<fs::path> Folders(const fs::path& in) {
    std::vector<fs::path> found;
    std::error_code ec;
    for (fs::directory_iterator it(in, ec), end; !ec && it != end; it.increment(ec)) {
        std::error_code type;
        if (it->is_directory(type)) found.push_back(it->path());
    }
    return found;
}

std::vector<fs::path> Files(const fs::path& in) {
    std::vector<fs::path> found;
    std::error_code ec;
    for (fs::directory_iterator it(in, ec), end; !ec && it != end; it.increment(ec)) {
        std::error_code type;
        if (it->is_regular_file(type) && it->path().extension() == L".txt") found.push_back(it->path());
    }
    return found;
}

bool FromCloud(const fs::path& folder) { return folder.filename().wstring().rfind(L"cloud-", 0) == 0; }

// A later row of the same word counts, and so does a later head.
bool Append(const fs::path& file, const std::string& data) {
    std::string all = Read(file);
    if (!all.empty() && all.back() != '\n') all.push_back('\n');
    return Write(file, all + data);
}

}  // namespace

bool Receive(const fs::path& user, const std::string& device, const std::string& name, const std::string& data) {
    std::lock_guard lock(g_mutex);
    const fs::path known = user / L"received" / Utf8ToWide(device) / Utf8ToWide(name);
    const std::string before = Read(known);
    if (before == data) return true;
    std::unordered_set<std::string_view> old;
    Lines(before, [&](std::string_view line) { old.insert(line); });
    std::string news;
    bool words = false;
    Lines(data, [&](std::string_view line) {
        if (line[0] != '#') {
            if (old.contains(line)) return;
            words = true;
        }
        news.append(line).push_back('\n');
    });
    if (words && !Append(user / L"inbox" / Utf8ToWide(device) / Utf8ToWide(name), news)) return false;
    return Write(known, data);
}

bool Waiting(const fs::path& user, const std::string& own) {
    std::lock_guard lock(g_mutex);
    for (const auto& folder : Folders(user / L"inbox"))
        if (!Files(folder).empty()) return true;
    for (const auto& folder : Folders(user / L"sync"))
        if (folder.filename() != Utf8ToWide(own) && !Files(folder).empty()) return true;
    return false;
}

void Wake(const fs::path& user) {
    std::lock_guard lock(g_mutex);
    const wchar_t* name = L"wanxiang.userdb.txt";
    if (const std::string woken = cloud::Woken(Read(Exported(user) / name)); !woken.empty()) Write(user / L"sync" / L"woken" / name, woken);
}

void Before(const fs::path& user, const std::string& own) {
    std::lock_guard lock(g_mutex);
    std::error_code ec;
    // Merging it into the dictionary that it came from takes long and changes nothing.
    if (!own.empty())
        for (const auto& file : Files(user / L"sync" / Utf8ToWide(own))) fs::remove(file, ec);
    for (const auto& folder : Folders(user / L"inbox")) {
        const fs::path to = user / L"sync" / folder.filename();
        for (const auto& file : Files(folder)) {
            std::error_code there;
            fs::create_directories(to, there);
            const fs::path target = to / file.filename();   // still there if the last merge failed
            if (fs::exists(target, there) ? Append(target, Read(file)) : MoveFileExW(file.c_str(), target.c_str(), 0) != FALSE)
                fs::remove(file, there);
        }
        fs::remove(folder, ec);   // if nothing is left in it
    }
}

void After(const fs::path& user, const std::string& own, bool merged) {
    std::lock_guard lock(g_mutex);
    std::error_code ec;
    if (merged)
        for (const auto& folder : Folders(user / L"sync"))
            if (folder.filename() != Utf8ToWide(own) && !FromCloud(folder)) fs::remove_all(folder, ec);
    if (own.empty()) return;
    fs::create_directories(Exported(user), ec);
    for (const auto& file : Files(user / L"sync" / Utf8ToWide(own)))
        MoveFileExW(file.c_str(), (Exported(user) / file.filename()).c_str(), MOVEFILE_REPLACE_EXISTING);
}

void Forget(const fs::path& user) {
    std::lock_guard lock(g_mutex);
    std::error_code ec;
    fs::remove_all(user / L"received", ec);
}

}  // namespace ayime::snapshots
