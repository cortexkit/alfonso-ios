import Foundation

extension ReturnRules {
    public struct Page: Decodable, Equatable, ApprovalPayload {
        public let run: Run?
        public let checklist: Checklist?
        public let notice: Notice?
        /// Use only when a held part's refusal identifies this restore.
        public let listLabel: SharedSentence
    }

    public struct Run: Decodable, Equatable, ApprovalPayload {
        public let id: String?
        public let heading: SharedSentence
        public let phase: SharedSentence?
        public let progress: Progress?
        public let continuation: SharedSentence?
        public let unchanged: SharedSentence?
        public let lostRemoved: SharedSentence?
        public let causes: [RestoreCause]
        public let parts: Parts?
        public let state: State?
        public let phaseFact: Phase?
        public let alive: Bool?
        public let bytes: Bytes?
    }

    public struct Bytes: Decodable, Equatable, Sendable {
        public let done: Int64
        public let total: Int64
    }

    public struct Progress: Decodable, Equatable, ApprovalPayload {
        public let text: SharedSentence
        public let bytes: Bytes
    }

    public struct Parts: Decodable, Equatable, ApprovalPayload {
        public let heading: SharedSentence
        public let chats: SharedSentence?
        public let rows: [Part]
    }

    public struct Part: Decodable, Equatable, ApprovalPayload {
        public let id: String?
        public let title: SharedSentence
        public let state: SharedSentence?
        public let stateFact: PartState?
        public let progress: Progress?
        public let bytes: Bytes?
        public let causes: [RestoreCause]
    }

    public struct Checklist: Decodable, Equatable, ApprovalPayload {
        public let run: String?
        public let heading: SharedSentence
        public let rows: [Task]
    }

    public struct Task: Decodable, Equatable, ApprovalPayload {
        public let id: String?
        /// Pass this value back as shown, not the task id or a key from a newer page.
        public let key: UInt64?
        public let canTick: Bool
        public let done: Bool?
        public let pending: Bool
        public let causes: [RestoreCause]
    }

    public struct Notice: Decodable, Equatable, ApprovalPayload {
        public let kind: NoticeKind
        public let words: RestoreNotice
    }

    public enum State: Decodable, Equatable, ApprovalPayload {
        case running, stopped, partial, done, undone, expired, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "running": .running
            case "stopped": .stopped
            case "partial": .partial
            case "done": .done
            case "undone": .undone
            case "expired": .expired
            case let word: .other(word)
            }
        }
    }

    public enum Phase: Decodable, Equatable, ApprovalPayload {
        case here, prepare, check, place, start, undo, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "here": .here
            case "prepare": .prepare
            case "check": .check
            case "place": .place
            case "start": .start
            case "undo": .undo
            case let word: .other(word)
            }
        }
    }

    public enum PartState: Decodable, Equatable, ApprovalPayload {
        case waiting, held, preparing, prepared, placing, back, leftOut, asBefore, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "waiting": .waiting
            case "held": .held
            case "preparing": .preparing
            case "prepared": .prepared
            case "placing": .placing
            case "back": .back
            case "left_out": .leftOut
            case "as_before": .asBefore
            case let word: .other(word)
            }
        }
    }

    public enum NoticeKind: Decodable, Equatable, ApprovalPayload {
        case notSent, refused, mayHaveRun, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "not_sent": .notSent
            case "refused": .refused
            case "may_have_run": .mayHaveRun
            case let word: .other(word)
            }
        }
    }
}
