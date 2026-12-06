load("@rules_cc//cc:objc_library.bzl", "objc_library")

config_setting(
    name = "arm64",
    constraint_values = ["@platforms//cpu:aarch64"],
)

# Replaces CMake's configure_file; the archive has no .git directory.
genrule(
    name = "version_header",
    outs = ["ggml-version.h"],
    cmd = "printf '#pragma once\\n#define GGML_VERSION \"0.26.0\"\\n#define GGML_COMMIT \"d1be6fde\"\\n' > $@",
)

# CMake defines this for whisper.cpp; its public headers do not supply a default.
# Force-include a generated header to keep string quoting out of compiler flags.
genrule(
    name = "whisper_version_header",
    outs = ["whisper-version.h"],
    cmd = "printf '#pragma once\\n#define WHISPER_VERSION \"1.9.5\"\\n' > $@",
)

# Deliberately no Metal/CoreML/ANEForge/OpenMP, plugin backends or host-native flags.
# The registry needs the loader helper definitions even without GGML_BACKEND_DL;
# the app must never call ggml_backend_load* (CPU registration is static).
# ARM NEON uses the target's default ISA, never the building Mac's CPU features.
objc_library(
    name = "whisper",
    srcs = [
        "src/whisper.cpp",
        "ggml/src/ggml.c",
        "ggml/src/ggml.cpp",
        "ggml/src/ggml-alloc.c",
        "ggml/src/ggml-backend.cpp",
        "ggml/src/ggml-backend-meta.cpp",
        "ggml/src/ggml-backend-dl.cpp",
        "ggml/src/ggml-backend-reg.cpp",
        "ggml/src/ggml-opt.cpp",
        "ggml/src/ggml-threading.cpp",
        "ggml/src/ggml-quants.c",
        "ggml/src/gguf.cpp",
        "ggml/src/ggml-cpu/ggml-cpu.c",
        "ggml/src/ggml-cpu/ggml-cpu.cpp",
        "ggml/src/ggml-cpu/repack.cpp",
        "ggml/src/ggml-cpu/hbm.cpp",
        "ggml/src/ggml-cpu/quants.c",
        "ggml/src/ggml-cpu/traits.cpp",
        "ggml/src/ggml-cpu/amx/amx.cpp",
        "ggml/src/ggml-cpu/amx/mmq.cpp",
        "ggml/src/ggml-cpu/tiled/tiled.cpp",
        "ggml/src/ggml-cpu/tiled/tiled-kernel.cpp",
        "ggml/src/ggml-cpu/binary-ops.cpp",
        "ggml/src/ggml-cpu/unary-ops.cpp",
        "ggml/src/ggml-cpu/vec.cpp",
        "ggml/src/ggml-cpu/ops.cpp",
    ] + select({
        ":arm64": [
            "ggml/src/ggml-cpu/arch/arm/quants.c",
            "ggml/src/ggml-cpu/arch/arm/repack.cpp",
        ],
        "//conditions:default": [
            "ggml/src/ggml-cpu/arch/x86/quants.c",
            "ggml/src/ggml-cpu/arch/x86/repack.cpp",
        ],
    }),
    hdrs = glob(["include/*.h", "src/**/*.h", "ggml/include/*.h", "ggml/src/**/*.h"]) + [":version_header", ":whisper_version_header"],
    includes = [".", "include", "src", "ggml/include", "ggml/src", "ggml/src/ggml-cpu"],
    defines = ["GGML_USE_CPU", "GGML_USE_ACCELERATE"],
    copts = ["-O2"],
    cxxopts = ["-std=c++17", "-include", "whisper-version.h"],
    sdk_frameworks = ["Accelerate"],
    visibility = ["//visibility:public"],
)
