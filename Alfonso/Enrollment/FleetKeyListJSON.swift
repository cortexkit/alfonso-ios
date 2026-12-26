import Foundation

/// JSON with the fleet list's byte, depth and integer rules. Object keys and
/// strings use bytes so Swift's Unicode-equivalent String equality can't merge
/// distinct wire values. Object equality ignores member order, not array order.
enum FleetKeyListJSON: Equatable {
    case object(Object)
    case array([Self])
    case string(Data)
    case integer(UInt64)
    case bool(Bool)
    case null

    struct Object: Equatable {
        fileprivate let fields: [Data: FleetKeyListJSON]

        var isEmpty: Bool { fields.isEmpty }

        subscript(_ name: String) -> FleetKeyListJSON? { fields[Data(name.utf8)] }

        func hasExactly(_ names: String...) -> Bool {
            fields.count == names.count && names.allSatisfy { self[$0] != nil }
        }
    }

    enum Failure: Error, Equatable {
        case invalidUTF8, byteOrderMark, malformedJSON, duplicateMember, depthLimit, invalidInteger
    }

    static func parse(_ data: Data) throws(Failure) -> Self {
        guard !data.starts(with: [0xef, 0xbb, 0xbf]) else { throw .byteOrderMark }
        guard String(data: data, encoding: .utf8) != nil else { throw .invalidUTF8 }
        var parser = Parser(bytes: Array(data))
        let value = try parser.value(parentDepth: 0)
        parser.skipWhitespace()
        guard parser.current == nil else { throw .malformedJSON }
        return value
    }

    private struct Parser {
        let bytes: [UInt8]
        var offset = 0

        var current: UInt8? { offset < bytes.count ? bytes[offset] : nil }

        mutating func skipWhitespace() {
            while let byte = current, byte == 0x20 || byte == 0x09 || byte == 0x0a || byte == 0x0d {
                offset += 1
            }
        }

        mutating func take(_ byte: UInt8) -> Bool {
            guard current == byte else { return false }
            offset += 1
            return true
        }

        mutating func value(parentDepth: Int) throws(Failure) -> FleetKeyListJSON {
            skipWhitespace()
            guard let byte = current else { throw .malformedJSON }
            switch byte {
            case 0x7b, 0x5b: // { [
                guard parentDepth < 16 else { throw .depthLimit }
                offset += 1
                return if byte == 0x7b { try object(depth: parentDepth + 1) }
                else { try array(depth: parentDepth + 1) }
            case 0x22: return .string(try string())
            case 0x2d, 0x30...0x39: return .integer(try integer())
            case 0x74: try literal("true"); return .bool(true)
            case 0x66: try literal("false"); return .bool(false)
            case 0x6e: try literal("null"); return .null
            default: throw .malformedJSON
            }
        }

        mutating func object(depth: Int) throws(Failure) -> FleetKeyListJSON {
            var fields: [Data: FleetKeyListJSON] = [:]
            skipWhitespace()
            if take(0x7d) { return .object(Object(fields: fields)) }
            repeat {
                skipWhitespace()
                let name = try string()
                guard fields[name] == nil else { throw .duplicateMember }
                skipWhitespace()
                guard take(0x3a) else { throw .malformedJSON }
                fields[name] = try value(parentDepth: depth)
                skipWhitespace()
            } while take(0x2c)
            guard take(0x7d) else { throw .malformedJSON }
            return .object(Object(fields: fields))
        }

        mutating func array(depth: Int) throws(Failure) -> FleetKeyListJSON {
            var elements: [FleetKeyListJSON] = []
            skipWhitespace()
            if take(0x5d) { return .array(elements) }
            repeat {
                elements.append(try value(parentDepth: depth))
                skipWhitespace()
            } while take(0x2c)
            guard take(0x5d) else { throw .malformedJSON }
            return .array(elements)
        }

        mutating func literal(_ text: String) throws(Failure) {
            for byte in text.utf8 {
                guard take(byte) else { throw .malformedJSON }
            }
        }

        mutating func integer() throws(Failure) -> UInt64 {
            guard let first = current, (0x31...0x39).contains(first) else { throw .invalidInteger }
            var value: UInt64 = 0
            while let byte = current, (0x30...0x39).contains(byte) {
                value = value * 10 + UInt64(byte - 0x30)
                guard value <= 9_007_199_254_740_991 else { throw .invalidInteger }
                offset += 1
            }
            switch current {
            case 0x2e, 0x65, 0x45: throw .invalidInteger // Fractions and exponents.
            default: return value
            }
        }

        mutating func string() throws(Failure) -> Data {
            guard take(0x22) else { throw .malformedJSON }
            var decoded = Data()
            // The input's UTF-8 is already validated. Outside of escapes, only
            // ASCII bytes can end a string or require special handling.
            var start = offset
            while let byte = current {
                switch byte {
                case 0x22:
                    decoded.append(contentsOf: bytes[start..<offset])
                    offset += 1
                    return decoded
                case 0x5c:
                    decoded.append(contentsOf: bytes[start..<offset])
                    offset += 1
                    try escape(into: &decoded)
                    start = offset
                case 0x00...0x1f:
                    throw .malformedJSON
                default:
                    offset += 1
                }
            }
            throw .malformedJSON
        }

        mutating func escape(into decoded: inout Data) throws(Failure) {
            guard let byte = current else { throw .malformedJSON }
            offset += 1
            switch byte {
            case 0x22, 0x2f, 0x5c: decoded.append(byte)
            case 0x62: decoded.append(0x08)
            case 0x66: decoded.append(0x0c)
            case 0x6e: decoded.append(0x0a)
            case 0x72: decoded.append(0x0d)
            case 0x74: decoded.append(0x09)
            case 0x75:
                let first = try codeUnit()
                var codePoint = first
                if (0xd800...0xdbff).contains(first) {
                    guard take(0x5c), take(0x75) else { throw .malformedJSON }
                    let second = try codeUnit()
                    guard (0xdc00...0xdfff).contains(second) else { throw .malformedJSON }
                    codePoint = 0x10000 + ((first - 0xd800) << 10) + (second - 0xdc00)
                }
                guard let scalar = Unicode.Scalar(codePoint) else { throw .malformedJSON }
                decoded.append(contentsOf: String(scalar).utf8)
            default: throw .malformedJSON
            }
        }

        mutating func codeUnit() throws(Failure) -> UInt32 {
            var value: UInt32 = 0
            for _ in 0..<4 {
                guard let byte = current else { throw .malformedJSON }
                let digit: UInt8
                switch byte {
                case 0x30...0x39: digit = byte - 0x30
                case 0x41...0x46: digit = byte - 0x41 + 10
                case 0x61...0x66: digit = byte - 0x61 + 10
                default: throw .malformedJSON
                }
                value = value * 16 + UInt32(digit)
                offset += 1
            }
            return value
        }
    }
}
