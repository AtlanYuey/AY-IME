// c++ -std=c++20 -Ishared/words shared/words/test.cpp shared/words/words.cpp -o /tmp/words && /tmp/words <empty folder>
#include "words.h"

#include <filesystem>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>

namespace fs = std::filesystem;

static int failures = 0;

static void Put(const fs::path &file, const std::string &text) {
    fs::create_directories(file.parent_path());
    std::ofstream(file, std::ios::binary) << text;
}
static std::string Get(const fs::path &file) {
    std::ifstream in(file, std::ios::binary);
    std::stringstream out;
    out << in.rdbuf();
    return out.str();
}
static void Check(const char *what, bool good) {
    std::cout << (good ? "ok      " : "FAILED  ") << what << "\n";
    failures += !good;
}

int main(int count, char **arg) {
    if (count < 2) return 2;
    const fs::path root = fs::path(arg[1]) / fs::path(u8"词库"), shared = root / "shared", user = root / "user";
    fs::remove_all(root);
    const std::string s = [&] { const auto t = shared.u8string(); return std::string(t.begin(), t.end()); }(),
                      u = [&] { const auto t = user.u8string(); return std::string(t.begin(), t.end()); }();
    const auto apply = [&] { return ay_words_apply(s.c_str(), u.c_str()); };
    const fs::path list = user / "dicts/jichu.dict.yaml";
    const std::string head = "# a\n---\nname: jichu\n...\n";
    // after the mark in the first line
    const auto body = [&] { const std::string t = Get(list); return t.substr(t.find('\n') + 1); };

    Put(shared / "dicts/jichu.dict.yaml", head + "# one\n甲\tjiǎ\t10\n乙\tyǐ\t20\n丙\tbǐng\t30\n丙\tbǐng\t30\n丁\tdīng");
    Check("no changes at all", apply() == 0 && !fs::exists(user));
    Put(user / "ay_main.txt", "AYW1 v1\n");
    Check("an empty list of changes", apply() == 0 && !fs::exists(list));
    Put(user / "ay_main.txt", "AYW1 v2\n=jichu\n-甲\tjiǎ\n-无\twú\n+丙\tbǐng\t5\n+新\txīn\t7\n+丁\tdīng\n=none\n+x\ty\t1\n");
    Check("changed", apply() == 1);
    Check("taken out, changed, added", body() == head + "# one\n乙\tyǐ\t20\n丙\tbǐng\t5\n丁\tdīng\n新\txīn\t7\n");
    const auto time = fs::last_write_time(list);
    Check("nothing is written twice", apply() == 1 && fs::last_write_time(list) == time);
    Put(user / "ay_main.txt", "AYW1 v3\n=jichu\n-甲\tjiǎ\n");
    Check("other changes start from the package again", apply() == 1 && body() == head + "# one\n乙\tyǐ\t20\n丙\tbǐng\t30\n丙\tbǐng\t30\n丁\tdīng\n");
    Put(shared / "dicts/jichu.dict.yaml", head + "乙\tyǐ\t20\r\n");
    Check("a new package has them already", apply() == 0 && !fs::exists(list));
    Put(user / "ay_main.txt", "AYW1 v4\n=jichu\n-乙\tyǐ\n");
    Check("windows lines", apply() == 1 && body() == head);
    Put(user / "ay_main.txt", "AYW1 v5\n=../x\n+a\tb\t1\n");
    Check("nonsense leaves the package's lists", apply() == -1 && !fs::exists(list));
    Put(user / "ay_main.txt", "<html>");
    Check("something else", apply() == -1);
    Put(user / "dicts/own.dict.yaml", "# mine\n");
    fs::remove(user / "ay_main.txt");
    Put(shared / "ay_main.txt", "AYW1 v6\n=jichu\n+乙\tyǐ\t21\n");
    Check("the changes in the package", apply() == 1 && body() == head + "乙\tyǐ\t21\n");
    Check("other files stay", fs::exists(user / "dicts/own.dict.yaml"));
    Put(shared / "version.txt", "18.4.10\n");
    Put(shared / "ay_main.txt", "AYW1 v18.4.9\n=jichu\n+乙\tyǐ\t21\n");
    Check("a package that is ahead of the changes", apply() == 0 && !fs::exists(list));
    Put(shared / "ay_main.txt", "AYW1 v18.5\n=jichu\n+乙\tyǐ\t21\n");
    Check("and behind them", apply() == 1);
    fs::remove_all(root);
    return failures != 0;
}
