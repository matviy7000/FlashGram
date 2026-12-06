import Foundation
import XCTest
import Postbox
import TelegramCore
import GGFeaturesShared
import GGVoiceTranscription

/// Exercises the registered preparation and real Telegram preservation merge, both
/// directly and through Postbox storage and live views with production decoders.
final class GGVoiceMediaAttributeMergeTests: XCTestCase {
    private static let register: Void = {
        initializeAccountManagement()
        GGVoiceShared.register()
    }()

    override class func setUp() {
        super.setUp()
        if Thread.isMainThread {
            let _ = self.register
        } else {
            DispatchQueue.main.sync { let _ = self.register }
        }
    }

    private enum Kind: Equatable {
        case voice
        case round
        case audio
    }

    private func file(id: Int64 = 1, resourceId: Int64 = 10, kind: Kind = .voice, accessHash: Int64 = 100) -> TelegramMediaFile {
        let attributes: [TelegramMediaFileAttribute]
        switch kind {
        case .voice, .audio:
            attributes = [.Audio(isVoice: kind == .voice, duration: 2, title: nil, performer: nil, waveform: nil)]
        case .round:
            attributes = [.Video(duration: 2, size: PixelDimensions(width: 240, height: 240), flags: [.instantRoundVideo], preloadSize: nil, coverTime: nil, videoCodec: nil)]
        }
        return TelegramMediaFile(
            fileId: MediaId(namespace: Namespaces.Media.CloudFile, id: id),
            partialReference: nil,
            resource: CloudDocumentMediaResource(datacenterId: 1, fileId: resourceId, accessHash: accessHash, size: 100, fileReference: Data([1]), fileName: nil),
            previewRepresentations: [],
            videoThumbnails: [],
            immediateThumbnailData: nil,
            mimeType: kind == .round ? "video/mp4" : "audio/ogg",
            size: 100,
            attributes: attributes,
            alternativeRepresentations: []
        )
    }

    private func localData(caption: String = "hello", requestId: String? = "job") throws -> [String: CodableEntry] {
        let text = "Привіт"
        return [
            GGVoiceDerivedDataKeys.originalTranscript: try XCTUnwrap(CodableEntry(GGVoiceOriginalTranscript(text: text, localeIdentifier: "uk"))),
            GGVoiceDerivedDataKeys.words: try XCTUnwrap(CodableEntry(GGTranscriptionWords(textLength: text.utf16.count, words: [GGTranscriptionWord(location: 0, length: text.utf16.count, start: 0, duration: 1)], originalText: text))),
            GGVoiceDerivedDataKeys.autoCaption: try XCTUnwrap(CodableEntry(GGVoiceAutoCaptionMark(text: caption, requestId: requestId)))
        ]
    }

    private func transcription(id: Int64 = 1, text: String = "Привіт", didRate: Bool = true) -> AudioTranscriptionMessageAttribute {
        return AudioTranscriptionMessageAttribute(id: id, text: text, isPending: false, didRate: didRate, error: nil)
    }

    private func merge(previousMedia: [Media], updatedMedia: [Media], text: String = "hello", previous: [MessageAttribute], incoming: [MessageAttribute] = []) throws -> [MessageAttribute] {
        var previous = previous
        var updated = incoming
        let prepare = try XCTUnwrap(telegramPostboxSeedConfiguration.prepareMessageAttributeMerge)
        prepare(MessageAttributeMergeContext(previousMedia: previousMedia, updatedMedia: updatedMedia, updatedText: text), &previous, &updated)
        telegramPostboxSeedConfiguration.mergeMessageAttributes(previous, &updated)
        return updated
    }

    private func derived(_ attributes: [MessageAttribute]) throws -> [String: CodableEntry] {
        XCTAssertEqual(attributes.filter { $0 is DerivedDataMessageAttribute }.count, 1)
        return try XCTUnwrap(attributes.first(where: { $0 is DerivedDataMessageAttribute }) as? DerivedDataMessageAttribute).data
    }

    private func assertNoVoiceData(_ attributes: [MessageAttribute], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(attributes.contains { $0 is AudioTranscriptionMessageAttribute }, file: file, line: line)
        for attribute in attributes {
            if let derived = attribute as? DerivedDataMessageAttribute {
                for key in [GGVoiceDerivedDataKeys.originalTranscript, GGVoiceDerivedDataKeys.words, GGVoiceDerivedDataKeys.autoCaption] {
                    XCTAssertNil(derived.data[key], file: file, line: line)
                }
            }
        }
    }

    func testUnchangedVoiceAndRoundCaptionPreserveOriginalTimingsAndRatedTranscription() throws {
        let data = try self.localData()
        let oldTranscription = self.transcription()
        for kind in [Kind.voice, .round] {
            let updated = try self.merge(previousMedia: [self.file(kind: kind)], updatedMedia: [self.file(kind: kind, accessHash: 200)], text: "user caption", previous: [oldTranscription, DerivedDataMessageAttribute(data: data)], incoming: [EditedMessageAttribute(date: 2, isHidden: false)])
            XCTAssertEqual(try self.derived(updated), data)
            XCTAssertEqual(updated.first(where: { $0 is AudioTranscriptionMessageAttribute }) as? AudioTranscriptionMessageAttribute, oldTranscription)
            XCTAssertEqual((updated.first(where: { $0 is EditedMessageAttribute }) as? EditedMessageAttribute)?.isHidden, false)
        }
    }

    func testAutomaticCaptionHidesOnlyByteExactTextIncludingLegacyMarks() throws {
        let caption = "caf\u{00e9}"
        let equivalent = "cafe\u{0301}"
        XCTAssertEqual(caption, equivalent, "Swift equality alone is not a byte-exact caption guard")
        for requestId in [String?.none, "job"] {
            let previous: [MessageAttribute] = [DerivedDataMessageAttribute(data: try self.localData(caption: caption, requestId: requestId))]
            for text in [caption, equivalent, caption + " "] {
                let updated = try self.merge(previousMedia: [self.file()], updatedMedia: [self.file()], text: text, previous: previous, incoming: [EditedMessageAttribute(date: 3, isHidden: false)])
                let edited = try XCTUnwrap(updated.first(where: { $0 is EditedMessageAttribute }) as? EditedMessageAttribute)
                XCTAssertEqual(edited.isHidden, text.utf8.elementsEqual(caption.utf8))
                XCTAssertEqual(edited.date, 3)
            }
        }
    }

    func testSameEditDateKeepsHiddenMarkButNewUserEditDoesNot() throws {
        let previous: [MessageAttribute] = [DerivedDataMessageAttribute(data: try self.localData()), EditedMessageAttribute(date: 3, isHidden: true)]
        for date in [Int32(3), Int32(4)] {
            let updated = try self.merge(previousMedia: [self.file()], updatedMedia: [self.file()], text: "user caption", previous: previous, incoming: [EditedMessageAttribute(date: date, isHidden: false)])
            XCTAssertEqual((updated.first(where: { $0 is EditedMessageAttribute }) as? EditedMessageAttribute)?.isHidden, date == 3)
        }
    }

    func testReplacementFileIdResourceIdTypeAndRemovalClearAllVoiceMetadata() throws {
        let data = try self.localData()
        for kind in [Kind.voice, .round] {
            let oldFile = self.file(kind: kind)
            let replacements: [[Media]] = [
                [self.file(id: 2, kind: kind)],
                [self.file(resourceId: 20, kind: kind)],
                [self.file(kind: kind == .voice ? .round : .voice)],
                [self.file(kind: .audio)],
                []
            ]
            for media in replacements {
                let updated = try self.merge(previousMedia: [oldFile], updatedMedia: media, previous: [self.transcription(), DerivedDataMessageAttribute(data: data), EditedMessageAttribute(date: 3, isHidden: true)], incoming: [EditedMessageAttribute(date: 3, isHidden: false)])
                self.assertNoVoiceData(updated)
                XCTAssertTrue(try self.derived(updated).isEmpty, "the last removed local entry must stay explicitly cleared")
                XCTAssertEqual((updated.first(where: { $0 is EditedMessageAttribute }) as? EditedMessageAttribute)?.isHidden, false)
            }
        }
    }

    func testCopiedOldTranscriptionIsRemovedByValueNotObjectIdentity() throws {
        let old = self.transcription()
        let encoder = PostboxEncoder()
        old.encode(encoder)
        let copy = AudioTranscriptionMessageAttribute(decoder: PostboxDecoder(buffer: encoder.makeReadBufferAndReset()))
        XCTAssertFalse(old === copy)
        XCTAssertEqual(old, copy)
        let data = try self.localData()
        let updated = try self.merge(previousMedia: [self.file()], updatedMedia: [self.file(resourceId: 20)], previous: [old, DerivedDataMessageAttribute(data: data)], incoming: [copy, DerivedDataMessageAttribute(data: data)])
        self.assertNoVoiceData(updated)
        XCTAssertTrue(try self.derived(updated).isEmpty)
    }

    func testDistinctIncomingTranscriptionNeverInheritsOldDidRateOrLocalTimings() throws {
        let old = self.transcription()
        // Even the same text belongs to new audio when an explicitly different transcript arrives.
        let incoming = self.transcription(id: 2, didRate: false)
        let data = try self.localData()
        let updated = try self.merge(previousMedia: [self.file()], updatedMedia: [self.file(id: 2)], previous: [old, DerivedDataMessageAttribute(data: data)], incoming: [incoming, DerivedDataMessageAttribute(data: data)])
        XCTAssertEqual(updated.first(where: { $0 is AudioTranscriptionMessageAttribute }) as? AudioTranscriptionMessageAttribute, incoming)
        XCTAssertTrue(try self.derived(updated).isEmpty)
    }

    func testReplacementPreservesUnrelatedDerivedEntriesWhenIncomingOmitsThem() throws {
        let other = try XCTUnwrap(CodableEntry("unrelated"))
        var data = try self.localData()
        data["other"] = other
        let updated = try self.merge(previousMedia: [self.file()], updatedMedia: [], previous: [self.transcription(), DerivedDataMessageAttribute(data: data)])
        self.assertNoVoiceData(updated)
        XCTAssertEqual(try self.derived(updated), ["other": other])
    }

    func testStrippingCopiedVoiceDataDoesNotAccidentallyClearOtherZones() throws {
        let other = try XCTUnwrap(CodableEntry("stored"))
        let incomingOther = try XCTUnwrap(CodableEntry("incoming"))
        let data = try self.localData()
        var storedData = data
        storedData["other"] = other
        for overridesOther in [false, true] {
            var incomingData = data
            if overridesOther { incomingData["other"] = incomingOther }
            let updated = try self.merge(previousMedia: [self.file()], updatedMedia: [self.file(id: 2)], previous: [DerivedDataMessageAttribute(data: storedData)], incoming: [DerivedDataMessageAttribute(data: incomingData)])
            self.assertNoVoiceData(updated)
            XCTAssertEqual(try self.derived(updated), ["other": overridesOther ? incomingOther : other])
        }
    }

    func testExplicitlyEmptyIncomingDerivedAttributeStillClearsAllZones() throws {
        var data = try self.localData()
        data["other"] = try XCTUnwrap(CodableEntry("stored"))
        for media in [[self.file()], [self.file(id: 2)]] {
            let updated = try self.merge(previousMedia: [self.file()], updatedMedia: media, previous: [DerivedDataMessageAttribute(data: data)], incoming: [DerivedDataMessageAttribute(data: [:])])
            XCTAssertTrue(try self.derived(updated).isEmpty)
        }
    }

    func testLegacyTranscriptionWithoutLocalDerivedDataRemainsReadableUntilMediaChanges() throws {
        let legacy = self.transcription()
        let preserved = try self.merge(previousMedia: [self.file()], updatedMedia: [self.file()], previous: [legacy])
        XCTAssertEqual(preserved.first as? AudioTranscriptionMessageAttribute, legacy)
        let replaced = try self.merge(previousMedia: [self.file()], updatedMedia: [], previous: [legacy])
        XCTAssertTrue(replaced.isEmpty)
    }

    func testNonVoiceMessagesAreNotChangedByVoicePreparation() throws {
        let data = try self.localData()
        let old = self.transcription()
        let updated = try self.merge(previousMedia: [self.file(kind: .audio)], updatedMedia: [], previous: [old, DerivedDataMessageAttribute(data: data)])
        XCTAssertEqual(try self.derived(updated), data)
        XCTAssertEqual(updated.first(where: { $0 is AudioTranscriptionMessageAttribute }) as? AudioTranscriptionMessageAttribute, old)
    }

    private func storedMessage(_ id: MessageId, media: [Media], attributes: [MessageAttribute], timestamp: Int32? = nil) -> StoreMessage {
        return StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: timestamp ?? (1000 + id.id), flags: [], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: nil, text: "hello", attributes: attributes, media: media)
    }

    private func makePostboxFixture() -> PostboxFixture {
        // Keep the fixture's small namespace/hole configuration, but use precisely
        // the same registered preparation, identity gate and preservation as the app.
        return PostboxFixture(name: "VoiceMediaStorage", seedConfiguration: MessageHistoryTableFixture.makeSeedConfiguration(
            mergeMessageAttributes: telegramPostboxSeedConfiguration.mergeMessageAttributes,
            prepareMessageAttributeMerge: telegramPostboxSeedConfiguration.prepareMessageAttributeMerge,
            mediaUpdateRequiresAttributeMerge: telegramPostboxSeedConfiguration.mediaUpdateRequiresAttributeMerge
        ))
    }

    private func checkStoredMediaInvalidation(shared: Bool, remove: Bool) throws {
        for kind in [Kind.voice, .round] {
            let replacements: [Media?] = remove ? [nil] : [
                self.file(id: 2, kind: kind),
                self.file(resourceId: 20, kind: kind),
                self.file(kind: kind == .voice ? .round : .voice),
                self.file(kind: .audio)
            ]
            for replacement in replacements {
                for retainsOtherZone in [false, true] {
                    let fixture = self.makePostboxFixture()
                    defer { fixture.close() }
                    let first = MessageHistoryTableFixture.messageId(peer: 100, id: 1)
                    let owners = shared ? [first, MessageHistoryTableFixture.messageId(peer: 101, id: 2)] : [first]
                    let unrelated = MessageHistoryTableFixture.messageId(peer: 102, id: 3)
                    let oldFile = self.file(kind: kind)
                    var data = try self.localData()
                    let other = try XCTUnwrap(CodableEntry("other-zone"))
                    if retainsOtherZone { data["other"] = other }
                    let oldTranscription = self.transcription()
                    let attributes: [MessageAttribute] = [oldTranscription, DerivedDataMessageAttribute(data: data)]
                    let messages = owners.map { self.storedMessage($0, media: [oldFile], attributes: attributes) } + [self.storedMessage(unrelated, media: [self.file(id: 99, resourceId: 99, kind: kind)], attributes: attributes)]
                    let _ = try XCTUnwrap(fixture.transaction { transaction in
                        return transaction.addMessages(messages, location: .Random)
                    })
                    let single = fixture.observeMessage(first)
                    let multiple = fixture.observe(.messages(Set(owners + [unrelated])), as: MessagesView.self)
                    let initial = try XCTUnwrap(multiple.waitForValues(count: 1).last).messages
                    single.waitForValues(count: 1)
                    XCTAssertEqual(initial.count, owners.count + 1)
                    for id in owners {
                        let stored = try XCTUnwrap(initial[id])
                        XCTAssertEqual(try self.derived(stored.attributes), data, "the real Postbox codec must retain the original and timings")
                        XCTAssertEqual(stored.attributes.first(where: { $0 is AudioTranscriptionMessageAttribute }) as? AudioTranscriptionMessageAttribute, oldTranscription)
                    }

                    let _ = try XCTUnwrap(fixture.transaction { transaction in
                        return transaction.updateMedia(oldFile.fileId, update: self.file(kind: kind, accessHash: 200))
                    })
                    let metadata = try XCTUnwrap(multiple.waitForValues(count: 2).last).messages
                    let metadataSingle = try XCTUnwrap(single.waitForValues(count: 2).last?.message)
                    XCTAssertEqual(try self.derived(metadataSingle.attributes), data)
                    for id in owners {
                        let stored = try XCTUnwrap(metadata[id])
                        XCTAssertEqual(try self.derived(stored.attributes), data)
                        XCTAssertEqual(stored.attributes.first(where: { $0 is AudioTranscriptionMessageAttribute }) as? AudioTranscriptionMessageAttribute, oldTranscription)
                        XCTAssertEqual(stored.stableVersion, try XCTUnwrap(initial[id]).stableVersion + (shared ? 0 : 1))
                        XCTAssertTrue(try XCTUnwrap(stored.media.first).isEqual(to: self.file(kind: kind, accessHash: 200)))
                    }

                    let _ = try XCTUnwrap(fixture.transaction { transaction in
                        return transaction.updateMedia(oldFile.fileId, update: replacement)
                    })
                    let final = try XCTUnwrap(multiple.waitForValues(count: 3).last).messages
                    let finalSingle = try XCTUnwrap(single.waitForValues(count: 3).last?.message)
                    self.assertNoVoiceData(finalSingle.attributes)
                    XCTAssertEqual(try self.derived(finalSingle.attributes), retainsOtherZone ? ["other": other] : [:])
                    for id in owners {
                        let stored = try XCTUnwrap(final[id])
                        self.assertNoVoiceData(stored.attributes)
                        XCTAssertEqual(try self.derived(stored.attributes), retainsOtherZone ? ["other": other] : [:])
                        XCTAssertEqual(stored.stableId, try XCTUnwrap(initial[id]).stableId)
                        XCTAssertEqual(stored.stableVersion, try XCTUnwrap(metadata[id]).stableVersion + 1)
                        XCTAssertEqual(stored.media.count, remove ? 0 : 1)
                        if let replacement { XCTAssertTrue(try XCTUnwrap(stored.media.first).isEqual(to: replacement)) }
                    }
                    let unaffected = try XCTUnwrap(final[unrelated])
                    XCTAssertEqual(try self.derived(unaffected.attributes), data)
                    XCTAssertEqual(unaffected.attributes.first(where: { $0 is AudioTranscriptionMessageAttribute }) as? AudioTranscriptionMessageAttribute, oldTranscription)
                    XCTAssertEqual(unaffected.stableVersion, try XCTUnwrap(initial[unrelated]).stableVersion)
                }
            }
        }
    }

    func testPostboxEmbeddedVoiceAndRoundReplacementClearsOriginalTimingsAndTranscription() throws {
        try self.checkStoredMediaInvalidation(shared: false, remove: false)
    }

    func testPostboxEmbeddedVoiceAndRoundRemovalClearsOriginalTimingsAndTranscription() throws {
        try self.checkStoredMediaInvalidation(shared: false, remove: true)
    }

    func testPostboxSharedVoiceAndRoundReplacementClearsEveryPeerAndLiveView() throws {
        try self.checkStoredMediaInvalidation(shared: true, remove: false)
    }

    func testPostboxSharedVoiceAndRoundRemovalClearsEveryPeerAndLiveView() throws {
        try self.checkStoredMediaInvalidation(shared: true, remove: true)
    }
}
