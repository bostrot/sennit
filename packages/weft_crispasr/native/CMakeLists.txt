# Builds libweft_crispasr: CrispASR's Cohere Transcribe 2 backend and its
# audio decoder, from a pinned CrispASR source, as one shared library.
#
# Everything is fetched by commit and checked against a SHA-256, so a build
# from the same pins yields the same library. Only the targets the wrapper
# needs are built (cohere_v2, crispasr-core, ctc-align, glint and ggml), not
# CrispASR's other backends, and all of it is linked statically and kept
# private: the library exports the weft_asr_* functions and nothing else, so
# its ggml cannot clash with the ggml that the Whisper and llama.cpp plugins
# load beside it.
cmake_minimum_required(VERSION 3.21)

project(weft_crispasr LANGUAGES C CXX)
if(APPLE)
  enable_language(OBJC OBJCXX)
endif()

# The pins. Change them together: the ggml commit is the submodule CrispASR
# records at its commit (`git ls-tree <commit> ggml`).
set(WEFT_CRISPASR_VERSION "0.8.57")
set(WEFT_CRISPASR_COMMIT "328e046a018610c4ac0354b1cc0d6fe2a9694f8e")
set(WEFT_CRISPASR_SHA256 "fc15d32714340df465a8e8c61f9fe82a4b16c15f4890a16d8218a638e5ec1a3d")
set(WEFT_GGML_COMMIT "1c9bc9943061adb75142f0b1385f779c76379539")
set(WEFT_GGML_SHA256 "fbac858f7c0b331a5bd07d699917df96f5398b5e914256fe9efd1dde0953a0de")

# A directory already holding the sources (both archives unpacked, ggml in
# its `ggml/` folder) skips the download, for offline and cached builds.
set(WEFT_CRISPASR_SOURCE_DIR "" CACHE PATH "Unpacked CrispASR source with ggml/")

include(FetchContent)
if(WEFT_CRISPASR_SOURCE_DIR)
  set(crispasr_SOURCE_DIR "${WEFT_CRISPASR_SOURCE_DIR}")
else()
  FetchContent_Declare(crispasr
    URL "https://github.com/CrispStrobe/CrispASR/archive/${WEFT_CRISPASR_COMMIT}.tar.gz"
    URL_HASH "SHA256=${WEFT_CRISPASR_SHA256}"
    DOWNLOAD_EXTRACT_TIMESTAMP TRUE)
  FetchContent_Populate(crispasr)
  FetchContent_Declare(crispasr_ggml
    URL "https://github.com/CrispStrobe/ggml/archive/${WEFT_GGML_COMMIT}.tar.gz"
    URL_HASH "SHA256=${WEFT_GGML_SHA256}"
    SOURCE_DIR "${crispasr_SOURCE_DIR}/ggml"
    DOWNLOAD_EXTRACT_TIMESTAMP TRUE)
  FetchContent_Populate(crispasr_ggml)
endif()

# CrispASR's src/CMakeLists.txt finds a few folders through CMAKE_SOURCE_DIR,
# which is this project and not CrispASR when it is built as a part of one.
# Its own root is PROJECT_SOURCE_DIR there, which is what those lines mean.
file(READ "${crispasr_SOURCE_DIR}/src/CMakeLists.txt" _crispasr_src_cmake)
string(REPLACE "\${CMAKE_SOURCE_DIR}" "\${PROJECT_SOURCE_DIR}"
  _crispasr_src_patched "${_crispasr_src_cmake}")
if(NOT _crispasr_src_patched STREQUAL _crispasr_src_cmake)
  file(WRITE "${crispasr_SOURCE_DIR}/src/CMakeLists.txt" "${_crispasr_src_patched}")
endif()

# Static everything, no -march=native (the library runs on phones and
# computers other than the one that built it: arm64 gets ggml's NEON baseline,
# x86-64 its AVX2 one), no optional codecs, downloads or tools. Ogg/Opus, the
# format voice messages arrive in, is decoded by CrispASR's own decoder.
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CRISPASR_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(CRISPASR_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(CRISPASR_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(CRISPASR_CURL OFF CACHE BOOL "" FORCE)
set(CRISPASR_SDL2 OFF CACHE BOOL "" FORCE)
set(CRISPASR_OPUS OFF CACHE BOOL "" FORCE)
set(CRISPASR_AMR OFF CACHE BOOL "" FORCE)
set(CRISPASR_NO_C2PA_NATIVE ON CACHE BOOL "" FORCE)
set(CRISPASR_WITH_ESPEAK_NG OFF CACHE STRING "" FORCE)
set(CRISPASR_ALL_WARNINGS OFF CACHE BOOL "" FORCE)
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
# CrispASR's mel code links OpenMP wherever the toolchain has it, and the NDK
# does: the library would then need a libomp.so no app ships. ggml's own
# thread pool does the heavy work either way.
set(CMAKE_DISABLE_FIND_PACKAGE_OpenMP ON)
set(GGML_BACKEND_DL OFF CACHE BOOL "" FORCE)
if(APPLE)
  set(GGML_METAL ON CACHE BOOL "" FORCE)
  set(GGML_METAL_EMBED_LIBRARY ON CACHE BOOL "" FORCE)
  set(GGML_BLAS OFF CACHE BOOL "" FORCE)
else()
  set(GGML_METAL OFF CACHE BOOL "" FORCE)
endif()

add_subdirectory("${crispasr_SOURCE_DIR}" crispasr EXCLUDE_FROM_ALL)

# The decoder lives in CrispASR's full library target, which links every
# backend; its two source files are compiled here instead.
set(_src "${crispasr_SOURCE_DIR}/src")
add_library(weft_crispasr SHARED
  weft_crispasr.cpp
  "${_src}/crispasr_audio.cpp"
  "${_src}/crispasr_audio_resample.cpp")
if(APPLE)
  set_source_files_properties("${_src}/crispasr_audio.cpp" PROPERTIES LANGUAGE OBJCXX)
endif()
target_compile_features(weft_crispasr PRIVATE cxx_std_17)
target_compile_definitions(weft_crispasr PRIVATE
  WEFT_CRISPASR_VERSION="${WEFT_CRISPASR_VERSION}" CRISPASR_BUILD)
target_include_directories(weft_crispasr PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}" "${_src}" "${crispasr_SOURCE_DIR}/include"
  "${crispasr_SOURCE_DIR}/examples")
target_link_libraries(weft_crispasr PRIVATE cohere_v2 crispasr-core glint ggml)
set_target_properties(weft_crispasr PROPERTIES
  C_VISIBILITY_PRESET hidden CXX_VISIBILITY_PRESET hidden
  OBJCXX_VISIBILITY_PRESET hidden VISIBILITY_INLINES_HIDDEN ON)

if(APPLE)
  target_link_libraries(weft_crispasr PRIVATE
    "-framework AudioToolbox" "-framework CoreFoundation" "-framework CoreAudio"
    "-framework AVFoundation" "-framework Foundation")
  target_link_options(weft_crispasr PRIVATE
    "-Wl,-exported_symbols_list,${CMAKE_CURRENT_SOURCE_DIR}/exports.txt" "-Wl,-dead_strip")
  set_target_properties(weft_crispasr PROPERTIES INSTALL_NAME_DIR "@rpath")
elseif(WIN32)
  target_link_libraries(weft_crispasr PRIVATE mfplat mfreadwrite mfuuid ole32)
else()
  target_link_options(weft_crispasr PRIVATE
    "-Wl,--version-script=${CMAKE_CURRENT_SOURCE_DIR}/exports.map"
    "-Wl,--exclude-libs,ALL" "-Wl,--gc-sections" "-Wl,-z,max-page-size=16384")
  if(ANDROID)
    # AAC and MP3 through the platform's own decoders (API 21 and later).
    target_compile_definitions(weft_crispasr PRIVATE CRISPASR_HAVE_MEDIA_NDK)
    target_link_libraries(weft_crispasr PRIVATE mediandk log)
  endif()
endif()

install(TARGETS weft_crispasr LIBRARY DESTINATION lib RUNTIME DESTINATION bin ARCHIVE DESTINATION lib)
