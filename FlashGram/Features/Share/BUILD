load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library", "swift_test")

# «Share → FlashGram» in other apps, also for a sideload without an App Group: the extension hands the shared items to the app
# over a connection inside of the phone.
swift_library(
    name = "GGShareLink",
    module_name = "GGShareLink",
    srcs = glob(["Link/*.swift"]),
    copts = ["-warnings-as-errors"],
    visibility = ["//visibility:public"],
)

# The extension's whole code (//Telegram:FlashGramShareExtension). It links none of Telegram's frameworks.
swift_library(
    name = "GGShareExtension",
    module_name = "GGShareExtension",
    srcs = glob(["Extension/*.swift"]),
    copts = ["-warnings-as-errors"],
    deps = [":GGShareLink"],
    visibility = ["//visibility:public"],
)

swift_library(
    name = "GGShare",
    module_name = "GGShare",
    srcs = glob(["Sources/*.swift"]),
    copts = ["-warnings-as-errors"],
    deps = [
        ":GGShareLink",
        "//FlashGram/GGCore:GGCore",
        "//FlashGram/GGHooks:GGHooks",
        "//submodules/AccountContext:AccountContext",
        "//submodules/Display:Display",
        "//submodules/OverlayStatusController:OverlayStatusController",
        "//submodules/ShareItems:ShareItems",
        "//submodules/ShareItems/Impl:ShareItemsImpl",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/TelegramCore:TelegramCore",
        "//submodules/UndoUI:UndoUI",
    ],
    visibility = ["//visibility:public"],
)

swift_test(
    name = "GGShareLinkTests",
    srcs = glob(["Tests/*.swift"]),
    copts = ["-warnings-as-errors"],
    deps = [":GGShareLink"],
)
