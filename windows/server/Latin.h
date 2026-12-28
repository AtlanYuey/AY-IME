// Spanish: words for what was typed, accents that were left out, and what comes next, from the
// tables of tools/latin/build_spanish.py. LatinWords does exactly what ios/Shared/Predict/
// LatinWords.swift does (tools/latin/cases.txt keeps the two together); LatinInput is the typing.
// No Windows calls here: tests/LatinTest.cpp covers it.
#pragma once

#include <cstdint>
#include <filesystem>
#include <optional>
#include <string>
#include <vector>

namespace ayime {

class LatinWords {
public:
    struct Offer {
        std::vector<std::wstring> items;
        bool replaces = false;   // the first one is what was typed, with its accents
    };

    bool Load(const std::filesystem::path& folder);
    bool Loaded() const { return !words_.empty(); }
    // For `typed`, the letters in front of the caret; `line` is the text in front of them.
    Offer For(const std::wstring& typed, const std::wstring& line) const;
    // Words that often follow the end of `line`.
    std::vector<std::wstring> Follow(const std::wstring& line) const;

    static bool IsLetter(wchar_t c);

private:
    struct Found {
        std::wstring word;
        int score;
        bool whole;
    };
    std::vector<Found> Beginning(const std::string& key, const std::wstring& typed, const std::vector<std::wstring>& expected) const;
    std::vector<std::wstring> Corrections(const std::string& key) const;
    std::vector<std::wstring> Continuations(const std::vector<std::wstring>& words) const;
    std::vector<std::wstring> Lookup(const std::string& key) const;
    size_t LowerBound(const std::string& key) const;

    std::string words_, next_;
};

// The word that is being typed in one application.
class LatinInput {
public:
    struct Answer {
        bool eaten = false;
        std::wstring commit;
    };

    Answer Key(const LatinWords& words, uint32_t keysym, uint32_t mask);
    Answer Choose(size_t index);
    // Ends the word as it was typed.
    std::wstring Finish();
    // Another place in the text: nothing is known about what is in front of it.
    void Forget() { line_.clear(); space_ = false; }

    const std::wstring& Word() const { return word_; }
    const std::vector<std::wstring>& Items() const { return items_; }
    int Highlighted() const { return highlighted_; }

private:
    void Refresh(const LatinWords& words);
    std::wstring Write(std::wstring text);

    std::wstring word_, line_;           // typed so far, and what we wrote in front of it
    std::vector<std::wstring> items_;
    int highlighted_ = 0;
    bool space_ = false;                 // a candidate was chosen: a space comes before the next word
};

}  // namespace ayime
