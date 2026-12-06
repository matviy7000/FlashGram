import Darwin
import Foundation
import SwiftSignalKit
import GGCore

/// One device-local model, outside the account database and excluded from backups.
/// No request downloads it implicitly. Only the explicit confirmation UI calls downloadConfirmed().
public final class GGWhisperModel {
    public static let shared = GGWhisperModel()
    public static let expectedBytes = GGWhisperModelManifest.expectedBytes
    public static let sha256 = GGWhisperModelManifest.sha256
    public static let downloadURL = GGWhisperModelManifest.downloadURL

    public enum State: Equatable {
        case checking
        case missing
        case downloading(Int64)
        case ready
        case failed
    }

    private let queue = DispatchQueue(label: "org.ghostgram.whisperModel", qos: .utility)
    private let promise = ValuePromise<State>(.checking, ignoreRepeated: true)
    private var currentState: State = .checking
    private var download: Disposable?
    private let directory: URL?
    private var modelURL: URL? { return self.directory?.appendingPathComponent(GGWhisperModelManifest.fileName) }

    private init() {
        self.directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ghostgram/whisper", isDirectory: true)
        self.queue.async {
            guard let path = self.modelURL else { self.setState(.failed); return }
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
                self.setState(GGFileIntegrity.verify(path, expectedBytes: Self.expectedBytes, sha256: Self.sha256) ? .ready : .failed)
            }
        }
    }

    public var state: Signal<State, NoError> { return self.promise.get() }

    private func setState(_ state: State) {
        self.currentState = state
        self.promise.set(state)
    }

    /// Waits for startup verification, but never for (and never starts) a download.
    func readyPath() -> Signal<String, GGSpeechError> {
        return self.state
        |> filter { $0 != .checking }
        |> take(1)
        |> castError(GGSpeechError.self)
        |> mapToSignal { state -> Signal<String, GGSpeechError> in
            guard state == .ready, let path = self.modelURL else { return .fail(.modelRequired) }
            return .single(path.path)
        }
    }

    public func downloadConfirmed() {
        self.queue.async {
            guard self.currentState != .checking, self.currentState != .ready, self.download == nil,
                var directory = self.directory, let model = self.modelURL else { return }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try directory.setResourceValues(values)
                var filesystem = statfs()
                guard statfs(directory.path, &filesystem) == 0, filesystem.f_bsize > 0 else {
                    self.setState(.failed)
                    return
                }
                let blockSize = UInt64(filesystem.f_bsize)
                let requiredBlocks = (GGWhisperModelManifest.requiredFreeBytes + blockSize - 1) / blockSize
                guard filesystem.f_bavail >= requiredBlocks else {
                    self.setState(.failed)
                    return
                }
            } catch {
                self.setState(.failed)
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
                        self.setState(.downloading(bytes))
                    case let .complete(file):
                        guard file.install(to: model) else {
                            self.setState(.failed)
                            return
                        }
                        let replacedModel = model.deletingLastPathComponent().appendingPathComponent("ggml-large-v3.bin")
                        _ = GGFileIntegrity.removeRegularFile(replacedModel)
                        self.setState(.ready)
                    }
                }
            }, error: { _ in
                self.queue.async {
                    self.download?.dispose()
                    self.download = nil
                    self.setState(.failed)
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
