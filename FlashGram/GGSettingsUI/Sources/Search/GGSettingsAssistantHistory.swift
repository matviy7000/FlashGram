import Foundation

struct GGSettingsAssistantMessage: Codable, Equatable {
    struct Clarification: Codable, Equatable {
        let operation: GGSettingsAssistantCommand.Operation
        let entryIds: [String]
    }

    let id: UUID
    let date: Date
    let isUser: Bool
    let text: String
    let settingId: String?
    let clarification: Clarification?
    let showOpenAction: Bool?

    init(_ text: String, isUser: Bool = false, settingId: String? = nil, clarification: Clarification? = nil, showOpenAction: Bool? = nil, date: Date = Date()) {
        self.id = UUID()
        self.date = date
        self.isUser = isUser
        self.text = text
        self.settingId = settingId
        self.clarification = clarification
        self.showOpenAction = showOpenAction
    }
}

/// The transcript is separate from settings exports and the Telegram message database.
final class GGSettingsAssistantHistory {
    static let retention: TimeInterval = 72 * 60 * 60
    static let shared = GGSettingsAssistantHistory(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FlashGramAssistant", isDirectory: true))

    private let directory: URL
    private let lock = NSLock()
    private var nextCleanup: Date?
    private var cleanupWork: DispatchWorkItem?

    init(directory: URL) {
        self.directory = directory
    }

    func messages(for account: Int64, now: Date = Date()) -> [GGSettingsAssistantMessage] {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.prune(file: self.file(for: account), now: now)
    }

    @discardableResult
    func append(_ message: GGSettingsAssistantMessage, for account: Int64, now: Date = Date()) -> [GGSettingsAssistantMessage] {
        self.lock.lock()
        defer { self.lock.unlock() }
        let file = self.file(for: account)
        var messages = self.prune(file: file, now: now)
        if now.timeIntervalSince(message.date) < Self.retention {
            messages.append(message)
            self.write(messages, file: file)
        }
        return messages
    }

    func pruneAll() {
        self.lock.lock()
        defer { self.lock.unlock() }
        let now = Date()
        self.cleanupWork?.cancel()
        self.cleanupWork = nil
        self.nextCleanup = nil
        let files = (try? FileManager.default.contentsOfDirectory(at: self.directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" && Int64(file.deletingPathExtension().lastPathComponent) != nil {
            self.scheduleCleanup(for: self.prune(file: file, now: now))
        }
    }

    private func scheduleCleanup(for messages: [GGSettingsAssistantMessage]) {
        guard let date = messages.map(\.date).min()?.addingTimeInterval(Self.retention),
              self.nextCleanup.map({ date < $0 }) ?? true else { return }
        self.cleanupWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.pruneAll() }
        self.cleanupWork = work
        self.nextCleanup = date
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0.1, date.timeIntervalSinceNow), execute: work)
    }

    private func file(for account: Int64) -> URL {
        return self.directory.appendingPathComponent("\(account).json")
    }

    private func prune(file: URL, now: Date) -> [GGSettingsAssistantMessage] {
        guard let data = try? Data(contentsOf: file), let stored = try? JSONDecoder().decode([GGSettingsAssistantMessage].self, from: data) else {
            return []
        }
        let messages = stored.filter { now.timeIntervalSince($0.date) < Self.retention }
        if messages.count != stored.count {
            self.write(messages, file: file)
        }
        return messages
    }

    private func write(_ messages: [GGSettingsAssistantMessage], file: URL) {
        if messages.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return
        }
        do {
            try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
            var directory = self.directory
            var protection = URLResourceValues()
            protection.isExcludedFromBackup = true
            try? directory.setResourceValues(protection)
            let data = try JSONEncoder().encode(messages)
            #if os(iOS)
            try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: file, options: .atomic)
            #endif
        } catch {
            // The settings chat remains usable when local storage is temporarily unavailable.
        }
    }
}
