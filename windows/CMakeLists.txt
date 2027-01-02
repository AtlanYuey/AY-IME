# AY-IME for Windows.
#
#   AYIME.<arch>.dll   TSF text service (x86, x64, arm64, arm64ec: one configure per arch;
#                      CI links arm64 + arm64ec into one ARM64X DLL, see windows.yml)
#   AYIMEServer.exe    librime host + candidate window (x64; runs emulated on arm64)
#   AYIMESettings.exe  settings window (x64; needs -DWEBVIEW2_DIR)
#
# Configure the server with -DRIME_INCLUDE_DIR=... -DRIME_LIBRARY=.../rime.lib,
# or -DAYIME_BUILD_SERVER=OFF to build only the text service.
cmake_minimum_required(VERSION 3.25)
project(AYIME VERSION 0.1.0 LANGUAGES CXX RC)

option(AYIME_BUILD_SERVER "Build AYIMEServer.exe" ON)
set(RIME_INCLUDE_DIR "" CACHE PATH "Directory containing rime_api.h")
set(RIME_LIBRARY "" CACHE FILEPATH "rime.lib import library")
set(WEBVIEW2_DIR "" CACHE PATH "Microsoft.Web.WebView2 package: its build/native folder")

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
# Static CRT: the text service loads into every application and must not
# depend on a particular Visual C++ runtime being installed.
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

string(TOLOWER "${CMAKE_GENERATOR_PLATFORM}" _platform)
if(_platform STREQUAL "win32")
  set(AYIME_ARCH x86)
elseif(_platform STREQUAL "arm64")
  set(AYIME_ARCH arm64)
elseif(_platform STREQUAL "arm64ec")
  set(AYIME_ARCH arm64ec)
else()
  set(AYIME_ARCH x64)
endif()

add_compile_definitions(UNICODE _UNICODE WINVER=0x0A00 _WIN32_WINNT=0x0A00 NOMINMAX)
add_compile_options(/utf-8 /W4 /permissive- /Zc:__cplusplus /EHsc /sdl /guard:cf /MP
                    /wd4100 /wd4201)
add_link_options(/guard:cf /DYNAMICBASE /NXCOMPAT)
if(NOT AYIME_ARCH MATCHES "^arm64")
  add_link_options(/CETCOMPAT)
endif()

# ---------------------------------------------------------------- text service
add_library(AYIME SHARED
  tsf/Dll.cpp
  tsf/TextService.cpp
  tsf/PipeClient.cpp
  tsf/KeyMap.cpp
  tsf/DisplayAttribute.cpp
  tsf/LangBarButton.cpp
  tsf/AYIME.def
  tsf/AYIME.rc)
set_target_properties(AYIME PROPERTIES OUTPUT_NAME "AYIME.${AYIME_ARCH}")
target_link_libraries(AYIME PRIVATE uuid ole32 oleaut32 advapi32 user32 gdi32)
# x64 programs on Windows on ARM read the same COM registration as native ones,
# so the DLL registered there must be ARM64X (ARM64 + ARM64EC code in one file).
# The ARM64 and ARM64EC builds copy every link input (objects, CRT libraries) to
# AYIME.repro; CI links both sets with /MACHINE:ARM64X (see windows.yml).
if(AYIME_ARCH MATCHES "^arm64")
  set(_repro "${CMAKE_BINARY_DIR}/AYIME.repro")
  file(MAKE_DIRECTORY "${_repro}")
  target_link_options(AYIME PRIVATE "/LINKREPRO:${_repro}")
endif()

# Loads the text service like an application does (run by CI on Windows on ARM).
if(NOT AYIME_ARCH STREQUAL "arm64ec")
  add_executable(AYIMELoadTest tests/LoadTest.cpp)
  set_target_properties(AYIMELoadTest PROPERTIES OUTPUT_NAME "AYIMELoadTest.${AYIME_ARCH}")
  target_link_libraries(AYIMELoadTest PRIVATE uuid ole32)
endif()

# ---------------------------------------------------------------- server
if(AYIME_BUILD_SERVER)
  if(NOT RIME_INCLUDE_DIR OR NOT RIME_LIBRARY)
    message(FATAL_ERROR "Set RIME_INCLUDE_DIR and RIME_LIBRARY (or -DAYIME_BUILD_SERVER=OFF)")
  endif()
  add_executable(AYIMEServer WIN32
    server/main.cpp
    server/Server.cpp
    server/Translate.cpp
    server/Ai.cpp
    server/ChatGpt.cpp
    server/Cloud.cpp
    server/CloudDrive.cpp
    server/CloudSeal.cpp
    server/CloudWords.cpp
    server/Http.cpp
    server/Loopback.cpp
    server/RimeHost.cpp
    server/Latin.cpp
    server/Builder.cpp
    server/Panel.cpp
    server/CandidateWindow.cpp
    server/MenuWindow.cpp
    server/Settings.cpp
    server/Hotwords.cpp
    server/Json.cpp
    server/Crypto.cpp
    server/Snapshots.cpp
    server/Sync.cpp
    server/Log.cpp
    server/Backdrop.cpp
    server/Firewall.cpp
    server/Grammar.cpp
    server/Sense.cpp
    ../shared/words/words.cpp
    server/AYIMEServer.rc)
  target_include_directories(AYIMEServer PRIVATE "${RIME_INCLUDE_DIR}")
  # Lets the settings window sign in to Google itself. A release gets it from the workflow; without
  # it the iPhone signs in and shares the account with this computer.
  if(DEFINED ENV{AYIME_GOOGLE_SECRET} AND NOT "$ENV{AYIME_GOOGLE_SECRET}" STREQUAL "")
    set_source_files_properties(server/CloudDrive.cpp PROPERTIES COMPILE_DEFINITIONS "AYIME_GOOGLE_SECRET=\"$ENV{AYIME_GOOGLE_SECRET}\"")
  endif()
  target_link_libraries(AYIMEServer PRIVATE "${RIME_LIBRARY}"
    d3d11 dxgi d2d1 dwrite dcomp dxguid shcore winhttp bcrypt crypt32 ws2_32 iphlpapi dnsapi
    shell32 ole32 oleaut32 advapi32 user32 gdi32 dbghelp dwmapi windowsapp CoreMessaging)
  # The manifest comes from AYIMEServer.rc.
  target_link_options(AYIMEServer PRIVATE /MANIFEST:NO)

  # Types "nihao" into a running server (CI smoke test of the installed copy).
  add_executable(AYIMEPipeTest tests/PipeTest.cpp)
  target_link_libraries(AYIMEPipeTest PRIVATE advapi32 user32 gdi32)
  # Types into Notepad through TSF with real key events and takes screenshots (CI).
  add_executable(AYIMETypeTest tests/TypeTest.cpp)
  target_link_libraries(AYIMETypeTest PRIVATE ole32 uuid user32 gdi32 shell32 advapi32 ws2_32 dbghelp)
  # How long the small model takes on this computer (CI).
  add_executable(AYIMESenseTest tests/SenseTest.cpp)
  add_executable(AYIMEPairsTest tests/PairsTest.cpp)
  add_executable(AYIMEWordsTest ../shared/words/test.cpp ../shared/words/words.cpp)
  add_executable(AYIMETypesetTest tests/TypesetTest.cpp)
  add_executable(AYIMELatinTest tests/LatinTest.cpp server/Latin.cpp)
  add_executable(AYIMEGroupTest tests/GroupTest.cpp server/Json.cpp)
  add_executable(AYIMESnapshotsTest tests/SnapshotsTest.cpp server/Snapshots.cpp server/CloudWords.cpp server/Json.cpp)
  add_executable(AYIMECloudTest tests/CloudTest.cpp server/CloudSeal.cpp server/CloudWords.cpp server/Crypto.cpp server/Json.cpp)
  target_link_libraries(AYIMECloudTest PRIVATE bcrypt crypt32)
endif()

# ---------------------------------------------------------------- settings app
if(AYIME_BUILD_SERVER AND WEBVIEW2_DIR)
  add_executable(AYIMESettings WIN32
    settings/main.cpp
    server/Json.cpp
    server/Backdrop.cpp
    settings/AYIMESettings.rc)
  target_include_directories(AYIMESettings PRIVATE "${WEBVIEW2_DIR}/include")
  target_link_libraries(AYIMESettings PRIVATE "${WEBVIEW2_DIR}/${AYIME_ARCH}/WebView2LoaderStatic.lib"
    dwmapi dwrite shell32 ole32 oleaut32 advapi32 user32 gdi32 version dxgi uxtheme windowsapp CoreMessaging)
  target_link_options(AYIMESettings PRIVATE /MANIFEST:NO)
endif()
