import Foundation

/// What a cache step claims about its session's prompt cache. The contract
/// names six; a value this build does not know is a newer verdict and reads as
/// `other` with its spelling kept, never as `unknown`, which means the cache's
/// health could not be judged for that step.
enum CacheStepVerdict: Equatable, Sendable {
    case coldStart
    case stable
    case warning
    case bust
    case fullBust
    case unknown
    /// A verdict a newer provider computes. Shown as received.
    case other(String)

    init(raw: String) {
        switch raw {
        case "cold_start": self = .coldStart
        case "stable": self = .stable
        case "warning": self = .warning
        case "bust": self = .bust
        case "full_bust": self = .fullBust
        case "unknown": self = .unknown
        default: self = .other(raw)
        }
    }

    /// The verdict as the wire spells it, so a value this build does not know
    /// makes the round trip unchanged.
    var raw: String {
        switch self {
        case .coldStart: "cold_start"
        case .stable: "stable"
        case .warning: "warning"
        case .bust: "bust"
        case .fullBust: "full_bust"
        case .unknown: "unknown"
        case let .other(raw): raw
        }
    }
}

/// Where a step came from. `file` is a step read from a harness store or a
/// runner's durable log, `runner` one known so far only from a runner's bus
/// event; a newer source reads as `other` with its spelling kept.
enum CacheStepSource: Equatable, Sendable {
    case file
    case runner
    case other(String)

    init(raw: String) {
        switch raw {
        case "file": self = .file
        case "runner": self = .runner
        default: self = .other(raw)
        }
    }

    var raw: String {
        switch self {
        case .file: "file"
        case .runner: "runner"
        case let .other(raw): raw
        }
    }
}

/// Whether a step's request body grew or shrank on a prompt drop. Open: a
/// newer value reads as `other` with its spelling kept.
enum CacheRequestSize: Equatable, Sendable {
    case smaller
    case notSmaller
    case other(String)

    init(raw: String) {
        switch raw {
        case "smaller": self = .smaller
        case "not_smaller": self = .notSmaller
        default: self = .other(raw)
        }
    }

    var raw: String {
        switch self {
        case .smaller: "smaller"
        case .notSmaller: "not_smaller"
        case let .other(raw): raw
        }
    }
}

extension CacheStepRow {
    var stepVerdict: CacheStepVerdict { CacheStepVerdict(raw: verdict) }

    var stepSource: CacheStepSource? { source.map(CacheStepSource.init(raw:)) }

    var checkedRequestSize: CacheRequestSize? { requestSize.map(CacheRequestSize.init(raw:)) }
}
