import Foundation

extension InteractiveAnswer {
    static let references = try? NSRegularExpression(pattern: #"\{([A-Za-z][A-Za-z0-9_]{0,39})\}"#)

    static func number(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        if value == 0 { return "0" }
        let raw = String(value)
        if !raw.contains("e") {
            return raw.hasSuffix(".0") ? String(raw.dropLast(2)) : raw
        }
        let pieces = raw.components(separatedBy: "e")
        guard let exponent = Int(pieces[1]) else { return raw }
        if exponent < -6 || exponent >= 21 { return pieces[0] + "e" + (exponent >= 0 ? "+" : "") + String(exponent) }
        let digits = pieces[0].filter(\.isNumber)
        let sign = value < 0 ? "-" : ""
        if exponent < 0 {
            return sign + "0." + String(repeating: "0", count: -exponent - 1) + digits
        }
        if exponent + 1 >= digits.count {
            return sign + digits + String(repeating: "0", count: exponent + 1 - digits.count)
        }
        return sign + digits.prefix(exponent + 1) + "." + digits.dropFirst(exponent + 1)
    }

    private enum Scalar {
        case text(String)
        case amount(Double)
        var formatted: String {
            switch self {
            case .text(let string): return string
            case .amount(let amount):
                return InteractiveAnswer.number(Double(String(format: "%.12g", amount)) ?? amount)
            }
        }
        var numeric: Double? {
            switch self {
            case .amount(let amount): return amount
            case .text(let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed == "true" { return 1 }
                if trimmed == "false" { return 0 }
                guard trimmed.range(of: #"^[+-]?(?:\d+(?:\.\d*)?|\.\d+)\z"#, options: .regularExpression) != nil else { return nil }
                return Double(trimmed)
            }
        }
    }

    func resolved(_ inputs: [String: String]) -> [Node] {
        guard version == 2 else { return nodes }
        let index = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var cache = [String: Scalar]()
        func read(_ key: String) -> Scalar {
            if let scalar = cache[key] { return scalar }
            guard let node = index[key] else { return .text("—") }
            if node.kind.control { return .text(node.choiceValue(inputs[key])) }
            guard node.kind == .metric else { return .text("—") }
            cache[key] = .text("—") // Stop cycles, including indirect references.
            let result = evaluate(node.value)
            cache[key] = result
            return result
        }
        func evaluate(_ source: String) -> Scalar {
            if source.hasPrefix("=") {
                guard let amount = Arithmetic.evaluate(String(source.dropFirst()), read: { read($0).numeric }) else {
                    return .text("—")
                }
                return .amount(amount)
            }
            guard source.contains("{") else { return .text(source) }
            let string = source as NSString
            guard let references = Self.references else { return .text("—") }
            let matches = references.matches(in: source, range: NSRange(location: 0, length: string.length))
            var offset = 0
            var result = ""
            for match in matches {
                let scalar = read(string.substring(with: match.range(at: 1)))
                if match.range.length == string.length { return scalar }
                result += string.substring(with: NSRange(location: offset, length: match.range.location - offset))
                result += scalar.formatted
                if result.utf16.count >= 1200 { return .text(result.answerPrefix(1200)) }
                offset = NSMaxRange(match.range)
            }
            return .text((result + string.substring(from: offset)).answerPrefix(1200))
        }
        func interpolate(_ source: String, numeric: Bool = false) -> String {
            let value = evaluate(source).formatted
            if numeric && (value == "true" || value == "false") { return value == "true" ? "1" : "0" }
            return value
        }
        return nodes.map { node in
            let value = node.kind.control || node.kind == .metric
                ? read(node.id).formatted : interpolate(node.value, numeric: node.kind == .progress)
            let items = node.items.map { item in
                Item(label: interpolate(item.label),
                     value: [.select, .options].contains(node.kind) ? item.value
                        : interpolate(item.value, numeric: [.line, .bars, .pie].contains(node.kind)),
                     detail: interpolate(item.detail))
            }
            return Node(id: node.id, parent: node.parent, kind: node.kind, label: interpolate(node.label), value: value, items: items)
        }
    }
}

extension String {
    func answerPrefix(_ limit: Int) -> String {
        String(decoding: utf16.prefix(limit), as: UTF16.self)
    }
}

/// Two stacks keep the wire expression depth off the Swift call stack. Only
/// decimals, arithmetic and numeric references are recognized, never source code.
private enum Arithmetic {
    static func evaluate(_ expression: String, read: (String) -> Double?) -> Double? {
        let bytes = Array(expression.utf8)
        var operators = [UInt8]()
        var values = [Double]()
        let priority: [UInt8: Int] = [43: 1, 45: 1, 42: 2, 47: 2, 126: 3] // + - * / unary minus
        func pop() -> Bool {
            guard let op = operators.popLast(), let right = values.popLast() else { return false }
            if op == 126 { values.append(-right); return true }
            guard let left = values.popLast() else { return false }
            switch op {
            case 43: values.append(left + right)
            case 45: values.append(left - right)
            case 42: values.append(left * right)
            case 47: values.append(left / right)
            default: return false
            }
            return values.last?.isFinite == true
        }
        var count = 0
        var i = 0
        var operand = true
        while i < bytes.count {
            let char = bytes[i]
            i += 1
            if [9, 10, 11, 12, 13, 32].contains(char) { continue }
            if operand {
                count += 1
                guard count <= 128 else { return nil }
                if char == 43 { continue }
                if char == 45 { operators.append(126); continue }
                if char == 40 { operators.append(char); continue }
                if char == 123 {
                    guard let end = bytes[i...].firstIndex(of: 125) else { return nil }
                    let id = String(decoding: bytes[i..<end], as: UTF8.self)
                    guard InteractiveAnswer.validName(id), let number = read(id), number.isFinite else { return nil }
                    values.append(number)
                    i = end + 1
                } else {
                    let start = i - 1
                    func decimal(_ byte: UInt8) -> Bool { byte == 46 || (48...57).contains(byte) }
                    guard decimal(char) else { return nil }
                    while i < bytes.count && decimal(bytes[i]) { i += 1 }
                    guard let number = Double(String(decoding: bytes[start..<i], as: UTF8.self)), number.isFinite else { return nil }
                    values.append(number)
                }
                operand = false
            } else if char == 41 {
                while let top = operators.last, top != 40 { guard pop() else { return nil } }
                guard operators.popLast() == 40 else { return nil }
            } else {
                guard let level = priority[char], char != 126 else { return nil }
                while let top = operators.last, let rank = priority[top], rank >= level { guard pop() else { return nil } }
                operators.append(char)
                operand = true
            }
        }
        guard !operand else { return nil }
        while !operators.isEmpty { guard pop() else { return nil } }
        return values.count == 1 ? values.first : nil
    }
}
