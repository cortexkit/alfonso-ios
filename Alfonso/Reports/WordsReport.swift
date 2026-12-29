import Foundation

/// What a person tells CortexKit about words that a Fonso wrote. It goes to
/// CortexKit's service directly and not through a computer, where the Fonso
/// could read it.
struct WordsReport: Encodable, Equatable, Sendable {
    enum Reason: String, CaseIterable, Encodable, Sendable {
        case sexual, hate, violence, illegal, deceptive, other

        var title: String {
            switch self {
            case .sexual: String(localized: .Reports.reportSexual)
            case .hate: String(localized: .Reports.reportHate)
            case .violence: String(localized: .Reports.reportViolence)
            case .illegal: String(localized: .Reports.reportIllegal)
            case .deceptive: String(localized: .Reports.reportDeceptive)
            case .other: String(localized: .Reports.reportOther)
            }
        }
    }

    struct App: Encodable, Equatable, Sendable {
        let version: String
        let build: String

        static let current: App = {
            func said(_ key: String) -> String { Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "0" }
            return App(version: said("CFBundleShortVersionString"), build: said("CFBundleVersion"))
        }()
    }

    /// The service counts letters as Unicode scalars.
    static let maxWords = 2_000
    static let maxNote = 1_000

    /// Names this report, not one try of sending it: the service takes the same
    /// name twice as one report.
    let id: String
    let reason: Reason
    let words: String
    let note: String
    /// The phone has no list of the models that everybody can use, and the name
    /// that somebody gave a model of their own can say where they work. So no
    /// report names a model.
    let model = "own model"
    let app: App

    init(id: String = newID(), reason: Reason, words: String, note: String, app: App = .current) {
        self.id = id
        self.reason = reason
        self.words = words
        self.note = note
        self.app = app
    }

    static func newID() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// The marked words as they are sent and shown: without space around them
    /// and without characters that nobody sees, and cut where the service would
    /// refuse them.
    static func words(from marked: String) -> String? {
        let words = cut(readable(marked).trimmingCharacters(in: .whitespacesAndNewlines), to: maxWords)
        return words.isEmpty ? nil : words
    }

    /// The service takes line breaks and tabs, and no other control character.
    /// A Fonso's words can hold some, for example from a program's output.
    static func readable(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return String(String.UnicodeScalarView(lines.unicodeScalars.filter {
            $0.properties.generalCategory != .control || $0 == "\n" || $0 == "\t"
        }))
    }

    static func cut(_ text: String, to limit: Int) -> String {
        guard text.unicodeScalars.count > limit else { return text }
        // Whole letters: a flag or an accented letter has several scalars.
        var kept = "", count = 0
        for letter in text {
            count += letter.unicodeScalars.count
            guard count <= limit else { break }
            kept.append(letter)
        }
        return kept
    }
}

/// Why a report hasn't arrived.
enum WordsReportProblem: Error, Equatable {
    /// The account has sent as many as it may in a day.
    case tooMany(untilTomorrow: Bool)
    case notSent

    var sentence: String {
        switch self {
        case .tooMany(true): String(localized: .Reports.reportManyTomorrow)
        case .tooMany(false): String(localized: .Reports.reportManyLater)
        case .notSent: String(localized: .Reports.reportFailed)
        }
    }
}
