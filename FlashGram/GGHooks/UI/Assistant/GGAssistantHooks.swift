// What the assistant («FlashGram AI») can ask of the features. The assistant lives in GGSettingsUI,
// below Music and Formula 1, so these features answer it through hooks.

import Foundation
import AccountContext
import GGCore

public enum GGAssistantHooks {
    public enum Music: Equatable {
        case play
        case shuffle
        case pause
        case next
        case previous
        /// A playlist or a song of the library, as the person named it.
        case named(String)
    }

    public enum MusicResult: Equatable {
        case playing(title: String, detail: String?)
        case paused
        /// There is nothing to pause or skip.
        case silent
        case emptyLibrary
        case notFound
        case failed
    }

    public enum Formula1Question {
        case nextRace
        case championship
    }

    public struct Answer: Equatable {
        public let title: String
        public let detail: String

        public init(title: String, detail: String) {
            self.title = title
            self.detail = detail
        }
    }

    /// Main thread; the answer comes on the main thread, once. `false` = the feature is not there.
    public static let music = GGHookPoint<(Music, AccountContext, @escaping (MusicResult) -> Void) -> Bool>("assistant.music")
    /// The same; `nil` = nothing to say (no connection, or the person hides results).
    public static let formula1 = GGHookPoint<(Formula1Question, AccountContext, @escaping (Answer?) -> Void) -> Bool>("assistant.formula1")

    public static func perform(_ music: Music, context: AccountContext, completion: @escaping (MusicResult) -> Void) -> Bool {
        return self.music.handlers.contains { $0(music, context, completion) }
    }

    public static func answer(_ question: Formula1Question, context: AccountContext, completion: @escaping (Answer?) -> Void) -> Bool {
        return self.formula1.handlers.contains { $0(question, context, completion) }
    }
}
