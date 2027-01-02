// Keeps the lists of 万象 in a package up to date: words that it has added, changed or taken out since.
//
// librime compiles <user>/dicts/x.dict.yaml instead of <shared>/dicts/x.dict.yaml if there is one. This
// writes such a list, made from the one in the package and ay_main.txt (tools/hotwords/build_words.py).
#pragma once

#ifdef __cplusplus
extern "C" {
#endif

/// To be called before every compilation, with the two data folders of librime (UTF-8). Takes ay_main.txt
/// from `user`, else from `shared`. Returns how many lists differ from the package, or -1 if something went
/// wrong: then that list stays as the package has it.
int ay_words_apply(const char *shared, const char *user);

#ifdef __cplusplus
}
#endif
