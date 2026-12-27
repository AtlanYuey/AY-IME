// The Windows firewall rule that lets paired phones reach this PC.
#pragma once

#include <string>

namespace ayime::firewall {

enum class State {
    Unknown,   // not looked at yet, or Windows does not tell
    Open,      // a phone on any of the networks this PC is connected to can reach us
    Blocked,
};

// Looks at the rules for `program` on every network that is connected now (each can be
// "private" or "public"). Takes a moment; needs COM on this thread.
State Check(const std::wstring& program);

// Replaces every inbound rule for `program` with one that allows the local network.
// Needs administrator rights ("AYIMEServer.exe /firewall").
bool Allow(const std::wstring& program);

std::wstring ProgramPath();
const char* Name(State state);

}  // namespace ayime::firewall
