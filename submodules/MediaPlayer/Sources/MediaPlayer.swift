import Foundation
import UIKit
import SwiftSignalKit
import Postbox
import CoreMedia
import TelegramCore
import TelegramAudio
import AudioFeatureExtraction

private let traceEvents = false

private struct MediaPlayerControlTimebase {
    let timebase: CMTimebase
    let isAudio: Bool
}

enum MediaPlayerPlaybackAction {
    case play
    case pause
}

private final class MediaPlayerLoadedState {
    let frameSource: MediaFrameSource
    let mediaBuffers: MediaPlaybackBuffers
    let controlTimebase: MediaPlayerControlTimebase
    var extraVideoFrames: ([MediaTrackFrame], CMTime)?
    var lostAudioSession: Bool = false
    
    init(frameSource: MediaFrameSource, mediaBuffers: MediaPlaybackBuffers, controlTimebase: MediaPlayerControlTimebase) {
        self.frameSource = frameSource
        self.mediaBuffers = mediaBuffers
        self.controlTimebase = controlTimebase
    }
}

private struct MediaPlayerSeekState {
    let duration: Double
}

private enum MediaPlayerState {
    case empty
    case seeking(frameSource: MediaFrameSource, timestamp: Double, seekState: MediaPlayerSeekState?, disposable: Disposable, action: MediaPlayerPlaybackAction, enableSound: Bool)
    case paused(MediaPlayerLoadedState)
    case playing(MediaPlayerLoadedState)
}

public enum MediaPlayerActionAtEnd {
    case loop((() -> Void)?)
    case action(() -> Void)
    case loopDisablingSound(() -> Void)
    case stop
}

public enum MediaPlayerPlayOnceWithSoundActionAtEnd {
    case loop
    case loopDisablingSound
    case stop
    case repeatIfNeeded
}

public enum MediaPlayerSeek {
    case none
    case start
    case automatic
    case timecode(Double)
}

public enum MediaPlayerStreaming {
    case none
    case conservative
    case earlierStart
    case story
    
    public var enabled: Bool {
        if case .none = self {
            return false
        } else {
            return true
        }
    }
    
    public var parameters: (Double, Double, Double) {
        switch self {
            case .none, .conservative:
                return (1.0, 2.0, 3.0)
            case .earlierStart:
                return (1.0, 1.0, 2.0)
            case .story:
                return (0.25, 0.5, 1.0)
        }
    }
    
    public var isSeekable: Bool {
        switch self {
        case .none, .conservative, .earlierStart:
            return true
        case .story:
            return false
        }
    }
}

private final class MediaPlayerAudioRendererContext {
    let id: UUID
    let renderer: MediaPlayerAudioRenderer
    var requestedFrames = false
    
    init(id: UUID, renderer: MediaPlayerAudioRenderer) {
        self.id = id
        self.renderer = renderer
    }
}

final class MediaPlayerContext {
    private let queue: Queue
    private let audioSessionManager: ManagedAudioSession
    
    private let makeFrameSource: () -> MediaFrameSource
    private let video: Bool
    private var enableSound: Bool
    private var baseRate: Double
    private var playAndRecord: Bool
    private var soundMuted: Bool
    private var ambient: Bool
    private var mixWithOthers: Bool
    private var keepAudioSessionWhilePaused: Bool
    // GHOST: see `ManagedAudioSessionIdlePlayback`
    private let keepsSessionWhenIdle: Bool
    private var continuePlayingWithoutSoundOnLostAudioSession: Bool
    private let isAudioVideoMessage: Bool
    // GHOST: what the playback equalizer treats this player as (GGPlaybackEqualizer)
    private var ggEqualizerKind: GGPlaybackEqualizerKind {
        if !self.video {
            return .audio
        }
        return self.isAudioVideoMessage ? .roundVideo : .video
    }
    
    private var seekId: Int = 0
    
    private var state: MediaPlayerState = .empty
    private var audioRenderer: MediaPlayerAudioRendererContext?
    private var forceAudioToSpeaker = false
    fileprivate let videoRenderer: VideoPlayerProxy
    
    private var tickTimer: SwiftSignalKit.Timer?
    private var fadeTimer: SwiftSignalKit.Timer?
    private var tickGeneration = 0
    private var fadeGeneration = 0
    private var controlGeneration = 0
    
    private var lastStatusUpdateTimestamp: Double?
    private let playerStatus: MediaPlayerValue<MediaPlayerStatus>
    private let playerStatusValue = Atomic<MediaPlayerStatus?>(value: nil)
    private let audioLevelPipe: ValuePipe<Float>
    private let audioFeatureTap: MediaPlayerAudioFeatureTap
    
    fileprivate var actionAtEnd: MediaPlayerActionAtEnd = .stop
    
    private var stoppedAtEnd = false
    private let stopState = MediaPlayerStopState()
    private var resourceLease: MediaPlayerResourceLease?
    private let resourceBlocked: Bool
    private var frameSource: MediaFrameSource?
    private var seekGeneration = 0
    private var seekResultAccepted = false
    private var retiringSources: [UUID: MediaFrameSource] = [:]
    private var retiringRenderers: [UUID: MediaPlayerAudioRenderer] = [:]
    // Includes handover/disposal and synchronous signal construction, not just
    // the factory call: any of these callouts can reenter terminal stop.
    private var pendingSourceTransitions = 0
    private var stopAcknowledgement: (() -> Void)?
    private var requestingStop = false

    var isStopped: Bool { self.stopState.isStopped || self.resourceBlocked }

    convenience init(
        queue: Queue, audioSessionManager: ManagedAudioSession,
        playerStatus: MediaPlayerValue<MediaPlayerStatus>, audioLevelPipe: ValuePipe<Float>,
        audioFeatureTap: MediaPlayerAudioFeatureTap, postbox: Postbox,
        userLocation: MediaResourceUserLocation, userContentType: MediaResourceUserContentType,
        resourceReference: MediaResourceReference, tempFilePath: String?, limitedFileRange: Range<Int64>?,
        streamable: MediaPlayerStreaming, video: Bool, preferSoftwareDecoding: Bool, playAutomatically: Bool,
        enableSound: Bool, baseRate: Double, fetchAutomatically: Bool, playAndRecord: Bool, soundMuted: Bool,
        ambient: Bool, mixWithOthers: Bool, keepAudioSessionWhilePaused: Bool,
        continuePlayingWithoutSoundOnLostAudioSession: Bool, storeAfterDownload: (() -> Void)? = nil,
        isAudioVideoMessage: Bool, keepsSessionWhenIdle: Bool = false
    ) {
        let localFilePath = tempFilePath ?? (resourceReference.resource as? LocalFileReferenceMediaResource)?.localFilePath
        self.init(
            queue: queue, audioSessionManager: audioSessionManager, playerStatus: playerStatus,
            audioLevelPipe: audioLevelPipe, audioFeatureTap: audioFeatureTap, makeFrameSource: {
                let (stallDuration, lowWaterDuration, highWaterDuration) = streamable.parameters
                return FFMpegMediaFrameSource(
                    queue: queue, postbox: postbox, userLocation: userLocation, userContentType: userContentType,
                    resourceReference: resourceReference, tempFilePath: localFilePath, limitedFileRange: limitedFileRange,
                    streamable: streamable.enabled, isSeekable: streamable.isSeekable, video: video,
                    preferSoftwareDecoding: preferSoftwareDecoding, fetchAutomatically: fetchAutomatically,
                    stallDuration: stallDuration, lowWaterDuration: lowWaterDuration, highWaterDuration: highWaterDuration,
                    storeAfterDownload: storeAfterDownload, isAudioVideoMessage: isAudioVideoMessage
                )
            }, localFilePath: localFilePath, video: video, playAutomatically: playAutomatically, enableSound: enableSound,
            baseRate: baseRate, playAndRecord: playAndRecord, soundMuted: soundMuted, ambient: ambient,
            mixWithOthers: mixWithOthers, keepAudioSessionWhilePaused: keepAudioSessionWhilePaused,
            continuePlayingWithoutSoundOnLostAudioSession: continuePlayingWithoutSoundOnLostAudioSession,
            isAudioVideoMessage: isAudioVideoMessage, keepsSessionWhenIdle: keepsSessionWhenIdle
        )
    }

    init(
        queue: Queue, audioSessionManager: ManagedAudioSession,
        playerStatus: MediaPlayerValue<MediaPlayerStatus>, audioLevelPipe: ValuePipe<Float>,
        audioFeatureTap: MediaPlayerAudioFeatureTap = MediaPlayerAudioFeatureTap(),
        makeFrameSource: @escaping () -> MediaFrameSource, localFilePath: String?, video: Bool,
        playAutomatically: Bool, enableSound: Bool, baseRate: Double, playAndRecord: Bool, soundMuted: Bool,
        ambient: Bool, mixWithOthers: Bool, keepAudioSessionWhilePaused: Bool,
        continuePlayingWithoutSoundOnLostAudioSession: Bool, isAudioVideoMessage: Bool, keepsSessionWhenIdle: Bool = false
    ) {
        assert(queue.isCurrent())
        
        self.queue = queue
        self.audioSessionManager = audioSessionManager
        self.playerStatus = playerStatus
        self.audioLevelPipe = audioLevelPipe
        self.audioFeatureTap = audioFeatureTap
        self.makeFrameSource = makeFrameSource
        let resourceLease = localFilePath.flatMap { MediaPlayerResourceFile.acquire(path: $0) }
        self.resourceLease = resourceLease
        self.resourceBlocked = localFilePath != nil && resourceLease == nil
        self.video = video
        self.enableSound = enableSound
        self.baseRate = baseRate
        self.playAndRecord = playAndRecord
        self.soundMuted = soundMuted
        self.ambient = ambient
        self.mixWithOthers = mixWithOthers
        self.keepAudioSessionWhilePaused = keepAudioSessionWhilePaused
        self.keepsSessionWhenIdle = keepsSessionWhenIdle
        self.continuePlayingWithoutSoundOnLostAudioSession = continuePlayingWithoutSoundOnLostAudioSession
        self.isAudioVideoMessage = isAudioVideoMessage
        
        self.videoRenderer = VideoPlayerProxy(queue: queue)
        
        self.videoRenderer.visibilityUpdated = { [weak self] value in
            assert(queue.isCurrent())
            
            if let strongSelf = self, !strongSelf.isStopped, !strongSelf.enableSound || strongSelf.continuePlayingWithoutSoundOnLostAudioSession {
                switch strongSelf.state {
                    case .empty:
                        if value && playAutomatically {
                            strongSelf.play()
                        }
                    case .paused:
                        if value {
                            strongSelf.play()
                        }
                    case .playing:
                        if !value {
                            strongSelf.pause(lostAudioSession: false)
                        }
                    case let .seeking(_, _, _, _, action, _):
                        switch action {
                            case .pause:
                                if value {
                                    strongSelf.play()
                                }
                            case .play:
                                if !value {
                                    strongSelf.pause(lostAudioSession: false)
                                }
                        }
                }
            }
        }
        
        self.videoRenderer.takeFrameAndQueue = (queue, { [weak self] in
            assert(queue.isCurrent())
            
            if let strongSelf = self, !strongSelf.isStopped {
                var maybeLoadedState: MediaPlayerLoadedState?
                
                switch strongSelf.state {
                    case .empty:
                        return .noFrames
                    case let .paused(state):
                        maybeLoadedState = state
                    case let .playing(state):
                        maybeLoadedState = state
                    case .seeking:
                        return .noFrames
                }
                
                if let loadedState = maybeLoadedState, let videoBuffer = loadedState.mediaBuffers.videoBuffer {
                    if let (extraVideoFrames, atTime) = loadedState.extraVideoFrames {
                        loadedState.extraVideoFrames = nil
                        return .restoreState(frames: extraVideoFrames, atTimestamp: atTime, soft: false)
                    } else {
                        return videoBuffer.takeFrame()
                    }
                } else {
                    return .noFrames
                }
            } else {
                return .noFrames
            }
        })
    }
    
    deinit {
        assert(self.queue.isCurrent())
        assert(self.stopState.isStopped)
    }
        
    private func retire(_ source: MediaFrameSource) {
        let id = UUID()
        self.retiringSources[id] = source
        let queue = self.queue
        source.stop { [weak self] in
            queue.async {
                guard let self else { return }
                self.retiringSources.removeValue(forKey: id)
                self.checkStopCompleted()
            }
        }
    }
    
    private func retireAudioRenderer() {
        guard let current = self.audioRenderer else { return }
        self.audioRenderer = nil
        let id = current.id
        self.retiringRenderers[id] = current.renderer
        let queue = self.queue
        current.renderer.shutdown { [weak self] in
            queue.async {
                guard let self else { return }
                self.retiringRenderers.removeValue(forKey: id)
                self.checkStopCompleted()
            }
        }
    }

    private func checkStopCompleted() {
        guard self.stopState.isStopped, !self.requestingStop,
              self.pendingSourceTransitions == 0,
              self.retiringSources.isEmpty, self.retiringRenderers.isEmpty,
              let acknowledgement = self.stopAcknowledgement else { return }
        self.stopAcknowledgement = nil
        self.resourceLease?.release()
        self.resourceLease = nil
        acknowledgement()
    }

    func stop(completion: @escaping () -> Void) {
        assert(self.queue.isCurrent())
        self.stopState.stop(request: { [self] acknowledgement in
            self.requestingStop = true
            self.stopAcknowledgement = acknowledgement
            self.playerStatus.invalidate()
            let _ = self.playerStatusValue.swap(nil)
            self.seekGeneration += 1
            self.controlGeneration += 1
            self.cancelFade()
            self.invalidateTickTimer()
            self.actionAtEnd = .stop
            self.videoRenderer.visibilityUpdated = nil
            self.videoRenderer.takeFrameAndQueue = nil
            self.videoRenderer.state = nil
            let previousState = self.state
            let source = self.frameSource
            self.frameSource = nil
            self.state = .empty
            if case let .playing(loaded) = previousState {
                CMTimebaseSetRate(loaded.controlTimebase.timebase, rate: 0.0)
            } else if case let .paused(loaded) = previousState {
                CMTimebaseSetRate(loaded.controlTimebase.timebase, rate: 0.0)
            }
            self.retireAudioRenderer()
            if let source { self.retire(source) }
            if case let .seeking(_, _, _, disposable, _, _) = previousState { disposable.dispose() }
            self.requestingStop = false
            self.checkStopCompleted()
        }, completion: completion)
    }

    private func invalidateTickTimer() {
        self.tickGeneration += 1
        self.tickTimer?.invalidate()
        self.tickTimer = nil
    }

    private func cancelFade() {
        self.fadeGeneration += 1
        self.fadeTimer?.invalidate()
        self.fadeTimer = nil
    }

    private func isCurrentLoadedState(_ loaded: MediaPlayerLoadedState) -> Bool {
        switch self.state {
        case let .paused(current), let .playing(current):
            return current === loaded
        case .empty, .seeking:
            return false
        }
    }

    func setActionAtEnd(_ action: MediaPlayerActionAtEnd) {
        assert(self.queue.isCurrent())
        guard !self.isStopped else { return }
        self.controlGeneration += 1
        self.actionAtEnd = action
    }

    private func makeAudioRenderer() -> MediaPlayerAudioRendererContext {
        let id = UUID()
        let queue = self.queue
        let renderer = MediaPlayerAudioRenderer(audioSession: .manager(self.audioSessionManager), forAudioVideoMessage: self.isAudioVideoMessage, playAndRecord: self.playAndRecord, soundMuted: self.soundMuted, ambient: self.ambient, mixWithOthers: self.mixWithOthers, forceAudioToSpeaker: self.forceAudioToSpeaker, baseRate: self.baseRate, audioLevelPipe: self.audioLevelPipe, audioFeatureTap: self.audioFeatureTap, updatedRate: { [weak self] in
            queue.async {
                guard let self, !self.isStopped, self.audioRenderer?.id == id else { return }
                self.tick()
            }
        }, audioPaused: { [weak self] in
            queue.async {
                guard let self, !self.isStopped, self.audioRenderer?.id == id else { return }
                if self.enableSound {
                    if self.continuePlayingWithoutSoundOnLostAudioSession {
                        self.continuePlayingWithoutSound(seek: .start)
                    } else {
                        self.pause(lostAudioSession: true, faded: false)
                    }
                } else {
                    self.seek(timestamp: 0.0, action: .play)
                }
            }
        }, ggEqualizerKind: self.ggEqualizerKind, keepsSessionWhenIdle: self.keepsSessionWhenIdle)
        return MediaPlayerAudioRendererContext(id: id, renderer: renderer)
    }

    private func publishStatus(_ status: MediaPlayerStatus) {
        let _ = self.playerStatusValue.swap(status)
        self.playerStatus.set(status)
    }

    private func publishSeekingStatus() {
        guard !self.isStopped, case let .seeking(_, timestamp, seekState, _, action, _) = self.state else { return }
        self.lastStatusUpdateTimestamp = nil
        let duration = seekState?.duration ?? 0.0
        let statusTimestamp = duration == 0.0 ? max(timestamp, 0.0) : min(max(timestamp, 0.0), duration)
        self.publishStatus(MediaPlayerStatus(generationTimestamp: CACurrentMediaTime(), duration: duration, dimensions: CGSize(), timestamp: statusTimestamp, baseRate: self.baseRate, seekId: self.seekId, status: .buffering(initial: false, whilePlaying: action == .play, progress: 0.0, display: true), soundEnabled: self.enableSound))
    }
    
    func seek(timestamp: Double) {
        assert(self.queue.isCurrent())
        guard !self.isStopped else { return }
        
        let action: MediaPlayerPlaybackAction
        switch self.state {
            case .empty, .paused:
                action = .pause
            case .playing:
                action = .play
            case let .seeking(_, _, _, _, currentAction, _):
                action = currentAction
        }
        self.seek(timestamp: timestamp, action: action)
    }
    
    func seek(timestamp: Double, action: MediaPlayerPlaybackAction) {
        assert(self.queue.isCurrent())
        guard !self.isStopped else { return }
        self.controlGeneration += 1
        self.cancelFade()
        
        var loadedState: MediaPlayerLoadedState?
        var seekState: MediaPlayerSeekState?
        switch self.state {
            case .empty:
                break
            case let .playing(currentLoadedState):
                loadedState = currentLoadedState
            case let .paused(currentLoadedState):
                loadedState = currentLoadedState
            case let .seeking(previousFrameSource, previousTimestamp, seekStateValue, previousDisposable, previousAction, previousEnableSound):
                if previousTimestamp.isEqual(to: timestamp) && self.enableSound == previousEnableSound {
                    self.state = .seeking(frameSource: previousFrameSource, timestamp: previousTimestamp, seekState: seekStateValue, disposable: previousDisposable, action: action, enableSound: self.enableSound)
                    if previousAction != action { self.publishSeekingStatus() }
                    return
                } else {
                    seekState = seekStateValue
                }
        }
        self.seekGeneration += 1
        let generation = self.seekGeneration
        self.pendingSourceTransitions += 1
        defer {
            self.pendingSourceTransitions -= 1
            self.checkStopCompleted()
        }
        self.seekResultAccepted = false
        self.invalidateTickTimer()
        let previousState = self.state
        let previousSource = self.frameSource
        self.frameSource = nil
        self.state = .empty
        if self.audioRenderer?.requestedFrames == true { self.retireAudioRenderer() }
        if let previousSource { self.retire(previousSource) }
        if case let .seeking(_, _, _, disposable, _, _) = previousState { disposable.dispose() }
        guard !self.isStopped && self.seekGeneration == generation else { return }
        self.videoRenderer.state = nil
        
        var loadedDuration: Double?
        if let loadedState = loadedState {
            self.seekId += 1
            
            if loadedState.controlTimebase.isAudio {
                self.audioRenderer?.renderer.setRate(0.0)
            } else {
                if !CMTimebaseGetRate(loadedState.controlTimebase.timebase).isEqual(to: 0.0) {
                    CMTimebaseSetRate(loadedState.controlTimebase.timebase, rate: 0.0)
                }
            }
            var duration: Double = 0.0
            if let videoTrackFrameBuffer = loadedState.mediaBuffers.videoBuffer {
                duration = max(duration, CMTimeGetSeconds(videoTrackFrameBuffer.duration))
            }

            if let audioTrackFrameBuffer = loadedState.mediaBuffers.audioBuffer {
                duration = max(duration, CMTimeGetSeconds(audioTrackFrameBuffer.duration))
            }
            loadedDuration = duration
            }
            
        let frameSource = self.makeFrameSource()
        guard !self.isStopped, self.seekGeneration == generation else {
            self.retire(frameSource)
            return
            }
        let disposable = MetaDisposable()
        let updatedSeekState: MediaPlayerSeekState?
        if let loadedDuration = loadedDuration {
            updatedSeekState = MediaPlayerSeekState(duration: loadedDuration)
        } else {
            updatedSeekState = seekState
        }
        self.state = .seeking(frameSource: frameSource, timestamp: timestamp, seekState: updatedSeekState, disposable: disposable, action: action, enableSound: self.enableSound)
        self.frameSource = frameSource
        
        // Install the seeking action before publication: a synchronous pause/play
        // subscriber must change this seek, not get overwritten by its caller.
        self.publishSeekingStatus()
        guard !self.isStopped, self.frameSource === frameSource, self.seekGeneration == generation else { return }
        
        let seekResult = frameSource.seek(timestamp: timestamp)
        |> deliverOn(self.queue)
        
        var receivedResult = false
        disposable.set(seekResult.start(next: { [weak self] seekResult in
            receivedResult = true
            if let strongSelf = self, !strongSelf.isStopped, strongSelf.frameSource === frameSource, strongSelf.seekGeneration == generation {
                let queue = strongSelf.queue
                seekResult.with { [weak self] result in
                    queue.async {
                        self?.seekingCompleted(frameSource: frameSource, generation: generation, seekResult: result)
                }
            }
            }
        }, error: { [weak self] _ in
            self?.seekingFailed(frameSource: frameSource, generation: generation)
        }, completed: { [weak self] in
            if !receivedResult { self?.seekingFailed(frameSource: frameSource, generation: generation) }
        }))
    }
    
    private func seekingFailed(frameSource: MediaFrameSource, generation: Int) {
        assert(self.queue.isCurrent())
        guard !self.isStopped, self.frameSource === frameSource, self.seekGeneration == generation,
              !self.seekResultAccepted, case let .seeking(_, _, _, disposable, _, _) = self.state else { return }
        self.pendingSourceTransitions += 1
        defer {
            self.pendingSourceTransitions -= 1
            self.checkStopCompleted()
        }
        self.seekGeneration += 1
        let failureGeneration = self.seekGeneration
        self.controlGeneration += 1
        self.cancelFade()
        self.invalidateTickTimer()
        self.frameSource = nil
        self.state = .empty
        self.videoRenderer.state = nil
        let previousStatus = self.playerStatusValue.with { $0 }
        self.retireAudioRenderer()
        self.retire(frameSource)
        disposable.dispose()
        guard !self.isStopped, self.seekGeneration == failureGeneration, let previousStatus else { return }
        // Decode failure is not EOF: release this attempt without advancing the
        // playlist, and leave a retryable paused status rather than eternal buffering.
        let status = MediaPlayerStatus(generationTimestamp: CACurrentMediaTime(), duration: previousStatus.duration, dimensions: previousStatus.dimensions, timestamp: previousStatus.timestamp, baseRate: self.baseRate, seekId: self.seekId, status: .paused, soundEnabled: self.enableSound)
        self.lastStatusUpdateTimestamp = nil
        self.publishStatus(status)
    }
    
    fileprivate func seekingCompleted(frameSource: MediaFrameSource, generation: Int, seekResult: MediaFrameSourceSeekResult) {
        if traceEvents {
            print("seekingCompleted at \(CMTimeGetSeconds(seekResult.timestamp))")
        }
        
        assert(self.queue.isCurrent())
        
        guard !self.isStopped, self.frameSource === frameSource, self.seekGeneration == generation,
              !self.seekResultAccepted, case let .seeking(_, _, _, _, action, _) = self.state else { return }
        self.seekResultAccepted = true
        
        var buffers = seekResult.buffers
        if !self.enableSound {
            buffers = MediaPlaybackBuffers(audioBuffer: nil, videoBuffer: buffers.videoBuffer)
        }
        
        buffers.audioBuffer?.statusUpdated = { [weak self] in
            guard let self, !self.isStopped, self.frameSource === frameSource, self.seekGeneration == generation else { return }
            self.tick()
        }
        buffers.videoBuffer?.statusUpdated = { [weak self] in
            guard let self, !self.isStopped, self.frameSource === frameSource, self.seekGeneration == generation else { return }
            self.tick()
        }
        let controlTimebase: MediaPlayerControlTimebase
        
        if let _ = buffers.audioBuffer {
            let renderer: MediaPlayerAudioRenderer
            if let currentRenderer = self.audioRenderer, !currentRenderer.requestedFrames {
                renderer = currentRenderer.renderer
            } else {
                self.retireAudioRenderer()
                let rendererContext = self.makeAudioRenderer()
                self.audioRenderer = rendererContext
                renderer = rendererContext.renderer
                renderer.start()
            }
            
            controlTimebase = MediaPlayerControlTimebase(timebase: renderer.audioTimebase, isAudio: true)
        } else {
            self.retireAudioRenderer()
            
            var timebase: CMTimebase?
            #if os(macOS)
            CMTimebaseCreateWithMasterClock(allocator: nil, masterClock: CMClockGetHostTimeClock(), timebaseOut: &timebase)
            #else
            CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &timebase)
            #endif
            controlTimebase = MediaPlayerControlTimebase(timebase: timebase!, isAudio: false)
            CMTimebaseSetTime(timebase!, time: seekResult.timestamp)
        }
        
        let loadedState = MediaPlayerLoadedState(frameSource: frameSource, mediaBuffers: buffers, controlTimebase: controlTimebase)
        loadedState.extraVideoFrames = (seekResult.extraDecodedVideoFrames, seekResult.timestamp)
        
        if let audioRenderer = self.audioRenderer?.renderer {
            let queue = self.queue
            audioRenderer.flushBuffers(at: seekResult.timestamp, completion: { [weak self] in
                queue.async { [weak self] in
                    if let strongSelf = self, !strongSelf.isStopped, strongSelf.frameSource === frameSource,
                       strongSelf.seekGeneration == generation, strongSelf.audioRenderer?.renderer === audioRenderer,
                       case let .seeking(_, _, _, _, currentAction, _) = strongSelf.state {
                        switch currentAction {
                            case .play:
                                strongSelf.state = .playing(loadedState)
                                strongSelf.audioRenderer?.renderer.start()
                            case .pause:
                                strongSelf.state = .paused(loadedState)
                        }
                        
                        strongSelf.lastStatusUpdateTimestamp = nil
                        strongSelf.tick()
                    }
                }
            })
        } else {
            switch action {
                case .play:
                    self.state = .playing(loadedState)
                case .pause:
                    self.state = .paused(loadedState)
            }
            
            self.lastStatusUpdateTimestamp = nil
            self.tick()
        }
    }
    
    private func beginFade(loadedState: MediaPlayerLoadedState, action: MediaPlayerPlaybackAction) {
        guard let audioRenderer = self.audioRenderer else { return }
        let generation = self.fadeGeneration
        var volume: Double = action == .play ? 0.0 : 1.0
        audioRenderer.renderer.setVolume(volume)
        let fadeTimer = SwiftSignalKit.Timer(timeout: 0.025, repeat: true, completion: { [weak self, weak audioRenderer] in
            guard let self, !self.isStopped, self.fadeGeneration == generation,
                  let audioRenderer, self.audioRenderer === audioRenderer,
                  self.isCurrentLoadedState(loadedState) else { return }
            switch (self.state, action) {
            case (.playing, .play), (.paused, .pause):
                break
            default:
                return
            }
            volume += action == .play ? 0.1 : -0.1
            let finished = action == .play ? volume >= 1.0 : volume <= 0.0
            audioRenderer.renderer.setVolume(min(1.0, max(0.0, volume)))
            if finished {
                self.cancelFade()
                if action == .pause { self.tick() }
            }
        }, queue: self.queue)
        self.fadeTimer = fadeTimer
        fadeTimer.start()
    }

    func play(faded: Bool = false) {
        assert(self.queue.isCurrent())
        guard !self.isStopped else { return }
        self.controlGeneration += 1
        self.cancelFade()
        self.audioRenderer?.renderer.setVolume(1.0)
        
        switch self.state {
            case .empty:
                self.stoppedAtEnd = false
                self.lastStatusUpdateTimestamp = nil
                if self.enableSound {
                    self.retireAudioRenderer()
                    let rendererContext = self.makeAudioRenderer()
                    self.audioRenderer = rendererContext
                    rendererContext.renderer.start()
                }
                self.seek(timestamp: 0.0, action: .play)
            case let .seeking(frameSource, timestamp, seekState, disposable, previousAction, enableSound):
                self.stoppedAtEnd = false
                self.state = .seeking(frameSource: frameSource, timestamp: timestamp, seekState: seekState, disposable: disposable, action: .play, enableSound: enableSound)
                self.lastStatusUpdateTimestamp = nil
                if previousAction != .play { self.publishSeekingStatus() }
            case let .paused(loadedState):
                if loadedState.lostAudioSession && !self.stoppedAtEnd {
                    self.stoppedAtEnd = false
                    let timestamp = CMTimeGetSeconds(CMTimebaseGetTime(loadedState.controlTimebase.timebase))
                    self.seek(timestamp: timestamp, action: .play)
                } else {
                    self.lastStatusUpdateTimestamp = nil
                    if self.stoppedAtEnd {
                        self.stoppedAtEnd = false
                        self.seek(timestamp: 0.0, action: .play)
                    } else {
                        self.state = .playing(loadedState)
                        if faded { self.beginFade(loadedState: loadedState, action: .play) }
                        self.tick()
                    }
                }
            case .playing:
                self.stoppedAtEnd = false
                // GHOST: silent since an interruption whose end iOS never reported.
                if self.enableSound && !self.soundMuted && !self.ambient {
                    self.audioSessionManager.reclaimAfterInterruption()
                }
                // An immediate play supersedes a pending fade-out as well.
                self.tick()
        }
    }
    
    fileprivate func playOnceWithSound(playAndRecord: Bool, seek: MediaPlayerSeek = .start) {
        assert(self.queue.isCurrent())
        guard !self.isStopped else { return }
        self.stoppedAtEnd = false
        
        if !self.enableSound {
            self.lastStatusUpdateTimestamp = nil
            self.enableSound = true
            self.playAndRecord = playAndRecord
            
            var loadedState: MediaPlayerLoadedState?
            switch self.state {
                case .empty:
                    break
                case let .playing(currentLoadedState):
                    loadedState = currentLoadedState
                case let .paused(currentLoadedState):
                    loadedState = currentLoadedState
                case .seeking:
                    break
            }
            
            var timestamp: Double
            if case let .timecode(time) = seek {
                timestamp = time
            }
            else if let loadedState = loadedState, case .none = seek {
                timestamp = CMTimeGetSeconds(CMTimebaseGetTime(loadedState.controlTimebase.timebase))
                if let duration = self.currentDuration(), duration != 0.0 {
                    if timestamp > duration - 2.0 {
                        timestamp = 0.0
                    }
                }
            } else {
                timestamp = 0.0
            }
            self.seek(timestamp: timestamp, action: .play)
        } else {
            if case let .timecode(time) = seek {
                self.seek(timestamp: Double(time), action: .play)
            } else if case .playing = self.state {
            } else {
                self.play()
            }
        }
        
    }
    
    fileprivate func setSoundMuted(soundMuted: Bool) {
        guard !self.isStopped else { return }
        self.soundMuted = soundMuted
        self.audioRenderer?.renderer.setSoundMuted(soundMuted: soundMuted)
    }
    
    fileprivate func continueWithOverridingAmbientMode(isAmbient: Bool) {
        guard !self.isStopped else { return }
        if self.ambient != isAmbient {
            self.ambient = isAmbient
            self.audioRenderer?.renderer.reconfigureAudio(ambient: self.ambient)
        }
    }
    
    fileprivate func continuePlayingWithoutSound(seek: MediaPlayerSeek) {
        guard !self.isStopped else { return }
        if self.enableSound {
            self.lastStatusUpdateTimestamp = nil
            
            var loadedState: MediaPlayerLoadedState?
            switch self.state {
                case .empty:
                    break
                case let .playing(currentLoadedState):
                    loadedState = currentLoadedState
                case let .paused(currentLoadedState):
                    loadedState = currentLoadedState
                case let .seeking(_, timestamp, _, _, action, _):
                    if self.enableSound {
                        self.enableSound = false
                        self.seek(timestamp: timestamp, action: action)
                    }
            }
            
            if let loadedState = loadedState {
                self.enableSound = false
                self.playAndRecord = false
                
                var timestamp: Double
                if case let .timecode(time) = seek {
                    timestamp = time
                } else if case .none = seek {
                    timestamp = CMTimeGetSeconds(CMTimebaseGetTime(loadedState.controlTimebase.timebase))
                    if let duration = self.currentDuration(), duration != 0.0 {
                        if timestamp > duration - 2.0 {
                            timestamp = 0.0
                        }
                    }
                } else {
                    timestamp = 0.0
                }
                
                self.seek(timestamp: timestamp, action: .play)
            }
        }
    }
    
    fileprivate func setContinuePlayingWithoutSoundOnLostAudioSession(_ value: Bool) {
        guard !self.isStopped else { return }
        if self.continuePlayingWithoutSoundOnLostAudioSession != value {
            self.continuePlayingWithoutSoundOnLostAudioSession = value
        }
    }
    
    func setBaseRate(_ baseRate: Double) {
        assert(self.queue.isCurrent())
        guard !self.isStopped, baseRate.isFinite, baseRate > 0.0 else { return }
        self.controlGeneration += 1
        self.baseRate = baseRate
        self.lastStatusUpdateTimestamp = nil
        // Queue the renderer update before tick/status can synchronously issue a
        // newer control. The old rate must never be applied after that control.
        self.audioRenderer?.renderer.setBaseRate(baseRate)
        
        if case .seeking = self.state {
            self.publishSeekingStatus()
        } else {
            self.tick()
        }
    }
    
    fileprivate func setForceAudioToSpeaker(_ value: Bool) {
        guard !self.isStopped else { return }
        if self.forceAudioToSpeaker != value {
            self.forceAudioToSpeaker = value
            
            self.audioRenderer?.renderer.setForceAudioToSpeaker(value)
        }
    }
    
    fileprivate func setKeepAudioSessionWhilePaused(_ value: Bool) {
        guard !self.isStopped else { return }
        if self.keepAudioSessionWhilePaused != value {
            self.keepAudioSessionWhilePaused = value
            
            var isPlaying = false
            switch self.state {
                case .playing:
                    isPlaying = true
                case let .seeking(_, _, _, _, action, _):
                    switch action {
                        case .play:
                            isPlaying = true
                        default:
                            break
                    }
                default:
                    break
            }
            if value && !isPlaying {
                self.audioRenderer?.renderer.stop()
            } else {
                self.audioRenderer?.renderer.start()
            }
        }
    }
    
    func pause(lostAudioSession: Bool, faded: Bool = false) {
        assert(self.queue.isCurrent())
        guard !self.isStopped else { return }
        self.controlGeneration += 1
        self.cancelFade()
        
        switch self.state {
            case .empty:
                break
            case let .seeking(frameSource, timestamp, seekState, disposable, previousAction, enableSound):
                self.state = .seeking(frameSource: frameSource, timestamp: timestamp, seekState: seekState, disposable: disposable, action: .pause, enableSound: enableSound)
                self.lastStatusUpdateTimestamp = nil
                if previousAction != .pause { self.publishSeekingStatus() }
            case let .paused(loadedState):
                if lostAudioSession {
                    loadedState.lostAudioSession = true
                }
                self.tick()
            case let .playing(loadedState):
                if lostAudioSession {
                    loadedState.lostAudioSession = true
                }
                self.state = .paused(loadedState)
                self.lastStatusUpdateTimestamp = nil
                
                if faded {
                    self.beginFade(loadedState: loadedState, action: .pause)
                }
                
                self.tick()
        }
    }
    
    fileprivate func togglePlayPause(faded: Bool) {
        assert(self.queue.isCurrent())
        guard !self.isStopped else { return }
        
        switch self.state {
            case .empty:
                self.play(faded: false)
            case let .seeking(_, _, _, _, action, _):
                switch action {
                    case .play:
                        self.pause(lostAudioSession: false, faded: faded)
                    case .pause:
                        self.play(faded: faded)
                }
            case .paused:
                if !self.enableSound {
                    self.playOnceWithSound(playAndRecord: false, seek: .none)
                } else {
                    self.play(faded: faded)
                }
            case .playing:
                self.pause(lostAudioSession: false, faded: faded)
        }
    }
    
    private func currentDuration() -> Double? {
        var maybeLoadedState: MediaPlayerLoadedState?
        switch self.state {
            case let .paused(state):
                maybeLoadedState = state
            case let .playing(state):
                maybeLoadedState = state
            default:
                break
        }
        
        guard let loadedState = maybeLoadedState else {
            return nil
        }
        
        var duration: Double = 0.0
        if let videoTrackFrameBuffer = loadedState.mediaBuffers.videoBuffer {
            duration = max(duration, CMTimeGetSeconds(videoTrackFrameBuffer.duration))
        }

        if let audioTrackFrameBuffer = loadedState.mediaBuffers.audioBuffer {
            duration = max(duration, CMTimeGetSeconds(audioTrackFrameBuffer.duration))
        }
        return duration
    }
    
    private func tick() {
        assert(self.queue.isCurrent())
        guard !self.isStopped else { return }
        self.invalidateTickTimer()
        let tickGeneration = self.tickGeneration
        let controlGeneration = self.controlGeneration
        let seekGeneration = self.seekGeneration
        let isCurrent: () -> Bool = {
            return !self.isStopped && self.tickGeneration == tickGeneration && self.controlGeneration == controlGeneration && self.seekGeneration == seekGeneration
        }
        
        var maybeLoadedState: MediaPlayerLoadedState?
        
        switch self.state {
            case .empty:
                return
            case let .paused(state):
                maybeLoadedState = state
            case let .playing(state):
                maybeLoadedState = state
            case .seeking:
                return
        }
        
        guard let loadedState = maybeLoadedState else {
            return
        }
        
        let timestamp = CMTimeGetSeconds(CMTimebaseGetTime(loadedState.controlTimebase.timebase))
        if traceEvents {
            print("tick at \(timestamp)")
        }
        
        var duration: Double = 0.0
        var videoStatus: MediaTrackFrameBufferStatus?
        if let videoTrackFrameBuffer = loadedState.mediaBuffers.videoBuffer {
            videoStatus = videoTrackFrameBuffer.status(at: timestamp)
            guard isCurrent() else { return }
            duration = max(duration, CMTimeGetSeconds(videoTrackFrameBuffer.duration))
        }
        
        var audioStatus: MediaTrackFrameBufferStatus?
        if let audioTrackFrameBuffer = loadedState.mediaBuffers.audioBuffer {
            audioStatus = audioTrackFrameBuffer.status(at: timestamp)
            guard isCurrent() else { return }
            duration = max(duration, CMTimeGetSeconds(audioTrackFrameBuffer.duration))
        }
        
        var performActionAtEndNow = false
        
        var worstStatus: MediaTrackFrameBufferStatus?
        for status in [videoStatus, audioStatus] {
            if let status = status {
                if let worst = worstStatus {
                    switch status {
                        case .buffering:
                            worstStatus = status
                        case let .full(currentFullUntil):
                            switch worst {
                                case .buffering:
                                    worstStatus = worst
                                case let .full(worstFullUntil):
                                    if currentFullUntil < worstFullUntil {
                                        worstStatus = status
                                    } else {
                                        worstStatus = worst
                                    }
                                case .finished:
                                    worstStatus = status
                            }
                        case let .finished(currentFinishedAt):
                            switch worst {
                                case .buffering, .full:
                                    worstStatus = worst
                                case let .finished(worstFinishedAt):
                                    if currentFinishedAt < worstFinishedAt {
                                        worstStatus = worst
                                    } else {
                                        worstStatus = status
                                    }
                            }
                    }
                } else {
                    worstStatus = status
                }
            }
        }
        
        var rate: Double
        var bufferingProgress: Float?
        
        if let worstStatus = worstStatus, case let .full(fullUntil) = worstStatus, fullUntil.isFinite {
            var playing = false
            if case .playing = self.state {
                playing = true
            } else if self.fadeTimer != nil {
                playing = true
            }
            if playing {
                rate = self.baseRate
                
                let nextTickDelay = max(0.0, fullUntil - timestamp) / self.baseRate
                let tickTimer = SwiftSignalKit.Timer(timeout: nextTickDelay, repeat: false, completion: { [weak self] in
                    guard let self, !self.isStopped, self.tickGeneration == tickGeneration else { return }
                    self.tick()
                }, queue: self.queue)
                self.tickTimer = tickTimer
                tickTimer.start()
            } else {
                rate = 0.0
            }
        } else if let worstStatus = worstStatus, case let .finished(finishedAt) = worstStatus, finishedAt.isFinite {
            let nextTickDelay = max(0.0, finishedAt - timestamp) / self.baseRate
            if nextTickDelay.isLessThanOrEqualTo(0.0) {
                rate = 0.0
                performActionAtEndNow = true
            } else {
                var playing = false
                if case .playing = self.state {
                    playing = true
                } else if self.fadeTimer != nil {
                    playing = true
                }
                if playing {
                    rate = self.baseRate
                    
                    let tickTimer = SwiftSignalKit.Timer(timeout: nextTickDelay, repeat: false, completion: { [weak self] in
                        guard let self, !self.isStopped, self.tickGeneration == tickGeneration else { return }
                        self.tick()
                    }, queue: self.queue)
                    self.tickTimer = tickTimer
                    tickTimer.start()
                } else {
                    rate = 0.0
                }
            }
        } else if case let .buffering(progress) = worstStatus {
            bufferingProgress = Float(progress)
            rate = 0.0
            //print("bufferingProgress = \(progress)")
            
            let tickTimer = SwiftSignalKit.Timer(timeout: 0.3, repeat: false, completion: { [weak self] in
                guard let self, !self.isStopped, self.tickGeneration == tickGeneration else { return }
                self.tick()
            }, queue: self.queue)
            self.tickTimer = tickTimer
            tickTimer.start()
        } else {
            bufferingProgress = 0.0
            rate = 0.0
        }
        
        var reportRate = rate
        
        if loadedState.controlTimebase.isAudio {
            if !rate.isZero {
                self.audioRenderer?.renderer.start()
            } else if case .paused = self.state, self.fadeTimer == nil, !self.keepAudioSessionWhilePaused {
                self.audioRenderer?.renderer.stop()
            }
            self.audioRenderer?.renderer.setRate(rate)
            if !rate.isZero, let audioRenderer = self.audioRenderer {
                let timebaseRate = CMTimebaseGetRate(audioRenderer.renderer.audioTimebase)
                if !timebaseRate.isEqual(to: rate) {
                    reportRate = timebaseRate
                }
            }
        } else {
            if !CMTimebaseGetRate(loadedState.controlTimebase.timebase).isEqual(to: rate) {
                CMTimebaseSetRate(loadedState.controlTimebase.timebase, rate: rate)
            }
        }
        
        if let videoTrackFrameBuffer = loadedState.mediaBuffers.videoBuffer, videoTrackFrameBuffer.hasFrames {
            self.videoRenderer.state = (loadedState.controlTimebase.timebase, true, videoTrackFrameBuffer.rotationAngle, videoTrackFrameBuffer.aspect)
        }
        
        if let audioRenderer = self.audioRenderer, let audioTrackFrameBuffer = loadedState.mediaBuffers.audioBuffer, audioTrackFrameBuffer.hasFrames {
            let queue = self.queue
            audioRenderer.requestedFrames = true
            let generation = self.seekGeneration
            audioRenderer.renderer.beginRequestingFrames(queue: queue.queue, takeFrame: { [weak self, weak audioTrackFrameBuffer, weak audioRenderer] in
                assert(queue.isCurrent())
                if let self, !self.isStopped, self.seekGeneration == generation,
                   let audioRenderer, self.audioRenderer === audioRenderer,
                   let audioTrackFrameBuffer = audioTrackFrameBuffer {
                    return audioTrackFrameBuffer.takeFrame()
                } else {
                    return .noFrames
                }
            })
        }
        
        var statusTimestamp = CACurrentMediaTime()
        let playbackStatus: MediaPlayerPlaybackStatus
        var isPlaying = false
        var isPaused = false
        if case .playing = self.state {
            isPlaying = true
        } else if case .paused = self.state {
            isPaused = true
        }
        if let bufferingProgress = bufferingProgress {
            playbackStatus = .buffering(initial: false, whilePlaying: isPlaying, progress: Float(bufferingProgress), display: true)
        } else if !rate.isZero {
            if isPaused && self.fadeTimer != nil {
                playbackStatus = .paused
            } else if reportRate.isZero {
                playbackStatus = .playing
                statusTimestamp = 0.0
            } else {
                playbackStatus = .playing
            }
        } else {
            if performActionAtEndNow && !self.stoppedAtEnd, case .loop = self.actionAtEnd, isPlaying {
                playbackStatus = .playing
            } else {
                playbackStatus = .paused
            }
        }
        
        if self.lastStatusUpdateTimestamp == nil || self.lastStatusUpdateTimestamp! < statusTimestamp + 500 {
            lastStatusUpdateTimestamp = statusTimestamp
            var reportTimestamp = timestamp
            if case .seeking(_, timestamp, _, _, _, _) = self.state {
                reportTimestamp = timestamp
            }
            let statusTimestamp: Double
            if duration == 0.0 {
                statusTimestamp = max(reportTimestamp, 0.0)
            } else {
                statusTimestamp = min(max(reportTimestamp, 0.0), duration)
            }
            let status = MediaPlayerStatus(generationTimestamp: CACurrentMediaTime(), duration: duration, dimensions: CGSize(), timestamp: statusTimestamp, baseRate: self.baseRate, seekId: self.seekId, status: playbackStatus, soundEnabled: self.enableSound)
            self.publishStatus(status)
            guard isCurrent() else { return }
        }

        if performActionAtEndNow, isPlaying {
            if !self.stoppedAtEnd {
                switch self.actionAtEnd {
                    case let .loop(f):
                        self.stoppedAtEnd = false
                        self.seek(timestamp: 0.0, action: .play)
                        // seek publishes buffering; its subscribers may stop,
                        // seek again, pause or change the end action synchronously.
                        if !self.isStopped, self.seekGeneration == seekGeneration + 1, self.controlGeneration == controlGeneration + 1 {
                        f?()
                        }
                    case .stop:
                        self.stoppedAtEnd = true
                        self.pause(lostAudioSession: false)
                    case let .action(f):
                        self.stoppedAtEnd = true
                        self.pause(lostAudioSession: false)
                        if !self.isStopped, self.seekGeneration == seekGeneration, self.controlGeneration == controlGeneration + 1 {
                        f()
                        }
                    case let .loopDisablingSound(f):
                        self.stoppedAtEnd = false
                        self.enableSound = false
                        self.seek(timestamp: 0.0, action: .play)
                        if !self.isStopped, self.seekGeneration == seekGeneration + 1, self.controlGeneration == controlGeneration + 1 {
                        f()
                }
            }
        }
    }
    }
}

public enum MediaPlayerPlaybackStatus: Equatable {
    case playing
    case paused
    case buffering(initial: Bool, whilePlaying: Bool, progress: Float, display: Bool)
    
    public static func ==(lhs: MediaPlayerPlaybackStatus, rhs: MediaPlayerPlaybackStatus) -> Bool {
        switch lhs {
            case .playing:
                if case .playing = rhs {
                    return true
                } else {
                    return false
                }
            case .paused:
                if case .paused = rhs {
                    return true
                } else {
                    return false
                }
            case let .buffering(initial, whilePlaying, progress, display):
                if case .buffering(initial, whilePlaying, progress, display) = rhs {
                    return true
                } else {
                    return false
                }
        }
    }
}

public struct MediaPlayerStatus: Equatable {
    public let generationTimestamp: Double
    public let duration: Double
    public let dimensions: CGSize
    public let timestamp: Double
    public let baseRate: Double
    public let seekId: Int
    public let status: MediaPlayerPlaybackStatus
    public let soundEnabled: Bool
    
    public init(generationTimestamp: Double, duration: Double, dimensions: CGSize, timestamp: Double, baseRate: Double, seekId: Int, status: MediaPlayerPlaybackStatus, soundEnabled: Bool) {
        self.generationTimestamp = generationTimestamp
        self.duration = duration
        self.dimensions = dimensions
        self.timestamp = timestamp
        self.baseRate = baseRate
        self.seekId = seekId
        self.status = status
        self.soundEnabled = soundEnabled
    }
}

public final class MediaPlayer {
    private let queue = Queue()
    private var contextRef: Unmanaged<MediaPlayerContext>?
    
    private let statusValue = MediaPlayerValue<MediaPlayerStatus>()
    
    public var status: Signal<MediaPlayerStatus, NoError> {
        return self.statusValue.signal
    }
    
    private let audioLevelPipe = ValuePipe<Float>()
    public var audioLevelEvents: Signal<Float, NoError> {
        return self.audioLevelPipe.signal()
    }

    private let audioFeatureTap = MediaPlayerAudioFeatureTap()
    /// The audio's analysis frames as the player decodes it, ahead of what is heard (`MediaPlayerAudioFeatureTap`); the
    /// extraction runs only while this is subscribed.
    public var audioFeatureEvents: Signal<[AudioFeatureFrame], NoError> {
        return self.audioFeatureTap.frames
    }
    
    public var actionAtEnd: MediaPlayerActionAtEnd = .stop {
        didSet {
            let value = self.actionAtEnd
            self.queue.async {
                if let context = self.contextRef?.takeUnretainedValue() {
                    context.setActionAtEnd(value)
                }
            }
        }
    }
    
    public init(audioSessionManager: ManagedAudioSession, postbox: Postbox, userLocation: MediaResourceUserLocation, userContentType: MediaResourceUserContentType, resourceReference: MediaResourceReference, tempFilePath: String? = nil, limitedFileRange: Range<Int64>? = nil, streamable: MediaPlayerStreaming, video: Bool, preferSoftwareDecoding: Bool, playAutomatically: Bool = false, enableSound: Bool, baseRate: Double = 1.0, fetchAutomatically: Bool, playAndRecord: Bool = false, soundMuted: Bool = false, ambient: Bool = false, mixWithOthers: Bool = false, keepAudioSessionWhilePaused: Bool = false, continuePlayingWithoutSoundOnLostAudioSession: Bool = false, storeAfterDownload: (() -> Void)? = nil, isAudioVideoMessage: Bool = false, keepsSessionWhenIdle: Bool = false) {
        let audioLevelPipe = self.audioLevelPipe
        let audioFeatureTap = self.audioFeatureTap
        self.queue.async {
            let context = MediaPlayerContext(queue: self.queue, audioSessionManager: audioSessionManager, playerStatus: self.statusValue, audioLevelPipe: audioLevelPipe, audioFeatureTap: audioFeatureTap, postbox: postbox, userLocation: userLocation, userContentType: userContentType, resourceReference: resourceReference, tempFilePath: tempFilePath, limitedFileRange: limitedFileRange, streamable: streamable, video: video, preferSoftwareDecoding: preferSoftwareDecoding, playAutomatically: playAutomatically, enableSound: enableSound, baseRate: baseRate, fetchAutomatically: fetchAutomatically, playAndRecord: playAndRecord, soundMuted: soundMuted, ambient: ambient, mixWithOthers: mixWithOthers, keepAudioSessionWhilePaused: keepAudioSessionWhilePaused, continuePlayingWithoutSoundOnLostAudioSession: continuePlayingWithoutSoundOnLostAudioSession, storeAfterDownload: storeAfterDownload, isAudioVideoMessage: isAudioVideoMessage, keepsSessionWhenIdle: keepsSessionWhenIdle)
            self.contextRef = Unmanaged.passRetained(context)
        }
    }
    
    deinit {
        let contextRef = self.contextRef
        self.queue.async {
            if let contextRef {
                contextRef.takeUnretainedValue().stop(completion: { contextRef.release() })
            }
        }
    }

    /// Terminal shutdown. Repeated callers share acknowledgement, on player queue,
    /// after all current/retiring FFmpeg workers and audio renderers have closed.
    public func stop(completion: @escaping () -> Void = {}) {
        self.queue.async {
            if let context = self.contextRef?.takeUnretainedValue() {
                context.stop(completion: completion)
            } else {
                completion()
            }
        }
    }
    
    public func play() {
        self.queue.async {
            if let context = self.contextRef?.takeUnretainedValue() {
                context.play()
            }
        }
    }
    
    public func playOnceWithSound(playAndRecord: Bool, seek: MediaPlayerSeek = .start) {
        self.queue.async {
            if let context = self.contextRef?.takeUnretainedValue() {
                context.playOnceWithSound(playAndRecord: playAndRecord, seek: seek)
            }
        }
    }
    
    public func setSoundMuted(soundMuted: Bool) {
        self.queue.async {
            if let context = self.contextRef?.takeUnretainedValue() {
                context.setSoundMuted(soundMuted: soundMuted)
            }
        }
    }
    
    public func continueWithOverridingAmbientMode(isAmbient: Bool) {
        self.queue.async {
            if let context = self.contextRef?.takeUnretainedValue() {
                context.continueWithOverridingAmbientMode(isAmbient: isAmbient)
            }
        }
    }
    
    public func continuePlayingWithoutSound(seek: MediaPlayerSeek = .start) {
        self.queue.async {
            if let context = self.contextRef?.takeUnretainedValue() {
                context.continuePlayingWithoutSound(seek: seek)
            }
        }
    }
    
    public func setContinuePlayingWithoutSoundOnLostAudioSession(_ value: Bool) {
        self.queue.async {
            if let context = self.contextRef?.takeUnretainedValue() {
                context.setContinuePlayingWithoutSoundOnLostAudioSession(value)
            }
        }
    }
    
    public func setForceAudioToSpeaker(_ value: Bool) {
        self.queue.async {
            if let context = self.contextRef?.takeUnretainedValue() {
                context.setForceAudioToSpeaker(value)
            }
        }
    }
    
    public func setKeepAudioSessionWhilePaused(_ value: Bool) {
        self.queue.async {
            if let context = self.contextRef?.takeUnretainedValue() {
                context.setKeepAudioSessionWhilePaused(value)
            }
        }
    }
    
    public func pause() {
        self.queue.async {
            if let context = self.contextRef?.takeUnretainedValue() {
                context.pause(lostAudioSession: false)
            }
        }
    }
    
    public func togglePlayPause(faded: Bool = false) {
        self.queue.async {
            if let context = self.contextRef?.takeUnretainedValue() {
                context.togglePlayPause(faded: faded)
            }
        }
    }
    
    public func seek(timestamp: Double, play: Bool? = nil) {
        self.queue.async {
            if let context = self.contextRef?.takeUnretainedValue() {
                if let play = play {
                    context.seek(timestamp: timestamp, action: play ? .play : .pause)
                } else {
                    context.seek(timestamp: timestamp)
                }
            }
        }
    }
    
    public func setBaseRate(_ baseRate: Double) {
        self.queue.async {
            if let context = self.contextRef?.takeUnretainedValue() {
                context.setBaseRate(baseRate)
            }
        }
    }
    
    public func attachPlayerNode(_ node: MediaPlayerNode) {
        let nodeRef: Unmanaged<MediaPlayerNode> = Unmanaged.passRetained(node)
        self.queue.async {
            if let context = self.contextRef?.takeUnretainedValue(), !context.isStopped {
                context.videoRenderer.attachNodeAndRelease(nodeRef)
            } else {
                Queue.mainQueue().async {
                    nodeRef.release()
                }
            }
        }
    }
}

