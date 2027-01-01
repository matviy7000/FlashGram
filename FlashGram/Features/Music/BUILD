load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library", "swift_test")
load("@build_bazel_rules_apple//apple:ios.bzl", "ios_unit_test")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")

# Shared by the player and the App Intents that start it from Shortcuts and Siri.
swift_library(
    name = "GGMusicCarCore",
    module_name = "GGMusicCarCore",
    srcs = glob(["CarCore/*.swift"]),
    copts = ["-warnings-as-errors"],
    deps = ["//FlashGram/Features/Formula1:GGFormula1Core"],
    visibility = ["//visibility:public"],
)

# Compiled into //FlashGram/Features/Formula1:GGFormula1Intents, the one module the app's
# App Intents metadata comes from.
filegroup(
    name = "MusicIntentSources",
    srcs = glob(["Intents/*.swift"]),
    visibility = ["//visibility:public"],
)

# Compiled into //FlashGram/Features/Formula1:GGFormula1WidgetIntents too. A button of the widget is drawn
# by the extension and runs in the app, so both have to know its intent.
filegroup(
    name = "MusicWidgetIntentSources",
    srcs = [
        "Intents/GGMusicPlaylistEntity.swift",
        "Intents/GGMusicWidgetIntents.swift",
    ],
    visibility = ["//visibility:public"],
)

swift_library(
    name = "GGMusic",
    module_name = "GGMusic",
    srcs = glob(["Sources/**/*.swift"]),
    copts = ["-warnings-as-errors"],
    deps = [
        ":GGMusicCarCore",
        "//FlashGram/Features/Formula1:GGFormula1Core",
        "//FlashGram/Features/Appearance:GGAppearanceSettings",
        "//FlashGram/Features/Shared:GGFeaturesShared",
        "//FlashGram/GGCore:GGCore",
        "//FlashGram/GGHooks:GGHooks",
        "//FlashGram/GGSettingsUI:GGSettingsUI",
        "//submodules/AccountContext:AccountContext",
        "//submodules/AsyncDisplayKit:AsyncDisplayKit",
        "//submodules/AvatarNode:AvatarNode",
        "//submodules/AudioFeatureExtraction",
        "//submodules/Display:Display",
        "//submodules/LocalizedPeerData:LocalizedPeerData",
        "//submodules/PhotoResources:PhotoResources",
        "//submodules/Postbox:Postbox",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/TelegramAudio:TelegramAudio",
        "//submodules/TelegramCore:TelegramCore",
        "//submodules/TelegramPresentationData:TelegramPresentationData",
        "//submodules/TelegramUIPreferences:TelegramUIPreferences",
        "//submodules/MediaPlayer:UniversalMediaPlayer",
        "//submodules/MusicAlbumArtResources:MusicAlbumArtResources",
        "//submodules/Utils/RangeSet:RangeSet",
    ],
    visibility = ["//visibility:public"],
)

# Foundation-only lease tests, included in the host AllTests suite.
swift_test(
    name = "GGMusicFileLeaseTests",
    srcs = ["Sources/GGMusicFileLease.swift", "Tests/GGMusicFileLeaseTests.swift"],
    copts = ["-warnings-as-errors"],
)

swift_test(
    name = "GGMusicValueTests",
    srcs = ["Sources/GGMusicValue.swift", "Tests/GGMusicValueTests.swift"],
    copts = ["-warnings-as-errors"],
    deps = ["//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit"],
)

swift_test(
    name = "GGMusicLibraryActionTests",
    srcs = ["Sources/GGMusicLibraryAction.swift", "Tests/GGMusicLibraryActionTests.swift"],
    copts = ["-warnings-as-errors"],
    deps = ["//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit"],
)

swift_test(
    name = "GGMusicCarCoreTests",
    srcs = ["Tests/GGMusicCarCoreTests.swift"],
    copts = ["-warnings-as-errors"],
    deps = [":GGMusicCarCore"],
)

# Real library, scanner, playlist and download queue; only network/clock/IO effects
# are injected. This target needs iOS and is run separately via Make.py test --target.
swift_library(
    name = "GGMusicTestsLib",
    testonly = True,
    srcs = glob(["IOSTests/**/*.swift"]),
    copts = ["-warnings-as-errors"],
    deps = [
        ":GGMusic",
        "//FlashGram/GGCore:GGCore",
        "//submodules/AccountContext:AccountContext",
        "//submodules/Postbox:Postbox",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/TelegramCore:TelegramCore",
        "//submodules/TelegramUIPreferences:TelegramUIPreferences",
    ],
)

ios_test_runner(
    name = "GGMusicTestRunner",
    device_type = "iPhone 17",
    os_version = "26.5",
)

ios_unit_test(
    name = "GGMusicTests",
    minimum_os_version = "15.0",
    runner = ":GGMusicTestRunner",
    deps = [":GGMusicTestsLib"],
    visibility = ["//visibility:public"],
)
