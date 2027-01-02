// The engine and the small language model, for Kotlin (engine/Native.kt).
//
// Texts go back and forth as UTF-8 in byte arrays: the strings of JNI know no characters beyond the
// first plane, and a word can contain an emoji.
//
// librime keeps global state. Every call to it is made by one thread at a time (engine/Engine.kt).
#include <jni.h>

#include <android/log.h>
#include <fcntl.h>
#include <sys/auxv.h>
#include <time.h>
#include <unistd.h>

#include <cstdint>
#include <cstring>
#include <map>
#include <mutex>
#include <string>
#include <vector>

#include <rime_api.h>

#include "sense.h"
#include "words.h"

#if defined(__aarch64__)
#include <asm/hwcap.h>
#endif

#define NATIVE(type, name) extern "C" JNIEXPORT type JNICALL Java_com_atlanyuey_ayime_engine_Native_##name

namespace {

std::string Text(JNIEnv *env, jbyteArray bytes) {
    if (!bytes) return {};
    std::string out(size_t(env->GetArrayLength(bytes)), '\0');
    env->GetByteArrayRegion(bytes, 0, jsize(out.size()), reinterpret_cast<jbyte *>(out.data()));
    return out;
}

jbyteArray Bytes(JNIEnv *env, const void *data, size_t size) {
    jbyteArray out = env->NewByteArray(jsize(size));
    if (out) env->SetByteArrayRegion(out, 0, jsize(size), static_cast<const jbyte *>(data));
    return out;
}

jbyteArray Bytes(JNIEnv *env, const std::string &s) { return Bytes(env, s.data(), s.size()); }

/// Numbers and texts one after the other, read by `Parcel` in Native.kt.
struct Writer {
    std::string data;
    void Number(int32_t n) { data.append(reinterpret_cast<const char *>(&n), sizeof n); }
    void String(const char *s) {
        const size_t size = s ? std::strlen(s) : 0;
        Number(int32_t(size));
        if (size) data.append(s, size);
    }
};

// ------------------------------------------------------------------ the engine

RimeApi *Api() {
    static RimeApi *api = rime_get_api();
    return api;
}

/// librime keeps the pointers it gets in its traits.
const char *Keep(const std::string &s) {
    static std::map<std::string, bool> kept;
    return kept.emplace(s, true).first->first.c_str();
}

RimeTraits g_traits;

// ------------------------------------------------------------------ the small model

/// Reads the whole text in front of the caret (shared/sense). The engine asks it while it sorts its
/// words (data/rime/lua/ay_rank.lua), on its own thread; the text is read before, in the background.
struct Sense {
    std::mutex lock;
    ay_sense *model = nullptr;
    int answers = -1;      // the file that the engine reads the answers from
    std::string line;      // what the word being typed follows on
} g_sense;

/// The library is built for processors that have this (android/scripts/build-native.sh).
bool IsFast() {
#if defined(__aarch64__)
    const unsigned long caps = getauxval(AT_HWCAP);
    return (caps & HWCAP_ASIMDDP) && (caps & HWCAP_ASIMDHP) && (caps & HWCAP_FPHP);
#elif defined(__x86_64__)
    __builtin_cpu_init();
    return __builtin_cpu_supports("avx2") && __builtin_cpu_supports("fma") && __builtin_cpu_supports("bmi2");
#else
    return false;
#endif
}

void OnNotice(void *, RimeSessionId, const char *type, const char *value) {
    if (!type || !value || std::strcmp(type, "property") != 0 || std::strncmp(value, "ay_ask=", 7) != 0) return;
    std::lock_guard guard(g_sense.lock);
    if (g_sense.answers < 0) return;
    char out[AY_SENSE_ANSWER] = {};
    ay_sense_answer(g_sense.model, g_sense.line.c_str(), value + 7, out);
    (void)!pwrite(g_sense.answers, out, sizeof out, 0);
}

}  // namespace

// ------------------------------------------------------------------ the engine

NATIVE(void, setUp)(JNIEnv *env, jobject, jbyteArray shared, jbyteArray user, jbyteArray logs, jbyteArray build,
                    jbyteArray version, jbyteArray name) {
    RIME_STRUCT(RimeTraits, traits);
    const std::string dir = Text(env, shared);
    traits.shared_data_dir = Keep(dir);
    traits.prebuilt_data_dir = Keep(dir + "/build");
    traits.user_data_dir = Keep(Text(env, user));
    traits.staging_dir = Keep(Text(env, build));
    traits.log_dir = Keep(Text(env, logs));
    traits.distribution_name = "AY-IME";
    traits.distribution_code_name = "ayime";
    traits.distribution_version = Keep(Text(env, version));
    traits.app_name = Keep("rime.ayime." + Text(env, name));
    traits.min_log_level = 2;
    g_traits = traits;
    static bool done = false;
    if (!done) Api()->setup(&g_traits);
    done = true;
}

/// Opens the compiled data. Nothing is compiled here.
NATIVE(void, open)(JNIEnv *, jobject) {
    Api()->set_notification_handler(OnNotice, nullptr);
    Api()->initialize(&g_traits);
    // Merging of dictionaries runs as tasks of the deployer, which come with these modules.
    Api()->deployer_initialize(&g_traits);
}

NATIVE(void, close)(JNIEnv *, jobject) { Api()->finalize(); }

/// Compiles schemas and dictionaries into the folder of `setUp`. Opens no dictionary of the user.
NATIVE(jboolean, compile)(JNIEnv *, jobject) {
    const int lists = ay_words_apply(g_traits.shared_data_dir, g_traits.user_data_dir);
    __android_log_print(lists < 0 ? ANDROID_LOG_WARN : ANDROID_LOG_INFO, "AYIME", "lists of 万象 with changes: %d", lists);
    Api()->deployer_initialize(&g_traits);
    Api()->run_task("installation_update");
    return Api()->run_task("workspace_update") ? JNI_TRUE : JNI_FALSE;
}

/// Merges the snapshots in the folder `sync` and exports the own words. Closes every session.
NATIVE(jboolean, mergeWords)(JNIEnv *, jobject) {
    Api()->cleanup_all_sessions();
    // Reads the id of this installation, which names the folder of the export.
    Api()->run_task("installation_update");
    return Api()->run_task("user_dict_sync") ? JNI_TRUE : JNI_FALSE;
}

NATIVE(jlong, createSession)(JNIEnv *, jobject) { return jlong(Api()->create_session()); }
NATIVE(void, destroySession)(JNIEnv *, jobject, jlong s) { Api()->destroy_session(RimeSessionId(s)); }

NATIVE(void, selectSchema)(JNIEnv *env, jobject, jlong s, jbyteArray id) {
    Api()->select_schema(RimeSessionId(s), Text(env, id).c_str());
}

NATIVE(jbyteArray, currentSchema)(JNIEnv *env, jobject, jlong s) {
    char id[128] = {};
    Api()->get_current_schema(RimeSessionId(s), id, sizeof id);
    return Bytes(env, id, std::strlen(id));
}

NATIVE(jboolean, processKey)(JNIEnv *, jobject, jlong s, jint code, jint mask) {
    return Api()->process_key(RimeSessionId(s), code, mask) ? JNI_TRUE : JNI_FALSE;
}

NATIVE(jbyteArray, takeCommit)(JNIEnv *env, jobject, jlong s) {
    RIME_STRUCT(RimeCommit, commit);
    if (!Api()->get_commit(RimeSessionId(s), &commit)) return nullptr;
    jbyteArray out = commit.text ? Bytes(env, commit.text, std::strlen(commit.text)) : nullptr;
    Api()->free_commit(&commit);
    return out;
}

NATIVE(void, clear)(JNIEnv *, jobject, jlong s) { Api()->clear_composition(RimeSessionId(s)); }

NATIVE(void, setInput)(JNIEnv *env, jobject, jlong s, jbyteArray text) {
    Api()->set_input(RimeSessionId(s), Text(env, text).c_str());
}

NATIVE(void, setProperty)(JNIEnv *env, jobject, jlong s, jbyteArray name, jbyteArray value) {
    Api()->set_property(RimeSessionId(s), Text(env, name).c_str(), Text(env, value).c_str());
}

NATIVE(void, setOption)(JNIEnv *env, jobject, jlong s, jbyteArray name, jboolean on) {
    Api()->set_option(RimeSessionId(s), Text(env, name).c_str(), on);
}

NATIVE(jboolean, selectCandidate)(JNIEnv *, jobject, jlong s, jint index) {
    return Api()->select_candidate(RimeSessionId(s), size_t(index)) ? JNI_TRUE : JNI_FALSE;
}

NATIVE(jboolean, deleteCandidate)(JNIEnv *, jobject, jlong s, jint index) {
    return Api()->delete_candidate(RimeSessionId(s), size_t(index)) ? JNI_TRUE : JNI_FALSE;
}

namespace {
/// Whether there are more, how many, and for each its index, text and comment.
void WriteCandidates(Writer &out, RimeSessionId s, int from, int limit) {
    Writer items;
    int count = 0;
    bool more = false;
    RimeCandidateListIterator it = {};
    const bool ok = from == 0 ? Api()->candidate_list_begin(s, &it) : Api()->candidate_list_from_index(s, &it, from);
    if (ok) {
        while (Api()->candidate_list_next(&it)) {
            if (count >= limit) {
                more = true;
                break;
            }
            items.Number(it.index);
            items.String(it.candidate.text);
            items.String(it.candidate.comment);
            ++count;
        }
        Api()->candidate_list_end(&it);
    }
    out.Number(more);
    out.Number(count);
    out.data += items.data;
}
}  // namespace

NATIVE(jbyteArray, candidates)(JNIEnv *env, jobject, jlong s, jint from, jint limit) {
    Writer out;
    WriteCandidates(out, RimeSessionId(s), from, limit);
    return Bytes(env, out.data);
}

/// The letters typed, how they are shown, the caret in them (bytes), the candidate that space takes, and
/// the first candidates.
NATIVE(jbyteArray, snapshot)(JNIEnv *env, jobject, jlong s, jint limit) {
    const auto session = RimeSessionId(s);
    Writer out;
    out.String(Api()->get_input(session));
    RIME_STRUCT(RimeContext, context);
    if (Api()->get_context(session, &context)) {
        out.String(context.composition.preedit);
        out.Number(context.composition.cursor_pos);
        out.Number(context.menu.highlighted_candidate_index + context.menu.page_no * std::max(context.menu.page_size, 1));
        Api()->free_context(&context);
    } else {
        out.String("");
        out.Number(0);
        out.Number(0);
    }
    WriteCandidates(out, session, 0, limit);
    return Bytes(env, out.data);
}

// ------------------------------------------------------------------ the small model

/// Maps the model; `answers` is the file for the engine. Takes a moment.
NATIVE(jboolean, senseOpen)(JNIEnv *env, jobject, jbyteArray model, jbyteArray answers) {
    ay_sense *opened = nullptr;
    if (IsFast()) {
        // One thread: two are a little faster, but wait for each other when the phone is busy.
        opened = ay_sense_open(Text(env, model).c_str(), 1);
        ay_sense_read(opened, "今天");   // gets it from the disk
    }
    const int file = open(Text(env, answers).c_str(), O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
    std::lock_guard guard(g_sense.lock);
    ay_sense_close(g_sense.model);
    g_sense.model = opened;
    if (g_sense.answers >= 0) close(g_sense.answers);
    g_sense.answers = file;
    return opened && file >= 0 ? JNI_TRUE : JNI_FALSE;
}

NATIVE(void, senseClose)(JNIEnv *, jobject) {
    std::lock_guard guard(g_sense.lock);
    ay_sense_close(g_sense.model);
    g_sense.model = nullptr;
}

/// A word begins behind `line`.
NATIVE(void, senseFollow)(JNIEnv *env, jobject, jbyteArray line) {
    std::string text = Text(env, line);
    std::lock_guard guard(g_sense.lock);
    g_sense.line = std::move(text);
}

/// Reads the text before the next word begins.
NATIVE(void, senseRead)(JNIEnv *env, jobject, jbyteArray before) {
    const std::string text = Text(env, before);
    std::lock_guard guard(g_sense.lock);
    if (g_sense.model) ay_sense_read(g_sense.model, text.c_str());
}

/// What is likely to come next, with tabs in between.
NATIVE(jbyteArray, senseNext)(JNIEnv *env, jobject, jbyteArray before) {
    const std::string text = Text(env, before);
    char out[512] = {};
    {
        std::lock_guard guard(g_sense.lock);
        if (!g_sense.model || ay_sense_next(g_sense.model, text.c_str(), out, sizeof out) <= 0) return nullptr;
    }
    return Bytes(env, out, std::strlen(out));
}

NATIVE(jfloat, senseTime)(JNIEnv *, jobject) {
    std::lock_guard guard(g_sense.lock);
    return g_sense.model ? ay_sense_time(g_sense.model) : 0;
}
