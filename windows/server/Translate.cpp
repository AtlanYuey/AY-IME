// AI translation while typing. With it on, finished words are not sent to the application:
// they stay in the composition ("draft"), and after a short pause the candidate window shows
// their translation. Enter commits the translation, Shift+Enter the text as typed.
#include "Server.h"

#include <algorithm>
#include <cwctype>
#include <thread>

#include "../common/Pairs.h"
#include "../common/Utf.h"
#include "Log.h"

namespace ayime {
namespace key = proto::key;
using State = TranslationCard::State;

namespace {
constexpr size_t kMaxDraft = 2000;

// The character a key types, 0 when it types none.
wchar_t CharacterOf(uint32_t keysym) {
    if (keysym >= 0x20 && keysym < 0x100 && keysym != 0x7f) return wchar_t(keysym);
    if ((keysym & 0xff000000u) == 0x01000000u && (keysym & 0xffffffu) < 0xffff) return wchar_t(keysym & 0xffff);
    if (keysym >= key::KP_0 && keysym <= key::KP_0 + 9) return wchar_t(L'0' + keysym - key::KP_0);
    if (keysym >= 0xffaa && keysym <= 0xffaf) return L"*+,-./"[keysym - 0xffaa];
    return 0;
}

bool IsModifier(uint32_t keysym) { return keysym >= 0xffe1 && keysym <= 0xffee; }
bool IsFunctionKey(uint32_t keysym) { return keysym >= key::F1 && keysym < key::F1 + 24; }
}  // namespace

void Server::TypeIntoDraft(Client& c, proto::Response& r, uint32_t keysym, uint32_t mask) {
    if (!translate_ && c.draft.empty()) return;
    if (!r.commit.empty()) {
        // “ or ”, ¿ or ?: by what the draft holds, like in a document.
        if (spanish_ && r.commit.size() == 1) r.commit[0] = pairs::SpanishMark(c.draft, true, r.commit[0]);
        c.draft += pairs::Plan(r.commit, {c.draft, L"", true, {}}, false).text;
        r.commit.clear();
        DraftChanged(c);
    }
    if (r.eaten() || r.composing() || (mask & key::ReleaseMask) || IsModifier(keysym) || IsFunctionKey(keysym)) {
        if (c.draft.size() > kMaxDraft && !r.composing()) r.commit = TakeDraft(c, true);
        return;
    }

    // The engine had no use for the key.
    const bool command = (mask & (key::ControlMask | key::AltMask | key::SuperMask)) != 0;
    const wchar_t character = command ? 0 : CharacterOf(keysym);
    if (c.draft.empty()) {
        // A sentence may start with a digit or a letter; in English mode, and for a space,
        // the key belongs to the application.
        if (!character || character == L' ' || r.asciiMode()) return;
        c.draft += character;
        r.flags |= proto::kEaten;
        DraftChanged(c);
        return;
    }
    if (mask & (key::AltMask | key::SuperMask)) return;
    r.flags |= proto::kEaten;
    if (character) {
        c.draft += character;
        DraftChanged(c);
        return;
    }
    switch (keysym) {
        case key::BackSpace:
            if (c.draft.size() > 1 && IS_LOW_SURROGATE(c.draft.back())) c.draft.pop_back();
            c.draft.pop_back();
            DraftChanged(c);
            break;
        case key::Escape:
            TakeDraft(c, true);
            break;
        case key::Return:
        case key::KP_Enter:
            if (mask & key::ShiftMask) {
                r.commit = TakeDraft(c, true);
                break;
            }
            if (c.translation == State::None) StartTranslation(c);
            if (c.translation == State::Waiting) c.commitWhenReady = true;
            else r.commit = TakeDraft(c, c.translation != State::Ready);
            break;
        default:
            break;   // the arrow keys must not leave the composition
    }
}

void Server::DraftChanged(Client& c) {
    c.translation = State::None;
    c.source.clear();
    c.translated.clear();
    c.commitWhenReady = false;
    PostMessageW(hwnd_, WM_APP_TRANSLATE, 0, 0);
}

std::wstring Server::TakeDraft(Client& c, bool original) {
    std::wstring text = original ? std::move(c.draft) : std::move(c.translated);
    c.draft.clear();
    c.translated.clear();
    c.source.clear();
    c.translation = State::None;
    c.commitWhenReady = false;
    return text;
}

void Server::OnTranslateTimer() {
    std::lock_guard lock(mutex_);
    auto it = clients_.find(active_);
    if (it == clients_.end()) return;
    Client& c = *it->second;
    if (c.draft.empty() || c.translation != State::None) return;
    if (c.composing) {   // in the middle of a word: wait for the sentence
        PostMessageW(hwnd_, WM_APP_TRANSLATE, 0, 0);
        return;
    }
    StartTranslation(c);
    Publish(c);
}

void Server::StartTranslation(Client& c) {
    const bool blank = std::all_of(c.draft.begin(), c.draft.end(), [](wchar_t ch) { return std::iswspace(ch) != 0; });
    c.source = c.draft;
    if (blank) {
        c.translated = c.draft;
        c.translation = State::Ready;
        return;
    }
    if (!ai_->Ready()) {
        c.translated = L"还没有添加 AI 服务。请在设置的「AI 翻译」里添加。";
        c.translation = State::Failed;
        return;
    }
    c.translation = State::Waiting;
    BeginWorker();
    std::thread([this, id = c.id, text = c.draft] {
        const AiResult result = ai_->Translate(WideToUtf8(text));
        {
            std::lock_guard lock(mutex_);
            auto it = clients_.find(id);
            // Typing went on meanwhile: this answer is about an older text.
            if (it != clients_.end() && it->second->translation == State::Waiting && it->second->source == text) {
                Client& c = *it->second;
                c.translation = result.ok ? State::Ready : State::Failed;
                c.translated = Utf8ToWide(result.ok ? result.text : result.error);
                if (result.ok && c.commitWhenReady) {
                    c.readyCommit = TakeDraft(c, false);
                    if (c.refresh && IsWindow(c.refresh)) PostMessageW(c.refresh, refreshMessage_, 0, 0);
                }
                c.commitWhenReady = false;
                Publish(c);
            }
        }
        EndWorker();
    }).detach();
}

// Puts the draft in front of the pinyin, for the text service.
void Server::Decorate(Client& c, proto::Response& r, bool withReady) {
    if (translate_) r.flags |= proto::kTranslate;
    if (spanish_) {   // the engine rests
        r.flags = (r.flags & ~proto::kComposing) | proto::kAsciiMode | proto::kSpanish;
        r.preedit = c.latin.Word();
        r.caret = uint32_t(r.preedit.size());
        c.composing = !r.preedit.empty();
        if (c.composing) r.flags |= proto::kComposing;
    }
    if (withReady && !c.readyCommit.empty()) {
        r.commit = std::move(c.readyCommit) + r.commit;
        c.readyCommit.clear();
    }
    if (c.draft.empty()) return;
    r.preedit.insert(0, c.draft);
    r.caret += uint32_t(c.draft.size());
    r.flags |= proto::kComposing | uint32_t(std::min<size_t>(c.draft.size(), 0xFFFF)) << proto::kDraftShift;
}

TranslationCard Server::Card(const Client& c) {
    TranslationCard card;
    if (c.draft.empty() || c.translation == State::None) return card;
    card.state = c.translation;
    card.title = Utf8ToWide(ai_->Label());
    card.text = c.translation == State::Waiting ? L"正在翻译…" : c.translated;
    card.hint = c.translation == State::Ready    ? L"Enter 译文　Shift+Enter 原文"
                : c.translation == State::Failed ? L"Enter 上屏原文"
                : c.commitWhenReady              ? L"译好后自动上屏"
                                                 : L"Shift+Enter 原文";
    return card;
}

void Server::SetTranslate(bool on, Client* c, proto::Response* r) {
    if (on && !ai_->Ready()) {
        PostMessageW(hwnd_, WM_COMMAND, 1 /* settings */, 1 /* at the translation page */);
        return;
    }
    if (on == translate_) return;
    translate_ = on;
    if (!on) {
        for (auto& [id, other] : clients_) {
            if (other->draft.empty()) continue;
            std::wstring text = TakeDraft(*other, true);
            if (r && other.get() == c) {
                r->commit += text;
                continue;
            }
            other->readyCommit += text;
            if (other->refresh && IsWindow(other->refresh)) PostMessageW(other->refresh, refreshMessage_, 0, 0);
        }
    }
    PostMessageW(hwnd_, WM_APP_MODETIP, on ? 2 : spanish_ ? 3 : globalAscii_ ? 1 : 0, 0);
}

// Windows keeps combinations with Alt from the input method in many applications (Chromium
// among them), so the shortcut is registered with the system, but only while somebody types
// with this input method. Where another program owns it, the text service may still see it.
void Server::UpdateShortcut() {
    bool wanted[2];
    {
        std::lock_guard lock(mutex_);
        wanted[0] = active_ != 0 && settings_.translateShortcut;
        wanted[1] = active_ != 0 && settings_.spanishShortcut;
    }
    for (int i = 0; i < 2; ++i) {
        if (wanted[i] == shortcutWanted_[i]) continue;
        shortcutWanted_[i] = wanted[i];
        const int id = i ? kSpanishHotkey : kTranslateHotkey;
        if (!wanted[i]) UnregisterHotKey(hwnd_, id);
        else if (!RegisterHotKey(hwnd_, id, MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, i ? 'E' : 'T'))
            log::Write(std::string("Ctrl+Alt+") + (i ? "E" : "T") + " belongs to another program");
    }
}

// ---------------------------------------------------------------- paired devices

std::string Server::AiSync(const json::Value& remote) {
    ai_->Merge(remote);
    cloud_->Merge(remote);
    if (const json::Value* settings = remote.get("settings"); settings && MergeSettings(*settings)) SetupChanged();
    json::Value v = ai_->Export();
    cloud_->Export(v);
    v.object["settings"] = SharedSettings();
    v.object["ok"] = json::Flag(true);
    return json::Dump(v);
}

// Something that the devices share is different now: all of them are told, wherever they are.
void Server::SetupChanged() {
    if (sync_) sync_->AiChanged();
    if (cloud_) cloud_->ConfigChanged();
}

// The same through the cloud, as far as this computer shares it.
json::Value Server::CloudConfig() {
    const SyncService::Options share = sync_->Current();
    json::Value v = share.ai ? ai_->Export() : json::Obj();
    v.object.erase("account");
    if (share.settings) v.object["settings"] = SharedSettings();
    if (share.enabled) v.object["members"] = sync_->CloudMembers();
    return v;
}

void Server::TakeCloudConfig(const json::Value& v) {
    const SyncService::Options share = sync_->Current();
    if (share.ai) ai_->Merge(v);
    if (const json::Value* settings = v.get("settings"); settings && share.settings && MergeSettings(*settings)) SetupChanged();
    if (const json::Value* members = v.get("members"); members && share.enabled) sync_->HearFromCloud(*members);
}

std::string Server::AiTranslate(const json::Value& request) {
    const AiResult result = ai_->Translate(json::Text(request, "text"), json::Text(request, "service"),
                                           json::Text(request, "target"));
    json::Value v = json::Obj();
    v.object["ok"] = json::Flag(result.ok);
    if (result.ok) {
        v.object["text"] = json::Str(result.text);
    } else {
        v.object["error"] = json::Str("translate");
        v.object["message"] = json::Str(result.error);
    }
    return json::Dump(v);
}

}  // namespace ayime
