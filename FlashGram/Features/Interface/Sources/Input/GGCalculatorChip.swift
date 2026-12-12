import UIKit
import ObjectiveC
import AsyncDisplayKit
import Display
import AccountContext
import ChatTextInputActionButtonsNode
import ChatTextInputPanelNode
import GGCore
import GGHooks

private var ggCalculatorButtonKey: UInt8 = 0

enum GGCalculatorChip {
    static func updateAfterTyping(_ panel: ChatTextInputPanelNode) {
        if self.existingButton(panel.view) != nil ||
            (InterfaceSettings.inputCalculator.value && GGCalculator.result(forComposerText: panel.inputTextState.inputText.string) != nil) {
            panel.requestLayout()
        }
    }

    static func layoutBelow(_ request: GGInputBarAccessoryRequest, offset: CGFloat) -> CGFloat {
        let existing = self.existingButton(request.hostView)
        guard InterfaceSettings.inputCalculator.value, request.isFocused,
              let panel = request.hostView.asyncdisplaykit_node as? ChatTextInputPanelNode,
              let result = GGCalculator.result(forComposerText: panel.inputTextState.inputText.string) else {
            existing?.removeFromSuperview()
            objc_setAssociatedObject(request.hostView, &ggCalculatorButtonKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            return 0
        }
        let button: UIButton
        if let existing {
            button = existing
        } else {
            button = UIButton(type: .system)
            button.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 16.0, weight: .semibold)
            button.layer.cornerRadius = 16.0
            button.layer.cornerCurve = .continuous
            button.addAction(UIAction { [weak panel] _ in
                guard let panel else { return }
                panel.interfaceInteraction?.updateTextInputStateAndMode { state, mode in
                    guard let result = GGCalculator.result(forComposerText: state.inputText.string) else { return (state, mode) }
                    return (state.replacingFlatRange(NSRange(location: 0, length: state.inputText.length), with: result), mode)
                }
                panel.requestLayout()
            }, for: .touchUpInside)
            request.hostView.addSubview(button)
            objc_setAssociatedObject(request.hostView, &ggCalculatorButtonKey, button, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        button.setTitle("= \(result)", for: .normal)
        button.setTitleColor(request.theme.chat.inputPanel.inputTextColor, for: .normal)
        button.backgroundColor = request.theme.chat.inputPanel.panelBackgroundColor
        let height: CGFloat = 32
        let availableWidth = max(0, request.contentFrame.width - 16)
        let width = min(availableWidth, button.sizeThatFits(CGSize(width: availableWidth, height: height)).width + 24)
        let frame = CGRect(x: request.contentFrame.minX + 8, y: request.contentFrame.maxY + offset + 6, width: width, height: height)
        button.bounds = CGRect(origin: .zero, size: frame.size)
        button.center = CGPoint(x: frame.midX, y: frame.midY)
        return height + 12
    }

    private static func existingButton(_ view: UIView) -> UIButton? {
        return objc_getAssociatedObject(view, &ggCalculatorButtonKey) as? UIButton
    }
}
