import Foundation
import SignedKit

/// Why something didn't work, in the words that all Alfonso apps share. A part of CortexKit sends causes (a code and the values
/// that a sentence needs), and `CauseWords` has the sentences.
///
/// A page keeps ``Causes`` and makes this anew each time it draws. So the sentences change with the language and with the name of
/// a computer while the page is open.
///
/// **Never on the page of an approval, a signature or a settings card.** What stands beside a button that allows something comes
/// only from facts that the app has checked, and a cause is what the other side says.
struct Trouble: Equatable, Sendable {
    /// What a part of CortexKit has sent, not yet in words.
    struct Causes: Equatable, Sendable {
        /// The JSON object that has the member `causes`.
        let object: Data
        /// The part's own message in English. It only stands in the text to copy.
        var message: String?

        init(object: Data, message: String? = nil) {
            self.object = object
            self.message = message
        }
    }

    /// What happened, and what the person can do about it.
    let first: CauseWords.Line
    /// The cause behind ``first``. A third one is never shown.
    let reason: CauseWords.Line?
    /// Everything about it for whoever helps, in English.
    let details: String

    /// Nil without causes, from an older program, and with unreadable ones. Then the page says what it said before.
    /// - Parameters:
    ///   - module: The id of the part of CortexKit that has answered.
    ///   - computer: What this phone calls the computer that it's about.
    ///   - changes: Whether the request could cost or change something. Then it isn't safe to send it again by itself.
    ///   - sameAgain: Whether exactly this request, with its id, can go out once more and is never done twice.
    ///   - names: What the app calls things, beside the parts of CortexKit, which have their names already.
    init?(_ causes: Causes?, module: String, on computer: String?, changes: Bool = false, sameAgain: Bool = false,
          names: CauseWords.Names = .init(), languages: [String] = Bundle.main.preferredLocalizations) {
        guard let causes else { return nil }
        var names = names
        names.modules.merge(ModuleNames.names) { own, _ in own }
        let told = CauseWords.tell(causes.object, .init(module: module, changes: changes, sameAgain: sameAgain, computer: computer,
                                                        languages: languages, names: names, message: causes.message))
        guard let first = told.first else { return nil }
        self.first = first
        // General words about the second cause would only repeat that something is wrong.
        reason = told.dropFirst().first.flatMap { $0.isKnown ? $0 : nil }
        details = ([first.details, reason?.details, computer.map { "Computer: \($0)" },
                    "App: \(appBuildPresentation(infoDictionary: Bundle.main.infoDictionary ?? [:]))"] as [String?])
            .compactMap(\.self).joined(separator: "\n")
    }

    /// The sentence for a place with room for only one.
    var short: SharedSentence { first.short ?? first.says }

    /// The code as it came, when the words don't know it. Somebody who helps can look it up.
    var unknownCode: String? {
        first.isKnown ? nil : PushPayloadReader.displayText(first.code, limit: 80)
    }
}

extension Trouble.Causes: Codable {
    /// Reads the value of a member `causes`. It takes any JSON, because only the shared words decide what is readable.
    init(from decoder: any Decoder) throws {
        object = try KeptJSON.object(["causes": KeptJSON(from: decoder)]).data()
        message = nil
    }

    /// Writes the value of a member `causes`, as it was read. ``message`` isn't kept.
    func encode(to encoder: any Encoder) throws {
        guard case let .object(members) = try JSONDecoder().decode(KeptJSON.self, from: object), let causes = members["causes"] else {
            throw EncodingError.invalidValue(object, .init(codingPath: encoder.codingPath, debugDescription: "No causes"))
        }
        try causes.encode(to: encoder)
    }
}

/// JSON that is written out as it was read. Whole numbers stay whole: amounts of money come as billionths, and a floating-point number
/// would round them.
indirect enum KeptJSON: Codable {
    case null, bool(Bool), unsigned(UInt64), signed(Int64), number(Double), string(String), list([KeptJSON]), object([String: KeptJSON])

    /// The same value always gives the same bytes.
    func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() {
            self = .null
        } else if let bool = try? value.decode(Bool.self) {
            self = .bool(bool)
        } else if let number = try? value.decode(UInt64.self) {
            self = .unsigned(number)
        } else if let number = try? value.decode(Int64.self) {
            self = .signed(number)
        } else if let number = try? value.decode(Double.self) {
            self = .number(number)
        } else if let string = try? value.decode(String.self) {
            self = .string(string)
        } else if let list = try? value.decode([KeptJSON].self) {
            self = .list(list)
        } else {
            self = .object(try value.decode([String: KeptJSON].self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case let .bool(bool): try value.encode(bool)
        case let .unsigned(number): try value.encode(number)
        case let .signed(number): try value.encode(number)
        case let .number(number): try value.encode(number)
        case let .string(string): try value.encode(string)
        case let .list(list): try value.encode(list)
        case let .object(object): try value.encode(object)
        }
    }
}
