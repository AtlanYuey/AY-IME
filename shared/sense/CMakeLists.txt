# The small language model as one library: this folder and llama.cpp, nothing else.
#   cmake -S shared/sense -B <build> -DLLAMA_DIR=<folder from tools/sense/fetch.sh runtime> [-DAY_SENSE_AVX2=ON]
# On Windows a DLL that needs no other DLL; everywhere else a static library.
cmake_minimum_required(VERSION 3.21)
if(MSVC)
  set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
endif()
cmake_policy(SET CMP0091 NEW)
project(ay_sense C CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

option(AY_SENSE_AVX2 "For processors with AVX2, FMA, F16C and BMI2" OFF)
if(NOT EXISTS "${LLAMA_DIR}/include/llama.h")
  message(FATAL_ERROR "LLAMA_DIR has to be the source of llama.cpp (tools/sense/fetch.sh runtime <folder>)")
endif()

set(BUILD_SHARED_LIBS OFF)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
foreach(off LLAMA_BUILD_COMMON LLAMA_BUILD_TESTS LLAMA_BUILD_TOOLS LLAMA_BUILD_EXAMPLES LLAMA_BUILD_SERVER LLAMA_BUILD_APP
            LLAMA_OPENSSL GGML_NATIVE GGML_OPENMP GGML_METAL GGML_BLAS GGML_ACCELERATE GGML_CPU_REPACK GGML_AVX512 GGML_AVX_VNNI)
  set(${off} OFF CACHE BOOL "" FORCE)
endforeach()
foreach(simd GGML_AVX GGML_AVX2 GGML_FMA GGML_F16C GGML_BMI2)
  set(${simd} ${AY_SENSE_AVX2} CACHE BOOL "" FORCE)
endforeach()
add_subdirectory("${LLAMA_DIR}" llama EXCLUDE_FROM_ALL)

if(WIN32)
  add_library(ay_sense SHARED sense.cpp)
  target_compile_definitions(ay_sense PRIVATE AY_SENSE_DLL WIN32_LEAN_AND_MEAN NOMINMAX _CRT_SECURE_NO_WARNINGS)
  set_target_properties(ay_sense PROPERTIES PREFIX "" OUTPUT_NAME "$<IF:$<BOOL:${AY_SENSE_AVX2}>,AYIMESense.avx2,AYIMESense.base>")
  if(MINGW)
    target_link_options(ay_sense PRIVATE -static)
  endif()
else()
  add_library(ay_sense STATIC sense.cpp)
endif()
target_link_libraries(ay_sense PRIVATE llama)
