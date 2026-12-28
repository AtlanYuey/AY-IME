// Makes the 万象 language model small enough for a phone: trim <in.gram> <out.gram> [limit]
//
// The model lists phrases of two to nine characters with a score each. Four of five phrases have
// four characters, most of them with a score close to the lowest; these are left out. Measured with
// sentences typed as whole pinyin (first candidate right): no model 65.5 %, this one 77.0 %, all of
// it 79.8 %, at 149 MB instead of 384 MB.
//
// The file (see librime-octagram, gram_db.cc): 32 bytes of format name, 4 of checksum, the number of
// units, the distance to them, then the units of a double array (darts-clone) whose keys are the
// phrases, two bytes for most characters. Build with -I<folder of librime's darts.h>.
#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>

#include "darts.h"

namespace {

constexpr char kFormat[] = "Rime::Grammar/1.0";
constexpr size_t kHeader = 44;
constexpr double kScale = 10000;   // GramDb::kValueScale

const uint32_t* units;
size_t unitCount;
double limit = 17.5;

bool HasLeaf(uint32_t u) { return u >> 8 & 1; }
uint32_t Label(uint32_t u) { return u & (1u << 31 | 0xff); }
uint32_t Offset(uint32_t u) { return (u >> 10) << ((u & (1u << 9)) >> 6); }

/// How many bytes the character takes whose first byte is `c` (gram_encoding.cc).
int Bytes(unsigned char c) { return !(c & 0x80) ? 1 : (c & 0xF0) == 0xE0 ? (c & 15) + 1 : 2; }

struct Phrases {
    std::string keys;                              // each ends with a zero
    std::vector<std::pair<size_t, int>> entries;   // where the key starts, score
};

/// Everything below the unit at `at`. `length`: characters so far; `rest`: bytes the last one lacks;
/// `ends`: a `$` came, the end of a sentence (the same byte can be the second half of a character).
void Walk(size_t at, int length, int rest, bool ends, std::string& key, Phrases& out) {
    const uint32_t unit = units[at];
    const size_t base = at ^ Offset(unit);
    if (HasLeaf(unit) && rest == 0) {
        const int score = units[base] & 0x7fffffff;
        if (length != 4 || ends || score / kScale >= limit) {
            out.entries.emplace_back(out.keys.size(), score);
            out.keys.append(key).push_back('\0');
        }
    }
    for (int c = 1; c < 256; ++c) {
        const size_t next = base ^ static_cast<size_t>(c);
        if (next >= unitCount || Label(units[next]) != static_cast<uint32_t>(c)) continue;
        key.push_back(static_cast<char>(c));
        if (rest > 0) Walk(next, length, rest - 1, ends, key, out);
        else if (c == '$') Walk(next, length, 0, true, key, out);
        else Walk(next, length + 1, Bytes(c) - 1, ends, key, out);
        key.pop_back();
    }
}

int Fail(const char* what) {
    std::fprintf(stderr, "trim: %s\n", what);
    return 1;
}

}  // namespace

int main(int argc, char** argv) {
    if (argc < 3) return Fail("usage: trim <in.gram> <out.gram> [limit]");
    if (argc > 3) limit = std::atof(argv[3]);

    const int file = open(argv[1], O_RDONLY);
    struct stat info{};
    if (file < 0 || fstat(file, &info) != 0 || static_cast<size_t>(info.st_size) < kHeader) return Fail("cannot read the model");
    const size_t size = info.st_size;
    void* map = mmap(nullptr, size, PROT_READ, MAP_SHARED, file, 0);
    if (map == MAP_FAILED) return Fail("cannot map the model");
    const char* data = static_cast<const char*>(map);
    uint32_t count;
    int32_t distance;
    std::memcpy(&count, data + 36, 4);
    std::memcpy(&distance, data + 40, 4);
    if (std::strncmp(data, kFormat, sizeof kFormat - 2) != 0 || distance != 4 || kHeader + count * size_t(4) > size)
        return Fail("this is not a model of the known format");
    units = reinterpret_cast<const uint32_t*>(data + kHeader);
    unitCount = count;

    std::vector<Phrases> parts(256);               // by first byte, so the whole stays in order
    std::atomic<int> next{1};
    std::vector<std::thread> threads;
    const size_t base = Offset(units[0]);
    for (unsigned i = 0; i < std::max(1u, std::thread::hardware_concurrency()); ++i)
        threads.emplace_back([&] {
            for (int c; (c = next++) < 256;) {
                const size_t at = base ^ static_cast<size_t>(c);
                if (at >= unitCount || Label(units[at]) != static_cast<uint32_t>(c)) continue;
                std::string key(1, static_cast<char>(c));
                Walk(at, 1, Bytes(c) - 1, false, key, parts[c]);
            }
        });
    for (auto& t : threads) t.join();

    std::vector<const char*> keys;
    std::vector<int> scores;
    for (const auto& part : parts)
        for (const auto& [start, score] : part.entries) {
            keys.push_back(part.keys.data() + start);
            scores.push_back(score);
        }
    // Another scale of scores would leave far more or far fewer.
    if (keys.size() < 12'000'000 || keys.size() > 30'000'000) {
        std::fprintf(stderr, "trim: %zu phrases left; the model has changed, choose the limit anew\n", keys.size());
        return 1;
    }

    Darts::DoubleArray trie;
    if (trie.build(keys.size(), keys.data(), nullptr, scores.data()) != 0) return Fail("cannot build the trie");
    for (size_t i = 0; i < keys.size(); i += 9973)
        if (trie.exactMatchSearch<int>(keys[i]) != scores[i]) return Fail("a phrase was lost");

    char header[kHeader] = {};
    std::memcpy(header, kFormat, sizeof kFormat);
    count = static_cast<uint32_t>(trie.size());
    std::memcpy(header + 36, &count, 4);
    std::memcpy(header + 40, &distance, 4);
    std::FILE* out = std::fopen(argv[2], "wb");
    if (!out) return Fail("cannot write");
    const bool ok = std::fwrite(header, 1, kHeader, out) == kHeader
        && std::fwrite(trie.array(), 1, trie.total_size(), out) == trie.total_size();
    if (std::fclose(out) != 0 || !ok) return Fail("cannot write");
    std::printf("%zu phrases, %zu MB\n", keys.size(), trie.total_size() / 1'000'000);
    return 0;
}
