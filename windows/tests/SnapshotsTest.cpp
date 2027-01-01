// Which words of the other devices are given to librime (server/Snapshots.h).
#include <cstdio>
#include <fstream>
#include <sstream>

#include "../server/Snapshots.h"

namespace fs = std::filesystem;
using namespace ayime;

static int failed = 0;
static void Check(const char* what, bool ok) {
    std::printf("%s %s\n", ok ? "ok    " : "FAILED", what);
    failed += !ok;
}
static std::string Read(const fs::path& file) {
    std::ifstream in(file, std::ios::binary);
    std::stringstream s;
    s << in.rdbuf();
    return s.str();
}
static void Put(const fs::path& file, const std::string& data) {
    fs::create_directories(file.parent_path());
    std::ofstream(file, std::ios::binary) << data;
}

int main() {
    const fs::path user = fs::temp_directory_path() / L"ayime-snapshots-test";
    fs::remove_all(user);
    const std::string name = "wanxiang.userdb.txt", head = "# Rime user dictionary\n#@/tick\t5\n", one = "ni hao \t\xE4\xBD\xA0\tc=1 d=1 t=1\n",
                      two = "wo \t\xE6\x88\x91\tc=1 d=1 t=2\n", more = "wo \t\xE6\x88\x91\tc=2 d=2 t=5\n";
    const fs::path inbox = user / "inbox/phone" / name, sync = user / "sync";
    Check("nothing waits at first", !snapshots::Waiting(user, "me"));
    Check("the first time everything is new", snapshots::Receive(user, "phone", name, head + one + two) && Read(inbox) == head + one + two);
    Check("it waits", snapshots::Waiting(user, "me"));
    Put(sync / "me" / name, head + one);
    Put(sync / "cloud-1" / name, head + two);
    snapshots::Before(user, "me");
    Check("the own export is not merged", !fs::exists(sync / "me" / name));
    Check("what was sent is", Read(sync / "phone" / name) == head + one + two && !fs::exists(inbox));
    Put(sync / "me" / name, head + one + two);
    snapshots::After(user, "me", true);
    Check("merged words are gone", !fs::exists(sync / "phone") && fs::exists(sync / "cloud-1" / name));
    Check("the export is there", Read(snapshots::Exported(user) / name) == head + one + two && !fs::exists(sync / "me" / name));
    fs::remove_all(sync / "cloud-1");
    Check("the same again brings nothing", snapshots::Receive(user, "phone", name, head + one + two) && !snapshots::Waiting(user, "me"));
    Check("only a new head brings nothing", snapshots::Receive(user, "phone", name, "#@/tick\t6\n" + one + two) && !snapshots::Waiting(user, "me"));
    Check("then only what changed", snapshots::Receive(user, "phone", name, head + one + more) && Read(inbox) == head + more);
    snapshots::Before(user, "me");
    snapshots::After(user, "me", false);
    Check("a failed merge keeps it", Read(sync / "phone" / name) == head + more && snapshots::Waiting(user, "me"));
    snapshots::Receive(user, "phone", name, head + one + two + more);
    snapshots::Before(user, "me");
    Check("and adds to it", Read(sync / "phone" / name) == head + more + head + two);
    snapshots::After(user, "me", true);
    snapshots::Forget(user);
    Check("all is new for a new dictionary", snapshots::Receive(user, "phone", name, head + one) && Read(inbox) == head + one);

    const std::string type = "#@/db_type\tuserdb\n#@/tick\t5\n", asleep = "wo \t\xE6\x88\x91\tc=3 d=0 t=5\n";
    Put(snapshots::Exported(user) / name, type + one);
    snapshots::Wake(user);
    Check("nothing to wake", !fs::exists(sync / "woken"));
    Put(snapshots::Exported(user) / name, type + one + asleep);
    snapshots::Wake(user);
    const std::string woken = Read(sync / "woken" / name);
    Check("a word that sleeps is woken", woken.find("c=3 d=1e-09 t=5") != std::string::npos && woken.find("ni hao") == std::string::npos);
    snapshots::Before(user, "me");
    Check("and merged", fs::exists(sync / "woken" / name));
    snapshots::After(user, "me", true);
    Check("once", !fs::exists(sync / "woken"));
    fs::remove_all(user);
    std::printf(failed ? "%d FAILED\n" : "all ok\n", failed);
    return failed ? 1 : 0;
}
