load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library", "swift_test")
load("@build_bazel_rules_apple//apple:ios.bzl", "ios_unit_test")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")

# Feature module GGMessages (W2-3): restriction bypasses, the outgoing text pipeline, translation,
# the message menu and gestures, the «Чаты» and «Уведомления» sections of the «Сообщения» category.
# May depend on everything below TelegramUI; never on TelegramUI or another GG<Feature> module
# (FOUNDATION_SPEC §1.1).
swift_library(
    name = "GGMessages",
    module_name = "GGMessages",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//FlashGram/GGCore:GGCore",
        "//FlashGram/GGHooks:GGHooks",
        "//FlashGram/GGSettingsUI:GGSettingsUI",
        "//FlashGram/Features/Shared:GGFeaturesShared",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/Postbox:Postbox",
        "//submodules/TelegramCore:TelegramCore",
        "//submodules/AccountContext:AccountContext",
        "//submodules/TelegramPresentationData:TelegramPresentationData",
        "//submodules/Display:Display",
        "//submodules/AsyncDisplayKit:AsyncDisplayKit",
        "//submodules/ContextUI:ContextUI",
        "//submodules/ItemListUI:ItemListUI",
        "//submodules/PresentationDataUtils:PresentationDataUtils",
        "//submodules/TelegramUI/Components/AlertComponent:AlertComponent",
        "//submodules/PromptUI:PromptUI",
        "//submodules/UndoUI:UndoUI",
        "//submodules/OverlayStatusController:OverlayStatusController",
        "//submodules/TextFormat:TextFormat",
        "//submodules/TranslateUI:TranslateUI",
        "//submodules/AppBundle:AppBundle",
        "//submodules/PeerInfoUI:PeerInfoUI",
        # `canEditMessage` for «Двойной тап — изменить» (BUGHUNT UI-42).
        "//submodules/TelegramUI/Components/Chat/ChatMessageItemCommon:ChatMessageItemCommon",
        "//submodules/TelegramUI/Components/Chat/ChatTextInputActionButtonsNode:ChatTextInputActionButtonsNode",
        "//submodules/TelegramUI/Components/Chat/ChatTextInputPanelNode:ChatTextInputPanelNode",
        # «Переслать без автора»: «Запланировать» in the picker (as in Telegram's forward).
        "//submodules/TelegramUI/Components/ChatScheduleTimeController:ChatScheduleTimeController",
    ],
    visibility = [
        "//visibility:public",
    ],
)

# Host (macOS) tests of the outgoing text pipeline core: only Sources/Pipeline/Core (Foundation),
# like //submodules/MetalEngine:MetalPipelineCacheTests. Run with
#   ./build-input/bazel-9.2.0-darwin-arm64 test //FlashGram/Features/Messages:GGMessagesTests
swift_test(
    name = "GGMessagesTests",
    srcs = glob([
        "Sources/Pipeline/Core/**/*.swift",
        "Tests/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
)

# Real structured composer values need AccountContext / UIKit, not the host pipeline test target.
swift_library(
    name = "GGMessagesComposerTestsLib",
    testonly = True,
    srcs = [
        "Sources/Menu/GGReplyTemplateInsertion.swift",
        "Sources/Pipeline/Core/GGDraftGuard.swift",
    ] + glob(["IOSTests/**/*.swift"]),
    copts = ["-warnings-as-errors"],
    deps = [
        "//submodules/AccountContext:AccountContext",
        "//submodules/TelegramCore:TelegramCore",
        "//submodules/TextFormat:TextFormat",
    ],
)

ios_test_runner(
    name = "GGMessagesComposerTestRunner",
    device_type = "iPhone 17",
    os_version = "26.5",
)

ios_unit_test(
    name = "GGMessagesComposerTests",
    minimum_os_version = "15.0",
    runner = ":GGMessagesComposerTestRunner",
    deps = [":GGMessagesComposerTestsLib"],
    visibility = ["//visibility:public"],
)
