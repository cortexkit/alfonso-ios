import Foundation

/// A sentence that all Alfonso apps share, in the pieces that an app draws one behind the other, with nothing added between.
///
/// It can stand on an approval page beside somebody's private words, so printing it shows nothing of it.
public struct SharedSentence: Decodable, Equatable, ApprovalPayload {
    /// It isn't always the one that was asked for, so VoiceOver's voice and the form of numbers and times go by this.
    public let language: String
    public let pieces: [Piece]

    public init(language: String, pieces: [Piece]) { (self.language, self.pieces) = (language, pieces) }

    public enum Piece: Decodable, Equatable, ApprovalPayload {
        /// The app's own words, with their spaces and marks.
        case words(text: String)
        /// `id` is as it came, to look something up, and never shown.
        case name(text: String, of: Whose, id: String?)
        /// Words from outside. The marks around them stand in the words beside them.
        case quote(text: String, from: String?)
        case count(count: UInt64)
        case size(bytes: UInt64)
        /// Billionths of the unit of a currency such as `USD`. Shown to the last digit that isn't zero, because a request can cost less than
        /// a cent.
        case money(nanos: UInt64, currency: String)
        /// Milliseconds since 1970.
        case time(at: Int64, form: TimeForm)
        /// The end of a countdown on the clock that never stands still, in milliseconds.
        case countdown(until: Int64)
        case duration(milliseconds: Int64)
    }

    public enum Whose: String, Decodable, Sendable {
        case fonso, computer, project, provider, program, module, model, other, workspace, plugin
        /// An address, a path or a version, which can't be taken for the app's own words.
        case address
    }

    public enum TimeForm: String, Decodable, Sendable {
        /// The time of day, with the day if it isn't today.
        case moment
        case day
        /// How long it is from now until then. The app counts it down.
        case left
        /// Only the time of day, because the words beside it name the day.
        case clock
    }
}
