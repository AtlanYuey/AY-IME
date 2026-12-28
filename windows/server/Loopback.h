// The last step of a sign-in in the browser: it comes back to a one-time listener on 127.0.0.1.
#pragma once

#include <atomic>
#include <cstdint>
#include <functional>
#include <map>
#include <string>

namespace ayime::loopback {

using Query = std::map<std::string, std::string>;
constexpr uintptr_t kNone = ~uintptr_t(0);

std::string RandomText(size_t bytes);   // URL-safe

// Listens on a free port; `redirect` becomes the address the browser has to return to.
uintptr_t Open(std::string& redirect);
// Waits up to five minutes for a visit with this `state`, and closes the listener. `finish` gets
// what the browser brought and returns what went wrong; the browser shows that, or `done`.
// Returns the problem, empty when there was none.
std::string Await(uintptr_t listener, const std::string& state, const std::atomic<bool>& cancel, const std::string& done,
                  const std::function<std::string(const Query&)>& finish);

}  // namespace ayime::loopback
