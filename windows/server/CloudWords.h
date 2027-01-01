// Personal words as every device keeps them in cloud storage (docs/CLOUD.md). Plain C++ without
// Windows, shared cases with ios/Shared/Sync/CloudWords.swift in tools/cloud.
//
// Every device writes only its own two files and reads those of the others, so nothing in the
// storage is ever overwritten by somebody else: `<id>.all` has all its words, `<id>.new` those
// that changed since. librime merges by the number of uses, in any order and any number of times.
#pragma once

#include <cstdint>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

namespace ayime::cloud {

struct Row {
    std::string key;      // "code\tword"
    int commits = 0;      // negative: deleted
    double weight = 0;    // recent use, as of Words::tick
};

struct Words {
    double tick = 0;      // librime's clock of that dictionary: words typed so far
    std::string name;     // of the device
    double time = 0;      // when it was written, ms since 1970
    std::vector<Row> rows;
};

// What the storage is known to have: hash of the key -> uses.
using Known = std::unordered_map<uint64_t, int>;

// librime's text snapshot (sync/<id>/wanxiang.userdb.txt).
bool FromSnapshot(std::string_view text, Words& out);
std::string ToSnapshot(const Words& words, const std::string& from);
// The words in our own export that librime does not offer any more, or soon will not, as a snapshot
// that brings them back once it is merged. Empty if there are none.
std::string Woken(std::string_view exported);

// The content of a file in the storage, before compression and encryption.
std::string Write(const Words& words);
bool Read(std::string_view text, Words& out);

// Own words the storage does not have like this yet.
std::vector<Row> Changed(const Words& own, const Known& known);
// Words of another device that are news here, with the uses librime needs to take them over.
// Once they are merged: Remember() everything in that file as it was.
std::vector<Row> News(const Words& theirs, const Known& known);
void Remember(Known& known, const std::vector<Row>& rows);
// Adds newer rows to those already in the own `.new` file.
void Overlay(Words& mine, const std::vector<Row>& rows, double tick);
// A new `.all`: the own words with what `.new` and `changed` say beyond them.
Words Full(Words own, const Words& mine, const std::vector<Row>& changed);

std::string SaveKnown(const Known& known);
bool LoadKnown(std::string_view data, Known& out);

// Raw DEFLATE (RFC 1951).
std::string Deflate(std::string_view data);
bool Inflate(std::string_view data, size_t size, std::string& out);   // `size`: of the result

// Payload before encryption: 1 byte (0 as is, 1 deflated), size (4 bytes, little endian), data.
std::string Squeeze(std::string_view text);
bool Unsqueeze(std::string_view payload, std::string& text);

// The sync password: 19 random letters and digits and one that checks them, so that a slip while
// copying it to another device shows at once. As it is stored and used for the key: no dashes.
constexpr size_t kPasswordLength = 20;
std::string MakePassword(const uint8_t random[kPasswordLength - 1]);
std::string CleanPassword(std::string_view typed);     // "" if it cannot be one
std::string ShownPassword(const std::string& clean);   // ABCDE-FGHJK-…

}  // namespace ayime::cloud
