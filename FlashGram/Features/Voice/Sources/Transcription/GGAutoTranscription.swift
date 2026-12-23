import Foundation
import UIKit
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import TelegramPresentationData
import UndoUI
import GGCore
import GGFeaturesShared
import GGVoiceTranscription

/// «Авторасшифровка своих»: after an own voice message (and, if switched on, an own round video)
/// without a caption has been delivered, it is transcribed and the text becomes its caption in the chosen
/// format, translated if asked.
///
/// Account-level, not tied to an open chat: `GGOutgoingHooks.didEnqueue` says in which chats something
/// was sent, the pending-message manager of that account reports deliveries there. One job at a time,
/// deduplicated by message id, with limits: up to 5 minutes of audio, not in Low Power Mode, not while the
/// device is hot. Recognition is Telegram's, on the device or on the server, as its settings say.
final class GGAutoTranscription {
    static let shared = GGAutoTranscription()

    static let maximumDuration: Double = 5.0 * 60.0
    private static let watchLifetime: Double = 15.0 * 60.0
    private static let maximumQueue = 20

    private struct ChatKey: Hashable {
        let account: AccountRecordId
        let peerId: PeerId
    }

    private final class Watcher {
        let disposable: Disposable
        var expiresAt: Double

        init(disposable: Disposable, expiresAt: Double) {
            self.disposable = disposable
            self.expiresAt = expiresAt
        }
    }

    private struct Job: Hashable {
        let account: AccountRecordId
        let messageId: MessageId
    }

    private var watchers: [ChatKey: Watcher] = [:]
    private var queue: [Job] = []
    private var queued = Set<Job>()
    private var finished: [Job] = []
    private var finishedSet = Set<Job>()
    private var current: Job?
    private let jobDisposable = MetaDisposable()

    private init() {
    }

    static func register() {
        GGOutgoingHooks.didEnqueue.register({ context, ids in
            // Called after the messages are stored; only a cheap check here, the rest on the main queue.
            guard GGVoiceSettings.autoTranscribe.value, ids.contains(where: { $0 != nil }) else {
                return
            }
            let account = context.account.id
            let peerId = context.peerId
            Queue.mainQueue().async {
                GGAutoTranscription.shared.watch(account: account, peerId: peerId)
            }
        }, order: 500)
    }

    // MARK: Watching deliveries

    private func watch(account: AccountRecordId, peerId: PeerId) {
        guard let context = GGVoiceAccounts.shared.context(for: account) else {
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        self.dropExpiredWatchers(now: now)
        let key = ChatKey(account: account, peerId: peerId)
        if let watcher = self.watchers[key] {
            watcher.expiresAt = now + GGAutoTranscription.watchLifetime
            return
        }
        let disposable = (context.account.pendingMessageManager.deliveredMessageEvents(peerId: peerId)
        |> deliverOnMainQueue).start(next: { [weak self] events in
            guard let self else {
                return
            }
            for event in events where event.id.namespace == Namespaces.Message.Cloud {
                self.consider(account: account, messageId: event.id)
            }
        })
        self.watchers[key] = Watcher(disposable: disposable, expiresAt: now + GGAutoTranscription.watchLifetime)
    }

    private func dropExpiredWatchers(now: Double) {
        for (key, watcher) in self.watchers where watcher.expiresAt < now {
            watcher.disposable.dispose()
            self.watchers.removeValue(forKey: key)
        }
    }

    // MARK: Queue

    private func consider(account: AccountRecordId, messageId: MessageId) {
        guard GGVoiceSettings.autoTranscribe.value else {
            return
        }
        let job = Job(account: account, messageId: messageId)
        if self.queued.contains(job) || self.finishedSet.contains(job) || self.current == job {
            return
        }
        if self.queue.count >= GGAutoTranscription.maximumQueue {
            return
        }
        self.queued.insert(job)
        self.queue.append(job)
        self.runNext()
    }

    private func markFinished(_ job: Job) {
        if self.finishedSet.insert(job).inserted {
            self.finished.append(job)
            if self.finished.count > 500 {
                let removed = self.finished.removeFirst()
                self.finishedSet.remove(removed)
            }
        }
    }

    private func runNext() {
        if self.current != nil || self.queue.isEmpty {
            return
        }
        let job = self.queue.removeFirst()
        self.queued.remove(job)
        guard let context = GGVoiceAccounts.shared.context(for: job.account) else {
            self.markFinished(job)
            self.runNext()
            return
        }
        self.current = job
        // Install the slot BEFORE start: a synchronous next/completion can start the following job.
        // Assigning this start's returned disposable directly would then dispose that following job.
        let request = MetaDisposable()
        self.jobDisposable.set(request)
        request.set((GGAutoTranscription.process(context: context, messageId: job.messageId)
        |> deliverOnMainQueue).start(next: { [weak self] outcome in
            guard let self, self.current == job else { return }
            if case .translationFailed = outcome {
                GGAutoTranscription.presentTranslationFailure(context: context)
            }
            self.jobFinished(job)
        }, completed: { [weak self] in
            self?.jobFinished(job)
        }))
    }

    private func jobFinished(_ job: Job) {
        guard self.current == job else {
            return
        }
        self.current = nil
        self.jobDisposable.set(nil)
        self.markFinished(job)
        self.runNext()
    }

    // MARK: One message

    private enum Outcome {
        case done
        case skipped
        case translationFailed
    }

    private static func eligibleFile(_ message: Message, accountPeerId: PeerId) -> TelegramMediaFile? {
        if message.flags.contains(.Incoming) || message.author?.id != accountPeerId {
            return nil
        }
        if !message.text.isEmpty {
            return nil
        }
        guard let file = GGVoiceTranscription.transcribableFile(in: message) else {
            return nil
        }
        if file.isInstantVideo && !GGVoiceSettings.autoTranscribeRoundVideos.value {
            return nil
        }
        var duration: Double = 0.0
        for attribute in file.attributes {
            switch attribute {
            case let .Audio(_, value, _, _, _):
                duration = Double(value)
            case let .Video(value, _, _, _, _, _):
                duration = value
            default:
                break
            }
        }
        if !duration.isFinite || duration <= 0.0 || duration > GGAutoTranscription.maximumDuration {
            return nil
        }
        return file
    }

    private static func deviceAllowsWork() -> Bool {
        if ProcessInfo.processInfo.isLowPowerModeEnabled {
            return false
        }
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical:
            return false
        default:
            return true
        }
    }

    private static func process(context: AccountContext, messageId: MessageId) -> Signal<Outcome, NoError> {
        let accountPeerId = context.account.peerId
        return context.engine.data.get(TelegramEngine.EngineData.Item.Messages.Message(id: messageId))
        |> mapToSignal { message -> Signal<Outcome, NoError> in
            guard let message = message?._asMessage(), let _ = GGAutoTranscription.eligibleFile(message, accountPeerId: accountPeerId), GGAutoTranscription.deviceAllowsWork() else {
                return .single(.skipped)
            }
            return GGAutoTranscription.transcribedText(context: context, message: message)
            |> mapToSignal { text -> Signal<Outcome, NoError> in
                guard let text, !text.isEmpty else {
                    return .single(.skipped)
                }
                return GGAutoTranscription.translatedIfNeeded(context: context, text: text)
                |> mapToSignal { finalText, translationFailed -> Signal<Outcome, NoError> in
                    return GGAutoTranscription.applyCaption(context: context, original: message, text: finalText)
                    |> map { applied -> Outcome in
                        if !applied {
                            return .skipped
                        }
                        return translationFailed ? .translationFailed : .done
                    }
                }
            }
        }
    }

    /// Waits for Telegram's final transcript. Translation only affects the caption.
    private static func transcribedText(context: AccountContext, message: Message) -> Signal<String?, NoError> {
        let messageId = message.id
        let readBack: Signal<String?, NoError> = context.engine.data.subscribe(TelegramEngine.EngineData.Item.Messages.Message(id: messageId))
        |> mapToSignal { value -> Signal<String?, NoError> in
            guard let current = value?._asMessage(), GGVoiceTranscription.sameMedia(message, current) else {
                return .single(nil)
            }
            guard let attribute = current.attributes.compactMap({ $0 as? AudioTranscriptionMessageAttribute }).first,
                  !attribute.isPending else { return .complete() }
            return .single(attribute.error == nil && !attribute.text.isEmpty ? attribute.text : nil)
        }
        |> take(1)
        |> timeout(30, queue: .mainQueue(), alternate: .single(nil))
        return GGVoiceTranscription.transcribe(context: context, message: message)
        |> mapToSignal { outcome -> Signal<String?, NoError> in
            switch outcome {
            case .stored:
                return readBack
            case .failed, .cancelled:
                return .single(nil)
            }
        }
    }

    /// Translated text and whether a translation was asked for and failed (then the original is used,
    /// and the user is told — never silently).
    private static func translatedIfNeeded(context: AccountContext, text: String) -> Signal<(String, Bool), NoError> {
        guard GGVoiceSettings.autoTranscribeTranslate.value else {
            return .single((text, false))
        }
        var language = GGVoiceSettings.autoTranscribeLanguage.value
        if language.isEmpty {
            language = context.sharedContext.currentPresentationData.with({ $0 }).strings.baseLanguageCode
        }
        if language.hasSuffix("-raw") { language = String(language.dropLast(4)) }
        return context.engine.messages.translate(text: text, toLang: language)
        |> timeout(120.0, queue: Queue.mainQueue(), alternate: .fail(.generic))
        |> map { result -> (String, Bool) in
            if let result, !result.0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, result.0.utf8.count <= 1024 * 1024 {
                return (result.0, false)
            }
            return (text, true)
        }
        |> `catch` { _ -> Signal<(String, Bool), NoError> in
            return .single((text, true))
        }
        |> then(.single((text, true)))
        |> take(1)
    }

    private static func entities(for text: String) -> [MessageTextEntity] {
        let length = (text as NSString).length
        guard length > 0, let format = GGTranscriptionFormat(rawValue: GGVoiceSettings.autoTranscribeFormat.value) else {
            return []
        }
        let type: MessageTextEntityType
        switch format {
        case .plain:
            return []
        case .quote:
            type = .BlockQuote(isCollapsed: false)
        case .bold:
            type = .Bold
        case .italic:
            type = .Italic
        case .underline:
            type = .Underline
        case .strikethrough:
            type = .Strikethrough
        case .monospace:
            type = .Code
        case .spoiler:
            type = .Spoiler
        }
        return [MessageTextEntity(range: 0 ..< length, type: type)]
    }

    /// Marks only the latest unchanged, still-captionless media. Rechecks inside the edit transaction;
    /// Telegram has no server-side CAS, so a later remote edit cannot be made atomic with this request.
    /// A failed/timed-out/no-result edit removes only this job's mark.
    private static func applyCaption(context: AccountContext, original: Message, text: String) -> Signal<Bool, NoError> {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            text.utf8.count <= 1024 * 1024,
            let mark = CodableEntry(GGVoiceAutoCaptionMark(text: text, requestId: UUID().uuidString)) else { return .single(false) }
        let messageId = original.id
        let entities = GGAutoTranscription.entities(for: text)
        let engine = context.engine
        return Signal { subscriber in
            let lifetime = GGVoiceCaptionLifetime(cleanup: {
                // Postbox mutations already queued at disposal still run. This cleanup is queued behind
                // them, and late installation checks lifetime.isActive inside its own transaction.
                let _ = GGAutoTranscription.setCaptionMark(context: context, original: original, mark: mark, install: false).start()
            })
            let request = MetaDisposable()
            request.set((GGAutoTranscription.setCaptionMark(context: context, original: original, mark: mark, install: true, canInstall: { lifetime.isActive })
            |> mapToSignal { installed -> Signal<Bool, NoError> in
                guard installed, lifetime.isActive else { return .single(false) }
                return engine.messages.requestEditMessage(messageId: messageId, text: text, media: .keep, entities: entities.isEmpty ? nil : TextEntitiesMessageAttribute(entities: entities), richText: nil, inlineStickers: [:], applyCondition: { current in
                    guard lifetime.isActive, GGVoiceSettings.autoTranscribe.value,
                        self.eligibleFile(current, accountPeerId: context.account.peerId) != nil,
                        GGVoiceTranscription.sameMedia(original, current) else { return false }
                    let data = (current.attributes.first(where: { $0 is DerivedDataMessageAttribute }) as? DerivedDataMessageAttribute)?.data
                    return data?[GGVoiceDerivedDataKeys.autoCaption] == mark
                })
                |> timeout(120.0, queue: Queue.mainQueue(), alternate: .fail(.generic))
                |> map { result -> Bool? in
                    if case let .done(value) = result {
                        return value
                    }
                    return nil
                }
                |> filter { $0 != nil }
                |> map { $0 ?? false }
                |> take(1)
                |> `catch` { _ -> Signal<Bool, NoError> in
                    return .single(false)
                }
                |> then(.single(false))
                |> take(1)
            }).start(next: { applied in
                lifetime.finish(applied: applied)
                subscriber.putNext(applied)
            }, completed: { subscriber.putCompletion() }))
            return ActionDisposable {
                lifetime.finish(applied: false)
                request.dispose()
            }
        }
    }

    private static func setCaptionMark(context: AccountContext, original: Message, mark: CodableEntry, install: Bool, canInstall: @escaping () -> Bool = { true }) -> Signal<Bool, NoError> {
        return context.account.postbox.transaction { transaction -> Bool in
            var changed = false
            transaction.updateMessage(original.id, update: { current in
                if install {
                    guard canInstall(), GGVoiceSettings.autoTranscribe.value,
                        GGVoiceTranscription.sameMedia(original, current),
                        self.eligibleFile(current, accountPeerId: context.account.peerId) != nil else { return .skip }
                }
                guard let attributes = GGVoiceCaptionMarkAttributes.updated(current.attributes, mark: mark, install: install) else { return .skip }
                changed = true
                return .update(StoreMessage(id: current.id, customStableId: nil, globallyUniqueId: current.globallyUniqueId, groupingKey: current.groupingKey, threadId: current.threadId, timestamp: current.timestamp, flags: StoreMessageFlags(current.flags), tags: current.tags, globalTags: current.globalTags, localTags: current.localTags, forwardInfo: current.forwardInfo.flatMap(StoreMessageForwardInfo.init), authorId: current.author?.id, text: current.text, attributes: attributes, media: current.media))
            })
            return changed
        }
    }

    private static func presentTranslationFailure(context: AccountContext) {
        guard UIApplication.shared.applicationState == .active else {
            return
        }
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let controller = UndoOverlayController(presentationData: presentationData, content: .info(title: nil, text: GGStrings.Voice.AutoTranscribe.translationFailed, timeout: nil, customUndoText: nil), elevatedLayout: false, position: .top, animateInAsReplacement: false, action: { _ in return false })
        context.sharedContext.mainWindow?.presentInGlobalOverlay(controller)
    }
}

/// The caption formats of the auto-transcription.
enum GGTranscriptionFormat: String, CaseIterable {
    case plain
    case quote
    case bold
    case italic
    case underline
    case strikethrough
    case monospace
    case spoiler

    var title: String {
        switch self {
        case .plain:
            return GGStrings.Voice.Format.plain
        case .quote:
            return GGStrings.Voice.Format.quote
        case .bold:
            return GGStrings.Voice.Format.bold
        case .italic:
            return GGStrings.Voice.Format.italic
        case .underline:
            return GGStrings.Voice.Format.underline
        case .strikethrough:
            return GGStrings.Voice.Format.strikethrough
        case .monospace:
            return GGStrings.Voice.Format.monospace
        case .spoiler:
            return GGStrings.Voice.Format.spoiler
        }
    }
}
