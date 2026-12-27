import Foundation

/// The size limits Cingulate enforces when a card is filed. A marker outside
/// them did not come from a well-formed card.
enum TransientPreviewLimits {
    /// The label's length in Unicode scalars, as Cingulate counts characters.
    static let labelCharacters = 1...120
    /// The text's length in UTF-8 bytes, counted on the decoded text (JSON
    /// escaping doesn't count).
    static let textBytes = 1...81_920
}

/// A pending card's temporary preview. A byte count alone does not mean the
/// text is complete: the sender may have shortened it before filing.
struct TransientPreviewMarker: Equatable, Sendable {
    let label: String
    let bytes: Int
    let complete: Bool

    init(label: String, bytes: Int) {
        self.label = label
        self.bytes = bytes
        complete = false
    }

    /// Only JSON true is an assertion. NSNumber also bridges 1 to Swift Bool.
    static func assertion(_ field: Any?) throws -> Bool {
        guard let field else { return false }
        guard let flag = field as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue else {
            throw ElicitationDecodeError(reason: "the temporary preview has an invalid flag")
        }
        return true
    }

    /// Members this build doesn't know are ignored, as on the card itself: one
    /// that matters to the choice comes only to an app that declared its
    /// feature.
    init(wire: Any) throws {
        typealias K = ElicitationWireKeys
        guard let object = wire as? [String: Any] else {
            throw ElicitationDecodeError(reason: "the temporary preview is not an object")
        }
        guard let label = object[K.previewLabel] as? String,
              TransientPreviewLimits.labelCharacters.contains(label.unicodeScalars.count) else {
            throw ElicitationDecodeError(reason: "the temporary preview has an invalid label")
        }
        guard let number = object[K.transientPreviewBytes] as? NSNumber,
              CFGetTypeID(number) == CFNumberGetTypeID(), !CFNumberIsFloatType(number),
              number == NSNumber(value: number.intValue),
              TransientPreviewLimits.textBytes.contains(number.intValue) else {
            throw ElicitationDecodeError(reason: "the temporary preview has an invalid size")
        }
        self.label = label
        bytes = number.intValue
        complete = try Self.assertion(object[K.transientPreviewComplete])
    }

    // A card refresh must compare the label just as strictly as an open does.
    // Swift String equality alone can keep the earlier opening alive.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.bytes == rhs.bytes && lhs.complete == rhs.complete && lhs.label.utf8.elementsEqual(rhs.label.utf8)
    }

}
