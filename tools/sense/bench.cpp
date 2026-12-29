// Asks the whole engine, with and without a model, which word it offers first.
//
//   bench <shared data> <user data> <schema> <model.gguf or -> <questions.tsv> [threads] [answers.tsv]
//
// A question is a line of: group, text in front of the caret, letters, right word. Prints how many
// were right for each group and how long a key press took. See docs/SENSE.md.
#include <rime_api.h>

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <map>
#include <string>
#include <vector>

#include "../../shared/sense/sense.h"

namespace {

struct Host {
    ay_sense *sense = nullptr;
    std::string before;
    std::string answers;   // the file that the engine reads
    int asked = 0;
};

void Told(void *context, RimeSessionId, const char *type, const char *value) {
    auto *host = static_cast<Host *>(context);
    if (std::string(type) != "property" || std::string(value).rfind("ay_ask=", 0) != 0) return;
    char out[AY_SENSE_ANSWER];
    ay_sense_answer(host->sense, host->before.c_str(), value + 7, out);
    std::ofstream(host->answers, std::ios::binary).write(out, sizeof out);
    host->asked++;
}

std::vector<std::string> Split(const std::string &line) {
    std::vector<std::string> parts(1);
    for (char c : line) {
        if (c == '\t') parts.emplace_back();
        else if (c != '\r') parts.back() += c;
    }
    return parts;
}

/// The Chinese characters right in front of the caret, at most eight, as the front ends hand over.
std::string Near(const std::string &text) {
    size_t at = text.size();
    for (int n = 0; n < 8 && at >= 3; n++) {
        const unsigned char c = static_cast<unsigned char>(text[at - 3]);
        if (c < 0xE4 || c > 0xE9) break;
        at -= 3;
    }
    return text.substr(at);
}

}  // namespace

int main(int count, char **arg) {
    if (count < 6) {
        std::fprintf(stderr, "bench <shared> <user> <schema> <model.gguf or -> <questions.tsv> [threads] [answers.tsv]\n");
        return 2;
    }
    Host host;
    host.answers = std::string(arg[2]) + "/ay_sense.txt";
    if (std::string(arg[4]) != "-") {
        host.sense = ay_sense_open(arg[4], count > 6 ? std::atoi(arg[6]) : 1);
        if (!host.sense) { std::fprintf(stderr, "cannot read %s\n", arg[4]); return 1; }
    }
    RimeApi *api = rime_get_api();
    RIME_STRUCT(RimeTraits, traits);
    traits.shared_data_dir = arg[1];
    traits.user_data_dir = arg[2];
    traits.app_name = "rime.sense";
    traits.distribution_name = traits.distribution_code_name = "AY-IME";
    traits.distribution_version = "1";
    traits.min_log_level = 2;
    traits.log_dir = "";
    api->setup(&traits);
    api->set_notification_handler(Told, &host);
    api->initialize(&traits);
    if (api->start_maintenance(False)) api->join_maintenance_thread();
    const RimeSessionId session = api->create_session();
    api->select_schema(session, arg[3]);
    if (host.sense) api->set_property(session, "ay_sense", host.answers.c_str());

    std::ifstream questions(arg[5]);
    std::ofstream answers(count > 7 ? arg[7] : "/dev/null");
    std::map<std::string, std::pair<int, int>> groups;
    std::vector<double> times;
    int right = 0, all = 0;
    for (std::string line; std::getline(questions, line);) {
        if (line.empty() || line[0] == '#') continue;
        const auto q = Split(line);
        if (q.size() < 4) continue;
        host.before = q[1];
        api->set_property(session, "ay_line", q[1].c_str());
        api->set_property(session, "ay_before", Near(q[1]).c_str());
        ay_sense_read(host.sense, q[1].c_str());   // the front ends do this between two words
        std::string first;
        for (char key : q[2]) {
            const auto start = std::chrono::steady_clock::now();
            api->process_key(session, key, 0);
            RIME_STRUCT(RimeContext, context);
            if (api->get_context(session, &context)) {
                first = context.menu.num_candidates ? context.menu.candidates[0].text : "";
                api->free_context(&context);
            }
            times.push_back(std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count());
        }
        api->clear_composition(session);
        const bool good = first == q[3];
        groups[q[0]].first += good;
        groups[q[0]].second++;
        right += good;
        all++;
        answers << line << '\t' << first << '\n';
        if (!good) std::printf("  %s [%s] %s, not %s\n", q[1].c_str(), q[2].c_str(), first.c_str(), q[3].c_str());
    }
    std::sort(times.begin(), times.end());
    for (const auto &[name, n] : groups) std::printf("%s %d/%d  ", name.c_str(), n.first, n.second);
    std::printf("\nright: %d of %d; asked %d times; a key press: half under %.1f ms, nine of ten under %.1f ms, longest %.1f ms\n",
                right, all, host.asked, times.empty() ? 0 : times[times.size() / 2],
                times.empty() ? 0 : times[times.size() * 9 / 10], times.empty() ? 0 : times.back());
    api->destroy_session(session);
    api->finalize();
    ay_sense_close(host.sense);
    return 0;
}
