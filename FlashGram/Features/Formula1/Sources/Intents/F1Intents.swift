#if os(iOS) && canImport(AppIntents)
import AppIntents
import Foundation
import UIKit
import GGFormula1Core

@available(iOS 16.0, *)
private func f1ShortcutState() -> F1WidgetState? {
    if let bundle = Bundle.main.bundleIdentifier,
       let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group." + bundle),
       let state = F1WidgetState.read(container: group) {
        return state
    }
    guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
    return F1WidgetState.read(container: support.appendingPathComponent("FlashGram", isDirectory: true))
}

@available(iOS 16.0, *)
public struct F1NextSessionIntent: AppIntent {
    public static var title: LocalizedStringResource = "Next Formula 1 Session"
    public static var description = IntentDescription("Read the next scheduled session saved by FlashGram.")
    public init() {}
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let state = f1ShortcutState() else { return .result(dialog: "Open Formula 1 in FlashGram to load the calendar.") }
        var text = state.title + " · " + state.subtitle
        if let date = state.date, date > Date() {
            text += " · " + date.formatted(date: .abbreviated, time: .shortened)
        }
        return .result(dialog: IntentDialog(stringLiteral: text))
    }
}

@available(iOS 16.0, *)
public struct F1OpenTimingIntent: AppIntent {
    public static var title: LocalizedStringResource = "Open Formula 1 Timing"
    public static var openAppWhenRun = true
    public init() {}
    @MainActor public func perform() async throws -> some IntentResult {
        if let url = F1DeepLink(route: "live").url { _ = await UIApplication.shared.open(url) }
        return .result()
    }
}

@available(iOS 16.0, *)
public struct F1OpenChampionshipIntent: AppIntent {
    public static var title: LocalizedStringResource = "Open Formula 1 Championship"
    public static var openAppWhenRun = true
    public init() {}
    @MainActor public func perform() async throws -> some IntentResult {
        if let url = F1DeepLink(route: "season").url { _ = await UIApplication.shared.open(url) }
        return .result()
    }
}

/// An app has a single shortcuts provider, so the music commands are listed here as well. They need iOS 17, and
/// the list cannot hold an `#available`: on iOS 16 the intents are only offered in the Shortcuts app.
@available(iOS 17.0, *)
public struct F1Shortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: F1NextSessionIntent(), phrases: ["Next race in \(.applicationName)", "Next session in \(.applicationName)"], shortTitle: "Next race", systemImageName: "flag.checkered")
        AppShortcut(intent: F1OpenTimingIntent(), phrases: ["Race timing in \(.applicationName)"], shortTitle: "Race timing", systemImageName: "waveform.path")
        AppShortcut(intent: F1OpenChampionshipIntent(), phrases: ["Championship in \(.applicationName)"], shortTitle: "Championship", systemImageName: "trophy")
        AppShortcut(intent: GGMusicPlayIntent(), phrases: ["Play music in \(.applicationName)", "Play \(.applicationName) music", "Play \(\.$playlist) in \(.applicationName)"], shortTitle: "Play music", systemImageName: "music.note.list")
        AppShortcut(intent: GGMusicNextIntent(), phrases: ["Next song in \(.applicationName)"], shortTitle: "Next song", systemImageName: "forward.end.fill")
    }
}
#endif
