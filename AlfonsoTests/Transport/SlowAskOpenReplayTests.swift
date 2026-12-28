import CoreFoundation
import CryptoKit
import os
import QuartzCore
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Replays a captured ask in the real page. Set `TEST_RUNNER_SLOW_ASK_REPLAY_DIR`
/// to the fixture directory when invoking xcodebuild; nothing runs by default.
@MainActor @Suite(.serialized)
struct SlowAskOpenReplayTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SLOW_ASK_REPLAY_DIR"] != nil))
    func openCapturedAsk() async throws {
        let variables = ProcessInfo.processInfo.environment
        let directory = URL(fileURLWithPath: try #require(variables["SLOW_ASK_REPLAY_DIR"]))
        let fixture = try ReplayInput(directory: directory)
        let client = ReplayClient(input: fixture,
            latency: Double(variables["SLOW_ASK_LATENCY_MS"] ?? "125") ?? 125,
            bandwidth: Double(variables["SLOW_ASK_BYTES_PER_SECOND"] ?? "1000000") ?? 1_000_000)
        let listed = try await client.pendingAsks()
        try #require(listed.unreadable.isEmpty)
        let row = try #require(listed.asks.first)
        try #require(row.thread?.count == 107)
        try #require(row.thread?.flatMap { $0.attachments ?? [] }.count == 8)
        try #require(row.attachments?.count == 14)
        let held = variables["SLOW_ASK_START"] == "held"
        let environment = AppEnvironment(managementClient: client, transportDescription: "Replay",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
        let engine = environment.projects.askEngine
        let activity = UserActivityMonitor()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = try #require(scene.keyWindow)
        let previous = window.rootViewController
        let landing = UIViewController()
        landing.view.backgroundColor = .systemBackground
        let button = UIButton(type: .system)
        button.setTitle("Open captured ask", for: .normal)
        button.frame = CGRect(x: 20, y: 120, width: 240, height: 48)
        landing.view.addSubview(button)
        let navigation = UINavigationController(rootViewController: landing)
        navigation.setNavigationBarHidden(true, animated: false)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.rootViewController = previous }
        try await Task.sleep(for: .milliseconds(350))

        let probe = ReplayFrameProbe(window: window, question: row.question)
        button.addAction(UIAction { _ in
            probe.start()
            let page = AskRecordScreen(requestID: row.requestID, engine: engine, initial: held ? row : nil,
                environment: environment, activity: activity, sceneState: scene.activationState)
            navigation.pushViewController(page, animated: false)
        }, for: .touchUpInside)
        // Give Instruments time to attach to the hosted test before sending the action.
        if let delay = Double(variables["SLOW_ASK_TRACE_WAIT_S"] ?? "") {
            try await Task.sleep(for: .seconds(delay))
        }
        button.sendActions(for: .touchUpInside)
        try await Task.sleep(for: .seconds(6))
        let frame = probe.finish()
        let events = await client.events(since: frame.start)
        let result = ReplayResult(start: held ? "held" : "by-id", frame: frame, requests: events)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(result)
        if let output = variables["SLOW_ASK_REPLAY_OUTPUT"] {
            try data.write(to: URL(fileURLWithPath: output))
        }
        print("SLOW ASK REPLAY\n\(String(decoding: data, as: UTF8.self))")
        #expect(frame.questionMs != nil, "The question was not visible to the frame probe")
    }
}

private struct ReplayInput: Sendable {
    struct Attachment: Decodable, Sendable {
        let isCurrent: Int
        let currentOrdinal: Int?
        let artifactId: String
        let kind: String
        let mime: String
        let byteCount: Int
        let digest: String
        let title: String

        var wire: [String: Any] {
            ["artifactId": artifactId, "kind": kind, "mime": mime, "byteCount": byteCount,
             "title": title, "sealed": true]
        }
    }

    struct File: Sendable {
        let body: Data
        let statReply: Data
        let mime: String
    }

    let getReply: Data
    let listReply: Data
    let requestID: String
    let files: [String: File]
    let fileIDs: [String]

    init(directory: URL) throws {
        let rows = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appending(path: "ask-row.json")))
        let row = try #require((rows as? [[String: Any]])?.first)
        let id = try #require(row["request_id"] as? String)
        requestID = id
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let attachments = try decoder.decode([Attachment].self,
            from: Data(contentsOf: directory.appending(path: "attachments.json")))
            .filter { $0.isCurrent == 1 }.sorted { ($0.currentOrdinal ?? -1) < ($1.currentOrdinal ?? -1) }
        try #require(attachments.map(\.currentOrdinal) == (0..<14).map(Optional.some))
        fileIDs = attachments.map(\.artifactId)
        let indexed = Dictionary(uniqueKeysWithValues: attachments.map { ($0.artifactId, $0) })
        files = try indexed.mapValues { attachment in
            let body = try Data(contentsOf: directory.appending(path: "blobs").appending(path: attachment.digest))
            try #require(body.count == attachment.byteCount)
            // The blob name is the store digest; the range RPC uses SHA-256.
            let hash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
            let stat = try Self.envelope(["size": body.count, "sealed": true, "sha256": hash,
                "mime": attachment.mime, "title": attachment.title])
            return File(body: body, statReply: stat, mime: attachment.mime)
        }
        // The pinned ask-form and ask-attachments samples use the public camel-case
        // fields and expand artifact IDs into metadata, including in each turn.
        let fields = ["recipient_kind": "recipientKind", "asker_session_id": "askerSessionID",
            "asker_agent_id": "askerAgentID", "question": "question", "context": "context",
            "why_it_matters": "whyItMatters", "scope": "scope", "reversibility": "reversibility",
            "default_decision": "defaultDecision", "asked_at": "askedAt", "answer_kind": "answerKind",
            "urgency": "urgency", "purpose": "purpose", "deliver": "deliver", "revision": "revision",
            "updated_at": "updatedAtMs", "renudge_attempts": "renudgeAttempts", "form_round": "round",
            "form_title": "title"]
        var record: [String: Any] = ["requestID": id, "answerPhotos": true]
        for (stored, wire) in fields {
            if let value = row[stored], !(value is NSNull) { record[wire] = value }
        }
        record["question"] = row["form_title"]
        if let revision = row["revision_deliver_revision"] as? Int,
           let deliver = row["revision_deliver"] as? String {
            record["revisionDeliver"] = ["revision": revision, "deliver": deliver]
        }
        for (stored, wire) in ["blocking": "blocking", "material_damage": "materialDamage"] {
            record[wire] = (row[stored] as? Int ?? 0) != 0
        }
        for (stored, wire) in ["form_rounds_json": "rounds", "revisions_json": "revisions",
                               "silence_policy_json": "silencePolicy", "options_json": "options", "refs_json": "refs"] {
            if let encoded = row[stored] as? String {
                record[wire] = try JSONSerialization.jsonObject(with: Data(encoded.utf8))
            }
        }
        let threadJSON = try #require(row["thread_json"] as? String)
        let thread = try #require(try JSONSerialization.jsonObject(with: Data(threadJSON.utf8)) as? [[String: Any]])
        record["thread"] = try thread.map { original in
            var entry = original
            if let ids = entry["artifactIds"] as? [String] {
                entry["attachments"] = try ids.map { id in try #require(indexed[id]).wire }
            }
            return entry
        }
        record["attachments"] = attachments.map(\.wire)
        getReply = try Self.envelope(record)
        listReply = try Self.envelope(["asks": [record]])
    }

    private static func envelope(_ result: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["result": result], options: [.sortedKeys])
    }
}

private let replayLog = OSLog(subsystem: "io.cortexkit.alfonso.replay", category: .pointsOfInterest)

private struct ReadEvent: Codable, Sendable {
    let method: String
    let artifact: String?
    let mime: String?
    let offset: Int?
    let bytes: Int
    let priority: String
    let started: Double
    var ended: Double?
}

private actor ReplayClient: ManagementClient {
    let input: ReplayInput
    let latency: Double
    let bandwidth: Double
    private var linkFree: Double = 0
    private var reads: [ReadEvent] = []

    init(input: ReplayInput, latency: Double, bandwidth: Double) {
        self.input = input
        self.latency = max(0, latency) / 1_000
        self.bandwidth = max(1, bandwidth)
    }

    func events(since start: Double) -> [ReadEvent] { reads.filter { $0.started >= start } }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let started = CACurrentMediaTime()
        let artifact = params["artifactId"] as? String ?? (params["index"] as? Int).flatMap {
            input.fileIDs.indices.contains($0) ? input.fileIDs[$0] : nil
        }
        let file = artifact.flatMap { input.files[$0] }
        let offset = params["offset"] as? Int
        let length = params["length"] as? Int
        let response: Data
        switch method {
        case FedOperation.askGet.rawValue:
            guard params["requestID"] as? String == input.requestID else { throw unsupported(method) }
            response = input.getReply
        case FedOperation.askListPendingForUser.rawValue:
            response = input.listReply
        case FedOperation.artifactStat.rawValue:
            guard let file else { throw unsupported(method) }
            response = file.statReply
        case FedOperation.artifactReadRange.rawValue:
            guard let file, let offset, let length, offset >= 0, offset <= file.body.count, length >= 0,
                  length <= file.body.count - offset else { throw unsupported(method) }
            response = Data(file.body[offset..<(offset + length)])
        default:
            throw unsupported(method)
        }
        let slot = reads.count
        reads.append(ReadEvent(method: method, artifact: artifact, mime: file?.mime,
            offset: offset, bytes: response.count, priority: String(describing: ManagementReadPriority.current),
            started: started))
        let signpost = OSSignpostID(log: replayLog)
        os_signpost(.begin, log: replayLog, name: "Fixture RPC", signpostID: signpost, "%{public}@", method)
        defer {
            reads[slot].ended = CACurrentMediaTime()
            os_signpost(.end, log: replayLog, name: "Fixture RPC", signpostID: signpost)
        }
        var deadline = started + latency
        // Concurrent ranges share one simulated upload link. Round-trip delays
        // can overlap, but each response reserves its bytes once the link is free.
        if method == FedOperation.artifactReadRange.rawValue {
            deadline = max(deadline, linkFree) + Double(response.count) / bandwidth
            linkFree = deadline
        }
        try await Task.sleep(for: .seconds(max(0, deadline - CACurrentMediaTime())))
        os_signpost(.begin, log: replayLog, name: "Transport envelope", signpostID: signpost)
        defer { os_signpost(.end, log: replayLog, name: "Transport envelope", signpostID: signpost) }
        return try FedManagementClient.decodeReply(body: response, method: method)
    }

    private func unsupported(_ method: String) -> ManagementCallError {
        ManagementCallError(message: "Not in the captured ask replay: \(method)")
    }
}

private struct ReplayResult: Codable {
    let start: String
    let frame: ReplayFrameProbe.Result
    let requests: [ReadEvent]
}

@MainActor
private final class ReplayFrameProbe {
    struct Result: Codable {
        let start: Double
        let questionMs: Double?
        let threadMs: Double?
        let mainAwakeThroughQuestionMs: Double?
        let longestAwakeFirstFiveSecondsMs: Double
        let observationMs: Double
        let longestAwakeStartMs: Double
    }

    private let window: UIWindow
    private let question: String
    private var observer: CFRunLoopObserver?
    private var awake: Double?
    private var startTime = 0.0
    private var questionTime: Double?
    private var threadTime: Double?
    private var awakeThroughQuestion = 0.0
    private var longest = 0.0
    private var longestStart = 0.0
    private var nextFrameCheck = 0.0

    init(window: UIWindow, question: String) {
        self.window = window
        self.question = question
    }

    func start() {
        observer = CFRunLoopObserverCreateWithHandler(nil,
            CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue |
            CFRunLoopActivity.beforeSources.rawValue | CFRunLoopActivity.exit.rawValue,
            true, CFIndex.max) { [weak self] _, activity in
                MainActor.assumeIsolated { self?.sample(activity) }
            }
        if let observer { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
        startTime = CACurrentMediaTime()
        awake = startTime
        os_signpost(.event, log: replayLog, name: "Open ask action")
    }

    private func sample(_ activity: CFRunLoopActivity) {
        let now = CACurrentMediaTime()
        switch activity {
        case .afterWaiting: awake = now
        case .beforeSources: if awake == nil { awake = now }
        case .beforeWaiting, .exit:
            if let awake {
                let elapsed = max(0, min(now, startTime + 5) - awake)
                if elapsed > longest { longest = elapsed; longestStart = awake }
                if questionTime == nil { awakeThroughQuestion += now - awake }
            }
            awake = nil
            if now >= nextFrameCheck { inspectCommittedLayout(at: now) }
        default: break
        }
    }

    private func inspectCommittedLayout(at now: Double) {
        guard questionTime == nil || threadTime == nil else { return }
        // The observer runs after the layout commit. Check only viewport
        // intersections: an eager scroll view may expose offscreen elements.
        let viewport = window.convert(window.bounds.inset(by: window.safeAreaInsets), to: nil)
        let elements = accessibilityLeaves(in: window)
        func visible(_ element: NSObject) -> Bool {
            let rect = element.accessibilityFrame
            return rect.width > 0 && rect.height > 0 && viewport.intersects(rect)
        }
        if questionTime == nil, elements.contains(where: { $0.accessibilityLabel?.contains(question) == true && visible($0) }) {
            questionTime = now
            os_signpost(.event, log: replayLog, name: "Question committed")
        }
        if threadTime == nil, elements.contains(where: { $0.accessibilityLabel?.lowercased() == "clarification" && visible($0) }) {
            threadTime = now
            os_signpost(.event, log: replayLog, name: "Thread heading committed")
        }
        // After the first frame only coarse visibility polling is necessary.
        if questionTime != nil { nextFrameCheck = now + 0.1 }
    }

    private func accessibilityLeaves(in root: UIView) -> [NSObject] {
        var visited: Set<ObjectIdentifier> = []
        var retained: [NSObject] = []
        var leaves: [NSObject] = []
        func visit(_ node: NSObject) {
            guard !node.accessibilityElementsHidden, visited.insert(ObjectIdentifier(node)).inserted else { return }
            if let view = node as? UIView, view.isHidden || view.alpha < 0.01 { return }
            retained.append(node)
            if node.isAccessibilityElement { leaves.append(node); return }
            if let children = node.accessibilityElements {
                children.compactMap { $0 as? NSObject }.forEach(visit)
            } else {
                let count = node.accessibilityElementCount()
                if count > 0 && count != NSNotFound {
                    for index in 0..<count {
                        if let child = node.accessibilityElement(at: index) as? NSObject { visit(child) }
                    }
                } else if let view = node as? UIView {
                    view.subviews.forEach(visit)
                }
            }
        }
        visit(root)
        return leaves
    }

    func finish() -> Result {
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        self.observer = nil
        let now = CACurrentMediaTime()
        os_signpost(.event, log: replayLog, name: "Observation ended")
        return Result(start: startTime, questionMs: questionTime.map { ($0 - startTime) * 1_000 },
            threadMs: threadTime.map { ($0 - startTime) * 1_000 },
            mainAwakeThroughQuestionMs: questionTime.map { _ in awakeThroughQuestion * 1_000 },
            longestAwakeFirstFiveSecondsMs: longest * 1_000, observationMs: (now - startTime) * 1_000,
            longestAwakeStartMs: (longestStart - startTime) * 1_000)
    }
}
