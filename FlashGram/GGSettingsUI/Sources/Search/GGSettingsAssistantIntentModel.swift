import Foundation

/// A task-specific, on-device classifier. Exact commands and setting writes are handled elsewhere.
/// The model can suggest an intent, but an inferred edit always needs the user's confirmation.
enum GGSettingsAssistantIntentModel {
    enum Intent: Int, CaseIterable {
        case on, off, down, up, greeting, help, unknown

        var operation: GGSettingsAssistantCommand.Operation? {
            switch self {
            case .on: return .toggle(true)
            case .off: return .toggle(false)
            case .down: return .step(-1)
            case .up: return .step(1)
            default: return nil
            }
        }
    }

    private static let weights = Data(base64Encoded: GGSettingsAssistantIntentWeights.encoded, options: .ignoreUnknownCharacters)
        .map { $0.map { Int8(bitPattern: $0) } } ?? []
    private static let buckets = GGSettingsAssistantIntentWeights.bucketCount

    static func classify(_ phrase: String) -> (intent: Intent, margin: Double) {
        var indexes = Set<Int>()
        for raw in phrase.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(12) {
            let word = Array("^" + String(raw.prefix(32)) + "$")
            for width in [2, 3] where word.count >= width {
                for start in 0 ... (word.count - width) {
                    var hash: UInt32 = 2_166_136_261
                    for byte in String(word[start ..< (start + width)]).utf8 {
                        hash = (hash ^ UInt32(byte)) &* 16_777_619
                    }
                    indexes.insert(Int(hash) % self.buckets)
                }
            }
        }
        guard !indexes.isEmpty, self.weights.count == self.buckets * Intent.allCases.count else {
            return (.unknown, 0)
        }

        let ranked = Intent.allCases.map { intent in
            let offset = intent.rawValue * self.buckets
            let points = indexes.reduce(0) { $0 + Int(self.weights[offset + $1]) }
            return (intent, Double(points) / (Double(indexes.count) * 28))
        }.sorted { $0.1 > $1.1 }
        return (ranked[0].0, ranked[0].1 - ranked[1].1)
    }

    static func inferEdit(_ input: String) -> GGSettingsAssistantCommand? {
        guard !GGSettingsAssistantCommand.isReadOnlyRequest(input) else { return nil }
        let words = GGSettingsAssistantCommand.cleanPhrase(input).split(whereSeparator: { $0.isWhitespace })
        guard words.count >= 2 else { return nil }
        var best: (command: GGSettingsAssistantCommand, margin: Double)?
        for count in 1 ... min(3, words.count - 1) {
            let prefix = words.prefix(count).joined(separator: " ")
            let result = self.classify(prefix)
            guard let operation = result.intent.operation, result.margin >= 0.23 else { continue }
            if best == nil || result.margin > best!.margin {
                best = (GGSettingsAssistantCommand(subject: words.dropFirst(count).joined(separator: " "), operation: operation), result.margin)
            }
        }
        return best?.command
    }
}
