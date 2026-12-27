#include "RimeHost.h"

#include <algorithm>
#include <cstring>

#include "../common/Utf.h"

namespace ayime {
namespace fs = std::filesystem;

void RimeHost::OnNotification(void* context, RimeSessionId, const char* type, const char* value) {
    auto* self = static_cast<RimeHost*>(context);
    if (!self || !type || !value) return;
    if (std::strcmp(type, "deploy") == 0) {
        if (std::strcmp(value, "success") == 0) self->deployOutcome_.store(1);
        else if (std::strcmp(value, "failure") == 0) self->deployOutcome_.store(-1);
    }
}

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
    staging_ = WideToUtf8((paths.user / L"build").wstring());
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
    api_->set_notification_handler(&RimeHost::OnNotification, this);
    api_->initialize(&traits);
    started_ = true;
    return true;
}

void RimeHost::Stop() {
    if (!started_) return;
    api_->set_notification_handler(nullptr, nullptr);
    api_->finalize();
    started_ = false;
}

bool RimeHost::Deploy(bool fullCheck) {
    if (!started_) return false;
    deployOutcome_.store(0);
    if (api_->start_maintenance(fullCheck ? True : False)) api_->join_maintenance_thread();
    // "failure" means at least one dictionary did not compile (a damaged hot-word file, say).
    // Rime still types with everything else, so only a missing main schema stops the IME.
    std::error_code ec;
    return fs::exists(paths_.user / L"build" / L"wanxiang.schema.yaml", ec);
}

bool RimeHost::SyncUserData() {
    if (!started_) return false;
    if (!api_->sync_user_data()) return false;
    api_->join_maintenance_thread();
    return true;
}

void RimeHost::WarmUp() {
    if (!started_) return;
    const RimeSessionId s = api_->create_session();   // closed by finalize / sync_user_data
    if (!s) return;
    api_->process_key(s, 'n', 0);
    api_->process_key(s, 'i', 0);
    api_->clear_composition(s);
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

proto::Response RimeHost::ProcessKey(RimeSessionId s, uint32_t keysym, uint32_t mask) {
    proto::Response r;
    if (!started_ || !s) return r;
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
        for (int i = 0; i < count; ++i) {
            Candidate c;
            if (hasLabels && ctx.select_labels[i] && ctx.select_labels[i][0]) {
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
