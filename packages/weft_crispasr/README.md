# weft_crispasr

On-device Cohere Transcribe 2 for Sennit's voice messages: the `cohere_v2`
backend of [CrispASR](https://github.com/CrispStrobe/CrispASR) (MIT, on ggml)
and its audio decoder, built into one small library, behind
`CohereTranscriber`.

## How the library is built

`hook/build.dart` runs CMake on `native/` for the platform being built
(Android arm64 and x86-64, iOS, macOS, Linux and Windows, all 64-bit), and
bundles the result as a native asset. `native/CMakeLists.txt` fetches CrispASR
and the ggml it records as a submodule by commit, each checked against a
SHA-256, and builds only the targets the wrapper needs. Everything is linked
statically and only the `weft_asr_*` functions are exported, so its ggml
never meets the ones the Whisper and llama.cpp plugins load.

Needs CMake (and Ninja, if present, is used) plus the platform's C++
toolchain: Xcode, the Android NDK Flutter picks, clang or GCC on Linux, Visual
Studio on Windows. Without CMake nothing is bundled and
`CohereTranscriber.isAvailable` is false; the app then offers no Cohere model.

To move to a newer CrispASR, change the pins at the top of
`native/CMakeLists.txt` together (the ggml commit is
`git ls-tree <commit> ggml` in CrispASR), and the version the test expects.

## Licences

See [LICENSE](LICENSE): CrispASR, ggml and the other parts compiled in.
