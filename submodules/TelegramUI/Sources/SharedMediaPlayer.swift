import Foundation
import UIKit
import SwiftSignalKit
import TelegramCore
import TelegramUIPreferences
import UniversalMediaPlayer
import AudioFeatureExtraction
import TelegramAudio
import AccountContext
import TelegramUniversalVideoContent
import DeviceProximity
import PeerMessagesMediaPlaylist
import GGFeaturesShared // GHOST: «без автовоспроизведения» (voice.disableAutoplay)

private enum SharedMediaPlaybackItem: Equatable {
    case audio(MediaPlayer)
    case instantVideo(OverlayInstantVideoNode)
    
    var playbackStatus: Signal<MediaPlayerStatus, NoError> {
        switch self {
            case let .audio(player):
                return player.status
            case let .instantVideo(node):
                return node.status |> map { status in
                    if let status = status {
                        return status
                    } else {
                        return MediaPlayerStatus(generationTimestamp: 0.0, duration: 0.0, dimensions: CGSize(), timestamp: 0.0, baseRate: 1.0, seekId: 0, status: .paused, soundEnabled: true)
                    }
                }
        }
    }
    
    static func ==(lhs: SharedMediaPlaybackItem, rhs: SharedMediaPlaybackItem) -> Bool {
        switch lhs {
            case let .audio(lhsPlayer):
                if case let .audio(rhsPlayer) = rhs, lhsPlayer === rhsPlayer {
                    return true
                } else {
                    return false
                }
            case let .instantVideo(lhsNode):
                if case let .instantVideo(rhsNode) = rhs, lhsNode === rhsNode {
                    return true
                } else {
                    return false
                }
        }
    }
    
    func setActionAtEnd(_ f: @escaping () -> Void) {
        switch self {
            case let .audio(player):
                player.actionAtEnd = .action(f)
            case let .instantVideo(node):
                node.playbackEnded = f
        }
    }
    
    func play() {
        switch self {
            case let .audio(player):
                player.play()
            case let .instantVideo(node):
                node.play()
        }
    }
    
    func pause() {
        switch self {
            case let .audio(player):
                player.pause()
            case let .instantVideo(node):
                node.pause()
        }
    }
    
    func togglePlayPause() {
        switch self {
            case let .audio(player):
                player.togglePlayPause(faded: true)
            case let .instantVideo(node):
                node.togglePlayPause()
        }
    }
    
    func seek(_ timestamp: Double) {
        switch self {
            case let .audio(player):
                player.seek(timestamp: timestamp)
            case let .instantVideo(node):
                node.seek(timestamp)
        }
    }
    
    func setSoundEnabled(_ value: Bool) {
        switch self {
            case .audio:
                break
            case let .instantVideo(node):
                node.setSoundEnabled(value)
        }
    }
    
    func setForceAudioToSpeaker(_ value: Bool) {
        switch self {
            case let .audio(player):
                player.setForceAudioToSpeaker(value)
            case let .instantVideo(node):
                node.setForceAudioToSpeaker(value)
        }
    }
}

final class SharedMediaPlayer {
    private weak var context: AccountContext?
    private weak var mediaManager: MediaManager?
    let engine: TelegramEngine
    private let audioSession: ManagedAudioSession
    private let overlayMediaManager: OverlayMediaManager
    private let playerIndex: Int32
    let playlist: SharedMediaPlaylist
    private let lifetime = SharedMediaPlayerGuard()
    private var playbackItemLifetime = SharedMediaPlayerGuard()
    private var stateUpdateLifetime = SharedMediaPlayerGuard()
    private var playbackStateLifetime = SharedMediaPlayerGuard()
    private var configuredPlaybackItemLifetime: SharedMediaPlayerGuard?
    private var startupIsCurrent: (() -> Bool)?

    private var isCurrentPlayer: Bool {
        return self.lifetime.isValid && (self.startupIsCurrent?() ?? true)
    }

    private var isValidForPlayback: Bool {
        return self.isCurrentPlayer && self.playlist.isValidForPlayback
    }
    
    private var playbackRate: AudioPlaybackRate
    
    private var proximityManagerIndex: Int?
    private let controlPlaybackWithProximity: Bool
    private var forceAudioToSpeaker = false
    
    private let stateDisposable = MetaDisposable()
    
    private var stateValue: SharedMediaPlaylistState?
    private var publishedState: SharedMediaPlaylistState?
    private var publishedPlaybackItem: SharedMediaPlaybackItem?
    private let playbackStatusDisposable = MetaDisposable()
    private var _playbackStateValue: SharedMediaPlayerState?
    private let playbackStateValue = SharedMediaPlayerValue<SharedMediaPlayerState?>()
    var playbackState: Signal<SharedMediaPlayerState?, NoError> {
        return self.playbackStateValue.signal
    }
    
    private let audioLevelPipe = ValuePipe<Float>()
    var audioLevel: Signal<Float, NoError> {
        return self.audioLevelPipe.signal()
    }
    private let audioLevelDisposable = MetaDisposable()
    /// The item's audio player: its analysis frames are subscribed to on demand only (`audioFeatures`).
    private let audioPlayerValue = Promise<MediaPlayer?>(nil)
    var audioFeatures: Signal<[AudioFeatureFrame], NoError> {
        return self.audioPlayerValue.get()
        |> mapToSignal { player -> Signal<[AudioFeatureFrame], NoError> in
            return player?.audioFeatureEvents ?? .never()
        }
    }
    
    private var playbackItem: SharedMediaPlaybackItem? {
        didSet {
            if playbackItem != oldValue {
                self.playbackItemLifetime.invalidate()
                self.playbackItemLifetime = SharedMediaPlayerGuard()
                let itemLifetime = self.playbackItemLifetime
                let subscription = MetaDisposable()
                self.audioLevelDisposable.set(subscription)
                guard self.isValidForPlayback, itemLifetime.isValid else { return }
                switch playbackItem {
                case let .audio(player):
                    self.audioPlayerValue.set(.single(player))
                    let audioLevelPipe = self.audioLevelPipe
                    subscription.set((player.audioLevelEvents
                    |> deliverOnMainQueue).startStrict(next: { [weak audioLevelPipe] value in
                        guard itemLifetime.isValid else { return }
                        audioLevelPipe?.putNext(value)
                    }))
                default:
                    self.audioPlayerValue.set(.single(nil))
                    break
                }
            }
        }
    }
    private var currentPlayedToEnd = false
    private var scheduledPlaybackAction: SharedMediaPlayerPlaybackControlAction?
    private var scheduledStartTime: Double?
    private(set) var controlGeneration = UUID()
    
    private let markItemAsPlayedDisposable = MetaDisposable()
    
    var playedToEnd: (() -> Void)?
    var cancelled: (() -> Void)?
    
    private var inForegroundDisposable: Disposable?
    
    private var currentPrefetchItems: (SharedMediaPlaybackDataSource, SharedMediaPlaybackDataSource)?
    private let prefetchDisposable = MetaDisposable()
    
    let type: MediaManagerPlayerType
    
    init(context: AccountContext, mediaManager: MediaManager, inForeground: Signal<Bool, NoError>, engine: TelegramEngine, audioSession: ManagedAudioSession, overlayMediaManager: OverlayMediaManager, playlist: SharedMediaPlaylist, initialOrder: MusicPlaybackSettingsOrder, initialLooping: MusicPlaybackSettingsLooping, initialPlaybackRate: AudioPlaybackRate, playerIndex: Int32, controlPlaybackWithProximity: Bool, type: MediaManagerPlayerType, continueInstantVideoLoopAfterFinish: Bool, isCurrent: @escaping () -> Bool) {
        self.context = context
        self.mediaManager = mediaManager
        self.engine = engine
        self.audioSession = audioSession
        self.overlayMediaManager = overlayMediaManager
        self.playlist = playlist
        self.playerIndex = playerIndex
        self.playbackRate = initialPlaybackRate
        self.controlPlaybackWithProximity = controlPlaybackWithProximity
        self.type = type
        self.startupIsCurrent = isCurrent
        defer { self.startupIsCurrent = nil }

        // setOrder can synchronously start a replacement on this same playlist. The
        // obsolete constructor must not change its looping or steal its callbacks.
        guard self.lifetime.perform(isCurrent: { isCurrent() && playlist.isValidForPlayback }, {
            playlist.setOrder(initialOrder)
        }, {
            playlist.setLooping(initialLooping)
        }) else {
            self.stop()
            return
        }
        
        if controlPlaybackWithProximity {
            self.forceAudioToSpeaker = !DeviceProximityManager.shared().currentValue()
        } else {
            self.forceAudioToSpeaker = true
        }
        
        playlist.currentItemDisappeared = { [weak self] in
            // A terminal playlist revokes playback BEFORE notifying us. Cancellation
            // needs player ownership, not permission to keep playing that playlist.
            guard let self, self.isCurrentPlayer else { return }
            self.cancelled?()
        }
        guard self.isValidForPlayback else { self.stop(); return }
        
        self.stateDisposable.set((playlist.state
        |> deliverOnMainQueue).startStrict(next: { [weak self] state in
            if let strongSelf = self, strongSelf.isValidForPlayback {
                strongSelf.stateUpdateLifetime.invalidate()
                let update = SharedMediaPlayerGuard()
                strongSelf.stateUpdateLifetime = update
                let isCurrent = { strongSelf.isValidForPlayback && update.isValid }
                let previousState = strongSelf.stateValue
                let playedToEndChanged = strongSelf.currentPlayedToEnd != state.playedToEnd
                // Record the incoming model before any effect can deliver a newer state.
                strongSelf.stateValue = state
                strongSelf.currentPlayedToEnd = state.playedToEnd
                strongSelf.updatePrefetchItems(item: state.item, previousItem: state.previousItem, nextItem: state.nextItem, ordering: state.order, isCurrent: isCurrent)
                guard isCurrent() else { return }
                if state.item?.playbackData != previousState?.item?.playbackData || (strongSelf.playbackItem == nil && state.item?.playbackData != nil) {
                let previousPlaybackItem = strongSelf.playbackItem
                    // Revoke EOF/status ownership BEFORE stopping/removing the old item.
                    strongSelf.playbackStateLifetime.invalidate()
                    strongSelf.playbackStateValue.invalidate()
                    strongSelf._playbackStateValue = nil
                    strongSelf.playbackItemLifetime.invalidate()
                    if let playbackItem = previousPlaybackItem {
                        switch playbackItem {
                            case let .audio(player):
                                player.stop()
                            case let .instantVideo(node):
                               node.setSoundEnabled(false)
                               strongSelf.overlayMediaManager.controller?.removeNode(node, customTransition: false)
                        }
                    }
                    guard isCurrent() else { return }
                    // didSet disposes the old audio-level source. Request silence first;
                    // stop can reenter a newer update, whose item must not be cleared here.
                    strongSelf.playbackItem = nil
                    guard isCurrent() else { return }
                    if let item = state.item, let playbackData = item.playbackData {
                        let rateValue: Double
                        if case .music = playbackData.type {
                            rateValue = 1.0
                        } else {
                            rateValue = strongSelf.playbackRate.doubleValue
                        }
                        
                        switch playbackData.type {
                            case .voice, .music:
                                switch playbackData.source {
                                    case let .telegramFile(fileReference, _, _):
                                    let player = MediaPlayer(audioSessionManager: strongSelf.audioSession, postbox: strongSelf.engine.account.postbox, userLocation: .other,  userContentType: .audio, resourceReference: fileReference.resourceReference(fileReference.media.resource), streamable: playbackData.type == .music ? .conservative : .none, video: false, preferSoftwareDecoding: false, enableSound: true, baseRate: rateValue, fetchAutomatically: true, playAndRecord: controlPlaybackWithProximity, isAudioVideoMessage: playbackData.type == .voice, keepsSessionWhenIdle: strongSelf.type == .music) // GHOST: keepsSessionWhenIdle
                                    guard isCurrent() else { player.stop(); return }
                                    strongSelf.playbackItem = .audio(player)
                                }
                            case .instantVideo:
                                if let mediaManager = strongSelf.mediaManager, let context = strongSelf.context, let item = item as? MessageMediaPlaylistItem {
                                    switch playbackData.source {
                                        case let .telegramFile(fileReference, _, _):
                                        weak var closingNode: OverlayInstantVideoNode?
                                        let videoNode = OverlayInstantVideoNode(context: context, audioSession: strongSelf.audioSession, manager: mediaManager.universalVideoManager, content: NativeVideoContent(id: .message(item.message.stableId, fileReference.media.fileId), userLocation: .peer(item.message.id.peerId), fileReference: fileReference, enableSound: false, baseRate: rateValue, isAudioVideoMessage: true, captureProtected: item.message.isCopyProtected(), storeAfterDownload: nil), close: { [weak self] in
                                                guard let self, self.isValidForPlayback,
                                                      let node = closingNode, self.playbackItem == .instantVideo(node) else { return }
                                                self.mediaManager?.setPlaylist(nil, type: .voice, control: .playback(.pause))
                                            })
                                            closingNode = videoNode
                                            guard isCurrent() else { videoNode.setSoundEnabled(false); return }
                                            strongSelf.playbackItem = .instantVideo(videoNode)
                                            guard isCurrent() else { return }
                                            videoNode.setSoundEnabled(true)
                                            guard isCurrent() else { return }
                                        videoNode.setBaseRate(rateValue)
                                    }
                                }
                        }
                    }
                    guard isCurrent() else { return }
                }
                    if let playbackItem = strongSelf.playbackItem {
                    let itemLifetime = strongSelf.playbackItemLifetime
                    let isItemCurrent = { isCurrent() && itemLifetime.isValid }
                    if strongSelf.configuredPlaybackItemLifetime !== itemLifetime {
                        playbackItem.setForceAudioToSpeaker(strongSelf.forceAudioToSpeaker)
                        guard isItemCurrent() else { return }
                        playbackItem.setActionAtEnd({ [weak self] in
                            Queue.mainQueue().async { [weak self] in
                                if let strongSelf = self, strongSelf.isValidForPlayback, itemLifetime.isValid {
                                    switch strongSelf.playlist.looping {
                                        case .item:
                                            guard let playbackItem = strongSelf.playbackItem else { return }
                                            let controlGeneration = strongSelf.controlGeneration
                                            itemLifetime.perform(isCurrent: { strongSelf.isValidForPlayback && strongSelf.controlGeneration == controlGeneration }, {
                                                playbackItem.seek(0.0)
                                            }, {
                                                playbackItem.play()
                                            })
                                        default:
                                            // GHOST: stop after a voice message / round video instead of playing the next one (voice.disableAutoplay)
                                            if strongSelf.type == .voice && GGVoiceRecordingHooks.disablesNextVoiceAutoplay {
                                                strongSelf.playedToEnd?()
                                                return
                                            }
                                            strongSelf.scheduledPlaybackAction = .play
                                            strongSelf.control(.next)
                                    }
                                }
                            }
                        })
                        guard isItemCurrent() else { return }
                        switch playbackItem {
                            case .audio:
                                break
                            case let .instantVideo(node):
                                strongSelf.overlayMediaManager.controller?.addNode(node, customTransition: false)
                        }
                        guard isItemCurrent() else { return }
                        strongSelf.configuredPlaybackItemLifetime = itemLifetime
                    }
                        if let scheduledPlaybackAction = strongSelf.scheduledPlaybackAction {
                            let controlGeneration = strongSelf.controlGeneration
                            let isScheduledCurrent = { isItemCurrent() && strongSelf.controlGeneration == controlGeneration }
                            strongSelf.scheduledPlaybackAction = nil
                            let scheduledStartTime = strongSelf.scheduledStartTime
                            strongSelf.scheduledStartTime = nil
                            
                             // A pending seek still applies when paused before resolution.
                             // Superseding controls skip the remaining effects, not the state
                             // bookkeeping / status subscription below this block.
                             itemLifetime.perform(isCurrent: isScheduledCurrent, {
                                 if let scheduledStartTime { playbackItem.seek(scheduledStartTime) }
                             }, {
                            switch scheduledPlaybackAction {
                                case .play:
                                    switch playbackItem {
                                        case let .audio(player):
                                                player.play()
                                        case let .instantVideo(node):
                                                node.playOnceWithSound(playAndRecord: controlPlaybackWithProximity)
                                    }
                                case .pause:
                                    playbackItem.pause()
                                case .togglePlayPause:
                                    playbackItem.togglePlayPause()
                            }
                             })
                        }
                    }
                guard isCurrent() else { return }
                if playedToEndChanged {
                    if state.playedToEnd {
                        if let playbackItem = strongSelf.playbackItem {
                            switch playbackItem {
                                case let .audio(player):
                                    player.pause()
                                case let .instantVideo(node):
                                    if continueInstantVideoLoopAfterFinish {
                                        node.setSoundEnabled(false)
                                    } else {
                                        node.pause()
                                    }
                            }
                        }
                        guard isCurrent() else { return }
                        strongSelf.playedToEnd?()
                    }
                }
                
                guard isCurrent() else { return }
                let updatePlaybackState = strongSelf.publishedState != state || strongSelf.publishedPlaybackItem != strongSelf.playbackItem || !strongSelf.playbackStateLifetime.isValid
                if updatePlaybackState {
                    strongSelf.publishedState = state
                    strongSelf.publishedPlaybackItem = strongSelf.playbackItem
                    strongSelf.playbackStateLifetime.invalidate()
                    let publication = SharedMediaPlayerGuard()
                    strongSelf.playbackStateLifetime = publication
                    let subscription = MetaDisposable()
                    strongSelf.playbackStatusDisposable.set(subscription)
                    guard isCurrent(), publication.isValid else { return }
                    let playlistId = strongSelf.playlist.id
                    let playlistLocation = strongSelf.playlist.location
                    let playerIndex = strongSelf.playerIndex
                    if let playbackItem = strongSelf.playbackItem, let item = state.item {
                        let itemLifetime = strongSelf.playbackItemLifetime
                        // The Promise carries only single values. A reentrant set must not
                        // replace a newer live status subscription with the obsolete one.
                        subscription.set((playbackItem.playbackStatus
                        |> deliverOnMainQueue).startStrict(next: { [weak self] itemStatus in
                            guard let self, self.isValidForPlayback, publication.isValid, itemLifetime.isValid else { return }
                            let value = SharedMediaPlayerState.item(SharedMediaPlayerItemPlaybackState(playlistId: playlistId, playlistLocation: playlistLocation, item: item, previousItem: state.previousItem, nextItem: state.nextItem, status: itemStatus, order: state.order, looping: state.looping, playerIndex: playerIndex))
                            self.publishPlaybackState(value)
                        }))
                        guard isCurrent(), publication.isValid else { return }
                        let markSubscription = MetaDisposable()
                        strongSelf.markItemAsPlayedDisposable.set(markSubscription)
                        guard isCurrent(), publication.isValid else { return }
                        markSubscription.set((playbackItem.playbackStatus
                        |> filter { status in
                            if case .playing = status.status {
                                return true
                            } else {
                                return false
                            }
                        }
                        |> take(1)
                        |> deliverOnMainQueue).startStrict(next: { [weak self] _ in
                            if let strongSelf = self, strongSelf.isValidForPlayback, publication.isValid, itemLifetime.isValid {
                                strongSelf.playlist.onItemPlaybackStarted(item)
                            }
                        }))
                    } else {
                        strongSelf.markItemAsPlayedDisposable.set(nil)
                        guard isCurrent(), publication.isValid else { return }
                        if state.item != nil || state.loading {
                            strongSelf.publishPlaybackState(.loading)
                        } else {
                            if !state.loading {
                                if let proximityManagerIndex = strongSelf.proximityManagerIndex {
                                    strongSelf.proximityManagerIndex = nil
                                    DeviceProximityManager.shared().remove(proximityManagerIndex)
                                }
                            }
                            guard isCurrent(), publication.isValid else { return }
                            strongSelf.publishPlaybackState(nil)
                        }
                    }
                }
            }
        }))
        
        guard isCurrent(), self.lifetime.isValid, playlist.isValidForPlayback else { self.stop(); return }
        
        if controlPlaybackWithProximity {
            let index = DeviceProximityManager.shared().add { [weak self] value in
                let forceAudioToSpeaker = !value
                if let strongSelf = self, strongSelf.isValidForPlayback, strongSelf.forceAudioToSpeaker != forceAudioToSpeaker {
                    let itemLifetime = strongSelf.playbackItemLifetime
                    strongSelf.forceAudioToSpeaker = forceAudioToSpeaker
                    strongSelf.playbackItem?.setForceAudioToSpeaker(forceAudioToSpeaker)
                    guard strongSelf.isValidForPlayback, itemLifetime.isValid else { return }
                    if !forceAudioToSpeaker {
                        // A voice or video message is being recorded: the sensor is covered by the user's face
                        // while speaking, not to ask for playback on the ear speaker. Resuming would push a
                        // playback audio session on top of the recorder's, and the recorder stops as soon as
                        // its session is deactivated.
                        //
                        // Only the resume is skipped, and the state above is tracked either way. This block is
                        // edge-triggered on forceAudioToSpeaker, so returning before the assignment would
                        // strand it at its old value for good: the sensor and the stored value would disagree
                        // from then on, and the next playback would take the wrong route - the ear speaker
                        // with the phone in hand, i.e. inaudible. The assignment is safe here because the
                        // playback holder is inactive while a recorder holds the session, so setOutputMode
                        // only records the intended mode instead of touching the live session.
                        if strongSelf.audioSession.getIsRecordingActive() {
                            return
                        }
                        if let playbackStateValue = strongSelf._playbackStateValue, case let .item(item) = playbackStateValue, item.status.timestamp < 1.5 {
                            guard strongSelf.control(.seek(0.0)) else { return }
                            guard strongSelf.isValidForPlayback, itemLifetime.isValid else { return }
                        }
                        strongSelf.control(.playback(.play))
                    } else {
                        strongSelf.control(.playback(.pause))
                    }
                }
            }
            // add() invokes the callback before returning its handle. stop() could not
            // remove that unassigned handle if the callback replaced this constructor.
            guard self.isValidForPlayback else {
                DeviceProximityManager.shared().remove(index)
                self.stop()
                return
        }
            self.proximityManagerIndex = index
        }
        guard isCurrent(), self.lifetime.isValid, playlist.isValidForPlayback else { self.stop(); return }
    }
    
    deinit {
        self.stop()
        }
        
    @discardableResult
    func control(_ action: SharedMediaPlayerControlAction) -> Bool {
        guard self.isValidForPlayback else { return false }
        let token = UUID()
        self.controlGeneration = token
        switch action {
            case .next:
                self.scheduledPlaybackAction = .play
                self.scheduledStartTime = nil
                self.playlist.control(.next)
            case .previous:
                self.scheduledStartTime = nil
                let threshold: Double = 5.0
                if let playbackStateValue = self._playbackStateValue, case let .item(item) = playbackStateValue, item.status.duration > threshold, item.status.timestamp > threshold {
                    self.scheduledPlaybackAction = nil
                    // This is one command, not a nested user control generation.
                    self.playbackItem?.seek(0.0)
                } else {
                    self.scheduledPlaybackAction = .play
                    self.playlist.control(.previous)
                }
            case let .playback(action):
                if let playbackItem = self.playbackItem {
                    self.scheduledPlaybackAction = nil
                    self.scheduledStartTime = nil
                    switch action {
                        case .play:
                            playbackItem.play()
                        case .pause:
                            playbackItem.pause()
                        case .togglePlayPause:
                            playbackItem.togglePlayPause()
                    }
                } else {
                    self.scheduledPlaybackAction = action
                }
            case let .seek(timestamp):
                if let playbackItem = self.playbackItem {
                    self.scheduledPlaybackAction = nil
                    self.scheduledStartTime = nil
                    playbackItem.seek(timestamp)
                } else {
                    self.scheduledPlaybackAction = .play
                    self.scheduledStartTime = timestamp
                }
            case let .setOrder(order):
                self.playlist.setOrder(order)
            case let .setLooping(looping):
                self.playlist.setLooping(looping)
            case let .setBaseRate(baseRate):
                self.playbackRate = baseRate
                if let playbackItem = self.playbackItem {
                    let rateValue: Double = baseRate.doubleValue
                    switch playbackItem {
                        case let .audio(player):
                            player.setBaseRate(rateValue)
                        case let .instantVideo(node):
                            node.setBaseRate(rateValue)
                    }
                }
        }
        return self.isValidForPlayback && self.controlGeneration == token
    }
    
    func stop() {
        let previousPlaybackItem = self.playbackItem
        let proximityManagerIndex = self.proximityManagerIndex
        self.lifetime.terminate(revoke: {
            self.playbackItemLifetime.invalidate()
            self.stateUpdateLifetime.invalidate()
            self.playbackStateLifetime.invalidate()
            self.playbackStateValue.invalidate()
            self.scheduledPlaybackAction = nil
            self.scheduledStartTime = nil
            self._playbackStateValue = nil
            self.publishedState = nil
            self.publishedPlaybackItem = nil
            self.proximityManagerIndex = nil
        }, stop: {
            if let playbackItem = previousPlaybackItem {
            switch playbackItem {
                case let .audio(player):
                        player.stop()
                case let .instantVideo(node):
                    node.setSoundEnabled(false)
                        self.overlayMediaManager.controller?.removeNode(node, customTransition: false)
            }
        }
        }, dispose: {
            // Even didSet can dispose a source synchronously, so it belongs after stop.
            self.playbackItem = nil
            self.stateDisposable.dispose()
            self.playbackStatusDisposable.dispose()
            self.markItemAsPlayedDisposable.dispose()
            self.prefetchDisposable.dispose()
            self.audioLevelDisposable.dispose()
            self.inForegroundDisposable?.dispose()
            self.inForegroundDisposable = nil
            if let proximityManagerIndex { DeviceProximityManager.shared().remove(proximityManagerIndex) }
        })
    }
    
    private func publishPlaybackState(_ value: SharedMediaPlayerState?) {
        // A nested status delivery can supersede this value even on the SAME item.
        // Gate each subscriber separately, not only the status source's callback.
        self._playbackStateValue = value
        self.playbackStateValue.set(value)
    }

    private func updatePrefetchItems(item: SharedMediaPlaylistItem?, previousItem: SharedMediaPlaylistItem?, nextItem: SharedMediaPlaylistItem?, ordering: MusicPlaybackSettingsOrder, isCurrent: () -> Bool) {
        var prefetchItems: (SharedMediaPlaybackDataSource, SharedMediaPlaybackDataSource)?
        if let playbackData = item?.playbackData {
            switch ordering {
                case .regular:
                    if let previousItem = previousItem?.playbackData {
                        prefetchItems = (playbackData.source, previousItem.source)
                    }
                case .reversed:
                    if let nextItem = nextItem?.playbackData {
                        prefetchItems = (playbackData.source, nextItem.source)
                    }
                case .random:
                    break
            }
        }
        if self.currentPrefetchItems?.0 != prefetchItems?.0 || self.currentPrefetchItems?.1 != prefetchItems?.1 {
            self.currentPrefetchItems = prefetchItems
            let subscription = MetaDisposable()
            self.prefetchDisposable.set(subscription)
            guard isCurrent() else { return }
            if let (current, next) = prefetchItems {
                let fetchedCurrentSignal: Signal<Never, NoError>
                let fetchedNextSignal: Signal<Never, NoError>
                switch current {
                    case let .telegramFile(file, _, _):
                        fetchedCurrentSignal = self.engine.resources.data(resource: EngineMediaResource(file.media.resource))
                        |> mapToSignal { data -> Signal<Void, NoError> in
                            if data.isComplete {
                                return .single(Void())
                            } else {
                                return .complete()
                            }
                        }
                        |> take(1)
                        |> ignoreValues
                }
                guard isCurrent() else { return }
                switch next {
                    case let .telegramFile(file, _, _):
                        fetchedNextSignal = self.engine.resources.fetch(reference: file.resourceReference(file.media.resource), userLocation: .other, userContentType: .audio)
                        |> ignoreValues
                        |> `catch` { _ -> Signal<Never, NoError> in
                            return .complete()
                        }
                }
                guard isCurrent() else { return }
                subscription.set((fetchedCurrentSignal |> then(fetchedNextSignal)).startStrict())
            }
        }
    }
}

