load("@build_bazel_rules_apple//apple:apple.bzl", "apple_dynamic_xcframework_import")

apple_dynamic_xcframework_import(
    name = "llama",
    bundle_only = True,
    xcframework_imports = glob(["llama.xcframework/**"], exclude = ["**/dSYMs/**"]),
    visibility = ["//visibility:public"],
)
