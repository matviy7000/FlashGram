import Darwin
import Foundation
import SwiftSignalKit
import GGCore
import GGLocalAssistantBridge

/// One device-local model, outside the account database and excluded from backups.
/// No request downloads it implicitly. Only the explicit confirmation UI calls downloadConfirmed().
final class GGLocalAssistantModel {
    static let shared = GGLocalAssistantModel()
    static let expectedBytes: Int64 = 491_400_032
    private static let sha256 = "74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db"
    private static let downloadURL = URL(string: "https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/9217f5db79a29953eb74d5343926648285ec7e67/qwen2.5-0.5b-instruct-q4_k_m.gguf")!

    enum State: Equatable {
        case checking
        case missing
        case downloading(Int64)
        case verifying
        case ready(URL)
        case failed(Failure)
    }

    enum Failure: Equatable {
        case proxy
        case network
        case server(Int)
        case integrity
        case diskSpace
        case storage
    }

    private let queue = DispatchQueue(label: "org.flashgram.assistant-model", qos: .utility)
    private let promise = ValuePromise<State>(.checking, ignoreRepeated: true)
    private var currentState: State = .checking
    private var download: Disposable?
    private let directory: URL?
    private var modelURL: URL? { return self.directory?.appendingPathComponent(Self.downloadURL.lastPathComponent) }

    private init() {
        self.directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("FlashGramAssistant/Model", isDirectory: true)
        self.queue.async {
            guard let path = self.modelURL else { self.setState(.failed(.storage)); return }
            // Interrupted downloads are never promoted to a model. Remove only our own staging files.
            if let directory = self.directory, let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                for file in files where file.lastPathComponent.hasPrefix("download-") && file.pathExtension == "partial" {
                    let name = file.deletingPathExtension().lastPathComponent
                    guard UUID(uuidString: String(name.dropFirst("download-".count))) != nil else { continue }
                    GGFileIntegrity.removeRegularFile(file)
                }
            }
            if !FileManager.default.fileExists(atPath: path.path) {
                self.setState(.missing)
            } else {
                self.setState(GGFileIntegrity.verify(path, expectedBytes: Self.expectedBytes, sha256: Self.sha256) ? .ready(path) : .failed(.integrity))
            }
        }
    }

    var state: Signal<State, NoError> { return self.promise.get() }

    private func setState(_ state: State) {
        self.currentState = state
        self.promise.set(state)
    }

    private var isDownloadBlockedByProxy: Bool {
        let network = GGNetwork.shared
        return network.proxyProvider?() == nil && network.isDirectConnectionAllowedProvider?() == false
    }

    func downloadConfirmed() {
        self.queue.async {
            if case .ready = self.currentState { return }
            guard GGLocalAssistantIsAvailable(), self.currentState != .checking, self.download == nil,
                var directory = self.directory, let model = self.modelURL else { return }
            guard !self.isDownloadBlockedByProxy else {
                self.setState(.failed(.proxy))
                return
            }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try directory.setResourceValues(values)
                var filesystem = statvfs()
                if statvfs(directory.path, &filesystem) == 0 {
                    let blockSize = UInt64(filesystem.f_frsize)
                    let requiredBytes = UInt64(Self.expectedBytes) + 64 * 1024 * 1024
                    if blockSize > 0 && UInt64(filesystem.f_bavail) < (requiredBytes + blockSize - 1) / blockSize {
                        self.setState(.failed(.diskSpace))
                        return
                    }
                }
            } catch {
                self.setState(.failed(.storage))
                return
            }
            let staging = directory.appendingPathComponent("download-\(UUID().uuidString).partial")
            self.setState(.downloading(0))
            // The owned event survives this queue hop. Installation rechecks its descriptor/hash
            // and policy before rename; dropped/failed events clean only their own staging file.
            self.download = GGNetwork.shared.download(url: Self.downloadURL, to: staging, expectedBytes: Self.expectedBytes, sha256: Self.sha256).start(next: { event in
                self.queue.async {
                    switch event {
                    case let .progress(bytes):
                        self.setState(bytes >= Self.expectedBytes ? .verifying : .downloading(bytes))
                    case let .complete(file):
                        self.setState(file.install(to: model) ? .ready(model) : .failed(self.isDownloadBlockedByProxy ? .proxy : .storage))
                    }
                }
            }, error: { error in
                self.queue.async {
                    self.download?.dispose()
                    self.download = nil
                    let failure: Failure
                    switch error {
                    case let .http(status): failure = .server(status)
                    case .tooLarge, .badSignature: failure = .integrity
                    case .network, .cancelled: failure = self.isDownloadBlockedByProxy ? .proxy : .network
                    }
                    self.setState(.failed(failure))
                }
            }, completed: {
                self.queue.async {
                    self.download?.dispose()
                    self.download = nil
                }
            })
        }
    }
}

enum GGLocalAssistantInference {
    static var isAvailable: Bool { return GGLocalAssistantIsAvailable() }
    private static let queue = DispatchQueue(label: "org.flashgram.assistant-inference", qos: .userInitiated)

    struct Prediction: Decodable {
        let index: Int
        let action: String
        let value: String

        var operation: GGSettingsAssistantCommand.Operation? {
            switch self.action {
            case "find": return .find
            case "on": return .toggle(true)
            case "off": return .toggle(false)
            case "set": return self.value.isEmpty || self.value.count > 80 ? nil : .set(self.value)
            case "up": return .step(1)
            case "down": return .step(-1)
            default: return nil
            }
        }
    }

    static func predict(
        input: String, candidates: [String], readOnly: Bool, modelPath: URL,
        completion: @escaping (Prediction?) -> Void
    ) -> Disposable {
        let cancellation = GGLocalAssistantCancellation()
        let deadline = DispatchWorkItem { cancellation.cancel() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 55, execute: deadline)
        let catalogue = candidates.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        let safeInput = input.replacingOccurrences(of: "<|", with: "< |")
        let mode = readOnly ? "This is a question about a setting. Use find, clarify, or unavailable." : "Use the action the user actually requests."
        let prompt = """
        <|im_start|>system
        Match the user's FlashGram settings request to a numbered row. Use only its listed actions.
        \(mode)
        Output only JSON: action, index, value. Use an empty value except for set. For set, use the requested number or a listed option. Use index 0 with clarify or unavailable if the target or change is unclear.
        Direct requests include “щоб не працювало” (off), “хочу щоб працювало” (on), “блискавки яскравіше” (up), “гучність трохи тихіше” (down), and “вистав на шістдесят” (set, 60).
        “Де увімкнути”, “чи ввімкнено”, “как включить”, “how to enable”, and “не вимикай” are not requests to edit. For them use find or clarify.
        Numbered settings:
        \(catalogue)
        <|im_end|>
        <|im_start|>user
        \(safeInput)<|im_end|>
        <|im_start|>assistant

        """
        self.queue.async {
            defer { deadline.cancel() }
            let prediction: Prediction? = autoreleasepool {
                guard !cancellation.isCancelled(), let raw = GGLocalAssistantRun(modelPath.path, prompt, cancellation),
                      let data = raw.data(using: .utf8) else { return nil }
                return try? JSONDecoder().decode(Prediction.self, from: data)
            }
            DispatchQueue.main.async { completion(prediction) }
        }
        return ActionDisposable {
            deadline.cancel()
            cancellation.cancel()
        }
    }
}
