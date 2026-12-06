import Foundation
import XCTest
import Postbox
import SwiftSignalKit
import TelegramCore
@testable import GGMusic

func ggMusicOnMain(_ body: () throws -> Void) rethrows {
    if Thread.isMainThread { try body() }
    else { try DispatchQueue.main.sync(execute: body) }
}

class GGMusicTestCase: XCTestCase {
    private static let register: Void = { initializeAccountManagement() }()

    override class func setUp() {
        super.setUp()
        ggMusicOnMain { let _ = self.register }
    }
}

enum GGMusicFixtures {
    static let peerId = PeerId(namespace: Namespaces.Peer.CloudChannel, id: ._internalFromInt64Value(42))

    static func channel(id: PeerId = peerId, protected: Bool = false) -> TelegramChannel {
        return TelegramChannel(id: id, accessHash: nil, title: "Fixture channel", username: nil,
            photo: [], creationDate: 0, version: 0, participationStatus: .member,
            info: .broadcast(TelegramChannelBroadcastInfo(flags: [])),
            flags: protected ? [.copyProtectionEnabled] : [], restrictionInfo: nil,
            adminRights: nil, bannedRights: nil, defaultBannedRights: nil, usernames: [],
            storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil,
            profileBackgroundEmojiId: nil, emojiStatus: nil, approximateBoostLevel: nil,
            subscriptionUntilDate: nil, verificationIconFileId: nil, sendPaidMessageStars: nil,
            linkedMonoforumId: nil)
    }

    static func file(id: Int64 = 1, resourceId: Int64 = 10, size: Int64 = 4, voice: Bool = false, round: Bool = false) -> TelegramMediaFile {
        var attributes: [TelegramMediaFileAttribute] = [.Audio(isVoice: voice, duration: 60,
            title: "Fixture song", performer: "Fixture artist", waveform: nil)]
        if round {
            attributes.append(.Video(duration: 60, size: PixelDimensions(width: 240, height: 240),
                flags: [.instantRoundVideo], preloadSize: nil, coverTime: nil, videoCodec: nil))
        }
        return TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.CloudFile, id: id),
            partialReference: nil, resource: CloudDocumentMediaResource(datacenterId: 1, fileId: resourceId,
                accessHash: 100, size: size, fileReference: Data([1]), fileName: "fixture.mp3"),
            previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil,
            mimeType: "audio/mpeg", size: size, attributes: attributes, alternativeRepresentations: [])
    }

    static func message(id: Int32 = 1, peerId: PeerId = peerId, namespace: Int32 = Namespaces.Message.Cloud,
        file: TelegramMediaFile = file(), protectedPeer: Bool = false, missingPeer: Bool = false,
        flags: MessageFlags = [], attributes: [MessageAttribute] = []) -> Message {
        let peer = channel(id: peerId, protected: protectedPeer)
        return Message(stableId: UInt32(max(0, id)), stableVersion: 0,
            id: MessageId(peerId: peerId, namespace: namespace, id: id), globallyUniqueId: nil,
            groupingKey: nil, groupInfo: nil, threadId: nil, timestamp: 0, flags: flags,
            tags: [], globalTags: [], localTags: [], customTags: [], forwardInfo: nil, author: nil,
            text: "This private caption must not enter the library", attributes: attributes, media: [file],
            peers: missingPeer ? SimpleDictionary() : SimpleDictionary([peerId: peer as Peer]),
            associatedMessages: SimpleDictionary(), associatedMessageIds: [], associatedMedia: [:],
            associatedThreadInfo: nil, associatedStories: [:])
    }

    static func track(_ id: Int32 = 1) -> GGMusicTrack {
        let file = file(id: Int64(id), resourceId: Int64(id) + 100)
        return GGMusicTrack(message: message(id: id, file: file), file: file)
    }

    static func changed(_ track: GGMusicTrack, _ fields: [String: Any]) throws -> GGMusicTrack {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(track)) as? [String: Any])
        for (key, value) in fields { object[key] = value }
        return try JSONDecoder().decode(GGMusicTrack.self, from: JSONSerialization.data(withJSONObject: object))
    }

    static func playlist(_ tracks: [GGMusicTrack]) -> GGMusicPlaylist {
        return GGMusicPlaylist(id: UUID().uuidString, title: "Fixture playlist", channelId: peerId.toInt64(), tracks: tracks)
    }
}

/// Real SwiftSignalKit subscriber: stale emissions after disposal are deliberately attempted.
final class GGMusicTestSource<Value> {
    private var subscriber: Subscriber<Value, NoError>?
    var onDispose: (() -> Void)?
    private(set) var subscriptions = 0
    private(set) var disposals = 0

    var signal: Signal<Value, NoError> {
        return Signal { [weak self] subscriber in
            guard let self else { return EmptyDisposable }
            self.subscriber = subscriber
            self.subscriptions += 1
            return ActionDisposable { [weak self] in
                guard let self else { return }
                self.disposals += 1
                self.onDispose?()
            }
        }
    }

    func emit(_ value: Value) { self.subscriber?.putNext(value) }
    func complete() { self.subscriber?.putCompletion() }
}

/// Retain callbacks even after timer disposal to exercise stale deadline delivery.
final class GGMusicTestClock {
    private(set) var callbacks: [() -> Void] = []
    private(set) var disposals = 0
    var onDispose: (() -> Void)?

    func schedule(_ callback: @escaping () -> Void) -> Disposable {
        self.callbacks.append(callback)
        return ActionDisposable { [weak self] in
            guard let self else { return }
            self.disposals += 1
            self.onDispose?()
        }
    }

    func fire(_ index: Int = 0) { self.callbacks[index]() }
}
