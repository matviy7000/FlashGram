import Foundation
import UIKit
import Display
import AppBundle
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import PresentationDataUtils
import AccountContext
import ContextUI
import GGHooks
import GGCore
import GGFeaturesShared

enum GGCurrencyConverter {
    private static let currencies = ["UAH", "CZK", "USD", "EUR"]
    private static let aliases = [
        "UAH": "UAH", "ГРН": "UAH", "₴": "UAH", "CZK": "CZK", "KČ": "CZK",
        "USD": "USD", "$": "USD", "EUR": "EUR", "€": "EUR"
    ]
    private static let pattern = try? NSRegularExpression(pattern:
        #"(?i)(?<![\p{L}\d.,])(?:((?:UAH|CZK|USD|EUR|грн|Kč|₴|\$|€))\s*([0-9]+(?:[ \u00A0\u202F][0-9]{3})*(?:[.,][0-9]{1,2})?)|([0-9]+(?:[ \u00A0\u202F][0-9]{3})*(?:[.,][0-9]{1,2})?)\s*((?:UAH|CZK|USD|EUR|грн|Kč|₴|\$|€)))(?![\p{L}\d])"#)

    static func register() {
        GGMessageMenuHooks.items.register({ menu in
            guard GGMessagesSettings.currencyConverter.value, menu.messages.count == 1,
                  let message = menu.messages.first, let amount = self.amount(in: message.text) else { return [] }
            return [.init(position: .bottom, item: .action(ContextMenuActionItem(
                text: GGStrings.MessageMenu.Currency.convert(amount: amount.text), icon: { theme in
                    generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Card"), color: theme.contextMenu.primaryColor)
                }, action: { _, dismiss in
                    dismiss(.default)
                    self.show(amount: amount.value, from: amount.currency, menu: menu)
                }
            )))]
        }, order: 350)
    }

    private static func amount(in text: String) -> (value: Double, currency: String, text: String)? {
        let text = String(text.prefix(4096))
        let source = text as NSString
        guard let match = self.pattern?.firstMatch(in: text, range: NSRange(location: 0, length: source.length)) else { return nil }
        let hasPrefix = match.range(at: 1).location != NSNotFound
        let symbol = source.substring(with: match.range(at: hasPrefix ? 1 : 4))
        let digits = source.substring(with: match.range(at: hasPrefix ? 2 : 3))
        guard let currency = self.aliases[symbol.uppercased()],
              let value = Double(digits.filter { !$0.isWhitespace }.replacingOccurrences(of: ",", with: ".")),
              value.isFinite, value > 0 else { return nil }
        return (value, currency, source.substring(with: match.range))
    }

    private static func show(amount: Double, from currency: String, menu: GGMessageMenuContext) {
        let _ = (menu.context.engine.payments.currencyRates()
        |> take(1)
        |> deliverOnMainQueue).startStandalone(next: { rates in
            var table: [String: Double] = ["USD": 1.0]
            for rate in rates ?? [] where rate.rate.isFinite && rate.rate > 0 {
                table[rate.currency.uppercased()] = rate.rate
            }
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: GGLocalization.shared.languageCode)
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 2
            let values: [String] = self.currencies.compactMap { target in
                guard target != currency, let source = table[currency], let destination = table[target] else { return nil }
                let result = amount / source * destination
                guard result.isFinite, let displayed = formatter.string(from: NSNumber(value: result)) else { return nil }
                return displayed + " " + target
            }
            let text = values.isEmpty ? GGStrings.MessageMenu.Currency.unavailable : values.joined(separator: "\n")
            let alert = textAlertController(context: menu.context, title: GGStrings.MessageMenu.Currency.title, text: text, actions: [
                TextAlertAction(type: .defaultAction, title: menu.presentationData.strings.Common_OK, action: {})
            ])
            menu.context.sharedContext.mainWindow?.present(alert, on: .root)
        })
    }
}
