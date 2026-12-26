import Foundation
import SubcFed

/// Finds the top-level members of an event object that SubcFed's strict
/// parser rejected, so the decoder can still classify it safely. It is a
/// grammar check and range finder, not a second value parser: values are
/// located, never interpreted. Every value the decoder reads is then parsed
/// strictly from its own byte range.
///
/// It runs iteratively over at most one budget-bounded message, so neither
/// nesting nor length can exhaust the stack.
enum GeminiTopLevelScanner {
    struct Member: Sendable {
        let name: String
        let valueRange: Range<Int>
    }

    enum Failure: Error, Equatable, Sendable {
        /// Not a single, grammatically valid JSON object in valid UTF-8.
        case structurallyInvalid
        /// A top-level name that cannot be decoded, or two names that are
        /// equal or canonically equivalent.
        case ambiguous
    }

    /// Deeper nesting than this is treated as invalid structure. It is far
    /// above SubcFed's own limit, so too-deep arguments still reach the local
    /// rejection rather than ending the call.
    static let maximumDepth = 1024

    struct Scan: Sendable {
        let bytes: [UInt8]
        let members: [Member]

        func member(_ name: String) -> Member? { members.first { $0.name == name } }

        enum Lookup: Sendable, Equatable {
            case absent
            /// Present, but SubcFed's strict parser rejects the value.
            case unreadable
            case value(FedJSONValue)
        }

        /// The member's value through SubcFed's strict parser.
        func value(_ name: String) -> Lookup {
            guard let member = member(name) else { return .absent }
            guard let value = try? FedJSONValue.parse(Data(bytes[member.valueRange])) else { return .unreadable }
            return .value(value)
        }

        /// A disposable copy with one member's value replaced by `null`. It is
        /// used only to classify a rejected event, never as the event itself.
        func replacingValue(of name: String) -> Data {
            guard let member = member(name) else { return Data(bytes) }
            var copy = Array(bytes[..<member.valueRange.lowerBound])
            copy.append(contentsOf: Array("null".utf8))
            copy.append(contentsOf: bytes[member.valueRange.upperBound...])
            return Data(copy)
        }
    }

    static func scan(_ data: Data) throws(Failure) -> Scan {
        guard String(data: data, encoding: .utf8) != nil else { throw .structurallyInvalid }
        var reader = Reader(bytes: Array(data))
        let ranges = try reader.topLevelObject()
        var members: [Member] = []
        var names = Set<String>()
        for (keyRange, valueRange) in ranges {
            // Key spellings may use escapes, so decode each one strictly.
            guard case let .string(name)? = try? FedJSONValue.parse(Data(reader.bytes[keyRange])) else {
                throw .ambiguous
            }
            // Swift string equality is canonical equivalence, which is what
            // SubcFed's parser treats as a duplicate, so the same set catches
            // both repeated and colliding names.
            guard names.insert(name).inserted else { throw .ambiguous }
            members.append(Member(name: name, valueRange: valueRange))
        }
        return Scan(bytes: reader.bytes, members: members)
    }

    private struct Reader {
        let bytes: [UInt8]
        var index = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        private var peek: UInt8? { index < bytes.count ? bytes[index] : nil }

        mutating func topLevelObject() throws(Failure) -> [(Range<Int>, Range<Int>)] {
            skipWhitespace()
            try consume(0x7B)
            var members: [(Range<Int>, Range<Int>)] = []
            skipWhitespace()
            if consumeIfPresent(0x7D) {
                return try finished(members)
            }
            while true {
                skipWhitespace()
                let keyStart = index
                try skipString()
                let keyRange = keyStart..<index
                skipWhitespace()
                try consume(0x3A)
                skipWhitespace()
                let valueStart = index
                try skipValue()
                members.append((keyRange, valueStart..<index))
                skipWhitespace()
                if consumeIfPresent(0x7D) { return try finished(members) }
                try consume(0x2C)
            }
        }

        private mutating func finished(
            _ members: [(Range<Int>, Range<Int>)]
        ) throws(Failure) -> [(Range<Int>, Range<Int>)] {
            skipWhitespace()
            guard index == bytes.count else { throw .structurallyInvalid }
            return members
        }

        /// Skips one complete value of any kind, keeping open containers on an
        /// explicit stack. `true` marks an object.
        private mutating func skipValue() throws(Failure) {
            var containers: [Bool] = []
            while true {
                skipWhitespace()
                guard let byte = peek else { throw .structurallyInvalid }
                var opened = false
                switch byte {
                case 0x7B, 0x5B:
                    let isObject = byte == 0x7B
                    index += 1
                    skipWhitespace()
                    if consumeIfPresent(isObject ? 0x7D : 0x5D) { break }
                    guard containers.count < GeminiTopLevelScanner.maximumDepth else { throw .structurallyInvalid }
                    containers.append(isObject)
                    if isObject { try skipMemberName() }
                    opened = true
                case 0x22: try skipString()
                case 0x74: try consumeLiteral("true")
                case 0x66: try consumeLiteral("false")
                case 0x6E: try consumeLiteral("null")
                case 0x2D, 0x30...0x39: try skipNumber()
                default: throw .structurallyInvalid
                }
                if opened { continue }

                // A value just ended: close every container it completes.
                while let isObject = containers.last {
                    skipWhitespace()
                    if consumeIfPresent(0x2C) {
                        if isObject { try skipMemberName() }
                        break
                    }
                    try consume(isObject ? 0x7D : 0x5D)
                    containers.removeLast()
                }
                if containers.isEmpty { return }
            }
        }

        private mutating func skipMemberName() throws(Failure) {
            skipWhitespace()
            try skipString()
            skipWhitespace()
            try consume(0x3A)
        }

        private mutating func skipString() throws(Failure) {
            try consume(0x22)
            while let byte = peek {
                index += 1
                switch byte {
                case 0x22: return
                case 0x5C:
                    guard let escape = peek else { throw .structurallyInvalid }
                    index += 1
                    switch escape {
                    case 0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74: break
                    case 0x75:
                        for _ in 0..<4 {
                            guard let digit = peek, isHexDigit(digit) else { throw .structurallyInvalid }
                            index += 1
                        }
                    default: throw .structurallyInvalid
                    }
                case 0x00..<0x20: throw .structurallyInvalid
                default: break
                }
            }
            throw .structurallyInvalid
        }

        private mutating func skipNumber() throws(Failure) {
            _ = consumeIfPresent(0x2D)
            if consumeIfPresent(0x30) {
                if let next = peek, isDigit(next) { throw .structurallyInvalid }
            } else {
                guard skipDigits() else { throw .structurallyInvalid }
            }
            if consumeIfPresent(0x2E) {
                guard skipDigits() else { throw .structurallyInvalid }
            }
            if peek == 0x65 || peek == 0x45 {
                index += 1
                if peek == 0x2B || peek == 0x2D { index += 1 }
                guard skipDigits() else { throw .structurallyInvalid }
            }
        }

        private mutating func skipDigits() -> Bool {
            let start = index
            while let byte = peek, isDigit(byte) { index += 1 }
            return index > start
        }

        private mutating func consumeLiteral(_ literal: String) throws(Failure) {
            let expected = Array(literal.utf8)
            guard index + expected.count <= bytes.count,
                  bytes[index..<(index + expected.count)].elementsEqual(expected) else { throw .structurallyInvalid }
            index += expected.count
        }

        private mutating func consume(_ byte: UInt8) throws(Failure) {
            guard consumeIfPresent(byte) else { throw .structurallyInvalid }
        }

        private mutating func consumeIfPresent(_ byte: UInt8) -> Bool {
            guard peek == byte else { return false }
            index += 1
            return true
        }

        private mutating func skipWhitespace() {
            while let byte = peek, byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D { index += 1 }
        }

        private func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }

        private func isHexDigit(_ byte: UInt8) -> Bool {
            isDigit(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte)
        }
    }
}
