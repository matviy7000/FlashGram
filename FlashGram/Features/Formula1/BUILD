load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library", "swift_test")

exports_files(["CIRCUIT_DATA_LICENSE.md"], visibility = ["//visibility:public"])

# Foundation-only domain and shared widget contract. Safe for host tests and extensions.
swift_library(
    name = "GGFormula1Core",
    module_name = "GGFormula1Core",
    srcs = glob(["Sources/Core/*.swift"]),
    copts = ["-warnings-as-errors"],
    visibility = ["//visibility:public"],
)

swift_library(
    name = "GGFormula1Artwork",
    module_name = "GGFormula1Artwork",
    srcs = glob(["Sources/Artwork/*.swift"]),
    copts = ["-warnings-as-errors"],
    deps = [":GGFormula1Core"],
    visibility = ["//visibility:public"],
)

swift_library(
    name = "GGFormula1",
    module_name = "GGFormula1",
    srcs = glob(["Sources/Data/*.swift", "Sources/UI/*.swift", "Sources/System/*.swift"]),
    copts = ["-warnings-as-errors"],
    deps = [
        ":GGFormula1Core",
        ":GGFormula1Artwork",
        "//FlashGram/GGCore:GGCore",
        "//FlashGram/GGHooks:GGHooks",
        "//submodules/AccountContext:AccountContext",
        "//submodules/AsyncDisplayKit:AsyncDisplayKit",
        "//submodules/Display:Display",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/TabBarUI:TabBarUI",
        "//submodules/ComponentFlow",
        "//submodules/TelegramUI/Components/GlassBackgroundComponent",
        "//submodules/TelegramUI/Components/LiquidLens",
        "//submodules/TelegramPresentationData:TelegramPresentationData",
        "//submodules/TelegramCore:TelegramCore",
    ],
    visibility = ["//visibility:public"],
)

swift_test(
    name = "GGFormula1CoreTests",
    srcs = glob(["Sources/Core/*.swift", "Tests/*.swift"]),
    copts = ["-warnings-as-errors"],
    visibility = ["//visibility:public"],
)

# The Garage widget's choice of the team, and the music widget's playlist and buttons.
# One module of intents per bundle: this one is the widget extension's.
swift_library(
    name = "GGFormula1WidgetIntents",
    module_name = "GGFormula1WidgetIntents",
    srcs = glob(["Sources/WidgetIntents/*.swift"]) + ["//FlashGram/Features/Music:MusicWidgetIntentSources"],
    copts = ["-warnings-as-errors"],
    linkopts = ["-Wl,-weak_framework,AppIntents"],
    deps = [
        ":GGFormula1Core",
        "//FlashGram/Features/Music:GGMusicCarCore",
        "//FlashGram/GGCore:GGCore",
    ],
    visibility = ["//visibility:public"],
)

swift_library(
    name = "GGFormula1Intents",
    module_name = "GGFormula1Intents",
    # App Intents metadata comes from one module per bundle: the app's music intents
    # are therefore compiled into this module too.
    srcs = glob(["Sources/Intents/*.swift"]) + ["//FlashGram/Features/Music:MusicIntentSources"],
    copts = ["-warnings-as-errors"],
    linkopts = ["-Wl,-framework,AppIntents"],
    deps = [
        ":GGFormula1Core",
        "//FlashGram/Features/Music:GGMusicCarCore",
    ],
    visibility = ["//visibility:public"],
)
