import Foundation
import CoreMedia
import AVFoundation
import XCTest
import SwiftSignalKit
import TelegramAudio
@testable import UniversalMediaPlayer

// These doubles replace only IO/session boundaries. Tests drive the production
// player, renderer, frame buffer, callback and resource registry.
final class LifecycleAudioSession: ManagedAudioSession {
    var params: [ManagedAudioSessionClientParams] = []
    var holders: [LifecycleSessionHolder] = []
    private var finishNewHolders = false

    func getIsHeadsetPluggedIn() -> Bool { return false }
    func getIsRecordingActive() -> Bool { return false }
    func headsetConnected() -> Signal<Bool, NoError> { return .single(false) }
    func isActive() -> Signal<Bool, NoError> { return .single(false) }
    func isPlaybackActive() -> Signal<Bool, NoError> { return .single(false) }
    func isOtherAudioPlaying() -> Bool { return false }
    func didActivateWithZeroVolume() -> Signal<Void, NoError> { return .never() }
    func push(params: ManagedAudioSessionClientParams) -> Disposable {
        let holder = LifecycleSessionHolder()
        self.params.append(params)
        self.holders.append(holder)
        // Never activate an actual audio session/graph in these deterministic tests.
        if self.finishNewHolders { holder.finish() }
        return holder
    }
    func finishAllHolders() {
        assert(audioPlayerRendererQueue.isCurrent())
        // A failed real-source test can still have a seek reply in flight.
        self.finishNewHolders = true
        for holder in self.holders {
            holder.onDispose = nil
            holder.finish()
        }
    }
    func dropAll() {}
    func applyVoiceChatOutputModeInCurrentAudioSession(outputMode: AudioSessionOutputMode) {}
    func callKitActivatedAudioSession() {}
    func callKitDeactivatedAudioSession() {}
}

final class LifecycleSessionHolder: ManagedAudioSessionDisposable {
    private var completions: [() -> Void] = []
    private var finished = false
    private(set) var disposeCalls = 0
    var onDispose: (() -> Void)?

    func dispose() { self.dispose(completion: {}) }
    func dispose(completion: @escaping () -> Void) {
        assert(audioPlayerRendererQueue.isCurrent())
        if self.finished { completion(); return }
        self.disposeCalls += 1
        self.completions.append(completion)
        self.onDispose?()
    }
    func finish() {
        assert(audioPlayerRendererQueue.isCurrent())
        self.finished = true
        let completions = self.completions
        self.completions = []
        for completion in completions { completion() }
    }
}

private final class LifecycleFrameDecoder: MediaTrackFrameDecoder {
    func send(frame: MediaTrackDecodableFrame) -> Bool { return false }
    func decode() -> MediaTrackFrame? { return nil }
    func takeQueuedFrame() -> MediaTrackFrame? { return nil }
    func takeRemainingFrame() -> MediaTrackFrame? { return nil }
    func reset() {}
    func sendEndToDecoder() -> Bool { return true }
}

final class LifecycleFrameSource: MediaFrameSource {
    let queue: Queue
    private var sinks: [Int: (MediaTrackEvent) -> Void] = [:]
    private var nextSink = 0
    private(set) var subscribers: [Subscriber<QueueLocalObject<MediaFrameSourceSeekResult>, MediaFrameSourceSeekError>] = []
    private var stopCompletions: [() -> Void] = []
    private var stopped = false
    private(set) var stopCalls = 0
    private(set) var seekDisposals = 0
    var acknowledgeStopImmediately = false
    var onStop: (() -> Void)?
    var onSeekStart: (() -> Void)?
    var onSeekDispose: (() -> Void)?

    init(queue: Queue) { self.queue = queue }
    func addEventSink(_ f: @escaping (MediaTrackEvent) -> Void) -> Int {
        self.nextSink += 1
        self.sinks[self.nextSink] = f
        return self.nextSink
    }
    func removeEventSink(_ index: Int) { self.sinks.removeValue(forKey: index) }
    func generateFrames(until timestamp: Double, types: [MediaTrackFrameType]) {}
    func seek(timestamp: Double) -> Signal<QueueLocalObject<MediaFrameSourceSeekResult>, MediaFrameSourceSeekError> {
        return Signal { [self] subscriber in
            self.subscribers.append(subscriber)
            self.onSeekStart?()
            return ActionDisposable { [self] in
                self.seekDisposals += 1
                self.onSeekDispose?()
            }
        }
    }
    func stop(completion: @escaping () -> Void) {
        assert(self.queue.isCurrent())
        self.stopCalls += 1
        if self.stopped { completion(); return }
        self.stopCompletions.append(completion)
        self.onStop?()
        if self.acknowledgeStopImmediately { self.finishStop() }
    }
    func finishStop() {
        assert(self.queue.isCurrent())
        self.stopped = true
        let completions = self.stopCompletions
        self.stopCompletions = []
        for completion in completions { completion() }
    }
    func result(timestamp: Double, duration: Double = 30.0) -> MediaFrameSourceSeekResult {
        assert(self.queue.isCurrent())
        let buffer = MediaTrackFrameBuffer(frameSource: self, decoder: LifecycleFrameDecoder(), type: .video, startTime: .zero, duration: CMTime(seconds: duration, preferredTimescale: 600), rotationAngle: 0.0, aspect: 1.0)
        for sink in Array(self.sinks.values) { sink(.endOfStream) }
        return MediaFrameSourceSeekResult(buffers: MediaPlaybackBuffers(audioBuffer: nil, videoBuffer: buffer), extraDecodedVideoFrames: [], timestamp: CMTime(seconds: timestamp, preferredTimescale: 600))
    }
    func succeed(timestamp: Double, duration: Double = 30.0, resultQueue: Queue? = nil) {
        let result = self.result(timestamp: timestamp, duration: duration)
        let value = QueueLocalObject(queue: resultQueue ?? self.queue, generate: { result })
        self.subscribers.last?.putNext(value)
    }
}

final class LifecyclePlayerHarness {
    let queue = Queue()
    let session = LifecycleAudioSession()
    let status = MediaPlayerValue<MediaPlayerStatus>()
    private(set) var statuses: [MediaPlayerStatus] = []
    private(set) var sources: [LifecycleFrameSource] = []
    var context: MediaPlayerContext!
    var onMakeSource: ((LifecycleFrameSource) -> Void)?
    var onStatus: ((MediaPlayerStatus) -> Void)?
    private var subscription: Disposable?

    init(localFilePath: String? = nil) {
        self.queue.sync {
            self.context = MediaPlayerContext(queue: self.queue, audioSessionManager: self.session, playerStatus: self.status, audioLevelPipe: ValuePipe<Float>(), makeFrameSource: { [unowned self] in
                let source = LifecycleFrameSource(queue: self.queue)
                self.sources.append(source)
                self.onMakeSource?(source)
                return source
            }, localFilePath: localFilePath, video: true, playAutomatically: false, enableSound: false, baseRate: 1.0, playAndRecord: false, soundMuted: false, ambient: false, mixWithOthers: false, keepAudioSessionWhilePaused: false, continuePlayingWithoutSoundOnLostAudioSession: false, isAudioVideoMessage: false)
            self.subscription = self.status.signal.start(next: { [weak self] status in
                guard let self else { return }
                self.statuses.append(status)
                self.onStatus?(status)
            })
        }
    }
    func close() {
        self.queue.sync {
            self.onMakeSource = nil
            self.onStatus = nil
            for source in self.sources {
                source.onStop = nil
                source.onSeekStart = nil
                source.onSeekDispose = nil
            }
            self.context.stop(completion: {})
            for source in self.sources { source.finishStop() }
            self.subscription?.dispose()
            self.subscription = nil
            self.context = nil
            self.sources = []
        }
    }
}

func lifecycleTimebase() -> CMTimebase {
    var timebase: CMTimebase?
    XCTAssertEqual(CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &timebase), noErr)
    return timebase!
}

func lifecycleRenderer(session: MediaPlayerAudioSessionControl = .custom({ _ in EmptyDisposable }), audioPaused: @escaping () -> Void = {}) -> AudioPlayerRendererContext {
    return AudioPlayerRendererContext(controlTimebase: lifecycleTimebase(), audioSession: session, forAudioVideoMessage: false, playAndRecord: false, useVoiceProcessingMode: false, soundMuted: false, ambient: false, mixWithOthers: false, forceAudioToSpeaker: false, baseRate: 1.0, audioLevelPipe: ValuePipe<Float>(), updatedRate: {}, audioPaused: audioPaused)
}

func lifecyclePCMFrame(bytes: Int, sampleIndex: Int64 = 0, value: UInt8 = 0x11) throws -> MediaTrackFrame {
    var description = AudioStreamBasicDescription(mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked, mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
    var format: CMAudioFormatDescription?
    XCTAssertEqual(CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format), noErr)
    var block: CMBlockBuffer?
    XCTAssertEqual(CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block), noErr)
    let data = Data(repeating: value, count: bytes)
    let blockBuffer = try XCTUnwrap(block)
    data.withUnsafeBytes { buffer in
        XCTAssertEqual(CMBlockBufferReplaceDataBytes(with: buffer.baseAddress!, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: bytes), noErr)
    }
    var sample: CMSampleBuffer?
    XCTAssertEqual(CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: blockBuffer, formatDescription: try XCTUnwrap(format), sampleCount: bytes / 4, presentationTimeStamp: CMTime(value: sampleIndex, timescale: 44100), packetDescriptions: nil, sampleBufferOut: &sample), noErr)
    return MediaTrackFrame(type: .audio, sampleBuffer: try XCTUnwrap(sample), resetDecoder: false, decoded: true)
}

func lifecycleRender(id: Int32, frames: Int = 256) -> Data {
    var output = Data(repeating: 0xff, count: frames * 4)
    output.withUnsafeMutableBytes { bytes in
        var buffers = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
        var flags = AudioUnitRenderActionFlags()
        var timestamp = AudioTimeStamp()
        XCTAssertEqual(rendererInputProc(refCon: UnsafeMutableRawPointer(bitPattern: Int(id))!, ioActionFlags: &flags, inTimeStamp: &timestamp, inBusNumber: 0, inNumberFrames: UInt32(frames), ioData: &buffers), noErr)
    }
    return output
}
