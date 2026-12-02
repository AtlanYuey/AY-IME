#include "RimeHost.h"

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
    api_->initialize(nullptr);
    started_ = true;
    return true;
}

void RimeHost::Stop() {
    if (!started_) return;
    api_->finalize();
    started_ = false;
}

bool RimeHost::Deploy(bool fullCheck) {
    if (!started_) return false;
    if (api_->start_maintenance(fullCheck ? True : False)) api_->join_maintenance_thread();
    return fs::exists(paths_.user / L"build" / L"wanxiang.schema.yaml");
}

bool RimeHost::SyncUserData() {
    if (!started_) return false;
    if (!api_->sync_user_data()) return false;
    api_->join_maintenance_thread();
    return true;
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
            r.caret = uint32_t(Utf8OffsetToWide(pre, size_t(ctx.composition.cursor_pos)));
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

bool RimeHost::SelectOnPage(RimeSessionId s, int index) {
    return started_ && s && api_->select_candidate_on_current_page(s, size_t(index));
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

CandidateState RimeHost::State(RimeSessionId s) {
    CandidateState st;
    if (!started_ || !s) return st;
    RIME_STRUCT(RimeContext, ctx);
    if (api_->get_context(s, &ctx)) {
        if (ctx.composition.length > 0 && ctx.composition.preedit) {
            std::string_view pre(ctx.composition.preedit);
            st.preedit = Utf8ToWide(pre);
            st.caret = Utf8OffsetToWide(pre, size_t(ctx.composition.cursor_pos));
            st.composing = true;
        }
        for (int i = 0; i < ctx.menu.num_candidates; ++i) {
            Candidate c;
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
