// "Sign in with ChatGPT" for open-source apps: translations run on the user's own ChatGPT
// plan instead of an API key. https://developers.openai.com/siwc/token-sharing-open-source
//
// The browser returns to a one-time listener on 127.0.0.1 (authorization code + PKCE).
// Tokens stay on this PC, encrypted for the Windows user; paired devices ask this PC to
// translate instead of getting a copy, because refresh tokens can only be used once.
#pragma once

#include <atomic>
#include <functional>
#include <mutex>
#include <string>
#include <thread>

#include "Ai.h"
#include "Json.h"

namespace ayime {

class ChatGpt {
public:
    ChatGpt() = default;
    ~ChatGpt();
    ChatGpt(const ChatGpt&) = delete;
    ChatGpt& operator=(const ChatGpt&) = delete;

    std::function<void()> onChange;

    void Load();
    bool SignedIn();
    json::Value State();   // {"state":"out"|"waiting"|"in","email","model","error"}
    // Returns the address to open in the browser and waits for it in the background.
    std::string Begin(std::string& error);
    void Cancel();
    void SignOut();        // also tells OpenAI to forget the token
    std::string Models();  // JSON: {"ok":true,"models":[{"id","name"}],"model":…}
    void SetModel(const std::string& id);
    AiResult Ask(const std::string& instructions, const std::string& text);

private:
    struct Account {
        std::string hostId;     // names this installation; stays the same between sign-ins
        std::string clientId;   // issued at the first sign-in
        std::string refresh, access, idToken;
        double expires = 0;     // ms since 1970
        std::string email, model;
    };
    struct Attempt {
        uintptr_t listener = 0;
        std::string redirect, state, nonce, verifier, clientId;
    };
    void Save();   // requires mutex_
    void Stop();   // ends a waiting sign-in
    void Wait(Attempt attempt);
    std::string Exchange(const Attempt& attempt, const std::string& code, const std::string& clientId);
    std::string AccessToken(bool force, std::string& error);
    static bool CheckIdToken(const std::string& token, const std::string& clientId, const std::string& nonce,
                             std::string& email);

    std::mutex mutex_;
    Account account_;
    std::string error_;
    std::atomic<bool> waiting_{false};
    std::atomic<bool> cancel_{false};
    std::mutex refreshMutex_;   // refresh tokens rotate: one refresh at a time
    std::mutex attemptMutex_;   // guards thread_
    std::thread thread_;
};

}  // namespace ayime
