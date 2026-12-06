import Foundation
import GGCore
import UIKit
import SwiftSignalKit
import Display
import AsyncDisplayKit
import TelegramPresentationData

/// Text is requested only after the listener opens the lyrics panel.
final class GGMusicLyricsView: UITextView {
    private struct Record: Decodable {
        let trackName: String
        let artistName: String
        let duration: Double?
        let syncedLyrics: String?
        let plainLyrics: String?
    }

    private let task = MetaDisposable()
    private var requestId = UUID()
    private var timeline: [(time: Double, range: NSRange)] = []
    private var displayedLine: Int?

    func close() {
        self.requestId = UUID()
        self.task.set(nil)
        self.timeline.removeAll()
        self.displayedLine = nil
        self.isHidden = true
    }

    func open(track: GGMusicTrack) {
        self.close()
        self.isHidden = false
        self.text = GGStrings.Music.loading
        var components = URLComponents()
        components.scheme = "https"
        components.host = "lrclib.net"
        components.path = "/api/search"
        var items = [URLQueryItem(name: "track_name", value: track.title)]
        if !track.performer.isEmpty {
            items.append(URLQueryItem(name: "artist_name", value: track.performer))
        }
        components.queryItems = items
        guard let url = components.url else {
            self.text = GGStrings.Music.lyricsUnavailable
            return
        }
        let request = GGNetworkRequest(url: url, maxBytes: 512 * 1024, allowedHosts: ["lrclib.net"], userAgent: "FlashGram iOS")
        let id = self.requestId
        let response = GGNetwork.shared.fetch(request)
        |> map { $0.data }
        |> `catch` { _ -> Signal<Data?, NoError> in .single(nil) }
        self.task.set((response |> deliverOnMainQueue).start(next: { [weak self] data in
            guard let self, self.requestId == id else { return }
            var match: Record?
            if let data,
               let records = try? JSONDecoder().decode([Record].self, from: data) {
                let candidates = records.filter {
                    $0.trackName.localizedCaseInsensitiveCompare(track.title) == .orderedSame &&
                    (track.performer.isEmpty || $0.artistName.localizedCaseInsensitiveCompare(track.performer) == .orderedSame)
                }
                match = candidates.min {
                    abs(($0.duration ?? 0) - Double(track.duration)) < abs(($1.duration ?? 0) - Double(track.duration))
                }
            }
            self.apply(match)
        }))
    }

    private func apply(_ record: Record?) {
        var lines: [(Double, String)] = []
        for line in (record?.syncedLyrics ?? "").components(separatedBy: .newlines) {
            guard line.hasPrefix("["), let end = line.firstIndex(of: "]") else { continue }
            let timestamp = line[line.index(after: line.startIndex)..<end].split(separator: ":")
            let words = line[line.index(after: end)...].trimmingCharacters(in: .whitespaces)
            guard !words.isEmpty, timestamp.count == 2, let minutes = Double(timestamp[0]),
                  let seconds = Double(timestamp[1]) else { continue }
            lines.append((minutes * 60 + seconds, words))
        }
        var location = 0
        let words = lines.sorted { $0.0 < $1.0 }.map { time, line -> String in
            let length = line.utf16.count
            self.timeline.append((time, NSRange(location: location, length: length)))
            location += length + 2
            return line
        }
        self.text = words.isEmpty ? (record?.plainLyrics ?? GGStrings.Music.lyricsUnavailable) : words.joined(separator: "\n\n")
        self.setContentOffset(.zero, animated: false)
    }

    func follow(position: Double) {
        guard !self.isHidden, !self.isDragging, !self.isDecelerating,
              let index = self.timeline.lastIndex(where: { $0.time <= position }),
              index != self.displayedLine else { return }
        self.displayedLine = index
        self.scrollRangeToVisible(self.timeline[index].range)
    }

    deinit { self.task.dispose() }
}

final class GGMusicLyricsController: ViewController {
    private let session: GGMusicSession
    private let track: GGMusicTrack
    private let lyrics = GGMusicLyricsView()
    private let cover = UIImageView()
    private let coverBlur = UIVisualEffectView()
    private var playback: Disposable?
    private var artwork: Disposable?

    init(session: GGMusicSession, track: GGMusicTrack) {
        self.session = session
        self.track = track
        let data = session.context.sharedContext.currentPresentationData.with { $0 }
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: data))
        self.title = GGStrings.Music.lyrics
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNodeDidLoad()
        let data = self.session.context.sharedContext.currentPresentationData.with { $0 }
        self.displayNode.backgroundColor = data.theme.list.blocksBackgroundColor
        self.lyrics.backgroundColor = .clear
        self.lyrics.textColor = data.theme.list.itemPrimaryTextColor
        self.lyrics.font = .preferredFont(forTextStyle: .title3)
        self.lyrics.adjustsFontForContentSizeCategory = true
        self.lyrics.isEditable = false
        self.lyrics.contentInsetAdjustmentBehavior = .never
        self.lyrics.textContainerInset = UIEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        if !UIAccessibility.isReduceTransparencyEnabled,
           let item = self.session.playerState?.item as? GGMusicPlaybackItem, item.track.id == self.track.id {
            self.cover.contentMode = .scaleAspectFill
            self.cover.clipsToBounds = true
            self.coverBlur.effect = UIBlurEffect(style: data.theme.overallDarkAppearance ? .systemThickMaterialDark : .systemThickMaterialLight)
            self.displayNode.view.addSubview(self.cover)
            self.displayNode.view.addSubview(self.coverBlur)
            self.coverBlur.isHidden = true
            self.artwork = (ggMusicCover(engine: self.session.context.engine, item: item) |> deliverOnMainQueue).start(next: { [weak self] image in
                self?.cover.image = image
                self?.coverBlur.isHidden = image == nil
            })
        }
        self.displayNode.view.addSubview(self.lyrics)
        self.lyrics.open(track: self.track)
        self.playback = (self.session.changes |> deliverOnMainQueue).start(next: { [weak self] _ in
            guard let self, let state = self.session.playerState,
                  (state.item as? GGMusicPlaybackItem)?.track.id == self.track.id else { return }
            self.lyrics.follow(position: state.status.timestamp)
        })
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        let top = self.navigationLayout(layout: layout).navigationFrame.maxY
        self.cover.frame = CGRect(x: 0, y: top, width: layout.size.width, height: max(0, layout.size.height - top))
        self.coverBlur.frame = self.cover.frame
        self.lyrics.frame = CGRect(x: layout.safeInsets.left, y: top,
                                  width: max(0, layout.size.width - layout.safeInsets.left - layout.safeInsets.right),
                                  height: max(0, layout.size.height - top - layout.intrinsicInsets.bottom))
    }

    deinit {
        self.playback?.dispose()
        self.artwork?.dispose()
    }
}
