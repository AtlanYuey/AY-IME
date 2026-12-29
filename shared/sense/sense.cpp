#include "sense.h"

#include "llama.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace {

constexpr int kContext = 256;    // tokens, text in front and all words together
constexpr int kBatch = 64;
constexpr size_t kFar = 72;      // characters in front that are read
constexpr size_t kNear = 40;     // at least so many when the text is cut at the end of a sentence
constexpr float kGoesOn = -0.5f; // a word goes on when the next token is as likely as this (logarithm)
constexpr float kPatience = 60;  // milliseconds that an answer may take on average
constexpr int kPause = 300;      // questions that are left out when it took longer
constexpr float kStall = 150;    // … and one answer: the device is busy with something else
constexpr int kStallPause = 30;

using Tokens = std::vector<llama_token>;

bool First(char c) { return (static_cast<unsigned char>(c) & 0xC0) != 0x80; }

/// The end of a long text, from the beginning of a sentence if there is one: while the user types on,
/// the beginning stays the same, and what was read once need not be read again.
std::string Tail(const std::string &text) {
    std::vector<size_t> at;
    for (size_t i = 0; i < text.size(); i++) if (First(text[i])) at.push_back(i);
    if (at.size() <= kFar) return text;
    for (size_t i = at.size() - kFar; i + kNear < at.size(); i++) {
        const std::string mark = text.substr(at[i], at[i + 1] - at[i]);
        for (const char *end : {"\n", "。", "！", "？", ".", "!", "?", "；", "，", ","})
            if (mark == end) return text.substr(at[i + 1]);
    }
    return text.substr(at[at.size() - kFar]);
}

/// Whole characters from the main block of Chinese ones, nothing else.
bool Chinese(const std::string &text) {
    if (text.empty() || text.size() % 3) return false;
    for (size_t i = 0; i < text.size(); i += 3) {
        const auto a = static_cast<unsigned char>(text[i]), b = static_cast<unsigned char>(text[i + 1]),
                   c = static_cast<unsigned char>(text[i + 2]);
        const int code = (a & 0x0F) << 12 | (b & 0x3F) << 6 | (c & 0x3F);
        if ((a & 0xF0) != 0xE0 || (b & 0xC0) != 0x80 || (c & 0xC0) != 0x80 || code < 0x4E00 || code > 0x9FFF) return false;
    }
    return true;
}

}  // namespace

struct ay_sense {
    std::mutex one;
    float time = 0;             // an average that forgets
    int asked = 0;
    int pause = 0;
    llama_model *model = nullptr;
    llama_context *context = nullptr;
    const llama_vocab *words = nullptr;
    llama_batch batch{};
    int size = 0;               // of the vocabulary
    std::vector<llama_token> start;   // what every text begins with, if the model wants that
    size_t room = kContext;     // tokens that the model has learned to look back
    std::unordered_map<std::string, llama_token> list;   // of a vocabulary that is a plain list of words
    size_t longest = 0;         // bytes of a word in it
    llama_token unknown = 0;
    Tokens read;                // what sequence 0 holds
    std::vector<float> next;    // logarithms of the probabilities of the token after `read`

    ~ay_sense() {
        if (batch.token) llama_batch_free(batch);
        if (context) llama_free(context);
        if (model) llama_model_free(model);
    }

    /// Reads the vocabulary when it is a list of words that wants the longest one to be taken. The
    /// function of llama.cpp for these never ends at a character that is not in the list.
    void List() {
        if (llama_vocab_type(words) != LLAMA_VOCAB_TYPE_RWKV) return;
        unknown = std::max(llama_vocab_bos(words), 0) + 1;
        for (llama_token i = 0; i < size; i++) {
            const std::string piece = Piece(i);
            if (llama_vocab_get_attr(words, i) & LLAMA_TOKEN_ATTR_UNKNOWN) unknown = i;
            if (piece.empty() || (llama_vocab_get_attr(words, i) & (LLAMA_TOKEN_ATTR_UNKNOWN | LLAMA_TOKEN_ATTR_CONTROL))) continue;
            list.emplace(piece, i);
            longest = std::max(longest, piece.size());
        }
    }

    /// How many tokens to leave out at the beginning, so that the text and a word behind it fit. They
    /// go sixteen at a time: what has been read stays of use for a while.
    size_t Over(const Tokens &text) const {
        const size_t most = room - std::min<size_t>(room / 4, 16);
        return text.size() <= most ? 0 : (text.size() - most + 15) / 16 * 16;
    }

    Tokens Split(const std::string &text, size_t without = 0) const {
        Tokens out = Whole(text);
        without = std::min(without, out.size() - start.size());
        out.erase(out.begin() + static_cast<std::ptrdiff_t>(start.size()),
                  out.begin() + static_cast<std::ptrdiff_t>(start.size() + without));
        return out;
    }

    Tokens Whole(const std::string &text) const {
        Tokens out(start);
        if (!list.empty()) {
            for (size_t at = 0; at < text.size();) {
                size_t length = std::min(longest, text.size() - at);
                auto found = list.end();
                for (; length > 0; length--) {
                    if (at + length < text.size() && !First(text[at + length])) continue;
                    if ((found = list.find(text.substr(at, length))) != list.end()) break;
                }
                out.push_back(found == list.end() ? unknown : found->second);
                if (found == list.end()) for (length = 1; at + length < text.size() && !First(text[at + length]);) length++;
                at += length;
            }
            return out;
        }
        out.resize(start.size() + text.size() + 8);
        const int n = llama_tokenize(words, text.data(), static_cast<int>(text.size()), out.data() + start.size(),
                                     static_cast<int>(text.size() + 8), false, false);
        out.resize(start.size() + static_cast<size_t>(std::max(n, 0)));
        return out;
    }

    Tokens Text(const std::string &text) const { return Split(text, Over(Split(text))); }

    std::string Piece(llama_token token) const {
        char text[64];
        const int length = llama_token_to_piece(words, token, text, sizeof text, 0, false);
        return length > 0 ? std::string(text, static_cast<size_t>(length)) : std::string();
    }

    void Add(llama_token token, size_t place, int sequence, bool ask) {
        const int i = batch.n_tokens++;
        batch.token[i] = token;
        batch.pos[i] = static_cast<llama_pos>(place);
        batch.n_seq_id[i] = 1;
        batch.seq_id[i][0] = sequence;
        batch.logits[i] = ask;
    }

    /// What has to be taken off every value of a row to get logarithms of probabilities.
    float Sum(const float *row) const {
        const float top = *std::max_element(row, row + size);
        double sum = 0;
        for (int i = 0; i < size; i++) sum += std::exp(static_cast<double>(row[i] - top));
        return top + static_cast<float>(std::log(sum));
    }

    bool Forget() {
        llama_memory_clear(llama_get_memory(context), false);
        read.clear();
        next.clear();
        return false;
    }

    /// Brings sequence 0 to exactly these tokens and fills `next`.
    bool Read(const Tokens &text) {
        if (text == read && !next.empty()) return true;
        size_t same = 0;
        while (same < read.size() && same + 1 < text.size() && read[same] == text[same]) same++;
        llama_memory_t memory = llama_get_memory(context);
        if (same == 0) llama_memory_clear(memory, false);
        else if (!llama_memory_seq_rm(memory, 0, static_cast<llama_pos>(same), -1)) return Forget();
        read.assign(text.begin(), text.begin() + static_cast<std::ptrdiff_t>(same));
        next.clear();
        while (read.size() < text.size()) {
            batch.n_tokens = 0;
            while (read.size() < text.size() && batch.n_tokens < kBatch) {
                Add(text[read.size()], read.size(), 0, read.size() + 1 == text.size());
                read.push_back(text[read.size()]);
            }
            if (llama_decode(context, batch)) return Forget();
        }
        const float *row = llama_get_logits_ith(context, -1);
        if (!row) return Forget();
        const float sum = Sum(row);
        next.resize(static_cast<size_t>(size));
        for (int i = 0; i < size; i++) next[static_cast<size_t>(i)] = row[i] - sum;
        return true;
    }
};

ay_sense *ay_sense_open(const char *path, int threads) {
    static const bool ready = [] {
        llama_log_set([](ggml_log_level, const char *, void *) {}, nullptr);
        llama_backend_init();
        return true;
    }();
    (void)ready;
    auto *sense = new ay_sense;
    llama_model_params how = llama_model_default_params();
    how.n_gpu_layers = 0;
    how.load_mode = LLAMA_LOAD_MODE_MMAP;
    how.use_extra_bufts = false;   // would copy the weights into memory of our own
    sense->model = llama_model_load_from_file(path, how);
    if (sense->model) {
        llama_context_params room = llama_context_default_params();
        room.n_ctx = kContext;
        room.n_batch = room.n_ubatch = kBatch;
        room.n_seq_max = AY_SENSE_WORDS + 1;
        room.kv_unified = true;
        room.n_threads = room.n_threads_batch = threads;
        room.no_perf = true;
        sense->context = llama_init_from_model(sense->model, room);
    }
    if (!sense->context) {
        delete sense;
        return nullptr;
    }
    sense->words = llama_model_get_vocab(sense->model);
    sense->size = llama_vocab_n_tokens(sense->words);
    sense->List();
    sense->room = std::min<size_t>(kContext - kBatch, static_cast<size_t>(std::max(llama_model_n_ctx_train(sense->model), 32)));
    sense->batch = llama_batch_init(kBatch, 0, 1);
    llama_token first = llama_vocab_bos(sense->words);
    if (first == LLAMA_TOKEN_NULL) first = llama_vocab_eos(sense->words);
    if (first != LLAMA_TOKEN_NULL) sense->start.push_back(first);
    return sense;
}

void ay_sense_close(ay_sense *sense) { delete sense; }

void ay_sense_read(ay_sense *sense, const char *before) {
    if (!sense || !before || !*before) return;
    std::lock_guard<std::mutex> lock(sense->one);
    const Tokens text = sense->Text(Tail(before));
    if (!text.empty()) sense->Read(text);
}

int ay_sense_score(ay_sense *sense, const char *before, const char *const *words, int count, float *scores) {
    count = std::min(count, AY_SENSE_WORDS);
    if (!sense || count <= 0) return 0;
    std::lock_guard<std::mutex> lock(sense->one);
    const std::string text = Tail(before ? before : "");

    // The end of the text and the beginning of a word can share a token, so every word is split
    // together with the text, and what all have in common is the part that is read once.
    const size_t without = sense->Over(sense->Split(text));
    std::vector<Tokens> all;
    for (int i = 0; i < count; i++) all.push_back(sense->Split(text + words[i], without));
    size_t common = all[0].size();
    for (const Tokens &one : all) {
        size_t same = 0;
        while (same < common && same < one.size() && one[same] == all[0][same]) same++;
        common = std::min(common, same);
        common = std::min(common, one.empty() ? 0 : one.size() - 1);
    }
    // Not even the text itself counts for more than its own length: a word that is alone in the call
    // is judged as a whole.
    common = std::max<size_t>(std::min(common, sense->Split(text, without).size()), 1);
    if (all[0].size() < common || !sense->Read(Tokens(all[0].begin(), all[0].begin() + static_cast<std::ptrdiff_t>(common)))) return 0;

    llama_memory_t memory = llama_get_memory(sense->context);
    struct Ask { int row; int word; llama_token token; };
    std::vector<Ask> asks;
    int done = 0;
    bool ok = true;
    sense->batch.n_tokens = 0;
    for (; done < count; done++) {
        const Tokens &one = all[static_cast<size_t>(done)];
        if (one.size() <= common) { scores[done] = -100; continue; }
        const int more = static_cast<int>(one.size() - common) - 1;
        if (sense->batch.n_tokens + more > kBatch) break;
        scores[done] = sense->next[static_cast<size_t>(one[common])];
        if (!more) continue;
        llama_memory_seq_cp(memory, 0, done + 1, -1, -1);
        for (size_t place = common; place + 1 < one.size(); place++) {
            asks.push_back({sense->batch.n_tokens, done, one[place + 1]});
            sense->Add(one[place], place, done + 1, true);
        }
    }
    if (sense->batch.n_tokens) {
        ok = llama_decode(sense->context, sense->batch) == 0;
        for (const Ask &ask : asks) {
            const float *row = ok ? llama_get_logits_ith(sense->context, ask.row) : nullptr;
            if (!row) { ok = false; break; }
            scores[ask.word] += row[ask.token] - sense->Sum(row);
        }
        for (int i = 1; i <= done; i++) llama_memory_seq_rm(memory, i, -1, -1);
    }
    if (!ok) sense->Forget();
    return ok ? done : 0;
}

int ay_sense_next(ay_sense *sense, const char *before, char *out, int size) {
    if (size > 0) *out = 0;
    if (!sense || size <= 0 || !before || !*before) return 0;
    std::lock_guard<std::mutex> lock(sense->one);
    const Tokens text = sense->Text(Tail(before));
    if (text.empty() || !sense->Read(text)) return 0;

    struct Word { std::string text; Tokens tokens; float score; bool whole; };
    std::vector<int> order(static_cast<size_t>(sense->size));
    for (size_t i = 0; i < order.size(); i++) order[i] = static_cast<int>(i);
    const size_t looked = std::min<size_t>(order.size(), 64);
    std::partial_sort(order.begin(), order.begin() + static_cast<std::ptrdiff_t>(looked), order.end(),
                      [&](int a, int b) { return sense->next[static_cast<size_t>(a)] > sense->next[static_cast<size_t>(b)]; });
    std::vector<Word> found;
    for (size_t i = 0; i < looked && found.size() < AY_SENSE_WORDS; i++) {
        const std::string piece = sense->Piece(order[i]);
        if (Chinese(piece)) found.push_back({piece, {order[i]}, sense->next[static_cast<size_t>(order[i])], false});
    }
    // A word can have several tokens: it goes on as long as one of them is by far the most likely.
    llama_memory_t memory = llama_get_memory(sense->context);
    for (size_t step = 0; step < 3 && !found.empty(); step++) {
        sense->batch.n_tokens = 0;
        std::vector<int> rows(found.size(), -1);
        for (size_t i = 0; i < found.size(); i++) {
            if (found[i].whole) continue;
            const int sequence = static_cast<int>(i) + 1;
            if (step == 0) llama_memory_seq_cp(memory, 0, sequence, -1, -1);
            rows[i] = sense->batch.n_tokens;
            sense->Add(found[i].tokens.back(), text.size() + step, sequence, true);
        }
        if (!sense->batch.n_tokens) break;
        if (llama_decode(sense->context, sense->batch)) { sense->Forget(); return 0; }
        for (size_t i = 0; i < found.size(); i++) {
            if (rows[i] < 0) continue;
            const float *row = llama_get_logits_ith(sense->context, rows[i]);
            const int best = static_cast<int>(std::max_element(row, row + sense->size) - row);
            const float chance = row[best] - sense->Sum(row);
            const std::string piece = sense->Piece(best);
            if (chance < kGoesOn || !Chinese(piece) || found[i].text.size() + piece.size() > 12) {
                found[i].whole = true;
                continue;
            }
            found[i].text += piece;
            found[i].tokens.push_back(best);
            found[i].score += chance;
        }
    }
    for (int i = 1; i <= static_cast<int>(found.size()); i++) llama_memory_seq_rm(memory, i, -1, -1);
    std::stable_sort(found.begin(), found.end(), [](const Word &a, const Word &b) { return a.score > b.score; });
    std::string all;
    int count = 0;
    for (const Word &word : found) {
        if (("\t" + all + "\t").find("\t" + word.text + "\t") != std::string::npos) continue;
        if (all.size() + word.text.size() + 2 > static_cast<size_t>(size)) break;
        all += (count++ ? "\t" : "") + word.text;
    }
    std::memcpy(out, all.c_str(), all.size() + 1);
    return count;
}

void ay_sense_answer(ay_sense *sense, const char *before, const char *ask, char out[AY_SENSE_ANSWER]) {
    std::memset(out, ' ', AY_SENSE_ANSWER);
    std::vector<std::string> parts(1);
    for (const char *p = ask ? ask : ""; *p; p++) {
        if (*p == '\t') parts.emplace_back();
        else parts.back() += *p;
    }
    size_t used = std::min<size_t>(parts[0].size(), 20);
    std::memcpy(out, parts[0].data(), used);
    float scores[AY_SENSE_WORDS];
    const int count = static_cast<int>(parts.size()) - 2;
    if (count < 1 || count > AY_SENSE_WORDS) return;
    if (!sense) return;
    {
        std::lock_guard<std::mutex> lock(sense->one);
        if (sense->pause > 0 && sense->pause--) return;
    }
    std::vector<const char *> words;
    for (size_t i = 2; i < parts.size(); i++) words.push_back(parts[i].c_str());
    const auto start = std::chrono::steady_clock::now();
    const bool good = ay_sense_score(sense, ((before ? before : "") + parts[1]).c_str(), words.data(), count, scores) == count;
    const float took = std::chrono::duration<float, std::milli>(std::chrono::steady_clock::now() - start).count();
    {
        std::lock_guard<std::mutex> lock(sense->one);
        sense->time += (took - sense->time) / static_cast<float>(std::min(++sense->asked, 12));
        // The first ones read the model from the disk.
        if (sense->asked >= 24 && sense->time > kPatience) {
            sense->pause = kPause;
            sense->asked = 12;
        } else if (took > kStall) {
            sense->pause = kStallPause;
        }
    }
    if (!good) return;
    // Hundredths, so that no decimal point can look different in another language.
    for (int i = 0; i < count; i++) {
        char number[16];
        const int length = std::snprintf(number, sizeof number, " %d", static_cast<int>(std::lround(std::max(scores[i], -100.0f) * 100)));
        std::memcpy(out + used, number, static_cast<size_t>(length));
        used += static_cast<size_t>(length);
    }
}

float ay_sense_time(ay_sense *sense) {
    if (!sense) return 0;
    std::lock_guard<std::mutex> lock(sense->one);
    return sense->time;
}
