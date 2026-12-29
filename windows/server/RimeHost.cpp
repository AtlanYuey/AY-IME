#include "RimeHost.h"

#include <algorithm>
#include <climits>
#include <cstring>
#include <string>

#include "../common/Utf.h"

namespace ayime {
namespace fs = std::filesystem;

bool RimeHost::Start(const Paths& paths) {
    if (started_) return true;
    paths_ = paths;
    std::error_code ec;
    fs::create_directories(paths.user, ec);
    fs::create_directories(paths.logs, ec);
    api_ = rime_get_api();
    if (!api_) return false;

    shared_ = WideToUtf8(paths.shared.wstring());
    user_ = WideToUtf8(paths.user.wstring());
    logs_ = WideToUtf8(paths.logs.wstring());
    staging_ = WideToUtf8(paths.staging.wstring());
    prebuilt_ = WideToUtf8((paths.shared / L"build").wstring());

    RIME_STRUCT(RimeTraits, traits);
    traits.shared_data_dir = shared_.c_str();
    traits.user_data_dir = user_.c_str();
    traits.log_dir = logs_.c_str();
    traits.staging_dir = staging_.c_str();
    traits.prebuilt_data_dir = prebuilt_.c_str();
    traits.distribution_name = "AY-IME";
    traits.distribution_code_name = "ayime";
    traits.distribution_version = "0.1.0";
    traits.app_name = "rime.ayime";
    traits.min_log_level = 2;
    if (!setupDone_) {
        api_->setup(&traits);   // once per process
        setupDone_ = true;
    }
    // Called on the thread that is in the engine. Nothing here may tell the engine anything: it holds
    // a lock, and every property that is set comes by here as well.
    api_->set_notification_handler([](void* self, RimeSessionId, const char* type, const char* value) {
        auto* host = static_cast<RimeHost*>(self);
        if (host->sense_ && std::strcmp(type, "property") == 0 && std::strncmp(value, "ay_ask=", 7) == 0)
            host->sense_->Answer(host->line_, value + 7);
    }, this);
    api_->initialize(&traits);
    // Identifies this installation, which dictionary sync needs. Nothing is compiled here.
    api_->deployer_initialize(&traits);
    api_->run_task("installation_update");
    started_ = true;
    return true;
}

void RimeHost::Stop() {
    if (!started_) return;
    api_->set_notification_handler(nullptr, nullptr);
    api_->finalize();
    started_ = false;
}

bool RimeHost::MergeWords() {
    if (!started_) return false;
    // sync_user_data would copy all the configuration files as well, while keys wait.
    api_->cleanup_all_sessions();
    return api_->run_task("user_dict_sync") != False;
}

bool RimeHost::WarmUp() {
    if (!started_) return false;
    const RimeSessionId s = api_->create_session();   // closed by finalize / MergeWords
    if (!s) return false;
    api_->process_key(s, 'n', 0);
    api_->process_key(s, 'i', 0);
    bool types = false;
    RIME_STRUCT(RimeContext, ctx);
    if (api_->get_context(s, &ctx)) {
        types = ctx.menu.num_candidates > 0;
        api_->free_context(&ctx);
    }
    api_->clear_composition(s);
    return types;
}

RimeSessionId RimeHost::CreateSession() {
    if (!started_) return 0;
    RimeSessionId s = api_->create_session();
    if (s) api_->set_option(s, "ascii_mode", False);
    return s;
}

void RimeHost::DestroySession(RimeSessionId s) {
    if (started_ && s) api_->destroy_session(s);
}

bool RimeHost::EnsureSession(RimeSessionId& s) {
    if (!started_) return false;
    if (s && api_->find_session(s)) return true;
    s = CreateSession();
    return s != 0;
}

void RimeHost::FillResponse(RimeSessionId s, proto::Response& r) {
    r.session = s;
    RIME_STRUCT(RimeCommit, commit);
    if (api_->get_commit(s, &commit)) {
        if (commit.text) r.commit = Utf8ToWide(commit.text);
        api_->free_commit(&commit);
    }
    RIME_STRUCT(RimeContext, ctx);
    if (api_->get_context(s, &ctx)) {
        if (ctx.composition.length > 0 && ctx.composition.preedit) {
            std::string_view pre(ctx.composition.preedit);
            r.preedit = Utf8ToWide(pre);
            const size_t pos = ctx.composition.cursor_pos > 0 ? size_t(ctx.composition.cursor_pos) : 0;
            r.caret = uint32_t(Utf8OffsetToWide(pre, pos));
            r.flags |= proto::kComposing;
        }
        api_->free_context(&ctx);
    }
    RIME_STRUCT(RimeStatus, status);
    if (api_->get_status(s, &status)) {
        if (status.is_ascii_mode) r.flags |= proto::kAsciiMode;
        if (status.is_composing) r.flags |= proto::kComposing;
        api_->free_status(&status);
    }
    if (GetTraditional(s)) r.flags |= proto::kTraditional;
}

void RimeHost::Follow(RimeSessionId s, const std::wstring& line) {
    if (!started_ || !s) return;
    line_ = WideToUtf8(line);
    // The engine's own model gets the Chinese characters right in front, none behind a comma.
    size_t from = line.size();
    while (from > 0 && line.size() - from < 8 && (line[from - 1] == 0x3007 ||
           (line[from - 1] >= 0x3400 && line[from - 1] <= 0x4DBF) || (line[from - 1] >= 0x4E00 && line[from - 1] <= 0x9FFF)))
        --from;
    api_->set_property(s, "ay_sense", sense_ && sense_->Ready() ? sense_->AnswerPath().c_str() : "");
    api_->set_property(s, "ay_line", line_.c_str());
    api_->set_property(s, "ay_before", WideToUtf8(line.substr(from)).c_str());
}

// Seconds that the clock on the wall is ahead of UTC.
static long ZoneOffset() {
    TIME_ZONE_INFORMATION zone{};
    const DWORD part = GetTimeZoneInformation(&zone);
    long bias = zone.Bias;
    if (part == TIME_ZONE_ID_STANDARD) bias += zone.StandardBias;
    if (part == TIME_ZONE_ID_DAYLIGHT) bias += zone.DaylightBias;
    return part == TIME_ZONE_ID_INVALID ? LONG_MIN : -bias * 60;
}

proto::Response RimeHost::ProcessKey(RimeSessionId s, uint32_t keysym, uint32_t mask) {
    proto::Response r;
    if (!started_ || !s) return r;
    if (keysym == 'i') {
        // For isj, the time (data/rime/lua/ay_modes.lua): the C library of the engine asks for the
        // time zone only once, and a laptop travels.
        const char* input = api_->get_input(s);
        const long offset = input && *input ? LONG_MIN : ZoneOffset();
        if (offset != LONG_MIN) api_->set_property(s, "ay_zone", std::to_string(offset).c_str());
    }
    if (api_->process_key(s, int(keysym), int(mask))) r.flags |= proto::kEaten;
    FillResponse(s, r);
    return r;
}

proto::Response RimeHost::Snapshot(RimeSessionId s) {
    proto::Response r;
    if (started_ && s) FillResponse(s, r);
    return r;
}

std::string RimeHost::Input(RimeSessionId s) const {
    if (!started_ || !s || !api_->get_input) return {};
    const char* raw = api_->get_input(s);
    return raw ? std::string(raw) : std::string();
}

bool RimeHost::SelectOnPage(RimeSessionId s, int index) {
    return started_ && s && index >= 0 && api_->select_candidate_on_current_page(s, size_t(index));
}

bool RimeHost::DeleteOnPage(RimeSessionId s, int index) {
    return started_ && s && index >= 0 && api_->delete_candidate_on_current_page &&
           api_->delete_candidate_on_current_page(s, size_t(index));
}

bool RimeHost::ChangePage(RimeSessionId s, bool backward) {
    return started_ && s && api_->change_page(s, backward ? True : False);
}

void RimeHost::Clear(RimeSessionId s) {
    if (started_ && s) api_->clear_composition(s);
}

void RimeHost::SetAsciiMode(RimeSessionId s, bool ascii) {
    if (started_ && s) api_->set_option(s, "ascii_mode", ascii ? True : False);
}

void RimeHost::SetTraditional(RimeSessionId s, bool traditional) {
    if (!started_ || !s) return;
    // Matches ios/Keyboard/KeyboardEngine.swift: 万象 groups s2s / s2t / s2hk / s2tw.
    api_->set_option(s, "s2s", traditional ? False : True);
    api_->set_option(s, "s2t", traditional ? True : False);
    api_->set_option(s, "s2hk", False);
    api_->set_option(s, "s2tw", False);
}

bool RimeHost::GetTraditional(RimeSessionId s) const {
    if (!started_ || !s) return false;
    return api_->get_option(s, "s2t") || api_->get_option(s, "s2hk") || api_->get_option(s, "s2tw");
}

CandidateState RimeHost::State(RimeSessionId s) {
    CandidateState st;
    if (!started_ || !s) return st;
    RIME_STRUCT(RimeContext, ctx);
    if (api_->get_context(s, &ctx)) {
        if (ctx.composition.length > 0 && ctx.composition.preedit) {
            std::string_view pre(ctx.composition.preedit);
            st.preedit = Utf8ToWide(pre);
            const size_t pos = ctx.composition.cursor_pos > 0 ? size_t(ctx.composition.cursor_pos) : 0;
            st.caret = Utf8OffsetToWide(pre, pos);
            st.composing = true;
        }
        const int count = ctx.menu.candidates ? std::max(0, ctx.menu.num_candidates) : 0;
        const bool hasLabels = RIME_STRUCT_HAS_MEMBER(ctx, ctx.select_labels) && ctx.select_labels != nullptr;
        const std::string_view selectKeys = ctx.menu.select_keys ? std::string_view(ctx.menu.select_keys) : std::string_view();
        // v123*456: the digits belong to the number, letters choose (data/rime/lua/ay_modes.lua).
        const char* input = api_->get_input(s);
        const bool letters = input && input[0] == 'v' && input[1] && !(input[1] >= 'a' && input[1] <= 'z');
        for (int i = 0; i < count; ++i) {
            Candidate c;
            if (letters && i < 9) {
                c.label.assign(1, wchar_t(L'a' + i));
            } else if (hasLabels && ctx.select_labels[i] && ctx.select_labels[i][0]) {
                c.label = Utf8ToWide(ctx.select_labels[i]);
            } else if (size_t(i) < selectKeys.size()) {
                c.label.assign(1, static_cast<wchar_t>(static_cast<unsigned char>(selectKeys[size_t(i)])));
            }
            if (ctx.menu.candidates[i].text) c.text = Utf8ToWide(ctx.menu.candidates[i].text);
            if (ctx.menu.candidates[i].comment) c.comment = Utf8ToWide(ctx.menu.candidates[i].comment);
            st.candidates.push_back(std::move(c));
        }
        st.highlighted = ctx.menu.highlighted_candidate_index;
        st.pageNo = ctx.menu.page_no;
        st.lastPage = ctx.menu.is_last_page != 0;
        api_->free_context(&ctx);
    }
    RIME_STRUCT(RimeStatus, status);
    if (api_->get_status(s, &status)) {
        st.asciiMode = status.is_ascii_mode != 0;
        api_->free_status(&status);
    }
    return st;
}

}  // namespace ayime
