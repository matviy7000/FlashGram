import Foundation
import UIKit
import SwiftSignalKit
import AVFoundation
import MobileCoreServices
import Display
import TelegramCore
import MediaPlayer
import TelegramAudio
import TelegramVoip
import UniversalMediaPlayer
import AudioFeatureExtraction
import TelegramPresentationData
import TelegramUIPreferences
import AccountContext
import TelegramUniversalVideoContent
import DeviceProximity
import MediaResources
import PhotoResources
import PeerMessagesMediaPlaylist

enum SharedMediaPlayerGroup: Int {
    case music = 0
    case voiceAndInstantVideo = 1
}

private let sharedAudioSession: ManagedAudioSession = {
    // Decided at launch, before ExperimentalUISettings and the app configuration load, so both inputs come from
    // UserDefaults: Debug Settings ▸ "Concurrent Audio Session [Restart App]" (on when never set) and the server's
    // killswitch as last remembered (`ConcurrentAudioSessionSwitch`).
    let audioSession: ManagedAudioSession
    let isConcurrent = ConcurrentAudioSessionSwitch.usesConcurrentSession(
        debugFlag: UserDefaults.standard.object(forKey: ExperimentalUISettings.concurrentAudioSessionDefaultsKey) as? Bool,
        rememberedKillswitch: ConcurrentAudioSessionSwitch.rememberedKillswitch()
    )
    if isConcurrent {
        audioSession = ConcurrentManagedAudioSession()
    } else {
        audioSession = ManagedAudioSessionImpl()
    }
    // Media can play during calls only with the concurrent session; the call then ducks it less.
    OngoingCallContext.AudioDevice.setReducesOtherAudioDucking(isConcurrent)
    let _ = (audioSession.headsetConnected() |> deliverOnMainQueue).startStandalone(next: { value in
        DeviceProximityManager.shared().setGloballyEnabled(!value)
    })
    return audioSession
}()

private struct GlobalControlOptions: OptionSet {
    var rawValue: Int32
    
    init(rawValue: Int32 = 0) {
        self.rawValue = rawValue
    }
    
    static let play = GlobalControlOptions(rawValue: 1 << 0)
    static let pause = GlobalControlOptions(rawValue: 1 << 1)
    static let previous = GlobalControlOptions(rawValue: 1 << 2)
    static let next = GlobalControlOptions(rawValue: 1 << 3)
    static let playPause = GlobalControlOptions(rawValue: 1 << 4)
    static let seek = GlobalControlOptions(rawValue: 1 << 5)
}

private struct VoiceMediaPlayerState {
    let state: (Account, SharedMediaPlayerItemPlaybackStateOrLoading)?
    let audioLevel: (AccountRecordId, SharedMediaPlaylistId, SharedMediaPlaylistItemId, Signal<Float, NoError>)?
}

public final class MediaManagerImpl: NSObject, MediaManager {
    public static var globalAudioSession: ManagedAudioSession {
        return sharedAudioSession
    }
    
    private let isCurrentPromise = ValuePromise<Bool>(false)
    var isCurrent: Bool = false {
        didSet {
            if self.isCurrent != oldValue {
                self.isCurrentPromise.set(self.isCurrent)
            }
        }
    }
    
    public weak var currentPictureInPictureNode: AnyObject?
    
    private let queue = Queue.mainQueue()
    
    private let accountManager: AccountManager<TelegramAccountManagerTypes>
    private let inForeground: Signal<Bool, NoError>
    private let presentationData: Signal<PresentationData, NoError>
    
    public let audioSession: ManagedAudioSession
    public let overlayMediaManager: OverlayMediaManager = OverlayMediaManager()
    let sharedVideoContextManager = SharedVideoContextManager()
    
    private var nextPlayerIndex: Int32 = 0
    
    private let voiceMediaPlayerStateDisposable = MetaDisposable()
    private var voicePlayerBinding = SharedMediaPlayerGuard()
    private var voiceMediaPlayer: SharedMediaPlayer? {
        didSet {
            if self.voiceMediaPlayer !== oldValue {
                self.voicePlayerBinding.invalidate()
                self.voiceMediaPlayerStateValue.invalidate()
                let binding = SharedMediaPlayerGuard()
                self.voicePlayerBinding = binding
                let subscription = MetaDisposable()
                self.voiceMediaPlayerStateDisposable.set(subscription)
                guard binding.isValid else { return }
                if let voiceMediaPlayer = self.voiceMediaPlayer {
                    let account = voiceMediaPlayer.engine.account
                    subscription.set((voiceMediaPlayer.playbackState
                    |> deliverOnMainQueue).startStrict(next: { [weak self, weak voiceMediaPlayer] state in
                        guard let strongSelf = self, let voiceMediaPlayer,
                              binding.isValid, strongSelf.voiceMediaPlayer === voiceMediaPlayer else { return }
                        // State and its audio-level source are one snapshot: an observer
                        // replacing playback cannot leave the old source paired with new state.
                        if let state, case let .item(item) = state {
                            let audioLevelValue: (AccountRecordId, SharedMediaPlaylistId, SharedMediaPlaylistItemId, Signal<Float, NoError>)? = (account.id, item.playlistId, item.item.id, voiceMediaPlayer.audioLevel)
                            strongSelf.voiceMediaPlayerStateValue.set(VoiceMediaPlayerState(state: (account, .state(item)), audioLevel: audioLevelValue))
                        } else {
                            let value: (Account, SharedMediaPlayerItemPlaybackStateOrLoading)? = state == nil ? nil : (account, .loading)
                            strongSelf.voiceMediaPlayerStateValue.set(VoiceMediaPlayerState(state: value, audioLevel: nil))
                        }
                    }))
                } else {
                    self.voiceMediaPlayerStateValue.set(VoiceMediaPlayerState(state: nil, audioLevel: nil))
                }
            }
        }
    }
    private let voiceMediaPlayerStateValue = SharedMediaPlayerValue<VoiceMediaPlayerState>(VoiceMediaPlayerState(state: nil, audioLevel: nil))
    var voiceMediaPlayerState: Signal<(Account, SharedMediaPlayerItemPlaybackStateOrLoading)?, NoError> {
        return self.voiceMediaPlayerStateValue.signal |> map { $0.state }
    }
    
    private let musicMediaPlayerStateDisposable = MetaDisposable()
    private var musicPlayerBinding = SharedMediaPlayerGuard()
    /// The music player's item and its analysis frames (`filteredMusicPlayerAudioFeatures`).
    private let musicMediaPlayerAudioFeatures = Promise<(AccountRecordId, SharedMediaPlaylistId, SharedMediaPlaylistItemId, Signal<[AudioFeatureFrame], NoError>)?>(nil)
    
    private var musicMediaPlayer: SharedMediaPlayer? {
        didSet {
            if self.musicMediaPlayer !== oldValue {
                self.musicPlayerBinding.invalidate()
                self.musicMediaPlayerStateValue.invalidate()
                let binding = SharedMediaPlayerGuard()
                self.musicPlayerBinding = binding
                let subscription = MetaDisposable()
                self.musicMediaPlayerStateDisposable.set(subscription)
                guard binding.isValid else { return }
                if let musicMediaPlayer = self.musicMediaPlayer {
                    let type = musicMediaPlayer.type
                    let account = musicMediaPlayer.engine.account
                    subscription.set((musicMediaPlayer.playbackState
                    |> deliverOnMainQueue).startStrict(next: { [weak self, weak musicMediaPlayer] state in
                        guard let self, let musicMediaPlayer,
                              binding.isValid, self.musicMediaPlayer === musicMediaPlayer else { return }
                        let value: (Account, SharedMediaPlayerItemPlaybackStateOrLoading, MediaManagerPlayerType)?
                        if let state, case let .item(item) = state {
                            value = (account, .state(item), type)
                        } else if state != nil {
                            value = (account, .loading, type)
                        } else {
                            value = nil
                        }
                        self.musicMediaPlayerStateValue.set(value)
                    }))
                    // The item's analysis frames, once per item (a status update re-subscribing would start the stream over).
                    let audioFeatures = musicMediaPlayer.audioFeatures
                    self.musicMediaPlayerAudioFeatures.set(musicMediaPlayer.playbackState
                    |> map { state -> (AccountRecordId, SharedMediaPlaylistId, SharedMediaPlaylistItemId, Signal<[AudioFeatureFrame], NoError>)? in
                        guard let state, case let .item(item) = state else {
                            return nil
                        }
                        return (account.id, item.playlistId, item.item.id, audioFeatures)
                    }
                    |> distinctUntilChanged(isEqual: { lhs, rhs in
                        switch (lhs, rhs) {
                        case (nil, nil):
                            return true
                        case let (lhs?, rhs?):
                            return lhs.0 == rhs.0 && lhs.1.isEqual(to: rhs.1) && lhs.2.isEqual(to: rhs.2)
                        default:
                            return false
                        }
                    }))
                } else {
                    let tracker = self.musicListenTracker
                    self.musicListenTracker = nil
                    self.musicMediaPlayerStateValue.set(nil)
                    self.musicMediaPlayerAudioFeatures.set(.single(nil))
                    tracker?.playerClosed()
                }
            }
        }
    }
    private let musicMediaPlayerStateValue = SharedMediaPlayerValue<(Account, SharedMediaPlayerItemPlaybackStateOrLoading, MediaManagerPlayerType)?>(nil)
    public var musicMediaPlayerState: Signal<(Account, SharedMediaPlayerItemPlaybackStateOrLoading, MediaManagerPlayerType)?, NoError> {
        return self.musicMediaPlayerStateValue.signal
    }
    
    private let globalMediaPlayerStateValue = SharedMediaPlayerValue<(Account, SharedMediaPlayerItemPlaybackStateOrLoading, MediaManagerPlayerType)?>()
    private let globalMediaPlayerStateDisposable = MetaDisposable()
    public var globalMediaPlayerState: Signal<(Account, SharedMediaPlayerItemPlaybackStateOrLoading, MediaManagerPlayerType)?, NoError> {
        return self.globalMediaPlayerStateValue.signal
    }
    public var activeGlobalMediaPlayerAccountId: Signal<(AccountRecordId, Bool)?, NoError> {
        return self.globalMediaPlayerState
        |> map { state -> (AccountRecordId, Bool)? in
            return state.flatMap { state -> (AccountRecordId, Bool) in
                var isPlaying = false
                if case let .state(value) = state.1 {
                    switch value.status.status {
                    case .playing:
                        isPlaying = true
                    case .buffering(_, true, _, _):
                        isPlaying = true
                    default:
                        break
                    }
                } else if state.2 == .music {
                    // GHOST: the next song is loading. In the background a pause gives up the audio session and the network.
                    isPlaying = true
                }
                return (state.0.id, isPlaying)
            }
        }
        |> distinctUntilChanged(isEqual: { lhs, rhs in
            if lhs?.0 != rhs?.0 {
                return false
            }
            if lhs?.1 != rhs?.1 {
                return false
            }
            return true
        })
    }
    
    private let setPlaylistByTypeDisposables = DisposableDict<MediaManagerPlayerType>()
    private var setPlaylistGenerations: [MediaManagerPlayerType: UUID] = [:]
    private var mediaPlaybackStateDisposable = MetaDisposable()
    
    private let sharedPlayerByGroup: [SharedMediaPlayerGroup: SharedMediaPlayer] = [:]
    private var currentOverlayVideoNode: OverlayMediaItemNode?
    
    private let globalControlsStatus = Promise<MediaPlayerStatus?>(nil)
    
    private let globalControlsDisposable = MetaDisposable()
    private let globalControlsArtworkDisposable = MetaDisposable()
    private let globalControlsArtwork = Promise<(Account, SharedMediaPlaybackAlbumArt)?>(nil)
    private let globalControlsStatusDisposable = MetaDisposable()
    private let globalAudioSessionForegroundDisposable = MetaDisposable()
    // GHOST: music between two songs and on pause
    private let idleMusicDisposable = MetaDisposable()
    private var musicBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var needsMusicBackgroundTime = false
    // GHOST: the button of the headphones while music is paused, see `PausedMusicRole`.
    /// Set by the wakeup manager: an inaudible sound keeps the app connected in the background.
    static var deliversInBackground = false
    /// The inaudible sound has to be silent as well, or iOS would not see a pause.
    static let pausedMusicSleeps = ValuePromise<Bool>(false, ignoreRepeated: true)
    private static let pausedMusicIsLongAgo = ValuePromise<Bool>(false, ignoreRepeated: true)
    private static var pausedMusicFallsAsleep: Date?
    private let externalOutput = ValuePromise<String?>(nil, ignoreRepeated: true)
    private let toggleOutputs = ValuePromise<Set<String>>([], ignoreRepeated: true)
    private var toggleOutputsValue = Set<String>()
    /// While paused, a Pause has arrived: the button on the lock screen, or an earbud that was taken out.
    private let hasPausedAgain = ValuePromise<Bool>(false, ignoreRepeated: true)
    private var musicIsPaused = false
    private var routeObserver: NSObjectProtocol?
    private var pausedMusicTask: UIBackgroundTaskIdentifier = .invalid

    private var musicListenTracker: MusicListenTracker?
    private let musicListenTrackingDisposable = MetaDisposable()

    public let universalVideoManager: UniversalVideoManager = UniversalVideoManagerImpl()
    
    public let galleryHiddenMediaManager: GalleryHiddenMediaManager = GalleryHiddenMediaManagerImpl()
    
    init(accountManager: AccountManager<TelegramAccountManagerTypes>, inForeground: Signal<Bool, NoError>, presentationData: Signal<PresentationData, NoError>) {
        self.accountManager = accountManager
        self.inForeground = inForeground
        self.presentationData = presentationData
        
        self.audioSession = sharedAudioSession
        
        super.init()
       
        let combinedPlayersSignal: Signal<(Account, SharedMediaPlayerItemPlaybackStateOrLoading, MediaManagerPlayerType)?, NoError> = combineLatest(queue: Queue.mainQueue(), self.voiceMediaPlayerState, self.musicMediaPlayerState)
        |> map { voice, music -> (Account, SharedMediaPlayerItemPlaybackStateOrLoading, MediaManagerPlayerType)? in
            if let voice = voice {
                return (voice.0, voice.1, .voice)
            } else if let music = music {
                return (music.0, music.1, music.2)
            } else {
                return nil
            }
        }
        self.globalMediaPlayerStateDisposable.set((combinedPlayersSignal
        |> distinctUntilChanged(isEqual: { lhs, rhs in
            return lhs?.0 === rhs?.0 && lhs?.1 == rhs?.1 && lhs?.2 == rhs?.2
        })).startStrict(next: { [weak self] value in
            guard let self else { return }
            self.globalMediaPlayerStateValue.set(value)
        }))
        
        var baseNowPlayingInfo: [String: Any]?
        
        var previousState: SharedMediaPlayerItemPlaybackState?
        var previousDisplayData: SharedMediaPlaybackDisplayData?
        var requestedArtwork: (Account, SharedMediaPlaybackAlbumArt)?
        let globalControlsArtwork = self.globalControlsArtwork
        let globalControlsStatus = self.globalControlsStatus

        func makeNowPlayingArtwork(_ image: UIImage) -> MPMediaItemArtwork {
            if #available(iOSApplicationExtension 10.0, iOS 10.0, *) {
                return MPMediaItemArtwork(boundsSize: image.size, requestHandler: { size in
                    guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return image }
                    let target = CGSize(width: min(image.size.width, size.width), height: min(image.size.height, size.height))
                    guard target != image.size else { return image }
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1.0
                    return UIGraphicsImageRenderer(size: target, format: format).image { _ in
                        image.draw(in: CGRect(origin: .zero, size: target))
                    }
                })
            } else {
                return MPMediaItemArtwork(image: image)
            }
        }
        
        var currentGlobalControlsOptions = GlobalControlOptions()
        
        self.globalControlsDisposable.set((combineLatest(self.globalMediaPlayerState, self.presentationData)
        |> deliverOnMainQueue).startStrict(next: { stateAndType, presentationData in
            // GHOST: between two songs the lock screen, the headphones and the car keep the player and its buttons. Taking them
            // away for that moment made the song vanish there, and iOS then handed the buttons to another app.
            if let (_, stateOrLoading, type) = stateAndType, type == .music, case .loading = stateOrLoading, baseNowPlayingInfo != nil {
                return
            }
            var updatedGlobalControlOptions = GlobalControlOptions()
            if let (_, stateOrLoading, type) = stateAndType, case .state = stateOrLoading {
                if type == .music {
                    updatedGlobalControlOptions.insert(.previous)
                    updatedGlobalControlOptions.insert(.next)
                    updatedGlobalControlOptions.insert(.seek)
                    // Bluetooth controls can send either explicit command after a long
                    // pause. Keep both registered for the lifetime of the music item.
                    updatedGlobalControlOptions.formUnion([.play, .pause])
                }
            }
            
            if let (account, stateOrLoading, type) = stateAndType, type == .music, case let .state(state) = stateOrLoading, let displayData = state.item.displayData {
                if previousDisplayData != displayData {
                    previousDisplayData = displayData
                    
                    var nowPlayingInfo: [String: Any] = [:]
                    
                    var artwork: SharedMediaPlaybackAlbumArt?
                    
                    switch displayData {
                        case let .music(title, performer, artworkValue, _, _):
                            artwork = artworkValue
                            
                            let titleText: String = title ?? presentationData.strings.MediaPlayer_UnknownTrack
                            let subtitleText: String = performer ?? presentationData.strings.MediaPlayer_UnknownArtist
                            
                            nowPlayingInfo[MPMediaItemPropertyTitle] = titleText
                            nowPlayingInfo[MPMediaItemPropertyArtist] = subtitleText
                        case let .voice(author, _):
                            let titleText: String = author?.debugDisplayTitle ?? ""
                            
                            nowPlayingInfo[MPMediaItemPropertyTitle] = titleText
                        case let .instantVideo(author, _, _):
                            let titleText: String = author?.debugDisplayTitle ?? ""
                            
                            nowPlayingInfo[MPMediaItemPropertyTitle] = titleText
                    }
                    
                    let nextArtwork = artwork.map { (account, $0) }
                    let artworkChanged = requestedArtwork?.0 !== nextArtwork?.0 || requestedArtwork?.1 != nextArtwork?.1
                    var needsArtworkFetch = artworkChanged
                    if !artworkChanged, let image = baseNowPlayingInfo?[MPMediaItemPropertyArtwork] {
                        nowPlayingInfo[MPMediaItemPropertyArtwork] = image
                    } else if let data = artwork?.resolvedImageData,
                              let image = decodeUntrustedImage(data, fittingPixelSize: CGSize(width: 640, height: 640)) {
                        // Keep image, title and playback position in the same system update.
                        nowPlayingInfo[MPMediaItemPropertyArtwork] = makeNowPlayingArtwork(UIImage(cgImage: image))
                        needsArtworkFetch = false
                    }
                    nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = state.status.duration as NSNumber
                    nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = state.status.timestamp as NSNumber
                    if case .playing = state.status.status {
                        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = 1.0 as NSNumber
                    } else {
                        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = 0.0 as NSNumber
                    }
                    baseNowPlayingInfo = nowPlayingInfo
                    requestedArtwork = nextArtwork
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
                    if artworkChanged {
                        globalControlsArtwork.set(.single(needsArtworkFetch ? nextArtwork : nil))
                    }
                    previousState = nil
                }
                
                if previousState != state {
                    previousState = state
                    globalControlsStatus.set(.single(state.status))
                }
            } else {
                previousState = nil
                previousDisplayData = nil
                requestedArtwork = nil
                globalControlsStatus.set(.single(nil))
                globalControlsArtwork.set(.single(nil))
                
                if baseNowPlayingInfo != nil {
                    baseNowPlayingInfo = nil
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
                }
            }
            
            if currentGlobalControlsOptions != updatedGlobalControlOptions {
                let commandCenter = MPRemoteCommandCenter.shared()
                
                var optionsAndCommands: [(GlobalControlOptions, MPRemoteCommand, Selector)] = [
                    (.play, commandCenter.playCommand, #selector(self.playCommandEvent(_:))),
                    (.pause, commandCenter.pauseCommand, #selector(self.pauseCommandEvent(_:))),
                    (.previous, commandCenter.previousTrackCommand, #selector(self.previousTrackCommandEvent(_:))),
                    (.next, commandCenter.nextTrackCommand, #selector(self.nextTrackCommandEvent(_:))),
                    ([.play, .pause], commandCenter.togglePlayPauseCommand, #selector(self.togglePlayPauseCommandEvent(_:)))
                ]
                if #available(iOSApplicationExtension 9.1, iOS 9.1, *) {
                    optionsAndCommands.append((.seek, commandCenter.changePlaybackPositionCommand, #selector(self.changePlaybackPositionCommandEvent(_:))))
                }
                
                for (option, command, selector) in optionsAndCommands {
                    let previousValue = !currentGlobalControlsOptions.intersection(option).isEmpty
                    let updatedValue = !updatedGlobalControlOptions.intersection(option).isEmpty
                    if previousValue != updatedValue {
                        if updatedValue {
                            command.isEnabled = true
                            command.addTarget(self, action: selector)
                        } else {
                            command.isEnabled = false
                            command.removeTarget(self, action: selector)
                        }
                    }
                }
                
                currentGlobalControlsOptions = updatedGlobalControlOptions
            }
        }))
        
        self.globalControlsArtworkDisposable.set((self.globalControlsArtwork.get()
        |> distinctUntilChanged(isEqual: { $0?.0 === $1?.0 && $0?.1 == $1?.1 })
        |> mapToSignal { value -> Signal<((Account, SharedMediaPlaybackAlbumArt)?, UIImage?), NoError> in
            if let (account, artwork) = value {
                return playerAlbumArt(engine: TelegramEngine(account: account), fileReference: artwork.fullSizeResource.file, albumArt: artwork, thumbnail: false, drawPlaceholderWhenEmpty: false)
                |> map { generator in
                    let arguments = TransformImageArguments(corners: ImageCorners(), imageSize: CGSize(width: 640, height: 640), boundingSize: CGSize(width: 640, height: 640), intrinsicInsets: .zero)
                    return (value, generator(arguments)?.generateImage())
                }
            } else {
                return .single((nil, nil))
            }
        } |> deliverOnMainQueue).startStrict(next: { request, image in
            guard requestedArtwork?.0 === request?.0, requestedArtwork?.1 == request?.1, let image else { return }
            if var nowPlayingInfo = baseNowPlayingInfo {
                nowPlayingInfo[MPMediaItemPropertyArtwork] = makeNowPlayingArtwork(image)
                MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
                baseNowPlayingInfo = nowPlayingInfo
            }
        }))
        
        self.globalControlsStatusDisposable.set((self.globalControlsStatus.get()
        |> deliverOnMainQueue).startStrict(next: { next in
            if let next = next {
                if var nowPlayingInfo = baseNowPlayingInfo {
                    nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = next.duration as NSNumber
                    switch next.status {
                        case .playing:
                            nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = 1.0 as NSNumber
                        case .buffering, .paused:
                            nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = 0.0 as NSNumber
                    }
                    nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = next.timestamp as NSNumber
                    
                    baseNowPlayingInfo = nowPlayingInfo
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
                }
            }
        }))
        
       
        let shouldKeepAudioSession: Signal<Bool, NoError> = combineLatest(queue: Queue.mainQueue(), self.globalMediaPlayerState, inForeground)
        |> map { stateAndType, inForeground -> Bool in
            var isPlaying = false
            if let (_, stateOrLoading, _) = stateAndType, case let .state(state) = stateOrLoading {
                switch state.status.status {
                    case .playing:
                        isPlaying = true
                    case let .buffering(_, whilePlaying, _, _):
                        isPlaying = whilePlaying
                    default:
                        break
                }
            } else if let (_, _, type) = stateAndType, type == .music {
                // GHOST: the next song is loading.
                isPlaying = true
            }
            if !inForeground {
                if !isPlaying {
                    return true
                }
            }
            return false
        }
        |> distinctUntilChanged
        |> mapToSignal { value -> Signal<Bool, NoError> in
            if value {
                return .single(true) |> delay(0.8, queue: Queue.mainQueue())
            } else {
                return .single(false)
            }
        }
        
        let throttledSignal = self.globalMediaPlayerState
        |> mapToThrottled { next -> Signal<(Account, SharedMediaPlayerItemPlaybackStateOrLoading, MediaManagerPlayerType)?, NoError> in
            return .single(next) |> then(.complete() |> delay(2.0, queue: Queue.concurrentDefaultQueue()))
        }
        
        self.mediaPlaybackStateDisposable.set(throttledSignal.startStrict(next: { accountStateAndType in
            let minimumStoreDuration: Double?
            if let (account, stateOrLoading, type) = accountStateAndType {
                switch type {
                    case .music:
                        minimumStoreDuration = 10.0 * 60.0
                    case .voice:
                        minimumStoreDuration = 5.0 * 60.0
                    case .file:
                        minimumStoreDuration = nil
                }
            
                if let minimumStoreDuration = minimumStoreDuration, case let .state(state) = stateOrLoading, state.status.duration >= minimumStoreDuration, case .playing = state.status.status {
                    if let item = state.item as? MessageMediaPlaylistItem {
                        var storedState: MediaPlaybackStoredState?
                        if state.status.timestamp > 5.0 && state.status.timestamp < state.status.duration - 5.0 {
                            storedState = MediaPlaybackStoredState(timestamp: state.status.timestamp, playbackRate: state.status.baseRate > 1.0 ? .x2 : .x1)
                        }
                        let _ = updateMediaPlaybackStoredStateInteractively(engine: TelegramEngine(account: account), messageId: item.message.id, state: storedState).startStandalone()
                    }
                }
            }
        }))

        self.musicListenTrackingDisposable.set((self.musicMediaPlayerState
        |> deliverOnMainQueue).startStrict(next: { [weak self] stateAndType in
            self?.musicListenTracker?.update(with: stateAndType)
        }))

        // GHOST: what the audio session and iOS have to keep for music while nothing sounds.
        self.toggleOutputsValue = Set(UserDefaults.standard.stringArray(forKey: MediaManagerImpl.toggleOutputsKey) ?? [])
        self.toggleOutputs.set(self.toggleOutputsValue)
        self.externalOutput.set(MediaManagerImpl.currentExternalOutput())
        self.routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main, using: { [weak self] _ in
            self?.externalOutput.set(MediaManagerImpl.currentExternalOutput())
        })
        let sendsToggle = combineLatest(queue: Queue.mainQueue(), self.externalOutput.get(), self.toggleOutputs.get(), self.hasPausedAgain.get())
        |> map { output, toggleOutputs, hasPausedAgain -> (Bool, Bool) in
            return (output != nil, output.map(toggleOutputs.contains) == true && !hasPausedAgain)
        }
        self.idleMusicDisposable.set((combineLatest(queue: Queue.mainQueue(), self.musicMediaPlayerState, inForeground, sendsToggle, MediaManagerImpl.pausedMusicIsLongAgo.get())
        |> map { stateAndType, inForeground, output, isLongAgo -> (ManagedAudioSessionIdlePlayback, Bool, PausedMusicRole?) in
            guard let (_, stateOrLoading, type) = stateAndType, type == .music else {
                return (.none, false, nil)
            }
            guard case let .state(state) = stateOrLoading else {
                return (.continuing, !inForeground, nil)
            }
            switch state.status.status {
            case .playing:
                return (.continuing, false, nil)
            case let .buffering(_, whilePlaying, _, _) where whilePlaying:
                return (.continuing, !inForeground, nil)
            case .buffering, .paused:
                let role = pausedMusicRole(inForeground: inForeground, deliversInBackground: MediaManagerImpl.deliversInBackground,
                                           hasExternalOutput: output.0, sendsToggle: output.1, isLongAgo: isLongAgo)
                return (role == .released ? .none : .paused, false, role)
            }
        }
        |> distinctUntilChanged(isEqual: { $0 == $1 })).startStrict(next: { [weak self] idlePlayback, needsBackgroundTime, role in
            guard let self else {
                return
            }
            self.audioSession.setIdlePlayback(idlePlayback)
            self.setNeedsBackgroundTimeForMusic(needsBackgroundTime)
            self.setPausedMusicRole(role)
        }))

        self.globalAudioSessionForegroundDisposable.set((shouldKeepAudioSession |> deliverOnMainQueue).startStrict(next: { [weak self] value in
            guard let strongSelf = self else {
                return
            }
            if strongSelf.isCurrent && value {
                strongSelf.audioSession.dropAll()
            }
        }))
    }
    
    deinit {
        self.voicePlayerBinding.invalidate()
        self.voiceMediaPlayerStateValue.invalidate()
        self.musicPlayerBinding.invalidate()
        self.musicMediaPlayerStateValue.invalidate()
        self.globalMediaPlayerStateValue.invalidate()
        self.musicMediaPlayerStateDisposable.dispose()
        self.globalMediaPlayerStateDisposable.dispose()
        self.globalControlsDisposable.dispose()
        self.globalControlsArtworkDisposable.dispose()
        self.globalControlsStatusDisposable.dispose()
        self.setPlaylistByTypeDisposables.dispose()
        self.mediaPlaybackStateDisposable.dispose()
        self.musicListenTrackingDisposable.dispose()
        self.globalAudioSessionForegroundDisposable.dispose()
        self.voiceMediaPlayerStateDisposable.dispose()
        self.idleMusicDisposable.dispose()
        if let routeObserver = self.routeObserver {
            NotificationCenter.default.removeObserver(routeObserver)
        }
    }

    // GHOST: headphones, a speaker or a car: whatever can have a button.
    private static func currentExternalOutput() -> String? {
        return AVAudioSession.sharedInstance().currentRoute.outputs.first(where: { $0.portType != .builtInSpeaker && $0.portType != .builtInReceiver })?.uid
    }

    private static let toggleOutputsKey = "flashgram.music.toggleOutputs"

    /// GHOST: a button that says "toggle" once says it always, whatever iOS takes the music for.
    private func noteToggleCommand() {
        guard let output = MediaManagerImpl.currentExternalOutput(), !self.toggleOutputsValue.contains(output) else {
            return
        }
        self.toggleOutputsValue.insert(output)
        UserDefaults.standard.set(Array(self.toggleOutputsValue.prefix(30)), forKey: MediaManagerImpl.toggleOutputsKey)
        self.toggleOutputs.set(self.toggleOutputsValue)
    }

    private func setPausedMusicRole(_ role: PausedMusicRole?) {
        self.musicIsPaused = role != nil
        if role == nil {
            self.hasPausedAgain.set(false)
            MediaManagerImpl.pausedMusicIsLongAgo.set(false)
        }
        let sleeps = role == .keptAsleep
        MediaManagerImpl.pausedMusicSleeps.set(sleeps)
        if !sleeps {
            MediaManagerImpl.pausedMusicFallsAsleep = nil
            self.endPausedMusicTask()
        } else if self.pausedMusicTask == .invalid {
            MediaManagerImpl.pausedMusicFallsAsleep = Date()
            // Headphones are often put away right after the pause. The app has to notice that before it is suspended: messages
            // go on arriving then.
            let task = UIApplication.shared.beginBackgroundTask(withName: "music-paused", expirationHandler: { [weak self] in
                self?.endPausedMusicTask()
            })
            self.pausedMusicTask = task
            Queue.mainQueue().after(25.0, { [weak self] in
                guard let self, self.pausedMusicTask == task else {
                    return
                }
                self.endPausedMusicTask()
            })
        }
    }

    private func endPausedMusicTask() {
        let task = self.pausedMusicTask
        self.pausedMusicTask = .invalid
        if task != .invalid {
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    /// GHOST: iOS woke the app for something else. Music that was paused long ago no longer keeps the messages waiting.
    static func pausedMusicMayGiveWay() {
        assert(Queue.mainQueue().isCurrent())
        if let date = self.pausedMusicFallsAsleep, Date().timeIntervalSince(date) > 30.0 * 60.0 {
            self.pausedMusicIsLongAgo.set(true)
        }
    }

    /// GHOST: iOS lets a woken app run for a command only until its handler returns, and the sound starts a moment later.
    private func stayAwakeForCommand() {
        var task: UIBackgroundTaskIdentifier = .invalid
        let end: () -> Void = {
            let ended = task
            task = .invalid
            if ended != .invalid {
                UIApplication.shared.endBackgroundTask(ended)
            }
        }
        task = UIApplication.shared.beginBackgroundTask(withName: "music-command", expirationHandler: end)
        Queue.mainQueue().after(20.0, end)
    }

    // GHOST: iOS suspends an app in the background within seconds once its sound stops, and the next song would never come.
    private func setNeedsBackgroundTimeForMusic(_ value: Bool) {
        assert(Queue.mainQueue().isCurrent())
        if value {
            guard self.musicBackgroundTask == .invalid else {
                return
            }
            self.musicBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "music-next-song", expirationHandler: { [weak self] in
                self?.endMusicBackgroundTask()
            })
        } else if self.musicBackgroundTask != .invalid {
            // The output starts a moment after the player says that it plays.
            let task = self.musicBackgroundTask
            Queue.mainQueue().after(2.0, { [weak self] in
                guard let self, self.musicBackgroundTask == task, !self.needsMusicBackgroundTime else {
                    return
                }
                self.endMusicBackgroundTask()
            })
        }
        self.needsMusicBackgroundTime = value
    }

    private func endMusicBackgroundTask() {
        let task = self.musicBackgroundTask
        self.musicBackgroundTask = .invalid
        if task != .invalid {
            UIApplication.shared.endBackgroundTask(task)
        }
    }
    
    public func audioRecorder(
        resumeData: AudioRecorderResumeData?,
        beginWithTone: Bool,
        pauseMusicOnRecording: Bool,
        applicationBindings: TelegramApplicationBindings,
        beganWithTone: @escaping (Bool) -> Void
    ) -> Signal<ManagedAudioRecorder?, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            
            self.queue.async { [applicationBindings] in
                let audioRecorder = ManagedAudioRecorderImpl(mediaManager: self, resumeData: resumeData, pushIdleTimerExtension: { [weak applicationBindings] in
                    return applicationBindings?.pushIdleTimerExtension() ?? EmptyDisposable
                }, beginWithTone: beginWithTone, pauseMusicOnRecording: pauseMusicOnRecording, beganWithTone: beganWithTone)
                subscriber.putNext(audioRecorder)
                
                disposable.set(ActionDisposable {
                })
            }
            return disposable
        }
    }
    
    public func setPlaylist(_ playlist: (AccountContext, SharedMediaPlaylist)?, type: MediaManagerPlayerType, control: SharedMediaPlayerControlAction) {
        assert(Queue.mainQueue().isCurrent())
        guard playlist?.1.isValidForPlayback != false else { return }
        // Claim the slot before constructing effects as well as before subscribing.
        // .file and .music share a slot; each request owns its disposable placeholder.
        let requestType: MediaManagerPlayerType
        switch type { case .voice: requestType = .voice; case .music, .file: requestType = .music }
        let token = UUID()
        self.setPlaylistGenerations[requestType] = token
        let request = MetaDisposable()
        self.setPlaylistByTypeDisposables.set(request, forKey: requestType)
        guard self.setPlaylistGenerations[requestType] == token, playlist?.1.isValidForPlayback != false else { return }
        let inputData: Signal<(AccountContext, SharedMediaPlaylist, MusicPlaybackSettings, MediaPlaybackStoredState?)?, NoError>
        if let (context, playlist) = playlist {
            inputData = self.accountManager.sharedData(keys: [ApplicationSpecificSharedDataKeys.musicPlaybackSettings])
            |> take(1)
            |> mapToSignal { sharedData -> Signal<(AccountContext, SharedMediaPlaylist, MusicPlaybackSettings, MediaPlaybackStoredState?)?, NoError> in
                let settings = sharedData.entries[ApplicationSpecificSharedDataKeys.musicPlaybackSettings]?.get(MusicPlaybackSettings.self) ?? MusicPlaybackSettings.defaultSettings
                
                if let location = playlist.location as? PeerMessagesPlaylistLocation, let messageId = location.messageId {
                    return mediaPlaybackStoredState(engine: context.engine, messageId: messageId)
                    |> map { storedState in
                        return (context, playlist, settings, storedState)
                    }
                } else {
                    return .single((context, playlist, settings, nil))
                }
            }
        } else {
            inputData = .single(nil)
        }
        
        guard self.setPlaylistGenerations[requestType] == token, playlist?.1.isValidForPlayback != false else { return }
        request.set((inputData
        |> deliverOnMainQueue).startStrict(next: { [weak self] inputData in
            // Cancellation may precede the shared-settings / stored-state delivery. Do
            // not pause or replace anyone else's player for that obsolete request.
            guard inputData?.1.isValidForPlayback != false else { return }
            if let strongSelf = self, strongSelf.setPlaylistGenerations[requestType] == token {
                let nextPlayerIndex = strongSelf.nextPlayerIndex
                strongSelf.nextPlayerIndex += 1
                switch type {
                    case .voice:
                        if let (context, playlist, settings, storedState) = inputData {
                            if let player = strongSelf.voiceMediaPlayer, areSharedMediaPlaylistsEqual(playlist, player.playlist), case .seek = control {
                                let controlGeneration = player.controlGeneration
                                strongSelf.musicMediaPlayer?.control(.playback(.pause))
                                guard strongSelf.setPlaylistGenerations[requestType] == token, playlist.isValidForPlayback,
                                      strongSelf.voiceMediaPlayer === player, player.controlGeneration == controlGeneration else { return }
                                player.control(control)
                            } else {
                                var continueInstantVideoLoopAfterFinish: Bool = true
                                var controlPlaybackWithProximity: Bool = true
                                if let playlist = playlist as? PeerMessagesMediaPlaylist {
                                    continueInstantVideoLoopAfterFinish = playlist.context.sharedContext.energyUsageSettings.autoplayVideo
                                    controlPlaybackWithProximity = playlist.context.sharedContext.currentMediaInputSettings.with({ $0.enableRaiseToSpeak })
                                }
                                
                                let voiceMediaPlayer = SharedMediaPlayer(context: context, mediaManager: strongSelf, inForeground: strongSelf.inForeground, engine: context.engine, audioSession: strongSelf.audioSession, overlayMediaManager: strongSelf.overlayMediaManager, playlist: playlist, initialOrder: .reversed, initialLooping: .none, initialPlaybackRate: settings.voicePlaybackRate, playerIndex: nextPlayerIndex, controlPlaybackWithProximity: controlPlaybackWithProximity, type: type, continueInstantVideoLoopAfterFinish: continueInstantVideoLoopAfterFinish, isCurrent: { strongSelf.setPlaylistGenerations[requestType] == token })
                                guard strongSelf.setPlaylistGenerations[requestType] == token, playlist.isValidForPlayback else { voiceMediaPlayer.stop(); return }
                                voiceMediaPlayer.playedToEnd = { [weak voiceMediaPlayer] in
                                    if let strongSelf = self, let voiceMediaPlayer = voiceMediaPlayer, voiceMediaPlayer === strongSelf.voiceMediaPlayer {
                                        voiceMediaPlayer.stop()
                                        guard voiceMediaPlayer === strongSelf.voiceMediaPlayer else { return }
                                        strongSelf.voiceMediaPlayer = nil
                                    }
                                }
                                voiceMediaPlayer.cancelled = { [weak voiceMediaPlayer] in
                                    if let strongSelf = self, let voiceMediaPlayer = voiceMediaPlayer, voiceMediaPlayer === strongSelf.voiceMediaPlayer {
                                        voiceMediaPlayer.stop()
                                        guard voiceMediaPlayer === strongSelf.voiceMediaPlayer else { return }
                                        strongSelf.voiceMediaPlayer = nil
                                    }
                                }
                                strongSelf.musicMediaPlayer?.control(.playback(.pause))
                                guard strongSelf.setPlaylistGenerations[requestType] == token, playlist.isValidForPlayback else { voiceMediaPlayer.stop(); return }
                                strongSelf.voiceMediaPlayer?.stop()
                                guard strongSelf.setPlaylistGenerations[requestType] == token, playlist.isValidForPlayback else { voiceMediaPlayer.stop(); return }
                                let controlGeneration = voiceMediaPlayer.controlGeneration
                                strongSelf.voiceMediaPlayer = voiceMediaPlayer
                                guard strongSelf.setPlaylistGenerations[requestType] == token, strongSelf.voiceMediaPlayer === voiceMediaPlayer,
                                      playlist.isValidForPlayback, voiceMediaPlayer.controlGeneration == controlGeneration else { return }
                                
                                var control = control
                                if case .seek = control {
                                } else if let timestamp = storedState?.timestamp {
                                    control = .seek(timestamp)
                                }
                                guard voiceMediaPlayer.control(control) else { return }
                                guard strongSelf.setPlaylistGenerations[requestType] == token, strongSelf.voiceMediaPlayer === voiceMediaPlayer else { return }
                                voiceMediaPlayer.control(.playback(.play))
                            }
                        } else {
                            strongSelf.musicMediaPlayer?.control(.playback(.pause))
                            guard strongSelf.setPlaylistGenerations[requestType] == token else { return }
                            strongSelf.voiceMediaPlayer?.stop()
                            guard strongSelf.setPlaylistGenerations[requestType] == token else { return }
                            strongSelf.voiceMediaPlayer = nil
                        }
                    case .music, .file:
                        if let (context, playlist, settings, storedState) = inputData {
                            if let player = strongSelf.musicMediaPlayer, areSharedMediaPlaylistsEqual(playlist, player.playlist), case .seek = control {
                                let controlGeneration = player.controlGeneration
                                strongSelf.voiceMediaPlayer?.control(.playback(.pause))
                                guard strongSelf.setPlaylistGenerations[requestType] == token, playlist.isValidForPlayback,
                                      strongSelf.musicMediaPlayer === player, player.controlGeneration == controlGeneration else { return }
                                player.control(control)
                            } else {
                                // Construct BEFORE stopping other audio: setOrder/setLooping
                                // publish synchronously and can invalidate this candidate.
                                let musicMediaPlayer = SharedMediaPlayer(context: context, mediaManager: strongSelf, inForeground: strongSelf.inForeground, engine: context.engine, audioSession: strongSelf.audioSession, overlayMediaManager: strongSelf.overlayMediaManager, playlist: playlist, initialOrder: settings.order, initialLooping: settings.looping, initialPlaybackRate: storedState?.playbackRate ?? .x1, playerIndex: nextPlayerIndex, controlPlaybackWithProximity: false, type: type, continueInstantVideoLoopAfterFinish: true, isCurrent: { strongSelf.setPlaylistGenerations[requestType] == token })
                                guard strongSelf.setPlaylistGenerations[requestType] == token, playlist.isValidForPlayback else { musicMediaPlayer.stop(); return }
                                musicMediaPlayer.cancelled = { [weak musicMediaPlayer] in
                                    if let strongSelf = self, let musicMediaPlayer = musicMediaPlayer, musicMediaPlayer === strongSelf.musicMediaPlayer {
                                        musicMediaPlayer.stop()
                                        guard musicMediaPlayer === strongSelf.musicMediaPlayer else { return }
                                        strongSelf.musicMediaPlayer = nil
                                    }
                                }
                                strongSelf.voiceMediaPlayer?.control(.playback(.pause))
                                guard strongSelf.setPlaylistGenerations[requestType] == token, playlist.isValidForPlayback else { musicMediaPlayer.stop(); return }
                                strongSelf.musicMediaPlayer?.stop()
                                guard strongSelf.setPlaylistGenerations[requestType] == token, playlist.isValidForPlayback else { musicMediaPlayer.stop(); return }
                                strongSelf.musicListenTracker = MusicListenTracker(engine: context.engine)
                                let controlGeneration = musicMediaPlayer.controlGeneration
                                strongSelf.musicMediaPlayer = musicMediaPlayer
                                guard strongSelf.setPlaylistGenerations[requestType] == token, strongSelf.musicMediaPlayer === musicMediaPlayer,
                                      playlist.isValidForPlayback, musicMediaPlayer.controlGeneration == controlGeneration else { return }
                                
                                var control = control
                                if case .seek = control {
                                } else if let timestamp = storedState?.timestamp {
                                    control = .seek(timestamp)
                                }
                                guard musicMediaPlayer.control(control) else { return }
                                guard strongSelf.setPlaylistGenerations[requestType] == token, strongSelf.musicMediaPlayer === musicMediaPlayer else { return }
                                musicMediaPlayer.control(.playback(.play))
                            }
                        } else {
                            strongSelf.voiceMediaPlayer?.control(.playback(.pause))
                            guard strongSelf.setPlaylistGenerations[requestType] == token else { return }
                            strongSelf.musicMediaPlayer?.stop()
                            guard strongSelf.setPlaylistGenerations[requestType] == token else { return }
                            strongSelf.musicMediaPlayer = nil
                        }
                }
            }
        }))
    }
    
    public func playlistControl(_ control: SharedMediaPlayerControlAction, type: MediaManagerPlayerType?) {
        assert(Queue.mainQueue().isCurrent())
        let selectedType: MediaManagerPlayerType
        if let type = type {
            selectedType = type
        } else if self.voiceMediaPlayer != nil {
            selectedType = .voice
        } else {
            selectedType = .music
        }
        switch selectedType {
            case .voice:
                self.voiceMediaPlayer?.control(control)
            case .music, .file:
                let musicMediaPlayer = self.musicMediaPlayer
                let controlGeneration = musicMediaPlayer?.controlGeneration
                if self.voiceMediaPlayer != nil {
                    switch control {
                        case .playback(.play), .playback(.togglePlayPause):
                            self.setPlaylist(nil, type: .voice, control: .playback(.pause))
                        default:
                            break
                    }
                }
                guard self.musicMediaPlayer === musicMediaPlayer, musicMediaPlayer?.controlGeneration == controlGeneration else { return }
                musicMediaPlayer?.control(control)
        }
    }
    
    @discardableResult
    public func playlistControl(_ control: SharedMediaPlayerControlAction, accountId: AccountRecordId, playlist: SharedMediaPlaylist, type: MediaManagerPlayerType) -> Bool {
        assert(Queue.mainQueue().isCurrent())
        return performSharedMediaPlayerControl(currentPlayer: { () -> SharedMediaPlayer? in
            switch type {
            case .voice: return self.voiceMediaPlayer
            case .music, .file: return self.musicMediaPlayer
            }
        }, isAuthorized: { player in
            return player.engine.account.id == accountId && player.playlist === playlist && playlist.isValidForPlayback
        }, generation: { $0.controlGeneration }, prepare: {
            switch type {
            case .voice: break
            case .music, .file:
                if self.voiceMediaPlayer != nil {
                    switch control {
                    case .playback(.play), .playback(.togglePlayPause):
                        self.setPlaylist(nil, type: .voice, control: .playback(.pause))
                    default: break
                    }
                }
            }
        }, control: { $0.control(control) })
    }

    public func filteredPlaylistState(accountId: AccountRecordId, playlistId: SharedMediaPlaylistId, itemId: SharedMediaPlaylistItemId, type: MediaManagerPlayerType) -> Signal<SharedMediaPlayerItemPlaybackState?, NoError> {
        let signal: Signal<(Account, SharedMediaPlayerItemPlaybackStateOrLoading)?, NoError>
        switch type {
            case .voice:
                signal = self.voiceMediaPlayerState
            case .music, .file:
                signal = self.musicMediaPlayerState
                |> map { value in
                    return value.flatMap { ($0.0, $0.1) }
                }
        }
        return signal
        |> map { stateOrLoading -> SharedMediaPlayerItemPlaybackState? in
            if let (account, stateOrLoading) = stateOrLoading, account.id == accountId, case let .state(state) = stateOrLoading {
                if state.playlistId.isEqual(to: playlistId) && state.item.id.isEqual(to: itemId) {
                    return state
                }
            }
            return nil
        } |> distinctUntilChanged(isEqual: { lhs, rhs in
            return lhs == rhs
        })
    }
    
    public func filteredMusicPlayerAudioFeatures(accountId: AccountRecordId, playlistId: SharedMediaPlaylistId, itemId: SharedMediaPlaylistItemId) -> Signal<[AudioFeatureFrame], NoError> {
        return self.musicMediaPlayerAudioFeatures.get()
        |> mapToSignal { value -> Signal<[AudioFeatureFrame], NoError> in
            guard let (accountIdValue, playlistIdValue, itemIdValue, signal) = value, accountIdValue == accountId, playlistId.isEqual(to: playlistIdValue), itemId.isEqual(to: itemIdValue) else {
                return .never()
            }
            return signal
        }
    }

    public func filteredPlayerAudioLevelEvents(accountId: AccountRecordId, playlistId: SharedMediaPlaylistId, itemId: SharedMediaPlaylistItemId, type: MediaManagerPlayerType) -> Signal<Float, NoError> {
        switch type {
            case .voice:
                return self.voiceMediaPlayerStateValue.signal
                |> map { $0.audioLevel }
                |> mapToSignal { value -> Signal<Float, NoError> in
                    guard let value = value else {
                        return .never()
                    }
                    let (accountIdValue, playlistIdValue, itemIdValue, signal) = value
                    if accountIdValue == accountId && playlistId.isEqual(to: playlistIdValue) && itemId.isEqual(to: itemIdValue) {
                        return signal
                    } else {
                        return .never()
                    }
                }
            case .music, .file:
                return .never()
        }
    }
    
    @objc func playCommandEvent(_ command: AnyObject) -> MPRemoteCommandHandlerStatus {
        self.stayAwakeForCommand() // GHOST
        Queue.mainQueue().async { [weak self] in
            self?.playlistControl(.playback(.play), type: .music)
        }
        
        return .success
    }
    
    @objc func pauseCommandEvent(_ command: AnyObject) -> MPRemoteCommandHandlerStatus {
        Queue.mainQueue().async { [weak self] in
            // GHOST: for iOS the paused music still plays, see `PausedMusicRole`.
            if let self, self.musicIsPaused {
                self.hasPausedAgain.set(true)
                return
            }
            self?.playlistControl(.playback(.pause), type: .music)
        }
        
        return .success
    }
    
    @objc func previousTrackCommandEvent(_ command: AnyObject) -> MPRemoteCommandHandlerStatus {
        self.stayAwakeForCommand() // GHOST
        Queue.mainQueue().async { [weak self] in
            self?.playlistControl(.previous, type: .music)
        }
        
        return .success
    }
    
    @objc func nextTrackCommandEvent(_ command: AnyObject) -> MPRemoteCommandHandlerStatus {
        self.stayAwakeForCommand() // GHOST
        Queue.mainQueue().async { [weak self] in
            self?.playlistControl(.next, type: .music)
        }
        
        return .success
    }
    
    @objc func togglePlayPauseCommandEvent(_ command: AnyObject) -> MPRemoteCommandHandlerStatus {
        self.stayAwakeForCommand() // GHOST
        Queue.mainQueue().async { [weak self] in
            self?.noteToggleCommand() // GHOST
            self?.playlistControl(.playback(.togglePlayPause), type: .music)
        }
        
        return .success
    }
    
    @objc func changePlaybackPositionCommandEvent(_ event: MPChangePlaybackPositionCommandEvent) -> MPRemoteCommandHandlerStatus {
        Queue.mainQueue().async { [weak self] in
            self?.playlistControl(.seek(event.positionTime), type: .music)
        }
        
        return .success
    }
    
    public func setOverlayVideoNode(_ node: OverlayMediaItemNode?) {
        if let currentOverlayVideoNode = self.currentOverlayVideoNode {
            self.overlayMediaManager.controller?.removeNode(currentOverlayVideoNode, customTransition: true)
            self.currentOverlayVideoNode = nil
        }
        
        if let node = node {
            self.currentOverlayVideoNode = node
            self.overlayMediaManager.controller?.addNode(node, customTransition: true)
        }
    }
    
    public func hasOverlayVideoNode(_ node: OverlayMediaItemNode) -> Bool {
        return self.currentOverlayVideoNode === node
    }
}

