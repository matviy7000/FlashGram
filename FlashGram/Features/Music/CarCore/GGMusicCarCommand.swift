import Foundation

public enum GGMusicCarCommand: Equatable, Sendable {
    /// `nil` continues the last playlist.
    case play(playlistID: String?, shuffled: Bool)
    case next
    case previous
    case pause
    /// For a widget that does not know whether music plays. `nil` is the last playlist.
    case toggle(playlistID: String?)

    fileprivate var payload: [String: String] {
        switch self {
        case let .play(playlistID, shuffled):
            var result = ["action": "play", "shuffled": shuffled ? "1" : "0"]
            result["playlist"] = playlistID
            return result
        case .next: return ["action": "next"]
        case .previous: return ["action": "previous"]
        case .pause: return ["action": "pause"]
        case let .toggle(playlistID):
            var result = ["action": "toggle"]
            result["playlist"] = playlistID
            return result
        }
    }

    fileprivate init?(payload: [String: String]) {
        switch payload["action"] {
        case "play": self = .play(playlistID: payload["playlist"], shuffled: payload["shuffled"] == "1")
        case "next": self = .next
        case "previous": self = .previous
        case "pause": self = .pause
        case "toggle": self = .toggle(playlistID: payload["playlist"])
        default: return nil
        }
    }
}

/// Carries a Siri or Shortcuts command to the music player inside the app process.
///
/// Intents are linked into the app's executable and the player into a framework, so they meet
/// through NotificationCenter instead of a shared static. iOS may start the app only for the
/// command: it is repeated until the player has registered and accepted it.
public enum GGMusicCarBus {
    private static let commandName = Notification.Name("FlashGram.Music.Car.Command")
    private static let replyName = Notification.Name("FlashGram.Music.Car.Reply")

    @MainActor
    public static func send(_ command: GGMusicCarCommand, timeout: TimeInterval = 26.0) async -> Bool {
        return await Request(command).run(timeout: timeout)
    }

    /// `handler` runs on the main thread, once per command, and must call its completion.
    public static func observe(_ handler: @escaping @MainActor (GGMusicCarCommand, _ completion: @escaping @MainActor (Bool) -> Void) -> Void) -> NSObjectProtocol {
        let seen = SeenRequests()
        return NotificationCenter.default.addObserver(forName: Self.commandName, object: nil, queue: .main) { note in
            guard let payload = note.userInfo as? [String: String], let id = payload["id"],
                  let command = GGMusicCarCommand(payload: payload) else { return }
            MainActor.assumeIsolated {
                guard seen.insert(id) else { return }
                Self.reply(id, "accepted")
                handler(command) { success in Self.reply(id, success ? "started" : "failed") }
            }
        }
    }

    @MainActor
    private static func reply(_ id: String, _ status: String) {
        NotificationCenter.default.post(name: Self.replyName, object: nil, userInfo: ["id": id, "status": status])
    }

    private final class SeenRequests: @unchecked Sendable {
        private var ids: [String] = []

        @MainActor
        func insert(_ id: String) -> Bool {
            guard !self.ids.contains(id) else { return false }
            self.ids.append(id)
            if self.ids.count > 32 { self.ids.removeFirst() }
            return true
        }
    }

    @MainActor
    private final class Request {
        private let id = UUID().uuidString
        private let command: GGMusicCarCommand
        private var accepted = false
        private var continuation: CheckedContinuation<Bool, Never>?
        private var observer: NSObjectProtocol?

        init(_ command: GGMusicCarCommand) { self.command = command }

        func run(timeout: TimeInterval) async -> Bool {
            return await withCheckedContinuation { continuation in
                self.continuation = continuation
                let id = self.id
                self.observer = NotificationCenter.default.addObserver(forName: GGMusicCarBus.replyName, object: nil, queue: .main) { [weak self] note in
                    guard let payload = note.userInfo as? [String: String], payload["id"] == id, let status = payload["status"] else { return }
                    MainActor.assumeIsolated { self?.receive(status) }
                }
                self.attempt(until: Date().addingTimeInterval(timeout))
            }
        }

        private func attempt(until deadline: Date) {
            guard self.continuation != nil else { return }
            guard Date() < deadline else { self.finish(false); return }
            if !self.accepted {
                var payload = self.command.payload
                payload["id"] = self.id
                NotificationCenter.default.post(name: GGMusicCarBus.commandName, object: nil, userInfo: payload)
            }
            // The pending attempt keeps this request alive until it finishes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                MainActor.assumeIsolated { self.attempt(until: deadline) }
            }
        }

        private func receive(_ status: String) {
            switch status {
            case "accepted": self.accepted = true
            case "started": self.finish(true)
            default: self.finish(false)
            }
        }

        private func finish(_ success: Bool) {
            if let observer = self.observer { NotificationCenter.default.removeObserver(observer) }
            self.observer = nil
            let continuation = self.continuation
            self.continuation = nil
            continuation?.resume(returning: success)
        }
    }
}
