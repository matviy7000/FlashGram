import Foundation
import TelegramCore
import AccountContext
import TextFormat

/// Append body paragraphs to the live structured draft; no send and no flat reconstruction.
/// The caller applies the transform through updateTextInputStateAndMode (compose/edit undo).
enum GGReplyTemplateInsertion {
    static func inserting(_ template: String, into state: ChatTextInputState) -> ChatTextInputState {
        let added = chatInputContent(from: NSAttributedString(string: template))
        guard !added.isEmpty else {
            return state
        }
        var content = state.content
        // Use an existing empty body line instead of adding an unintended blank separator.
        // Empty headings, lists, code, quotes and off-axis content must never be discarded.
        if case let .paragraph(paragraph)? = content.blocks.last,
            paragraph.style == .body, paragraph.list == nil, paragraph.text.isEmpty,
            paragraph.runs.allSatisfy({ $0.attributes == ChatInputInlineAttributes() }) {
            content.blocks.removeLast()
        }
        content.blocks.append(contentsOf: added.blocks)
        return ChatTextInputState(content: content, selectionRange: content.length ..< content.length)
    }
}
