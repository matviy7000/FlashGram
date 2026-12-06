load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library", "swift_test")
load("@build_bazel_rules_apple//apple:ios.bzl", "ios_unit_test")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")

filegroup(
    name = "DeviceInstallerBundle",
    srcs = glob(["Native/build/ios_arm64/GGDeviceInstaller.framework.zip"], allow_empty = True),
    visibility = ["//FlashGram/Features/Vless:__pkg__"],
)

swift_library(
    name = "GGSigningManager",
    module_name = "GGSigningManager",
    srcs = glob(["Sources/**/*.swift"]),
    copts = ["-warnings-as-errors"],
    deps = [
        "//FlashGram/GGCore:GGCore",
        "//FlashGram/GGHooks:GGHooks",
        "//FlashGram/GGSettingsUI:GGSettingsUI",
        "//submodules/AccountContext:AccountContext",
        "//submodules/Display:Display",
        "//submodules/TelegramPresentationData:TelegramPresentationData",
        "@gg_zipfoundation//:ZIPFoundation",
    ],
    visibility = ["//visibility:public"],
)

# Actual iOS Security importer/Keychain record logic and SwiftUI view model. Uses public
# synthetic non-Apple keys and an injected Keychain client; never touches user credentials.
swift_library(
    name = "GGSigningMaterialsTestsLib",
    testonly = True,
    srcs = glob(["IOSTests/**/*.swift"]),
    copts = ["-warnings-as-errors"],
    deps = [":GGSigningManager"],
)

ios_test_runner(
    name = "GGSigningMaterialsTestRunner",
    device_type = "iPhone 17",
    os_version = "26.5",
)

ios_unit_test(
    name = "GGSigningMaterialsTests",
    minimum_os_version = "15.0",
    runner = ":GGSigningMaterialsTestRunner",
    deps = [":GGSigningMaterialsTestsLib"],
    visibility = ["//visibility:public"],
)

# Archive/storage, Mach-O hashes and independent public Security CMS binding.
# Synthetic non-Apple fixtures; no Telegram, UIKit, credentials or Apple trust claim.
swift_test(
    name = "GGSigningCoreTests",
    srcs = glob(["Sources/Core/*.swift", "Tests/*.swift"]),
    copts = ["-warnings-as-errors"],
    deps = ["@gg_zipfoundation//:ZIPFoundation"],
    visibility = ["//visibility:public"],
)
