// The little JSON that tool calls need, without Foundation.

/// A JSON value. Objects keep their order.
public indirect enum JSONValue: Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case text(String)
    case array([JSONValue])
    case object([(key: String, value: JSONValue)])

    /// The value of `key`; nil when it is missing, null, or this is no object.
    public subscript(key: String) -> JSONValue? {
        guard case .object(let members) = self else { return nil }
        for m in members where m.key.utf8.elementsEqual(key.utf8) {
            if case .null = m.value { return nil }
            return m.value
        }
        return nil
    }

    public var string: String? {
        if case .text(let t) = self { return t }
        return nil
    }

    /// nil when `text` is not exactly one JSON value.
    public init?(parsing text: String) {
        var parser = JSONParser(bytes: [UInt8](text.utf8))
        guard let value = parser.value(depth: 0) else { return nil }
        parser.skipSpace()
        guard parser.position == parser.bytes.count else { return nil }
        self = value
    }

    /// Compact, with numbers rounded to a hundredth.
    public var encoded: String {
        var out: [UInt8] = []
        write(to: &out)
        return String(decoding: out, as: UTF8.self)
    }

    private func write(to out: inout [UInt8]) {
        switch self {
        case .null: out += [UInt8]("null".utf8)
        case .bool(let b): out += [UInt8]((b ? "true" : "false").utf8)
        case .number(let n): out += [UInt8](decimalText(n, digits: 2).utf8)
        case .text(let t): Self.write(t, to: &out)
        case .array(let values):
            out.append(0x5B)
            for (i, v) in values.enumerated() {
                if i > 0 { out.append(0x2C) }
                v.write(to: &out)
            }
            out.append(0x5D)
        case .object(let members):
            out.append(0x7B)
            for (i, m) in members.enumerated() {
                if i > 0 { out.append(0x2C) }
                Self.write(m.key, to: &out)
                out.append(0x3A)
                m.value.write(to: &out)
            }
            out.append(0x7D)
        }
    }

    private static func write(_ text: String, to out: inout [UInt8]) {
        let hex = [UInt8]("0123456789abcdef".utf8)
        out.append(0x22)
        for b in text.utf8 {
            switch b {
            case 0x22, 0x5C: out += [0x5C, b]
            case 0x0A: out += [0x5C, 0x6E]
            case 0..<0x20: out += [0x5C, 0x75, 0x30, 0x30, hex[Int(b >> 4)], hex[Int(b & 15)]]
            default: out.append(b)
            }
        }
        out.append(0x22)
    }
}

/// At most `digits` places after the point, without zeros at the end.
func decimalText(_ value: Double, digits: Int) -> String {
    guard value.isFinite, abs(value) < 1e12 else { return "0" }
    var unit = 1
    for _ in 0..<digits { unit *= 10 }
    let n = Int((abs(value) * Double(unit)).rounded())
    var out = value < 0 && n > 0 ? "-" : ""
    out += String(n / unit)
    var rest = n % unit
    if rest > 0 {
        out += "."
        while rest > 0 {
            unit /= 10
            out += String(rest / unit)
            rest %= unit
        }
    }
    return out
}

private struct JSONParser {
    let bytes: [UInt8]
    var position = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    private var next: UInt8? { position < bytes.count ? bytes[position] : nil }

    mutating func skipSpace() {
        while let b = next, b == 0x20 || (0x09...0x0D).contains(b) { position += 1 }
    }

    private mutating func take(_ b: UInt8) -> Bool {
        skipSpace()
        guard next == b else { return false }
        position += 1
        return true
    }

    private mutating func take(word: StaticString) -> Bool {
        let n = word.utf8CodeUnitCount
        guard position + n <= bytes.count else { return false }
        for i in 0..<n where bytes[position + i] != word.utf8Start[i] { return false }
        position += n
        return true
    }

    mutating func value(depth: Int) -> JSONValue? {
        skipSpace()
        guard depth < 20, let b = next else { return nil }
        switch b {
        case 0x7B:
            position += 1
            var members: [(key: String, value: JSONValue)] = []
            if take(0x7D) { return .object(members) }
            repeat {
                skipSpace()
                guard let key = text(), take(0x3A), let v = value(depth: depth + 1) else { return nil }
                members.append((key, v))
            } while take(0x2C)
            return take(0x7D) ? .object(members) : nil
        case 0x5B:
            position += 1
            var values: [JSONValue] = []
            if take(0x5D) { return .array(values) }
            repeat {
                guard let v = value(depth: depth + 1) else { return nil }
                values.append(v)
            } while take(0x2C)
            return take(0x5D) ? .array(values) : nil
        case 0x22: return text().map { .text($0) }
        case 0x74: return take(word: "true") ? .bool(true) : nil
        case 0x66: return take(word: "false") ? .bool(false) : nil
        case 0x6E: return take(word: "null") ? .null : nil
        default: return number().map { .number($0) }
        }
    }

    private mutating func digits(_ value: inout Double) -> Int {
        var n = 0
        while let b = next, (0x30...0x39).contains(b) {
            value = value * 10 + Double(b - 0x30)
            position += 1
            n += 1
        }
        return n
    }

    private mutating func number() -> Double? {
        var negative = false, value = 0.0, power = 0
        if next == 0x2D { negative = true; position += 1 }
        guard digits(&value) > 0 else { return nil }
        if next == 0x2E {
            position += 1
            power = -digits(&value)
            guard power < 0 else { return nil }
        }
        if next == 0x65 || next == 0x45 {
            position += 1
            var sign = 1, e = 0.0
            if next == 0x2D { sign = -1; position += 1 } else if next == 0x2B { position += 1 }
            guard digits(&e) > 0, e < 400 else { return nil }
            power += sign * Int(e)
        }
        // Not a loop over the power of a hostile number: at most some hundred digits.
        guard abs(power) < 1000 else { return nil }
        var scale = 1.0
        for _ in 0..<abs(power) { scale *= 10 }
        value = power < 0 ? value / scale : value * scale
        return value.isFinite ? (negative ? -value : value) : nil
    }

    private mutating func hex4() -> UInt32? {
        guard position + 4 <= bytes.count else { return nil }
        var v: UInt32 = 0
        for _ in 0..<4 {
            let b = bytes[position]
            position += 1
            switch b {
            case 0x30...0x39: v = v << 4 | UInt32(b - 0x30)
            case 0x41...0x46: v = v << 4 | UInt32(b - 0x37)
            case 0x61...0x66: v = v << 4 | UInt32(b - 0x57)
            default: return nil
            }
        }
        return v
    }

    private mutating func text() -> String? {
        guard next == 0x22 else { return nil }
        position += 1
        var out: [UInt8] = []
        while let b = next {
            position += 1
            if b == 0x22 { return String(decoding: out, as: UTF8.self) }
            guard b == 0x5C else {
                out.append(b)
                continue
            }
            guard let e = next else { return nil }
            position += 1
            switch e {
            case 0x22, 0x5C, 0x2F: out.append(e)
            case 0x62: out.append(0x08)
            case 0x66: out.append(0x0C)
            case 0x6E: out.append(0x0A)
            case 0x72: out.append(0x0D)
            case 0x74: out.append(0x09)
            case 0x75:
                guard var v = hex4() else { return nil }
                if (0xD800..<0xDC00).contains(v), take(word: "\\u") {
                    guard let low = hex4(), (0xDC00..<0xE000).contains(low) else { return nil }
                    v = 0x10000 + (v - 0xD800) << 10 + (low - 0xDC00)
                }
                guard let scalar = Unicode.Scalar(v) else { return nil }
                out += [UInt8](String(Character(scalar)).utf8)
            default: return nil
            }
        }
        return nil
    }
}
