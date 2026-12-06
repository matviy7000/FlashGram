load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library", "swift_test")
load("@build_bazel_rules_apple//apple:ios.bzl", "ios_unit_test")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")
load("@rules_cc//cc:objc_library.bzl", "objc_library")

# Owner: W3-1 («Голос»). Targets:
#
#   GGVoiceDSP           — plain C: the one voice effect graph (voice messages, round videos, calls)
#                          and the playback equalizer. No Foundation, realtime-safe processing. Linked
#                          into UniversalMediaPlayer (equalizer in the audio renderers) and GGVoice.
#   GGVoiceTranscription — offline Whisper for voice messages and round videos, without Premium.
#                          Confirmed model download, automatic language detection, token timings,
#                          the word bubbles model, the transcription quote. Used by the bubble nodes.
#   GGVoice              — the feature: menu, preview, voice changer for voice messages / round
#                          videos / calls, equalizer parameters, auto-transcription, migrations.
#
# Filegroups compiled INTO upstream modules (their BUILD lists the label in srcs), so the code stays
# under FlashGram/:
#   TelegramAudioPoints                 — the built-in microphone policy (ManagedAudioSession).
#   UniversalMediaPlayerSources         — the equalizer instance of the audio renderers.
#   ChatMessageInteractiveFileNodeSources — the word bubbles layer of the transcription.

objc_library(
    name = "GGVoiceDSP",
    enable_modules = True,
    module_name = "GGVoiceDSP",
    srcs = glob([
        "DSP/Sources/**/*.c",
    ]),
    hdrs = glob([
        "DSP/PublicHeaders/**/*.h",
    ]),
    includes = [
        "DSP/PublicHeaders",
        "DSP/PublicHeaders/GGVoiceDSP",
    ],
    copts = [
        "-std=c11",
        "-O2",
        "-Werror",
    ],
    visibility = [
        "//visibility:public",
    ],
)

objc_library(
    name = "GGWhisperBridge",
    enable_modules = True,
    module_name = "GGWhisperBridge",
    srcs = glob(["Whisper/Sources/**/*.mm"]),
    hdrs = glob(["Whisper/PublicHeaders/**/*.h"]),
    includes = ["Whisper/PublicHeaders"],
    cxxopts = ["-std=c++17", "-O2", "-Werror"],
    sdk_frameworks = ["Foundation"],
    deps = ["@gg_whisper_cpp//:whisper"],
)

swift_library(
    name = "GGVoiceTranscription",
    module_name = "GGVoiceTranscription",
    srcs = glob([
        "Transcription/Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        ":GGWhisperBridge",
        "//FlashGram/GGCore:GGCore",
        "//FlashGram/Features/Shared:GGFeaturesShared",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/Postbox:Postbox",
        "//submodules/TelegramCore:TelegramCore",
        "//submodules/AccountContext:AccountContext",
        "//submodules/MediaPlayer:UniversalMediaPlayer",
        "//submodules/TelegramPresentationData:TelegramPresentationData",
        "//submodules/Display:Display",
        "//submodules/PresentationDataUtils:PresentationDataUtils",
        "//submodules/ItemListUI:ItemListUI",
        "//submodules/TranslateUI:TranslateUI",
    ],
    visibility = [
        "//visibility:public",
    ],
)

swift_test(
    name = "GGVoiceTranscriptionModelTests",
    srcs = [
        "Transcription/Sources/GGSpeechTranscript.swift",
        "Transcription/Sources/GGTranscriptionWordsModel.swift",
        "Transcription/Sources/GGVoiceCaptionLifetime.swift",
        "Transcription/Sources/GGVoiceRequestLifetime.swift",
        "Transcription/Sources/GGWhisperText.swift",
        "Transcription/Sources/GGWhisperModelManifest.swift",
    ] + glob(["Transcription/Tests/**/*.swift"]),
    copts = ["-warnings-as-errors"],
)

swift_library(
    name = "GGVoiceTranscriptionTestsLib",
    testonly = True,
    srcs = glob(["Transcription/IOSTests/**/*.swift"]) + [
        "//submodules/Postbox:PostboxTestFixtureSources",
    ],
    deps = [
        ":GGVoiceTranscription",
        "//FlashGram/Features/Shared:GGFeaturesShared",
        "//submodules/Postbox:Postbox",
        "//submodules/TelegramCore:TelegramCore",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/sqlcipher:sqlcipher",
    ],
)

ios_test_runner(
    name = "GGVoiceTranscriptionTestRunner",
    device_type = "iPhone 17",
    os_version = "26.5",
)

ios_unit_test(
    name = "GGVoiceTranscriptionTests",
    minimum_os_version = "15.0",
    runner = ":GGVoiceTranscriptionTestRunner",
    deps = [":GGVoiceTranscriptionTestsLib"],
    visibility = ["//visibility:public"],
)

filegroup(
    name = "TelegramAudioPoints",
    srcs = glob([
        "Points/TelegramAudio/**/*.swift",
    ]),
    visibility = [
        "//submodules/TelegramAudio:__pkg__",
    ],
)

filegroup(
    name = "UniversalMediaPlayerSources",
    srcs = glob([
        "Points/UniversalMediaPlayer/**/*.swift",
    ]),
    visibility = [
        "//submodules/MediaPlayer:__pkg__",
    ],
)

filegroup(
    name = "ChatMessageInteractiveFileNodeSources",
    srcs = glob([
        "Points/ChatMessageInteractiveFileNode/**/*.swift",
    ]),
    visibility = [
        "//submodules/TelegramUI/Components/Chat/ChatMessageInteractiveFileNode:__pkg__",
    ],
)

# Feature module GGVoice. May depend on everything below TelegramUI; never on TelegramUI or another
# GG<Feature> module (FOUNDATION_SPEC §1.1). GGCameraPipeline, GGCallAudio and GGCallsMediaHooks are
# the light point libraries of W3-2 / W3-3, not their feature modules.
swift_library(
    name = "GGVoice",
    module_name = "GGVoice",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        ":GGVoiceDSP",
        ":GGVoiceTranscription",
        "//FlashGram/GGCore:GGCore",
        "//FlashGram/GGHooks:GGHooks",
        "//FlashGram/GGSettingsUI:GGSettingsUI",
        "//FlashGram/Features/Shared:GGFeaturesShared",
        "//FlashGram/Features/CameraMasks:GGCameraPipeline",
        "//FlashGram/Features/CallsMedia/CallAudio:GGCallAudio",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/Postbox:Postbox",
        "//submodules/TelegramCore:TelegramCore",
        "//submodules/AccountContext:AccountContext",
        "//submodules/TelegramPresentationData:TelegramPresentationData",
        "//submodules/TelegramUIPreferences:TelegramUIPreferences",
        "//submodules/Display:Display",
        "//submodules/AsyncDisplayKit:AsyncDisplayKit",
        "//submodules/ItemListUI:ItemListUI",
        "//submodules/PresentationDataUtils:PresentationDataUtils",
        "//submodules/TelegramAudio:TelegramAudio",
        "//submodules/TelegramVoip:TelegramVoip",
        "//submodules/TelegramCallsUI:TelegramCallsUI",
        "//submodules/UndoUI:UndoUI",
        "//submodules/PromptUI:PromptUI",
    ],
    visibility = [
        "//visibility:public",
    ],
)
