load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")

# Aggregator of the feature modules: only `register()` calls. TelegramUI depends on it.
# Owner: W1-2; the twelve feature modules are listed once here so nobody edits it in waves 2–4.
swift_library(
    name = "GGFeatures",
    module_name = "GGFeatures",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//FlashGram/GGCore:GGCore",
        "//FlashGram/GGSettingsUI:GGSettingsUI",
        "//FlashGram/Features/Formula1:GGFormula1",
        "//FlashGram/Features/Shared:GGFeaturesShared",
        "//FlashGram/Features/GhostMode:GGGhostMode",
        "//FlashGram/Features/AntiDelete:GGAntiDelete",
        "//FlashGram/Features/Messages:GGMessages",
        "//FlashGram/Features/Appearance:GGAppearance",
        "//FlashGram/Features/Interface:GGInterface",
        "//FlashGram/Features/Voice:GGVoice",
        "//FlashGram/Features/Music:GGMusic",
        "//FlashGram/Features/SigningManager:GGSigningManager",
        "//FlashGram/Features/CameraMasks:GGCameraMasks",
        "//FlashGram/Features/CallsMedia:GGCallsMedia",
        "//FlashGram/Features/Security:GGSecurity",
        "//FlashGram/Features/NetworkSpoof:GGNetworkSpoof",
        "//FlashGram/Features/Vless:GGVless",
        "//FlashGram/Features/ProfileExport:GGProfileExport",
        # W5-SG: Swiftgram-parity features
        "//FlashGram/Features/Extras:GGExtras",
        # W7-RD2: «Дата регистрации»
        "//FlashGram/Features/RegDate:GGRegDate",
        # «Share → FlashGram» in other apps
        "//FlashGram/Features/Share:GGShare",
    ],
    visibility = [
        "//visibility:public",
    ],
)
