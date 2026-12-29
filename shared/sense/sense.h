// AY-IME: how well a word goes on from the text in front of it.
//
// A small language model reads the whole text in front of the caret, so 钓了很多 yu is 鱼 and
// 下了一整天的 yu is 雨. It runs on the device; nothing is sent anywhere. The same code and the same
// model file serve the keyboard on iOS and the server on Windows. Which model it is, and how another
// one takes its place, is written in docs/SENSE.md.
//
// Every function may be called from any thread; calls wait for each other.
#pragma once

#ifdef __cplusplus
extern "C" {
#endif

#ifdef AY_SENSE_DLL
#define AY_SENSE_API __declspec(dllexport)
#else
#define AY_SENSE_API
#endif

typedef struct ay_sense ay_sense;

/// `model`: path of the .gguf file, UTF-8. The weights stay in the file and are mapped, not copied.
/// NULL if it cannot be read.
AY_SENSE_API ay_sense *ay_sense_open(const char *model, int threads);
AY_SENSE_API void ay_sense_close(ay_sense *sense);

/// Reads the text in front once, so that the first letter of the next word does not have to wait.
AY_SENSE_API void ay_sense_read(ay_sense *sense, const char *before);

/// The most words that one call looks at.
#define AY_SENSE_WORDS 12

/// scores[i]: natural logarithm of the probability that words[i] comes after `before`, up to a
/// constant that is the same for all words of the call. Returns how many were scored, 0 on failure.
AY_SENSE_API int ay_sense_score(ay_sense *sense, const char *before, const char *const *words, int count, float *scores);

/// Words that are likely to come after `before`, the best one first, with tabs between them: Chinese
/// characters only. Returns how many there are, at most AY_SENSE_WORDS.
AY_SENSE_API int ay_sense_next(ay_sense *sense, const char *before, char *out, int size);

/// The size of an answer.
#define AY_SENSE_ANSWER 256

/// Answers data/rime/lua/ay_rank.lua. `ask`, the property "ay_ask", is a number, the words already
/// chosen for the front part of the letters, and the words to choose from, with tabs between them.
/// `out` becomes the same number and one score for each word, filled up with spaces; the number alone
/// says that there is no opinion. The caller puts `out` into the file named by the property
/// "ay_sense". Works with NULL for `sense`. On a device that is too slow it stops asking the model for
/// a while, so that typing never waits for it.
AY_SENSE_API void ay_sense_answer(ay_sense *sense, const char *before, const char *ask, char out[AY_SENSE_ANSWER]);

/// How long an answer took lately, in milliseconds; 0 before the first one.
AY_SENSE_API float ay_sense_time(ay_sense *sense);

#ifdef __cplusplus
}
#endif
