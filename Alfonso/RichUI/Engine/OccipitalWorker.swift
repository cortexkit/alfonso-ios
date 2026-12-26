import Foundation
import OccipitalKit

/// The fixed text metrics used to record the library calls in EngineVectorTests.
/// For real text sizes, `RichTextMetricsProvider` measures with TextKit.
struct OccipitalFixedMetrics: OccipitalMetricsProvider {
    func lineHeight(style: OccipitalTextStyle) -> Double { 20 }
    func height(text: String, style: OccipitalTextStyle, width: Double, maxLines: Int?) -> Double { 20 }
    func width(text: String, style: OccipitalTextStyle) -> Double { Double(text.utf8.count) }
}

private struct OccipitalMetricsAdapter: TextMetrics {
    let provider: any OccipitalMetricsProvider

    func l(style: TextStyle) -> Double {
        guard let style = OccipitalTextStyle(rawValue: style.rawValue) else { return .nan }
        return provider.lineHeight(style: style)
    }

    func t(text: String, style: TextStyle, width: Double, maxLines: Int?) -> Double {
        guard let style = OccipitalTextStyle(rawValue: style.rawValue) else { return .nan }
        return provider.height(text: text, style: style, width: width, maxLines: maxLines)
    }

    func tw(text: String, style: TextStyle) -> Double {
        guard let style = OccipitalTextStyle(rawValue: style.rawValue) else { return .nan }
        return provider.width(text: text, style: style)
    }
}

/// Handles never reach the engine actor. The lock protects account lookup and
/// creation across workers; local strong references keep handles alive through
/// an in-flight call even when another worker closes the chat.
private final class OccipitalAccounts: @unchecked Sendable {
    static let shared = OccipitalAccounts()
    private let lock = NSLock()
    private var app: OccipitalAccount?
    private var chats: [OccipitalChatScope: OccipitalAccount] = [:]

    func open(_ scope: OccipitalChatScope) throws {
        lock.lock()
        defer { lock.unlock() }
        if app == nil { app = try OccipitalAccount.app() }
        chats[scope] = try OccipitalAccount.chat()
    }

    func close(_ scope: OccipitalChatScope) {
        lock.lock()
        defer { lock.unlock() }
        chats.removeValue(forKey: scope)
    }

    func accounts(for scope: OccipitalChatScope) -> (OccipitalAccount, OccipitalAccount)? {
        lock.lock()
        defer { lock.unlock() }
        guard let chat = chats[scope], let app else { return nil }
        return (chat, app)
    }
}

/// Only the serial queue accesses the metrics provider or creates sessions.
/// The unchecked conformance permits queue submission, not access to their state
/// from another executor. The factory gives each worker its own metrics provider.
final class OccipitalWorker: @unchecked Sendable {
    private let queue: DispatchQueue
    private var metricsID: UUID?
    private var metrics: OccipitalMetricsAdapter?
    private var streams: [UUID: ReplySession] = [:]

    init(index: Int) {
        queue = DispatchQueue(label: "io.cortexkit.rich-ui.worker.\(index)", qos: .userInitiated)
    }

    func submit(
        _ work: @escaping @Sendable (OccipitalWorker) -> OccipitalExecution,
        completion: @escaping @Sendable (OccipitalExecution) -> Void
    ) {
        queue.async { completion(work(self)) }
    }

    fileprivate static func capture(_ body: () throws -> String?) -> OccipitalCall {
        do { return OccipitalCall(status: .ok, response: try body()) }
        catch let error as OccipitalError {
            switch error {
            case .invalidArgument: return OccipitalCall(status: .invalidArgument, response: nil)
            case .refused(let json): return OccipitalCall(status: .refused, response: json)
            case .rejected(let json): return OccipitalCall(status: .rejected, response: json)
            case .measureError: return OccipitalCall(status: .measureError, response: nil)
            case .panic: return OccipitalCall(status: .panic, response: nil)
            case .sessionState: return OccipitalCall(status: .sessionState, response: nil)
            case .internal: return OccipitalCall(status: .internalError, response: nil)
            }
        } catch { return OccipitalCall(status: .internalError, response: nil) }
    }

    func open(_ scope: OccipitalChatScope) -> OccipitalExecution {
        OccipitalExecution(calls: [Self.capture {
            try OccipitalAccounts.shared.open(scope)
            return nil
        }])
    }

    /// Replays the library's batch-measurement sample without switching any app measurement to the batch API.
    static func replayBatchMeasurement(tree: String, paths: String, layout: String) -> OccipitalCall {
        capture {
            try Occipital.measureBlocks(
                tree: tree, paths: paths, layout: layout,
                metrics: OccipitalMetricsAdapter(provider: OccipitalFixedMetrics()))
        }
    }

    func close(_ scope: OccipitalChatScope) -> OccipitalExecution {
        OccipitalAccounts.shared.close(scope)
        return OccipitalExecution(calls: [])
    }

    func openStream(_ id: UUID, stamp: String, layout: String, scope: OccipitalChatScope) -> OccipitalExecution {
        guard let (chat, app) = OccipitalAccounts.shared.accounts(for: scope) else {
            return OccipitalExecution(legacy: .closedChat)
        }
        return OccipitalExecution(calls: [Self.capture {
            streams[id] = try ReplySession(stamp: stamp, layout: layout, chat: chat, app: app)
            return nil
        }])
    }

    func appendStream(_ id: UUID, bytes: Data) -> OccipitalExecution {
        guard let session = streams[id] else { return OccipitalExecution(legacy: .closedChat) }
        let result = OccipitalExecution(calls: [Self.capture { try session.chunk(bytes) }])
        if result.legacyReason != nil { streams.removeValue(forKey: id) }
        return result
    }

    func closeStream(_ id: UUID) -> OccipitalExecution {
        streams.removeValue(forKey: id)
        return OccipitalExecution(calls: [])
    }

    func finishStream(_ id: UUID, tail: Data) -> OccipitalExecution {
        guard let session = streams.removeValue(forKey: id) else { return OccipitalExecution(legacy: .closedChat) }
        return OccipitalExecution(calls: [Self.capture {
            try session.finish(tail, records: RichReplyStrings.emptyRecords)
        }])
    }

    func perform(
        _ request: OccipitalRequest, scope: OccipitalChatScope?,
        factory: OccipitalMetricsFactory, deadline: ContinuousClock.Instant?
    ) -> OccipitalExecution {
        if metricsID != factory.id {
            metrics = OccipitalMetricsAdapter(provider: factory.make())
            metricsID = factory.id
        }
        guard let metrics else { return OccipitalExecution(legacy: .library(.internalError)) }
        switch request {
        case .toolTemplate(let request):
            let profile: ToolTemplateProfile
            switch request.profile {
            case .row: profile = .row
            case .page: profile = .page
            }
            return OccipitalExecution(calls: [Self.capture {
                try Occipital.evaluateToolTemplate(request.source, profile: profile,
                    executionDialect: request.executionDialect, input: request.input,
                    truncatedFields: request.truncatedFields, view: request.view,
                    nowMs: request.nowMs, zone: request.zone, notice: request.notice)
            }])
        case .checkProgram(let source, let context):
            return OccipitalExecution(calls: [Self.capture { try Occipital.checkProgram(source, context: context) }])
        case .measureTree(let tree, let layout):
            return OccipitalExecution(calls: [Self.capture { try Occipital.measureTree(tree: tree, layout: layout, metrics: metrics) }])
        case .measureBlock(let tree, let path, let layout):
            return OccipitalExecution(calls: [Self.capture { try Occipital.measureBlock(tree: tree, path: path, layout: layout, metrics: metrics) }])
        case .reply(let stamp, let layout, let steps):
            guard let scope, let (chat, app) = OccipitalAccounts.shared.accounts(for: scope) else {
                return OccipitalExecution(legacy: .closedChat)
            }
            var session: ReplySession?
            var calls = [Self.capture {
                session = try ReplySession(stamp: stamp, layout: layout, chat: chat, app: app)
                return nil
            }]
            guard let session else { return OccipitalExecution(calls: calls) }
            for step in steps {
                if let deadline, ContinuousClock.now >= deadline { return OccipitalExecution(legacy: .timeout) }
                let call = Self.capture {
                    switch step {
                    case .chunk(let bytes): return try session.chunk(bytes)
                    case .finish(let tail, let records): return try session.finish(tail, records: records)
                    case .event(let event): return try session.event(event)
                    case .measure(let layout): return try session.measure(layout: layout, metrics: metrics)
                    }
                }
                calls.append(call)
                // A recovered panic invalidates the session; free it on this
                // queue instead of passing the damaged handle to another call.
                if call.status == .panic || call.status == .internalError { break }
            }
            return OccipitalExecution(calls: calls)
        }
    }
}
