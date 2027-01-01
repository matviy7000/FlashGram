import AccountContext
import Display
import Foundation
import GGCore
import SwiftSignalKit
import TelegramCore
import UIKit
import UniformTypeIdentifiers

/// The listener's own files for the songs of a playlist, from the device or from a chat. It works from whichever screen asks:
/// the playlist itself need not be shown.
final class GGMusicFileImport: NSObject, UIDocumentPickerDelegate {
    enum Mode {
        case append
        case replace(GGMusicTrack)
        case matchPlaylist
    }

    private let session: GGMusicSession
    private let playlistID: String
    private weak var screen: GGMusicScreen?
    /// What the open window is for. A window that never came must not stand in the way of the next one.
    private var pending: Mode?
    private var lease: GGMusicFileLease?
    private let download = MetaDisposable()
    /// The song with the file that it has got.
    private let attached: (GGMusicTrack) -> Void

    var isBusy: Bool { return self.lease != nil }

    init(session: GGMusicSession, playlistID: String, screen: GGMusicScreen, attached: @escaping (GGMusicTrack) -> Void) {
        self.session = session
        self.playlistID = playlistID
        self.screen = screen
        self.attached = attached
    }

    deinit {
        self.lease?.cancel()
        self.download.dispose()
    }

    /// Asks where the file is.
    func choose(_ mode: Mode, title: String) {
        guard !self.isBusy else { self.screen?.toast(GGStrings.Music.loading); return }
        self.screen?.presentOptions(title: title, options: [
            GGMusicOption(title: GGStrings.Music.fileFromDevice, icon: "folder") { [weak self] in self?.chooseFile(mode) },
            GGMusicOption(title: GGStrings.Music.fileFromChat, icon: "paperplane") { [weak self] in self?.chooseInChats(mode) }
        ])
    }

    func chooseFile(_ mode: Mode) {
        guard !self.isBusy else { self.screen?.toast(GGStrings.Music.loading); return }
        self.pending = mode
        // A video with the song is a file of the song, too.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.audio, .mpeg4Movie, .quickTimeMovie], asCopy: true)
        if case .matchPlaylist = mode { picker.allowsMultipleSelection = true }
        picker.delegate = self
        self.screen?.native(picker)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { self.pending = nil }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let mode = self.pending else { return }
        self.pending = nil
        self.add(urls, mode: mode)
    }

    // MARK: - Chats

    /// Telegram's own list of songs: the saved ones, the latest of all chats, and a search among them.
    private func chooseInChats(_ mode: Mode) {
        guard let navigation = self.screen?.navigationController as? NavigationController else { return }
        let context = self.session.context
        var close: (() -> Void)?
        let list = context.sharedContext.makeAttachmentFileController(context: context, updatedPresentationData: nil, audio: true, bannedSendMedia: nil, presentGallery: {}, presentFiles: { [weak self] in
            close?()
            self?.chooseFile(mode)
        }, presentDocumentScanner: nil, send: { [weak self] media, _, _, _ in
            guard let self, let file = media.first?.concrete(TelegramMediaFile.self) else { return }
            self.fetch(file, mode: mode)
        })
        guard let controller = list as? ViewController else { return }
        close = { [weak controller] in controller?.dismiss() }
        controller.navigationPresentation = .modal
        navigation.pushViewController(controller)
    }

    private func fetch(_ file: FileMediaReference, mode: Mode) {
        let context = self.session.context
        let peer: Signal<EnginePeer?, NoError>
        if case let .message(message, _) = file, let id = message.peer?.id {
            peer = context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: id))
        } else {
            peer = .single(nil)
        }
        let resource = file.media.resource, mediaBox = context.account.postbox.mediaBox
        let path = peer
        |> take(1)
        |> mapToSignal { peer -> Signal<String?, NoError> in
            if GGMusicLibrary.peerIsProtected(peer?._asPeer()) { return .single(nil) }
            return Signal { subscriber in
                let fetching = fetchedMediaResource(mediaBox: mediaBox, userLocation: .other, userContentType: .audio, reference: file.resourceReference(resource)).start()
                let data = mediaBox.resourceData(resource).start(next: { data in
                    guard data.complete else { return }
                    subscriber.putNext(data.path)
                    subscriber.putCompletion()
                })
                return ActionDisposable { fetching.dispose(); data.dispose() }
            }
            |> timeout(300.0, queue: .mainQueue(), alternate: .single(""))
        }
        let name = (file.media.fileName ?? "").components(separatedBy: "/").joined(separator: "-")
        let fileExtension = (name as NSString).pathExtension.isEmpty ? (UTType(mimeType: file.media.mimeType)?.preferredFilenameExtension ?? "mp3") : (name as NSString).pathExtension
        self.screen?.toast(GGStrings.Music.loading)
        self.download.set((path |> take(1) |> deliverOnMainQueue).start(next: { [weak self] path in
            guard let self else { return }
            guard let path else { self.screen?.error(GGStrings.Music.protectedChannel); return }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let base = String((name as NSString).deletingPathExtension.prefix(100))
            let copy = folder.appendingPathComponent(base.isEmpty ? "audio" : base).appendingPathExtension(fileExtension)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try FileManager.default.copyItem(atPath: path, toPath: copy.path)
            } catch {
                self.screen?.error(GGStrings.Music.audioImportFailed)
                return
            }
            self.add([copy], mode: mode, removing: folder)
        }))
    }

    // MARK: - The library

    private func add(_ urls: [URL], mode: Mode, removing folder: URL? = nil) {
        let expected = GGMusicLibrary.playlists.snapshot(for: self.session.context.account.id.gg)
        // The playlist can have changed while the file was being chosen, for instance by the covers that have come meanwhile.
        // The song is looked up in it as it is now.
        guard !urls.isEmpty, let index = expected.value.firstIndex(where: { $0.id == self.playlistID }) else {
            if let folder { try? FileManager.default.removeItem(at: folder) }
            return
        }
        let directory = GGMusicLibrary.directory(self.session.context)
        let lease = GGMusicFileLease()
        self.lease = lease
        Task { @MainActor [weak self] in
            var prepared: [String: GGMusicTrack] = [:]
            var saved = false
            defer {
                for track in prepared.values where !saved {
                    try? FileManager.default.removeItem(at: directory.appendingPathComponent(GGMusicLibrary.offlineFileName(track)))
                }
                if let folder { try? FileManager.default.removeItem(at: folder) }
                if self?.lease === lease { self?.lease = nil }
            }
            switch mode {
            case .matchPlaylist:
                let catalog = expected.value[index].tracks.filter(\.canFindFullAudio)
                let recordings = Dictionary(grouping: catalog.compactMap { track in track.recording.map { ($0, track) } }, by: { $0.0 }).mapValues { $0.map { $0.1 } }
                let identifiers = Dictionary(grouping: catalog.compactMap { track in track.isrc.map { ($0, track) } }, by: { $0.0 }).mapValues { $0.map { $0.1 } }
                for url in urls {
                    guard lease.isActive, self != nil else { return }
                    let track = try? await GGMusicLocalImport.prepare(url, directory: directory, lease: lease, matchCatalog: { recording, duration, isrc in
                        let candidates = (isrc.flatMap { identifiers[$0] } ?? []) + (recording.flatMap { recordings[$0] } ?? [])
                        guard let match = GGMusicLocalImport.matchedCatalogTrack(candidates, duration: duration, isrc: isrc), prepared[match.id] == nil else { return nil }
                        return match
                    })
                    if let track { prepared[track.id] = track }
                }
            case .append, .replace:
                var target: GGMusicTrack?
                if case let .replace(song) = mode {
                    target = expected.value[index].tracks.first(where: { $0.id == song.id })
                    guard target != nil else { return }
                }
                // The listener says which song it is: neither its length nor its tags may object.
                let sound = (try? await GGMusicLocalImport.sound(of: urls[0])) ?? urls[0]
                defer { if sound != urls[0] { try? FileManager.default.removeItem(at: sound) } }
                guard let track = try? await GGMusicLocalImport.prepare(sound, directory: directory, lease: lease, catalogTrack: target, verifiesRecording: false) else {
                    if lease.isActive { self?.screen?.error(GGStrings.Music.audioImportFailed) }
                    return
                }
                prepared[track.id] = track
            }
            guard lease.isActive, let self, !prepared.isEmpty || { if case .matchPlaylist = mode { return true } else { return false } }() else { return }
            if !prepared.isEmpty {
                // Reading a long file takes a moment, too.
                let current = GGMusicLibrary.playlists.snapshot(for: self.session.context.account.id.gg)
                var playlists = current.value
                guard let index = playlists.firstIndex(where: { $0.id == self.playlistID }) else { return }
                if case .append = mode {
                    playlists[index].tracks += prepared.values
                } else {
                    playlists[index].tracks = playlists[index].tracks.map { prepared[$0.id] ?? $0 }
                }
                saved = GGMusicLibrary.playlists.set(playlists, matching: current) != nil
                if !saved { self.screen?.error(GGStrings.Music.libraryLimit); return }
            }
            switch mode {
            case .matchPlaylist:
                self.screen?.error(GGStrings.Music.matchAudioFilesResult(matched: String(prepared.count), skipped: String(urls.count - prepared.count)))
            case .replace:
                if let track = prepared.values.first { self.attached(track) }
            case .append:
                break
            }
        }
    }
}
