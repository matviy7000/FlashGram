import Foundation
import XCTest
import TelegramCore
import AccountContext
import TextFormat

final class GGReplyTemplateInsertionTests: XCTestCase {
    func testEmptyAndPlainDraftsPlaceCaretAtTheEnd() {
        let empty = GGReplyTemplateInsertion.inserting("reply", into: ChatTextInputState())
        XCTAssertEqual(empty.content.plainText, "reply")
        XCTAssertEqual(empty.selectionRange, 5 ..< 5)
        let original = ChatTextInputState(inputText: NSAttributedString(string: "draft"), selectionRange: 0 ..< 0)
        let result = GGReplyTemplateInsertion.inserting("reply", into: original)
        XCTAssertEqual(result.content.plainText, "draft\nreply")
        XCTAssertEqual(result.content.blocks.first, original.content.blocks.first)
        XCTAssertEqual(result.selectionRange, 11 ..< 11)
        XCTAssertEqual(original.content.plainText, "draft", "the immutable original is an undo snapshot")
    }

    func testPreservesHeadingsListsCodeQuotesAndOffAxisContent() {
        let blocks: [ChatInputBlock] = [
            .paragraph(ChatInputParagraph(style: .heading1, runs: [ChatInputRun(text: "heading")])),
            .paragraph(ChatInputParagraph(list: ChatInputListMembership(marker: .bullet, level: 1), runs: [ChatInputRun(text: "item")])),
            .code(ChatInputCode(language: "swift", runs: [ChatInputRun(text: "code")])),
            .blockQuote(ChatInputBlockQuote(content: chatInputContent(from: NSAttributedString(string: "quote")), collapsed: true)),
            .media(ChatInputMedia(items: [])),
            .table(ChatInputTable()),
            .paragraph(ChatInputParagraph(style: .heading2)),
            .code(ChatInputCode())
        ]
        for block in blocks {
            let content = ChatInputContent(blocks: [block])
            let original = ChatTextInputState(content: content, selectionRange: 0 ..< 0)
            let result = GGReplyTemplateInsertion.inserting("reply", into: original)
            XCTAssertEqual(result.content.blocks.first, block)
            XCTAssertEqual(result.content.blocks.count, 2)
            XCTAssertEqual(result.selectionRange, result.content.length ..< result.content.length)
        }
    }

    func testUsesOneEmptyBodyLineAndPreservesIntentionalBlankLines() {
        let original = ChatTextInputState(inputText: NSAttributedString(string: "draft\n\n"), selectionRange: 0 ..< 0)
        let result = GGReplyTemplateInsertion.inserting("first\n\nsecond\n", into: original)
        XCTAssertEqual(result.content.plainText, "draft\n\nfirst\n\nsecond\n")
        XCTAssertEqual(result.selectionRange, result.content.length ..< result.content.length)
        XCTAssertEqual(GGReplyTemplateInsertion.inserting("", into: original), original)
    }

    func testDraftGuardDetectsCaretAndStructureChangesWithTheSameFlatText() {
        let original = ChatTextInputState(inputText: NSAttributedString(string: "same"), selectionRange: 4 ..< 4)
        let caretMoved = ChatTextInputState(content: original.content, selectionRange: 0 ..< 0)
        let heading = ChatTextInputState(content: ChatInputContent(blocks: [
            .paragraph(ChatInputParagraph(style: .heading1, runs: [ChatInputRun(text: "same")]))
        ]), selectionRange: 4 ..< 4)
        XCTAssertEqual(original.inputText.string, heading.inputText.string)
        XCTAssertFalse(GGDraftGuard.isCurrent(original: original, current: caretMoved))
        XCTAssertFalse(GGDraftGuard.isCurrent(original: original, current: heading))
        XCTAssertFalse(GGDraftGuard.isCurrent(original: original, current: nil))
    }
}
