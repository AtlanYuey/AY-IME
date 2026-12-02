// Small append-only log in %APPDATA%\AY-IME\Logs\AYIMEServer.log, plus a crash
// handler that records where the server died and writes a minidump next to it.
#pragma once

#include <string>

namespace ayime::log {

void Init();                         // opens the log and installs the crash handler
void Write(const std::string& line); // UTF-8, one line, timestamped
void Write(const std::wstring& line);

}  // namespace ayime::log
