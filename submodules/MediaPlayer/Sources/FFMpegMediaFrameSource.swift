import Foundation
import SwiftSignalKit
import Postbox
import TelegramCore

private func contextForCurrentThread() -> FFMpegMediaFrameSourceContext? {
    return Thread.current.threadDictionary["FFMpegMediaFrameSourceContext"] as? FFMpegMediaFrameSourceContext
}

public final class FFMpegMediaFrameSource: NSObject, MediaFrameSource {
    private let queue: Queue
    private let postbox: Postbox
    private let userLocation: MediaResourceUserLocation
    private let userContentType: MediaResourceUserContentType
    private let resourceReference: MediaResourceReference
    private let tempFilePath: String?
    private let limitedFileRange: Range<Int64>?
    private let streamable: Bool
    private let isSeekable: Bool
    private let stallDuration: Double
    private let lowWaterDuration: Double
    private let highWaterDuration: Double
    private let video: Bool
    private let preferSoftwareDecoding: Bool
    private let fetchAutomatically: Bool
    private let maximumFetchSize: Int?
    private let storeAfterDownload: (() -> Void)?
    private let isAudioVideoMessage: Bool
    
    private let taskQueue: MediaPlayerThreadTaskQueue
    private let thread: Thread
    private var stopped = false
    
    private let eventSinkBag = Bag<(MediaTrackEvent) -> Void>()
    private var generatingFrames = false
    private var requestedFrameGenerationTimestamp: Double?
    
    @objc private static func threadEntry(_ taskQueue: MediaPlayerThreadTaskQueue) {
        autoreleasepool {
            let context = FFMpegMediaFrameSourceContext(thread: Thread.current, cancellation: taskQueue.cancellation)
            let localStorage = Thread.current.threadDictionary
            localStorage["FFMpegMediaFrameSourceContext"] = context

            taskQueue.loop()
            context.close()
            Thread.current.threadDictionary.removeObject(forKey: "FFMpegMediaFrameSourceContext")
        }
        taskQueue.finishTermination()
    }
   
    public init(queue: Queue, postbox: Postbox, userLocation: MediaResourceUserLocation, userContentType: MediaResourceUserContentType, resourceReference: MediaResourceReference, tempFilePath: String?, limitedFileRange: Range<Int64>?, streamable: Bool, isSeekable: Bool, video: Bool, preferSoftwareDecoding: Bool, fetchAutomatically: Bool, maximumFetchSize: Int? = nil, stallDuration: Double = 1.0, lowWaterDuration: Double = 2.0, highWaterDuration: Double = 3.0, storeAfterDownload: (() -> Void)? = nil, isAudioVideoMessage: Bool = false) {
        self.queue = queue
        self.postbox = postbox
        self.userLocation = userLocation
        self.userContentType = userContentType
        self.resourceReference = resourceReference
        let localPath = tempFilePath ?? (resourceReference.resource as? LocalFileReferenceMediaResource)?.localFilePath
        self.tempFilePath = localPath
        self.limitedFileRange = limitedFileRange
        self.streamable = streamable
        self.isSeekable = isSeekable
        self.video = video
        self.preferSoftwareDecoding = preferSoftwareDecoding
        self.fetchAutomatically = fetchAutomatically
        self.maximumFetchSize = maximumFetchSize
        self.stallDuration = stallDuration
        self.lowWaterDuration = lowWaterDuration
        self.highWaterDuration = highWaterDuration
        self.storeAfterDownload = storeAfterDownload
        self.isAudioVideoMessage = isAudioVideoMessage
        
        let resourceLease = localPath.flatMap { MediaPlayerResourceFile.acquire(path: $0) }
        let taskQueue = MediaPlayerThreadTaskQueue(resourceLease: resourceLease)
        self.taskQueue = taskQueue
        if localPath != nil && resourceLease == nil {
            self.stopped = true
            taskQueue.terminate()
        }
        
        self.thread = Thread(target: FFMpegMediaFrameSource.self, selector: #selector(FFMpegMediaFrameSource.threadEntry(_:)), object: taskQueue)
        super.init()
        self.thread.name = "FFMpegMediaFrameSourceContext"
        self.thread.start()
    }
    
    deinit {
        assert(self.queue.isCurrent())
        
        self.taskQueue.terminate()
    }

    /// Terminal, unlike pause. Completion is delivered on the source's queue
    /// after worker/context cleanup, even if seek results still retain the source.
    public func stop(completion: @escaping () -> Void) {
        assert(self.queue.isCurrent())
        self.stopped = true
        self.requestedFrameGenerationTimestamp = nil
        self.eventSinkBag.removeAll()
        let queue = self.queue
        self.taskQueue.terminate(completion: {
            queue.async(completion)
        })
    }
    
    public func addEventSink(_ f: @escaping (MediaTrackEvent) -> Void) -> Int {
        assert(self.queue.isCurrent())
        
        return self.eventSinkBag.add(f)
    }
    
    public func removeEventSink(_ index: Int) {
        assert(self.queue.isCurrent())
        
        self.eventSinkBag.remove(index)
    }
    
    public func generateFrames(until timestamp: Double, types: [MediaTrackFrameType]) {
        assert(self.queue.isCurrent())
        guard !self.stopped else { return }
        
        if self.requestedFrameGenerationTimestamp == nil || !self.requestedFrameGenerationTimestamp!.isEqual(to: timestamp) {
            self.requestedFrameGenerationTimestamp = timestamp
            
            self.internalGenerateFrames(until: timestamp, types: types)
        }
    }
    
    public func ensureHasFrames(until timestamp: Double) -> Signal<Never, NoError> {
        assert(self.queue.isCurrent())
        
        return Signal { subscriber in
            let cancellation = MediaPlayerReadCancellation()
            let disposable = ActionDisposable { cancellation.cancel() }
            guard !self.stopped else {
                subscriber.putCompletion()
                return disposable
            }
            self.performWithContext { context in
                context.withCancellation(cancellation) {
                    let _ = context.takeFrames(until: timestamp, types: [.audio, .video])
                }
                subscriber.putCompletion()
            }
            return disposable
        }
        |> runOn(self.queue)
    }
    
    private func internalGenerateFrames(until timestamp: Double, types: [MediaTrackFrameType]) {
        if self.stopped || self.generatingFrames {
            return
        }
        
        self.generatingFrames = true
        
        let postbox = self.postbox
        let resourceReference = self.resourceReference
        let tempFilePath = self.tempFilePath
        let limitedFileRange = self.limitedFileRange
        let queue = self.queue
        let streamable = self.streamable
        let isSeekable = self.isSeekable
        let userLocation = self.userLocation
        let video = self.video
        let preferSoftwareDecoding = self.preferSoftwareDecoding
        let fetchAutomatically = self.fetchAutomatically
        let maximumFetchSize = self.maximumFetchSize
        let storeAfterDownload = self.storeAfterDownload
        let isAudioVideoMessage = self.isAudioVideoMessage
        
        self.performWithContext { [weak self] context in
            context.initializeState(postbox: postbox, userLocation: userLocation, resourceReference: resourceReference, tempFilePath: tempFilePath, limitedFileRange: limitedFileRange, streamable: streamable, isSeekable: isSeekable, video: video, preferSoftwareDecoding: preferSoftwareDecoding, fetchAutomatically: fetchAutomatically, maximumFetchSize: maximumFetchSize, storeAfterDownload: storeAfterDownload, isAudioVideoMessage: isAudioVideoMessage)
            
            let (frames, endOfStream) = context.takeFrames(until: timestamp, types: types)
            
            queue.async { [weak self] in
                if let strongSelf = self, !strongSelf.stopped {
                    strongSelf.generatingFrames = false
                    
                    for sink in strongSelf.eventSinkBag.copyItems() {
                        guard !strongSelf.stopped else { break }
                        sink(.frames(frames))
                        if endOfStream && !strongSelf.stopped {
                            sink(.endOfStream)
                        }
                    }
                    
                    if strongSelf.requestedFrameGenerationTimestamp != nil && !strongSelf.requestedFrameGenerationTimestamp!.isEqual(to: timestamp) {
                        strongSelf.internalGenerateFrames(until: strongSelf.requestedFrameGenerationTimestamp!, types: types)
                    }
                }
            }
        }
    }
    
    func performWithContext(_ f: @escaping (FFMpegMediaFrameSourceContext) -> Void) {
        assert(self.queue.isCurrent())
        guard !self.stopped else { return }
        
        taskQueue.enqueue {
            if let context = contextForCurrentThread(), !context.isCancelled {
                f(context)
            }
        }
    }
    
    public func seek(timestamp: Double) -> Signal<QueueLocalObject<MediaFrameSourceSeekResult>, MediaFrameSourceSeekError> {
        assert(self.queue.isCurrent())
        
        return Signal { [self] subscriber in
            let cancellation = MediaPlayerReadCancellation()
            let disposable = ActionDisposable { cancellation.cancel() }
            guard !self.stopped else {
                subscriber.putError(.generic)
                return disposable
            }
            
            let queue = self.queue
            let postbox = self.postbox
            let userLocation = self.userLocation
            let resourceReference = self.resourceReference
            let tempFilePath = self.tempFilePath
            let limitedFileRange = self.limitedFileRange
            let streamable = self.streamable
            let isSeekable = self.isSeekable
            let video = self.video
            let preferSoftwareDecoding = self.preferSoftwareDecoding
            let fetchAutomatically = self.fetchAutomatically
            let maximumFetchSize = self.maximumFetchSize
            let storeAfterDownload = self.storeAfterDownload
            let isAudioVideoMessage = self.isAudioVideoMessage
            
            self.performWithContext { [weak self] context in
                context.withCancellation(cancellation) {
                context.initializeState(postbox: postbox, userLocation: userLocation, resourceReference: resourceReference, tempFilePath: tempFilePath, limitedFileRange: limitedFileRange, streamable: streamable, isSeekable: isSeekable, video: video, preferSoftwareDecoding: preferSoftwareDecoding, fetchAutomatically: fetchAutomatically, maximumFetchSize: maximumFetchSize, storeAfterDownload: storeAfterDownload, isAudioVideoMessage: isAudioVideoMessage)
                
                context.seek(timestamp: timestamp, completed: { streamDescriptionsAndTimestamp in
                    queue.async {
                        if let strongSelf = self, !strongSelf.stopped, !cancellation.isCancelled {
                            if let (streamDescriptions, timestamp) = streamDescriptionsAndTimestamp {
                                strongSelf.requestedFrameGenerationTimestamp = nil
                                subscriber.putNext(QueueLocalObject(queue: queue, generate: {
                                    if let strongSelf = self, !strongSelf.stopped, !cancellation.isCancelled {
                                        var audioBuffer: MediaTrackFrameBuffer?
                                        var videoBuffer: MediaTrackFrameBuffer?
                                        
                                        if let audio = streamDescriptions.audio {
                                            audioBuffer = MediaTrackFrameBuffer(frameSource: strongSelf, decoder: audio.decoder, type: .audio, startTime: audio.startTime, duration: audio.duration, rotationAngle: 0.0, aspect: 1.0, stallDuration: strongSelf.stallDuration, lowWaterDuration: strongSelf.lowWaterDuration, highWaterDuration: strongSelf.highWaterDuration)
                                        }
                                        
                                        var extraDecodedVideoFrames: [MediaTrackFrame] = []
                                        if let video = streamDescriptions.video {
                                            videoBuffer = MediaTrackFrameBuffer(frameSource: strongSelf, decoder: video.decoder, type: .video, startTime: video.startTime, duration: video.duration, rotationAngle: video.rotationAngle, aspect: video.aspect, stallDuration: strongSelf.stallDuration, lowWaterDuration: strongSelf.lowWaterDuration, highWaterDuration: strongSelf.highWaterDuration)
                                            for videoFrame in streamDescriptions.extraVideoFrames {
                                                if !video.decoder.send(frame: videoFrame) {
                                                    break
                                                }
                                            }
                                            while true {
                                                if let decodedFrame = video.decoder.decode() {
                                                    extraDecodedVideoFrames.append(decodedFrame)
                                                } else {
                                                    break
                                                }
                                            }
                                        }
                                        
                                        return MediaFrameSourceSeekResult(buffers: MediaPlaybackBuffers(audioBuffer: audioBuffer, videoBuffer: videoBuffer), extraDecodedVideoFrames: extraDecodedVideoFrames, timestamp: timestamp)
                                    } else {
                                        return MediaFrameSourceSeekResult(buffers: MediaPlaybackBuffers(audioBuffer: nil, videoBuffer: nil), extraDecodedVideoFrames: [], timestamp: timestamp)
                                    }
                                }))
                                subscriber.putCompletion()
                            } else {
                                subscriber.putError(.generic)
                            }
                        } else {
                            subscriber.putError(.generic)
                        }
                    }
                })
                }
            }
            
            return disposable
        }
    }
}
