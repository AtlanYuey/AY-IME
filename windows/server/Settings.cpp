#include "Settings.h"

#include <windows.h>
#include <bcrypt.h>
#include <shlobj.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <mutex>
#include <sstream>
#include <vector>

#include "Json.h"
#include "SettingsLog.h"

namespace ayime {
namespace fs = std::filesystem;

namespace {
void StripUtf8Bom(std::string& text) {
    if (text.size() >= 3 && static_cast<unsigned char>(text[0]) == 0xEF &&
        static_cast<unsigned char>(text[1]) == 0xBB && static_cast<unsigned char>(text[2]) == 0xBF) {
        text.erase(0, 3);
    }
}

bool ReadFileStrict(const fs::path& p, std::string& out) {
    out.clear();
    for (int attempt = 0; attempt < 4; ++attempt) {
        std::ifstream f(p, std::ios::binary);
        if (f) {
            std::stringstream ss;
            ss << f.rdbuf();
            out = ss.str();
            return true;
        }
        Sleep(25);
    }
    return false;
}

bool WriteFileAtomic(const fs::path& target, const std::string& data) {
    fs::path tmp = target;
    tmp += L"." + std::to_wstring(GetCurrentThreadId()) + L".tmp";
    {
        std::ofstream file(tmp, std::ios::binary | std::ios::trunc);
        file.write(data.data(), std::streamsize(data.size()));
        file.flush();
        if (!file) {
            std::error_code ec;
            fs::remove(tmp, ec);
            return false;
        }
    }
    if (MoveFileExW(tmp.c_str(), target.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) return true;
    std::error_code ec;
    fs::remove(tmp, ec);
    return false;
}
}  // namespace

fs::path Settings::Directory() {
    PWSTR path = nullptr;
    fs::path dir;
    if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_RoamingAppData, KF_FLAG_CREATE, nullptr, &path)) && path) {
        dir = fs::path(path) / L"AY-IME";
        CoTaskMemFree(path);
    } else {
        wchar_t env[MAX_PATH * 2]{};
        if (GetEnvironmentVariableW(L"APPDATA", env, DWORD(std::size(env))) > 0) {
            dir = fs::path(env) / L"AY-IME";
        } else if (GetEnvironmentVariableW(L"USERPROFILE", env, DWORD(std::size(env))) > 0) {
            dir = fs::path(env) / L"AppData" / L"Roaming" / L"AY-IME";
        }
    }
    std::error_code ec;
    if (!dir.empty()) fs::create_directories(dir, ec);
    return dir;
}

fs::path Settings::FilePath() { return Directory() / L"settings.json"; }

static std::string ReadFile(const fs::path& p) {
    std::ifstream f(p, std::ios::binary);
    std::stringstream ss;
    ss << f.rdbuf();
    return ss.str();
}

std::optional<Settings> Settings::TryLoad() {
    const fs::path path = FilePath();
    std::error_code ec;
    if (!fs::exists(path, ec)) return Settings().Sanitized();

    std::string text;
    if (!ReadFileStrict(path, text)) return std::nullopt;
    StripUtf8Bom(text);
    json::Value root;
    if (text.empty() || !json::Parse(text, root) || root.type != json::Value::Type::Object) return std::nullopt;
    return FromJson(root);
}

Settings Settings::FromJson(const json::Value& root) {
    Settings s;
    if (auto a = root.get("appearance")) {
        if (auto v = a->get("theme")) s.theme = v->asString(s.theme);
        if (auto v = a->get("fontFamily")) s.fontFamily = v->asString(s.fontFamily);
        if (auto v = a->get("fontWeight")) s.fontWeight = int(v->asNumber(s.fontWeight));
        if (auto v = a->get("accent")) s.accent = v->asString(s.accent);
    }
    if (auto in = root.get("input")) {
        if (auto f = in->get("fuzzy")) {
            auto b = [&](const char* k, bool& field) { if (auto v = f->get(k)) field = v->asBool(field); };
            b("zh_z", s.fuzzy_zh_z); b("ch_c", s.fuzzy_ch_c); b("sh_s", s.fuzzy_sh_s);
            b("n_l", s.fuzzy_n_l); b("f_h", s.fuzzy_f_h); b("r_l", s.fuzzy_r_l);
            b("an_ang", s.fuzzy_an_ang); b("en_eng", s.fuzzy_en_eng); b("in_ing", s.fuzzy_in_ing);
        }
        if (auto v = in->get("spaceSelectsFirst")) s.spaceSelectsFirst = v->asBool(s.spaceSelectsFirst);
        if (auto v = in->get("directCapitals")) s.directCapitals = v->asBool(s.directCapitals);
        if (auto v = in->get("faces")) s.faces = v->asBool(s.faces);
        if (auto v = in->get("fixTypos")) s.fixTypos = v->asBool(s.fixTypos);
        if (auto v = in->get("sense")) s.sense = v->asBool(s.sense);
        if (auto v = in->get("traditional")) s.traditional = v->asBool(s.traditional);
    }
    if (auto h = root.get("hotwords")) {
        if (auto v = h->get("autoUpdate")) s.hotwordsAutoUpdate = v->asBool(s.hotwordsAutoUpdate);
    }
    if (auto y = root.get("sync")) {
        if (auto v = y->get("enabled")) s.syncEnabled = v->asBool(s.syncEnabled);
        if (auto v = y->get("clipboard")) s.syncClipboard = v->asBool(s.syncClipboard);
        if (auto v = y->get("dictionary")) s.syncDictionary = v->asBool(s.syncDictionary);
        if (auto v = y->get("ai")) s.syncAi = v->asBool(s.syncAi);
        if (auto v = y->get("settings")) s.syncSettings = v->asBool(s.syncSettings);
    }
    if (auto w = root.get("windows")) {
        if (auto v = w->get("candidateLayout")) s.candidateLayout = v->asString(s.candidateLayout);
        if (auto v = w->get("fontSize")) s.fontSize = v->asNumber(s.fontSize);
        if (auto v = w->get("cornerRadius")) s.cornerRadius = int(v->asNumber(s.cornerRadius));
        if (auto v = w->get("transparency")) s.transparency = int(v->asNumber(s.transparency));
        if (auto v = w->get("trayIcon")) s.trayIcon = v->asBool(s.trayIcon);
        if (auto v = w->get("toggleKey")) s.toggleKey = v->asString(s.toggleKey);
        if (auto v = w->get("pageKeys"); v && v->type == json::Value::Type::Array) {
            s.pageMinusEqual = s.pageCommaPeriod = false;
            for (auto& k : v->array) {
                if (k.asString("") == "minus_equal") s.pageMinusEqual = true;
                if (k.asString("") == "comma_period") s.pageCommaPeriod = true;
            }
        }
        if (auto v = w->get("selectKeys")) s.selectKeys = v->asString(s.selectKeys);
        if (auto v = w->get("grammarModel")) s.grammarModel = v->asBool(s.grammarModel);
        if (auto v = w->get("pairSymbols")) s.pairSymbols = v->asBool(s.pairSymbols);
        if (auto v = w->get("spanishShortcut")) s.spanishShortcut = v->asBool(s.spanishShortcut);
        if (auto v = w->get("translateShortcut")) s.translateShortcut = v->asBool(s.translateShortcut);
        // appearance.candidateCount / showPinyin are the iOS values; Windows has its own,
        // since the candidate window numbers 1–9 like the system IME and keeps pinyin inline.
        if (auto v = w->get("candidateCount")) s.candidateCount = int(v->asNumber(s.candidateCount));
        if (auto v = w->get("showPinyin")) s.showPinyin = v->asBool(s.showPinyin);
    }
    return s.Sanitized();
}

Settings Settings::Load() { return TryLoad().value_or(Settings().Sanitized()); }

Settings Settings::Sanitized() const {
    Settings s = *this;
    if (!std::isfinite(s.fontSize)) s.fontSize = 16.0;
    s.fontSize = std::clamp(s.fontSize, 10.0, 32.0);
    s.fontWeight = std::clamp(s.fontWeight, 100, 900);
    // 9 per page: 万象's 7/8/9 tone keys then select candidates while the menu is open.
    s.candidateCount = std::clamp(s.candidateCount, 3, 9);
    s.cornerRadius = std::clamp(s.cornerRadius, 0, 24);
    s.transparency = std::clamp(s.transparency, 0, 100);
    if (s.theme != "light" && s.theme != "dark") s.theme = "system";
    if (s.candidateLayout != "vertical") s.candidateLayout = "horizontal";
    if (s.toggleKey != "ctrl" && s.toggleKey != "none") s.toggleKey = "shift";
    if (s.selectKeys != "semicolon_quote") s.selectKeys = "none";
    return s;
}

void Settings::Put(json::Value& root) const {
    auto obj = [](json::Value& parent, const char* key) -> json::Value& {
        json::Value& v = parent.object[key];
        if (v.type != json::Value::Type::Object) { v = json::Value(); v.type = json::Value::Type::Object; }
        return v;
    };
    auto str = [](json::Value& o, const char* k, const std::string& v) {
        json::Value x; x.type = json::Value::Type::String; x.string = v; o.object[k] = x;
    };
    auto num = [](json::Value& o, const char* k, double v) {
        json::Value x; x.type = json::Value::Type::Number; x.number = v; o.object[k] = x;
    };
    auto boo = [](json::Value& o, const char* k, bool v) {
        json::Value x; x.type = json::Value::Type::Boolean; x.boolean = v; o.object[k] = x;
    };
    Settings s = Sanitized();
    { json::Value x; x.type = json::Value::Type::Number; x.number = 1; root.object["version"] = x; }
    auto& a = obj(root, "appearance");
    str(a, "theme", s.theme); str(a, "fontFamily", s.fontFamily);
    num(a, "fontWeight", s.fontWeight); str(a, "accent", s.accent);
    auto& in = obj(root, "input");
    auto& f = obj(in, "fuzzy");
    boo(f, "zh_z", s.fuzzy_zh_z); boo(f, "ch_c", s.fuzzy_ch_c); boo(f, "sh_s", s.fuzzy_sh_s);
    boo(f, "n_l", s.fuzzy_n_l); boo(f, "f_h", s.fuzzy_f_h); boo(f, "r_l", s.fuzzy_r_l);
    boo(f, "an_ang", s.fuzzy_an_ang); boo(f, "en_eng", s.fuzzy_en_eng); boo(f, "in_ing", s.fuzzy_in_ing);
    boo(in, "spaceSelectsFirst", s.spaceSelectsFirst);
    boo(in, "directCapitals", s.directCapitals);
    boo(in, "faces", s.faces);
    boo(in, "fixTypos", s.fixTypos);
    boo(in, "sense", s.sense);
    boo(in, "traditional", s.traditional);
    boo(obj(root, "hotwords"), "autoUpdate", s.hotwordsAutoUpdate);
    auto& y = obj(root, "sync");
    boo(y, "enabled", s.syncEnabled); boo(y, "clipboard", s.syncClipboard); boo(y, "dictionary", s.syncDictionary);
    boo(y, "ai", s.syncAi); boo(y, "settings", s.syncSettings);
    auto& w = obj(root, "windows");
    str(w, "candidateLayout", s.candidateLayout); num(w, "fontSize", s.fontSize);
    num(w, "cornerRadius", s.cornerRadius);
    num(w, "transparency", s.transparency); boo(w, "trayIcon", s.trayIcon);
    str(w, "toggleKey", s.toggleKey); str(w, "selectKeys", s.selectKeys);
    boo(w, "pairSymbols", s.pairSymbols);
    boo(w, "grammarModel", s.grammarModel); boo(w, "translateShortcut", s.translateShortcut);
    boo(w, "spanishShortcut", s.spanishShortcut);
    num(w, "candidateCount", s.candidateCount); boo(w, "showPinyin", s.showPinyin);
    json::Value pages; pages.type = json::Value::Type::Array;
    if (s.pageMinusEqual) { json::Value x; x.type = json::Value::Type::String; x.string = "minus_equal"; pages.array.push_back(x); }
    if (s.pageCommaPeriod) { json::Value x; x.type = json::Value::Type::String; x.string = "comma_period"; pages.array.push_back(x); }
    w.object["pageKeys"] = pages;
}

void Settings::Save() const {
    // Keep keys we do not know about (e.g. iOS-only ones) by editing the parsed tree.
    json::Value root;
    std::string text;
    if (ReadFileStrict(FilePath(), text)) StripUtf8Bom(text);
    if (text.empty() || !json::Parse(text, root) || root.type != json::Value::Type::Object) root = json::Obj();
    Put(root);

    WriteFileAtomic(FilePath(), json::Pretty(root));
}

// ---------------------------------------------------------------- shared settings

namespace {
std::mutex shareMutex;

fs::path LogPath() { return Settings::Directory() / L"settings-log.json"; }

prefs::Values ValuesOf(const Settings& s) {
    json::Value tree = json::Obj();
    s.Put(tree);
    return prefs::ByKey(tree, "pc");
}

// When settings.json was written, ms since 1970: what is different in it was changed then.
double Written() {
    WIN32_FILE_ATTRIBUTE_DATA data{};
    if (!GetFileAttributesExW(Settings::FilePath().c_str(), GetFileExInfoStandard, &data)) return 1;
    const ULARGE_INTEGER t{{data.ftLastWriteTime.dwLowDateTime, data.ftLastWriteTime.dwHighDateTime}};
    return std::max(1.0, std::floor(double(t.QuadPart) / 10000.0 - 11644473600000.0));
}

void WriteLog(const prefs::Log& log) { WriteFileAtomic(LogPath(), json::Dump(log.ToJson())); }

// Requires shareMutex.
prefs::Log Noted() {
    prefs::Log log;
    json::Value v;
    std::string text;
    std::error_code ec;
    if (fs::exists(LogPath(), ec) && ReadFileStrict(LogPath(), text) && json::Parse(text, v)) log = prefs::Log::FromJson(v);
    // Half-written settings say nothing.
    if (const auto now = Settings::TryLoad(); now && log.Note(ValuesOf(*now), ValuesOf(Settings()), Written())) WriteLog(log);
    return log;
}
}  // namespace

json::Value SharedSettings() {
    std::lock_guard lock(shareMutex);
    return Noted().Shared();
}

bool MergeSettings(const json::Value& remote) {
    if (remote.object.empty()) return false;
    std::lock_guard lock(shareMutex);
    prefs::Log log = Noted();
    FILETIME ft;
    GetSystemTimeAsFileTime(&ft);
    const ULARGE_INTEGER t{{ft.dwLowDateTime, ft.dwHighDateTime}};
    if (!log.Merge(remote, double(t.QuadPart) / 10000.0 - 11644473600000.0)) return false;
    WriteLog(log);   // first: these are not changes of this computer
    const auto now = Settings::TryLoad();
    if (!now) return true;
    const prefs::Values due = log.Due(ValuesOf(*now));
    if (due.empty()) return true;
    json::Value tree = json::Obj();
    now->Put(tree);
    for (const auto& [key, value] : due) prefs::Set(tree, prefs::Path(key, "pc"), value);
    const Settings next = Settings::FromJson(tree);
    next.Save();
    log.Written(due, ValuesOf(next));
    WriteLog(log);
    return true;
}

// ---------------------------------------------------------------- Rime patches

static const char* kHeader = "# \xE7\x94\xB1 AY-IME \xE6\xA0\xB9\xE6\x8D\xAE\xE8\xAE\xBE\xE7\xBD\xAE\xE8\x87\xAA\xE5\x8A\xA8\xE7\x94\x9F\xE6\x88\x90\xEF\xBC\x8C\xE6\x89\x8B\xE5\x8A\xA8\xE4\xBF\xAE\xE6\x94\xB9\xE4\xBC\x9A\xE8\xA2\xAB\xE8\xA6\x86\xE7\x9B\x96\xE3\x80\x82\n";

// librime builds the dictionaries of a schema's own translator and of the schemas
// it depends on, never those of extra translators; ay_hotwords.schema.yaml exists
// only so the hot-word table and prism get compiled.
static std::string HotwordPatch(const char* prism) {
    return std::string(
        "  schema/dependencies/+:\n"
        "    - ") + prism + "\n"
        "  engine/translators/+:\n"
        "    - script_translator@ay_hotwords\n"
        "    - lua_translator@*ay_modes*T\n"
        "  ay_hotwords:\n"
        "    dictionary: ay_hotwords\n"
        "    prism: " + prism + "\n"
        "    enable_user_dict: false\n"
        "    enable_sentence: false\n"
        "    enable_completion: false\n"
        "    initial_quality: 2.6\n"
        "    comment_format:\n"
        "      - xform/.*//\n"
        "\n";
}

static std::vector<std::string> FuzzyRules(const Settings& s);

// The schema that compiles the hot words for full pinyin. Its dictionary codes
// are toneless ("guo tai ban"), so only the ü/u spellings and fuzzy rules apply.
static std::string HotwordSchema(const Settings& s) {
    std::string out = std::string(kHeader) +
        "schema:\n"
        "  schema_id: ay_hotwords\n"
        "  name: AY \xE7\x83\xAD\xE8\xAF\x8D\n"   // AY 热词
        "  version: \"1\"\n"
        "engine:\n"
        "  translators:\n"
        "    - script_translator\n"
        "translator:\n"
        "  dictionary: ay_hotwords\n"
        "  prism: ay_hotwords\n"
        "speller:\n"
        "  alphabet: zyxwvutsrqponmlkjihgfedcba\n"
        "  delimiter: \" '\"\n"
        "  algebra:\n"
        "    - derive/^([nl])ve$/$1ue/\n"
        "    - derive/^([jqxy])u$/$1v/\n";
    for (auto& rule : FuzzyRules(s)) out += "    - " + rule + "\n";
    return out;
}

static std::vector<std::string> FuzzyRules(const Settings& s) {
    std::vector<std::string> r;
    if (s.fuzzy_zh_z) { r.push_back("derive/^zh/z/"); r.push_back("derive/^z([^h])/zh$1/"); }
    if (s.fuzzy_ch_c) { r.push_back("derive/^ch/c/"); r.push_back("derive/^c([^h])/ch$1/"); }
    if (s.fuzzy_sh_s) { r.push_back("derive/^sh/s/"); r.push_back("derive/^s([^h])/sh$1/"); }
    if (s.fuzzy_n_l) { r.push_back("derive/^n/l/"); r.push_back("derive/^l/n/"); }
    if (s.fuzzy_f_h) { r.push_back("derive/^f/h/"); r.push_back("derive/^h/f/"); }
    if (s.fuzzy_r_l) { r.push_back("derive/^r/l/"); r.push_back("derive/^l/r/"); }
    if (s.fuzzy_an_ang) { r.push_back("derive/ang(\\d?)$/an$1/"); r.push_back("derive/an(\\d?)$/ang$1/"); }
    if (s.fuzzy_en_eng) { r.push_back("derive/eng(\\d?)$/en$1/"); r.push_back("derive/en(\\d?)$/eng$1/"); }
    if (s.fuzzy_in_ing) { r.push_back("derive/ing(\\d?)$/in$1/"); r.push_back("derive/in(\\d?)$/ing$1/"); }
    return r;
}

static std::string FuzzyPatch(const Settings& s) {
    const std::vector<std::string> r = FuzzyRules(s);
    if (r.empty()) return "";
    std::string out = "  speller/algebra/+:\n";
    for (auto& x : r) out += "    - " + x + "\n";
    return out;
}

static std::string KeyPatch(const Settings& s) {
    const char* shift = s.toggleKey == "shift" ? "commit_code" : "noop";
    const char* ctrl = s.toggleKey == "ctrl" ? "commit_code" : "noop";
    std::string out = std::string(
        "  ascii_composer/switch_key/Shift_L: ") + shift + "\n"
        "  ascii_composer/switch_key/Shift_R: " + shift + "\n"
        "  ascii_composer/switch_key/Control_L: " + ctrl + "\n"
        "  ascii_composer/switch_key/Control_R: " + ctrl + "\n";
    std::vector<std::string> b;
    b.push_back("{when: composing, accept: KP_Enter, send: Return}");
    if (s.pageCommaPeriod) {
        b.push_back("{when: has_menu, accept: comma, send: Page_Up}");
        b.push_back("{when: has_menu, accept: period, send: Page_Down}");
    }
    if (s.selectKeys == "semicolon_quote") {
        b.push_back("{when: has_menu, accept: semicolon, send: 2}");
        b.push_back("{when: has_menu, accept: apostrophe, send: 3}");
    }
    if (!b.empty()) {
        out += "  key_binder/bindings/+:\n";
        for (auto& x : b) out += "    - " + x + "\n";
    }
    return out;
}

static std::string Sha256Hex(const std::string& data) {
    BCRYPT_ALG_HANDLE alg = nullptr;
    BCRYPT_HASH_HANDLE hash = nullptr;
    unsigned char digest[32] = {};
    if (BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, nullptr, 0) == 0) {
        if (BCryptCreateHash(alg, &hash, nullptr, 0, nullptr, 0, 0) == 0) {
            BCryptHashData(hash, (PUCHAR)data.data(), (ULONG)data.size(), 0);
            BCryptFinishHash(hash, digest, sizeof digest, 0);
            BCryptDestroyHash(hash);
        }
        BCryptCloseAlgorithmProvider(alg, 0);
    }
    static const char* hex = "0123456789abcdef";
    std::string out;
    for (unsigned char c : digest) { out += hex[c >> 4]; out += hex[c & 15]; }
    return out;
}

// nijao → 你好 (data/rime/lua/ay_fix.lua). The words of the corrected letters come from a translator of
// its own that learns nothing; what is chosen is learned by the main one.
static constexpr const char* kTypoPatch =
    "  engine/filters/@before 1: lua_filter@*ay_fix*F\n"
    "  ay_fix:\n"
    "    dictionary: wanxiang\n"
    "    prism: wanxiang\n"
    "    enable_user_dict: false\n"
    "    contextual_suggestions: true\n"
    "    max_homophones: 8\n"
    "    initial_quality: 3\n";

RimeConfig RenderRimeConfig(const Settings& in) {
    Settings s = in.Sanitized();
    RimeConfig c;
    c.files["default.custom.yaml"] = std::string(kHeader) +
        "patch:\n"
        "  schema_list:\n"
        "    - schema: wanxiang\n"
        "  menu/page_size: " + std::to_string(s.candidateCount) + "\n"
        "\n";
    // 万象 stops a held Backspace once the input is empty and then eats every Backspace until
    // it sees the key released, so committed text could not be deleted. Delete like every
    // other IME instead. Same in ios/Shared/RimeConfigWriter.swift.
    c.files["wanxiang.custom.yaml"] = std::string(kHeader) + "patch:\n" + HotwordPatch("ay_hotwords") +
                                      "  super_processor/enable_backspace_limit: false\n"
                                      // Words are chosen by the one written before them, too, and one that fits
                                      // goes ahead of one that was once chosen (data/rime/lua/ay_rank.lua).
                                      "  engine/filters/@before 0: lua_filter@*ay_rank\n"
                                      "  translator/contextual_suggestions: true\n"
                                      // The text in front of the caret, from the server (ay_context.lua).
                                      "  engine/processors/@before 0: lua_processor@*ay_context\n"
                                      // Signs behind numbers, faces behind 哈哈 (data/rime/lua/ay_symbols.lua).
                                      "  engine/filters/+:\n"
                                      "    - lua_filter@*ay_symbols\n"
                                      "    - lua_filter@*ay_modes*F\n"
                                      // v123*456, umumu (data/rime/lua/ay_modes.lua).
                                      "  engine/processors/@before 1: lua_processor@*ay_modes*P\n"
                                      "  recognizer/patterns/ay_v: \"^v([-+(.0-9].*|[a-z]+[(].*|u[+]?[0-9a-f]*[0-9][0-9a-f]*|u[+])$\"\n"
                                      "  ay_symbols/faces: " + (s.faces ? "true" : "false") + "\n"
                                      "  ay_symbols/face_at: 5\n" + (s.fixTypos ? kTypoPatch : "") + FuzzyPatch(s) + KeyPatch(s);
    c.files["ay_hotwords.schema.yaml"] = HotwordSchema(s);
    std::string joined;
    for (auto& [name, content] : c.files) joined += name + "\n" + content + "\n";
    c.hash = Sha256Hex(joined);
    return c;
}

std::string WriteRimeConfig(const Settings& s, const fs::path& userDir) {
    RimeConfig c = RenderRimeConfig(s);
    std::error_code ec;
    fs::create_directories(userDir, ec);
    for (auto& [name, content] : c.files) {
        fs::path p = userDir / fs::path(std::u8string(name.begin(), name.end()));
        if (ReadFile(p) == content) continue;
        WriteFileAtomic(p, content);
    }
    return c.hash;
}

}  // namespace ayime
