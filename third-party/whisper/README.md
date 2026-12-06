# whisper.cpp

`MODULE.bazel` pins v1.9.5 (commit `d1be6fde11ac6e0407606b4e42fe72d34add8037`)
with the archive's SHA-256. `whisper.BUILD` mirrors the base/CPU CMake sources and
selects target ARM64 or x86, with Accelerate vector operations. No Metal shaders,
CoreML assets, runtime backend discovery, ANEForge/private runtime, or host ISA flags.
The bridge supplies inert ANEForge symbols because v1.9.5 references them unconditionally.

The multilingual `small` Q5_1 model is downloaded only after an in-app confirmation,
not included in the IPA. Its revision, byte count and SHA-256 are pinned separately
in `GGWhisperModel.swift`. Recognition never sets Whisper's English-only `translate`
flag. Token timings are estimates, not exact alignment.

Upstream is MIT-licensed; retain `LICENSE` below and the license in the archive.
