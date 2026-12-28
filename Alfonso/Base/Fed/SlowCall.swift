import Foundation
import SubcFed

/// One management call that took long enough to be felt, as the phone saw it.
package struct SlowCall: Sendable, Equatable {
    /// A call under this is not worth reporting: a reader does not notice it.
    package static let threshold: Duration = .seconds(1)
    /// How many are kept. The screen shows a recent pattern, not a history.
    package static let limit = 8

    package let method: String
    package let milliseconds: Int
    package let finishedAt: Date

    /// `calls` with this one appended if it was slow, dropping the oldest past
    /// the limit.
    package static func recording(
        method: String, elapsed: Duration, in calls: [SlowCall], now: Date = Date()
    ) -> [SlowCall] {
        guard elapsed >= threshold else { return calls }
        let (seconds, attoseconds) = elapsed.components
        let milliseconds = Int(seconds) * 1_000 + Int(attoseconds / 1_000_000_000_000_000)
        var updated = calls
        updated.append(SlowCall(method: method, milliseconds: milliseconds, finishedAt: now))
        if updated.count > limit { updated.removeFirst(updated.count - limit) }
        return updated
    }

    /// The calls on this launch that took a second or more, newest first, and the
    /// transport's saved state, file by file.
    package static func report(_ calls: [SlowCall], stateFiles: [TransportStateFile]?) -> String {
        var lines: [String]
        if let stateFiles {
            let total = stateFiles.reduce(0) { $0 + $1.bytes }
            lines = ["Connection state saved on this phone: \(TransportStateFile.size(total))"]
            lines += stateFiles.map { "  \($0.line)" }
        } else {
            lines = ["Connection state saved on this phone: unknown"]
        }
        if calls.isEmpty {
            lines.append("No call took a second or more on this launch.")
        } else {
            let time = DateFormatter()
            time.dateFormat = "HH:mm:ss"
            lines.append("Calls that took a second or more:")
            lines += calls.reversed().map {
                "  \($0.method) \($0.milliseconds) ms at \(time.string(from: $0.finishedAt))"
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Where the last change and the last read spent their time, and how each
    /// reply ended. Admit is the time before the request leaves this phone;
    /// for a change it includes reconnect reconciliation, waiting its turn
    /// behind earlier changes, and saving the change's record.
    /// A long round trip is the network or the computer; a long wait or
    /// handling time is this phone. The reply part names the frame's kind, any
    /// error code and the body's size, never the body itself.
    package static func timingReport(change: FedCallTimings?, read: FedCallTimings?) -> String {
        func reply(_ facts: FedReplyFacts) -> String {
            let code = facts.errorCode.map { " \($0)" } ?? ""
            let body = facts.bodyOmitted ? "body omitted" : size(facts.bodyBytes)
            return "reply \(facts.kind)\(code), \(body)"
        }
        func line(_ name: String, _ timings: FedCallTimings?) -> String {
            guard let t = timings else { return "\(name): none yet on this connection" }
            return "\(name) (\(t.method)): \(t.totalMs) ms total = admit \(t.admitMs), round trip \(t.roundTripMs), "
                + "waiting \(t.queuedMs), handling \(t.terminalMs); \(reply(t.reply))"
        }
        return [line("Last change sent", change), line("Last read", read)].joined(separator: "\n")
    }

    package static func size(_ bytes: Int) -> String { "\(bytes) bytes" }

    /// The protocol features the current session settled on, so a reading can be
    /// matched to the wire it was taken over.
    package static func featuresLine(_ features: [String]?) -> String {
        guard let features else { return "Connection features: not connected" }
        return "Connection features: " + features.joined(separator: ", ")
    }

    /// Every file the transport keeps on this device, sorted by name.
    ///
    /// Each change the phone sends writes to this state, so its size is part of
    /// what a change costs. Each file's data-protection class is read too: the
    /// database and the journal files SQLite creates beside it must share one
    /// class, and only a device can show which one they actually got.
    package static func transportStateFiles(fileManager: FileManager = .default) -> [TransportStateFile]? {
        let root = AppStores.current.places.connectionState
        guard let files = fileManager.enumerator(
            at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        else { return nil }
        var found: [TransportStateFile] = []
        for case let url as URL in files {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            let protection = (try? fileManager.attributesOfItem(atPath: url.path))?[.protectionKey]
                as? FileProtectionType
            found.append(TransportStateFile(
                name: url.lastPathComponent, bytes: values?.fileSize ?? 0, protection: protection))
        }
        return found.sorted { $0.name < $1.name }
    }

    package init(method: String, milliseconds: Int, finishedAt: Date) {
        self.method = method
        self.milliseconds = milliseconds
        self.finishedAt = finishedAt
    }
}

/// One file of the transport's saved state, as the Connection screen lists it.
package struct TransportStateFile: Sendable, Equatable {
    package let name: String
    package let bytes: Int
    package let protection: FileProtectionType?

    package var line: String {
        "\(name) \(Self.size(bytes)) · \(Self.label(protection))"
    }

    package static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// The class in words; "until first unlock" is the one a background wake
    /// after a restart cannot read.
    package static func label(_ protection: FileProtectionType?) -> String {
        switch protection {
        case .complete?: "protected while locked"
        case .completeUnlessOpen?: "protected unless open"
        case .completeUntilFirstUserAuthentication?: "protected until first unlock"
        case .none?: "not protected"
        case let other?: other.rawValue
        case nil: "protection unknown"
        }
    }

    package init(name: String, bytes: Int, protection: FileProtectionType?) {
        self.name = name
        self.bytes = bytes
        self.protection = protection
    }
}
