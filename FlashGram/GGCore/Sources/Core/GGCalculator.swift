import Foundation

public enum GGCalculator {
    public static func result(forComposerText text: String) -> String? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("="), !line.contains(where: \.isNewline) else { return nil }
        return self.evaluate(String(line.dropFirst()))
    }

    public static func evaluate(_ expression: String) -> String? {
        var text = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("=") {
            text = text.dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty, text.count <= 256 else { return nil }
        var parser = Parser(characters: Array(text))
        guard let value = parser.expression(), parser.next == nil, value.isFinite, abs(value) < 1e15 else { return nil }
        var formatted = String(format: "%.6f", value)
        while formatted.hasSuffix("0") { formatted.removeLast() }
        if formatted.hasSuffix(".") { formatted.removeLast() }
        return formatted == "-0" ? "0" : formatted
    }

    private struct Parser {
        let characters: [Character]
        var index = 0

        var next: Character? {
            var position = self.index
            while position < self.characters.count && self.characters[position].isWhitespace { position += 1 }
            return position < self.characters.count ? self.characters[position] : nil
        }

        mutating func take() {
            while self.index < self.characters.count && self.characters[self.index].isWhitespace { self.index += 1 }
            self.index += 1
        }

        mutating func expression(minimumPrecedence: Int = 0) -> Double? {
            guard var result = self.operand() else { return nil }
            while let op = self.next {
                let precedence: Int
                switch op {
                case "+", "-", "−": precedence = 1
                case "*", "×", "/", "÷", "%": precedence = 2
                case "^": precedence = 3
                default: return result
                }
                if precedence < minimumPrecedence { return result }
                self.take()
                guard let right = self.expression(minimumPrecedence: op == "^" ? precedence : precedence + 1) else { return nil }
                switch op {
                case "+": result += right
                case "-", "−": result -= right
                case "*", "×": result *= right
                case "/", "÷": result /= right
                case "%": result = result.truncatingRemainder(dividingBy: right)
                case "^": result = pow(result, right)
                default: return nil
                }
                guard result.isFinite else { return nil }
            }
            return result
        }

        private mutating func operand() -> Double? {
            if self.next == "+" { self.take(); return self.expression(minimumPrecedence: 3) }
            if self.next == "-" || self.next == "−" {
                self.take()
                return self.expression(minimumPrecedence: 3).map { -$0 }
            }
            if self.next == "(" {
                self.take()
                guard let result = self.expression(), self.next == ")" else { return nil }
                self.take()
                return result
            }
            while self.index < self.characters.count && self.characters[self.index].isWhitespace { self.index += 1 }
            var number = ""
            while self.index < self.characters.count {
                let character = self.characters[self.index]
                if character == "." || character == "," {
                    number.append(".")
                } else if character.isASCII && character.isNumber {
                    number.append(character)
                } else {
                    break
                }
                self.index += 1
            }
            return Double(number)
        }
    }
}
