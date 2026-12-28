import CoreFoundation
import Foundation

package enum ConnectionReport: Sendable, Equatable {
    case report(bytes: Data, omittedCount: Int)
    case empty
    case nothingRecognizable(omittedCount: Int)
    case failed

    package static func build(from log: ConnectionLog = .app) async -> Self {
        do { return try await log.withReportSnapshot { try sanitize($0) } }
        catch { return .failed }
    }

    package var canShare: Bool {
        if case .report = self { return true }
        return false
    }

    package struct ShareFile: Sendable {
        package let url: URL

        fileprivate init(url: URL) { self.url = url }

        /// Call after the activity sheet finishes or cancels, or if presentation never starts.
        package func finish() async { await ConnectionReportExports.shared.finish(url) }
    }

    package func prepareShare(in temporaryDirectory: URL = FileManager.default.temporaryDirectory) async throws -> ShareFile? {
        guard case let .report(bytes, _) = self else { return nil }
        return try await ConnectionReportExports.shared.write(bytes, in: temporaryDirectory)
    }

    private enum Event: String {
        case launch, phase, path, teardown, dial, candidate, mirror, backoff, relay, transport
        case session, sessionSetup, connectTime, sessionProof, call, unreadable, approvalKey, tapKey, share
    }

    private static func sanitize(_ rows: [ConnectionLog.SnapshotRow]) throws -> Self {
        guard !rows.isEmpty else { return .empty }
        var labels: [Data: String] = [:]
        var cleanRows: [[String: Any]] = []
        for row in rows {
            guard let process = row.process, let event = Event(rawValue: row.event),
                  var fields = fields(for: event, in: row.fields) else { continue }
            let hasComputer: Bool
            switch event {
            case .teardown, .dial, .session, .sessionSetup, .connectTime, .sessionProof, .approvalKey, .tapKey:
                guard row.fields["computer"] is String else { continue }
                hasComputer = true
            case .share:
                guard row.fields["computer"] == nil || row.fields["computer"] is String else { continue }
                hasComputer = row.fields["computer"] != nil
            default:
                hasComputer = false
            }
            if hasComputer, let name = row.fields["computer"] as? String {
                // Swift String equality folds canonically equivalent spellings.
                // The log only has a display name, so group by its exact bytes.
                let key = Data(name.utf8)
                let label = labels[key] ?? "Computer \(labels.count + 1)"
                labels[key] = label
                fields["computer"] = label
            }
            cleanRows.append(["wallTimeMS": row.time, "process": process.rawValue,
                              "event": event.rawValue, "fields": fields])
        }
        let omitted = rows.count - cleanRows.count
        guard !cleanRows.isEmpty else { return .nothingRecognizable(omittedCount: omitted) }
        var bytes = Data()
        for object in [["omittedCount": omitted]] + cleanRows {
            try bytes.append(JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
            bytes.append(10)
        }
        return .report(bytes: bytes, omittedCount: omitted)
    }

    private typealias Log = ConnectionLog

    private struct Field {
        let name: String
        let optional: Bool
        let decode: (Any) -> Any?

        init(_ name: String, optional: Bool = false, decode: @escaping (Any) -> Any?) {
            self.name = name
            self.optional = optional
            self.decode = decode
        }

        static func choice<Value: RawRepresentable>(_ name: String, _ type: Value.Type,
                                                     optional: Bool = false) -> Self where Value.RawValue == String {
            Self(name, optional: optional) { ($0 as? String).flatMap(type.init(rawValue:))?.rawValue }
        }

        static func integer(_ name: String, optional: Bool = false, signed: Bool = false) -> Self {
            Self(name, optional: optional) {
                guard let value = Log.integer($0), signed || value >= 0 else { return nil }
                return value
            }
        }

        static func boolean(_ name: String) -> Self {
            Self(name) {
                guard let value = $0 as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
                return value.boolValue
            }
        }

        static func duration(_ name: String) -> Self {
            Self(name, optional: true) {
                guard let value = $0 as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
                      value.doubleValue.isFinite, value.doubleValue >= 0 else { return nil }
                return value.doubleValue
            }
        }

        static func interfaces(_ name: String, optional: Bool = false) -> Self {
            Self(name, optional: optional) {
                guard let values = $0 as? [[String: Any]] else { return nil }
                let kinds = values.compactMap { ($0["kind"] as? String).flatMap(Log.InterfaceKind.init(rawValue:)) }
                guard kinds.count == values.count else { return nil }
                return kinds.map { ["kind": $0.rawValue] }
            }
        }

        static func counts(_ name: String, keys: [String]) -> Self {
            Self(name, optional: true) {
                guard let values = $0 as? [String: Any] else { return nil }
                return read(keys.map { .integer($0) }, in: values)
            }
        }

        static func read(_ schema: [Self], in input: [String: Any]) -> [String: Any]? {
            var output: [String: Any] = [:]
            for field in schema {
                if field.optional && input[field.name] == nil { continue }
                guard let raw = input[field.name], let value = field.decode(raw) else { return nil }
                output[field.name] = value
            }
            return output
        }
    }

    private static func fields(for event: Event, in input: [String: Any]) -> [String: Any]? {
        let result = Field.choice("result", Log.Cause.self, optional: true)
        let milliseconds = Field.integer("milliseconds", optional: true)
        let suppression = Field.duration("suppressionSeconds")
        let operation = Field.choice("operation", FedOperation.self)
        let schema: [Field]
        switch event {
        case .launch: schema = []
        case .phase: schema = [.choice("phase", Log.Phase.self), .boolean("protectedDataAvailable")]
        case .path:
            schema = [.interfaces("oldInterfaces", optional: true), .choice("oldStatus", Log.Status.self, optional: true),
                      .interfaces("newInterfaces"), .choice("newStatus", Log.Status.self), .boolean("hop")]
        case .teardown: schema = [.choice("initiator", Log.Initiator.self), .choice("cause", Log.Cause.self)]
        case .dial:
            schema = [.choice("step", Log.DialStep.self), .choice("caller", Log.Caller.self), .integer("waiters"),
                      milliseconds, result]
        case .candidate:
            schema = [.choice("kind", Log.Kind.self), .choice("decision", Log.Decision.self),
                      .choice("source", Log.Source.self, optional: true),
                      .choice("reason", Log.Cause.self, optional: true), suppression]
        case .mirror:
            schema = [.choice("socket", Log.Socket.self, optional: true), .choice("state", Log.SocketState.self, optional: true),
                      .choice("decision", Log.Decision.self, optional: true), result, suppression,
                      .counts("countsByKind", keys: Log.Kind.allCases.map(\.rawValue)),
                      .counts("countsByProvenance", keys: ["self", "observed"])]
        case .backoff:
            schema = [.choice("change", Log.Change.self), .choice("stage", Log.Stage.self), .choice("reason", Log.Cause.self)]
        case .relay: schema = [.choice("edge", Log.Edge.self), milliseconds, result]
        case .transport: schema = [.choice("kind", Log.Kind.self), .choice("edge", Log.Edge.self), milliseconds, result]
        case .session: schema = [.choice("state", Log.Session.self), .choice("cause", Log.Cause.self)]
        case .sessionSetup:
            schema = [.integer("helloMs", signed: true), .integer("localCatalogSentMs", signed: true),
                      .integer("peerCatalogAppliedMs", signed: true), .integer("readyMs", signed: true),
                      .integer("appAttestMs", optional: true, signed: true)]
        case .connectTime:
            schema = [.choice("kind", Log.Kind.self), .boolean("quantumSafeLink"), .integer("failedPaths"),
                      .integer("readyMs"), .integer("firstAnswerMs")]
        case .sessionProof: schema = [.choice("failure", Log.ProofFailure.self)]
        case .call: schema = [operation, .integer("waitMilliseconds"), Field("outcome", decode: callOutcome)]
        case .unreadable: schema = [operation]
        case .approvalKey: schema = [.choice("step", Log.ApprovalKeyStep.self)]
        case .tapKey: schema = [.choice("step", Log.TapKeyStep.self)]
        case .share:
            schema = [.choice("stage", Log.ShareStage.self), .choice("edge", Log.Edge.self, optional: true),
                      Field("offered", optional: true) {
                          guard let values = $0 as? [String] else { return nil }
                          let kinds = values.compactMap(Log.Kind.init(rawValue:))
                          return kinds.count == values.count ? kinds.map(\.rawValue) : nil
                      }, milliseconds, result]
        }
        return Field.read(schema, in: input)
    }

    private static func callOutcome(_ raw: Any) -> Any? {
        guard let value = raw as? String else { return nil }
        switch value {
        case Log.CallOutcome.undispatched.value: return Log.CallOutcome.undispatched.value
        case Log.CallOutcome.replied.value: return Log.CallOutcome.replied.value
        case Log.CallOutcome.noReply.value: return Log.CallOutcome.noReply.value
        case Log.CallOutcome.settled.value: return Log.CallOutcome.settled.value
        case Log.CallOutcome.fencedLocally.value: return Log.CallOutcome.fencedLocally.value
        case Log.CallOutcome.ownEffectUnknown.value: return Log.CallOutcome.ownEffectUnknown.value
        case Log.CallOutcome.notOffered.value: return Log.CallOutcome.notOffered.value
        case "refused fed_target_unavailable": return "refused fed_target_unavailable"
        case "refused fed_busy": return "refused fed_busy"
        case "refused fed_unknown_module": return "refused fed_unknown_module"
        case "refused fed_not_exposed": return "refused fed_not_exposed"
        case "refused fed_unknown_operation": return "refused fed_unknown_operation"
        default: return value.hasPrefix("refused ") ? "refused" : nil
        }
    }
}

private actor ConnectionReportExports {
    static let shared = ConnectionReportExports()
    private var live: Set<URL> = []
    private var finished: Set<URL> = []

    func write(_ bytes: Data, in temporaryDirectory: URL) throws -> ConnectionReport.ShareFile {
        let folder = temporaryDirectory.appendingPathComponent("AlfonsoConnectionReports", isDirectory: true)
        // Only retry removal of files this process has already released. A file
        // with an unrecognized owner could still be in use by a share activity.
        for url in finished.filter({ $0.deletingLastPathComponent() == folder }) { remove(url) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("alfonso-connection-log-\(UUID().uuidString).txt")
        try bytes.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        live.insert(url)
        return .init(url: url)
    }

    func finish(_ url: URL) {
        guard live.remove(url) != nil else { return }
        remove(url)
    }

    private func remove(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
            finished.remove(url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            finished.remove(url)
        } catch {
            finished.insert(url)
        }
    }
}
