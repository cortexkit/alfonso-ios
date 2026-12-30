import Foundation

struct SendingEmpty: Codable {}

/// A Rust enum with one member. Unlike Swift's synthesized decoder, this can preserve an unfamiliar variant's name.
struct SendingTag {
    struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    private let box: KeyedDecodingContainer<Key>
    private let key: Key
    var name: String { key.stringValue }
    var word: String {
        // The shared decoder has already converted the tag from snake_case.
        name.replacingOccurrences(of: "([A-Z]+)([A-Z][a-z])", with: "$1_$2", options: .regularExpression)
            .replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1_$2", options: .regularExpression).lowercased()
    }

    init(_ decoder: any Decoder) throws {
        box = try decoder.container(keyedBy: Key.self)
        guard box.allKeys.count == 1, let key = box.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Expected one sending variant"))
        }
        self.key = key
    }

    func read<Value: Decodable>() throws -> Value { try box.decode(Value.self, forKey: key) }
    func contents() throws -> KeyedDecodingContainer<Key> { try box.nestedContainer(keyedBy: Key.self, forKey: key) }

    static func write(_ name: String, _ value: some Encodable, to encoder: any Encoder) throws {
        var box = encoder.container(keyedBy: Key.self)
        try box.encode(value, forKey: Key(stringValue: name))
    }
}

extension KeyedDecodingContainer<SendingTag.Key> {
    func field<Value: Decodable>(_ name: String) throws -> Value { try decode(Value.self, forKey: .init(stringValue: name)) }
    func optional<Value: Decodable>(_ name: String) throws -> Value? { try decodeIfPresent(Value.self, forKey: .init(stringValue: name)) }
}
