# One library for the app: librime with its plugins, the small language model, and the way to them from Kotlin.
# The static libraries come from android/scripts/build-native.sh.
cmake_minimum_required(VERSION 3.31)
project(ayime LANGUAGES C CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(VENDOR "${CMAKE_CURRENT_SOURCE_DIR}/../../../../vendor/${ANDROID_ABI}")
if(NOT EXISTS "${VENDOR}/lib/librime.a")
  message(FATAL_ERROR "No engine for ${ANDROID_ABI}: run android/scripts/build-native.sh ${ANDROID_ABI}")
endif()

foreach(name rime ay_sense llama ggml ggml-cpu ggml-base opencc yaml-cpp leveldb marisa)
  add_library(v_${name} STATIC IMPORTED)
  set_target_properties(v_${name} PROPERTIES IMPORTED_LOCATION "${VENDOR}/lib/lib${name}.a")
endforeach()

set(WORDS "${CMAKE_CURRENT_SOURCE_DIR}/../../../../../shared/words")
add_library(ayime SHARED ayime.cpp "${WORDS}/words.cpp")
target_include_directories(ayime PRIVATE "${VENDOR}/include" "${WORDS}")
target_compile_options(ayime PRIVATE -Wall -Wextra -fvisibility=hidden)
target_link_libraries(ayime PRIVATE
  # The modules of librime announce themselves when they are loaded; nothing calls them by name.
  "$<LINK_LIBRARY:WHOLE_ARCHIVE,v_rime>"
  v_opencc v_yaml-cpp v_leveldb v_marisa
  v_ay_sense v_llama v_ggml v_ggml-cpu v_ggml-base
  log)
target_link_options(ayime PRIVATE -Wl,--exclude-libs,ALL -Wl,--gc-sections)
