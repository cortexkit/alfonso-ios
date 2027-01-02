extension AllComputers {
    public struct UpdateWindow: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let whatHappens: SharedSentence
        public let rows: [TickRow]
        public let button: SharedSentence?
    }

    public struct TickRow: Decodable, Equatable, ApprovalPayload {
        public let id: String
        public let name: SharedSentence
        public let says: SharedSentence
        public let quote: String?
        /// A computer can only be ticked if it has a plan.
        public let planDigest: String?
        public let isTicked: Bool
        /// Stands below a computer where somebody has to allow this phone, too.
        public let asksFirst: SharedSentence?
    }

    public struct ConsentRow: Encodable, Equatable, ApprovalPayload {
        public let id: String, pairingID: String, planDigest: String

        public init(id: String, pairingID: String, planDigest: String) {
            (self.id, self.pairingID, self.planDigest) = (id, pairingID, planDigest)
        }
    }

    public struct Planned: Encodable, Equatable, ApprovalPayload {
        public let id: String, planDigest: String

        public init(id: String, planDigest: String) {
            (self.id, self.planDigest) = (id, planDigest)
        }
    }

    /// What has happened in a round, for the rules to remember. One about a computer that isn't in it changes nothing.
    public enum RoundStep: Encodable, Equatable, ApprovalPayload {
        /// The person has confirmed these, in a new round or in the one that goes on.
        case confirm(me: String, issuedAtMs: Int64, computers: [Planned])
        /// One has refused the confirmation.
        case acceptRefused(id: String, code: String)
        /// A start is about to be sent. It has to be stored first.
        case starts(id: String)
        case startEnded(id: String, end: StartEnd)
        /// An answer has come that was asked for after the last of these steps.
        case readAnew(id: String)
        /// The person goes on without this one, as its line stood when `roundStands` was asked last.
        case goesOn(id: String)
        /// The person ends the round after this one, as `RoundStand.stop` offered.
        case stopsAfter(id: String)
    }

    public enum StartEnd: Encodable, Equatable, ApprovalPayload {
        case accepted, lost
        case refused(code: String)
    }

    struct RoundStepReply: Decodable, Equatable, ApprovalPayload {
        let memory: String
    }

    struct RoundTakeReply: Decodable, Equatable, ApprovalPayload {
        let isTaken: Bool
    }

    struct ConsentReply: Decodable, Equatable, ApprovalPayload {
        let statement: String
    }

    struct RoundStandsReply: Decodable, Equatable, ApprovalPayload {
        let round: RoundStand?
    }

    public struct RoundStand: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        /// Above the lines, as long as the round goes on.
        public let above: SharedSentence
        /// Nil if nothing is under way, or if nothing would begin after it.
        public let stop: Stop?
        public let lines: [RunLine]
        public let next: Next
    }

    /// The button that ends the round after the computer `id`.
    public struct Stop: Decodable, Equatable, ApprovalPayload {
        public let id: String
        public let label: SharedSentence
    }

    public struct RunLine: Decodable, Equatable, ApprovalPayload {
        public let id: String
        public let name: SharedSentence
        public let says: SharedSentence
        public let quote: String?
        /// Why it refused the confirmation or the start.
        public let refusal: SharedSentence?
        /// The plan confirmed for the round, even if the computer has offered a different plan since then.
        public let planDigest: String
        public let state: RunState
    }

    public enum RunState: Decodable, Equatable, ApprovalPayload {
        case waits, starts, working, restarting, away, updated, trouble
        case nothingChanged, notFinished, offNow, busy, doesntStart, notStarted
        /// It asks its person first whether this phone may update it. Then the same confirmation counts.
        case allowThere
        case other(String)

        public init(from decoder: any Decoder) throws {
            switch try decoder.singleValueContainer().decode(String.self) {
            case "waits": self = .waits
            case "starts": self = .starts
            case "working": self = .working
            case "restarting": self = .restarting
            case "away": self = .away
            case "updated": self = .updated
            case "trouble": self = .trouble
            case "nothing_changed": self = .nothingChanged
            case "not_finished": self = .notFinished
            case "off_now": self = .offNow
            case "busy": self = .busy
            case "doesnt_start": self = .doesntStart
            case "allow_there": self = .allowThere
            case "not_started": self = .notStarted
            case let name: self = .other(name)
            }
        }
    }

    public enum Next: Decodable, Equatable, ApprovalPayload {
        case start(id: String, plan: String)
        case wait
        case askToGoOn(about: String, then: String, says: SharedSentence, button: SharedSentence)
        case askAgain(ids: [String], says: SharedSentence)
        case done
        /// Nothing can go on any more.
        case over
        case other

        public init(from decoder: any Decoder) throws {
            if let word = try? decoder.singleValueContainer().decode(String.self) {
                switch word {
                case "wait": self = .wait
                case "done": self = .done
                case "over": self = .over
                default: self = .other
                }
                return
            }
            guard let tag = try? SendingTag(decoder) else {
                self = .other
                return
            }
            switch tag.name {
            case "start":
                let plan: PlannedReply = try tag.read()
                self = .start(id: plan.id, plan: plan.planDigest)
            case "askToGoOn":
                struct Question: Decodable { let about: String, then: String, says: SharedSentence, button: SharedSentence }
                let question: Question = try tag.read()
                self = .askToGoOn(about: question.about, then: question.then, says: question.says, button: question.button)
            case "askAgain":
                struct Question: Decodable { let ids: [String], says: SharedSentence }
                let question: Question = try tag.read()
                self = .askAgain(ids: question.ids, says: question.says)
            default:
                self = .other
            }
        }

        private struct PlannedReply: Decodable { let id: String, planDigest: String }
    }
}
