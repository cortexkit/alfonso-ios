import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct AskReadingPositionTests {
    @Test func unchangedPollKeepsTheVisibleTurn() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let before = try await fixture.scrollToMiddle()
        let renders = fixture.page.viewsReconfigured
        let reads = await fixture.client.reads
        await fixture.poll()
        #expect(await fixture.client.reads == reads + 1)
        #expect(fixture.page.viewsReconfigured == renders)
        fixture.expectPosition(before, phase: "unchanged poll")
    }

    @Test func changedPollKeepsTheVisibleTurn() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let before = try await fixture.scrollToMiddle()
        let old = try #require(fixture.page.clarificationThreadView)
        await fixture.client.updateRecord(try Fixture.record(title: "The renamed evidence title now wraps onto several lines "
            + "so it also changes the measured height of turns referencing it.", revision: 2))
        await fixture.poll()
        let rebuilt = fixture.page.clarificationThreadView !== old
        try #require(rebuilt)
        fixture.expectPosition(before, phase: "changed poll rebuild")
        try await fixture.settle()
        fixture.expectPosition(before, phase: "changed poll measurement")
    }

    @Test func fleetMentionRefreshKeepsTheVisibleTurn() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let before = try await fixture.scrollToMiddle()
        let old = try #require(fixture.page.clarificationThreadView)
        fixture.directory.update([.init(agentID: "reader", name: "Release reviewer", harness: "codex", session: "review", creature: nil)])
        fixture.page.refreshContent()
        let rebuilt = fixture.page.clarificationThreadView !== old
        try #require(rebuilt)
        fixture.expectPosition(before, phase: "fleet rebuild")
        try await fixture.settle()
        fixture.expectPosition(before, phase: "fleet measurement")
    }

    @Test func attachmentCompletionKeepsTheVisibleTurn() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let ref = AskAttachmentRef.inline(0)
        let fetch = Task { await fixture.model.fetchAttachment(requestID: fixture.id, ref: ref) }
        defer { Task { await fixture.client.releaseFile() } }
        try #require(await WatchTestSupport.eventually { fixture.model.attachmentFetchState(requestID: fixture.id, ref: ref) == .loading })
        let before = try await fixture.scrollToMiddle()
        let renders = fixture.page.viewsReconfigured
        await fixture.client.releaseFile()
        await fetch.value
        fixture.page.refreshContent()
        try #require(fixture.page.viewsReconfigured > renders)
        #expect(fixture.model.attachmentFetchState(requestID: fixture.id, ref: ref) == .failed(nil))
        fixture.expectPosition(before, phase: "attachment completion")
        try await fixture.settle()
        fixture.expectPosition(before, phase: "attachment measurement")
    }

    @Test func photoPreviewArrivalKeepsTheVisibleTurn() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let before = try await fixture.scrollToMiddle()
        let renders = fixture.page.viewsReconfigured
        let ref = AskAttachmentRef.inline(1)
        #expect(fixture.model.attachmentPhotoPreviews[fixture.id]?[ref] == nil)
        await fixture.model.fetchAttachment(requestID: fixture.id, ref: ref)
        fixture.page.refreshContent()
        try #require(fixture.model.attachmentPhotoPreviews[fixture.id]?[ref] != nil)
        #expect(fixture.page.viewsReconfigured > renders)
        fixture.expectPosition(before, phase: "photo preview arrival")
        try await fixture.settle()
        fixture.expectPosition(before, phase: "photo preview measurement")
    }

    @Test func incomingReplyDoesNotClearAnUnsentClarification() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let editor = try #require(fixture.page.mentionEditors["clarification"]?.editor)
        editor.inputView = UIView(frame: .zero)
        try #require(editor.becomeFirstResponder())
        editor.insertText("My unsent follow-up")
        try #require(fixture.page.clarificationText == "My unsent follow-up")

        await fixture.client.updateRecord(try Fixture.record(appendReply: true))
        await fixture.poll()
        try #require(fixture.page.clarificationThreadView?.input.entries.count == 41)
        #expect(editor.isFirstResponder)
        #expect(editor.text == "My unsent follow-up")
        #expect(fixture.page.clarificationText == "My unsent follow-up")
    }

    @Test func evidenceSectionKeepsItsPositionWhenTheOpeningGrows() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try await fixture.settle()
        let old = try #require(fixture.page.evidenceSection?.block)
        let scroll = fixture.page.scroll
        scroll.contentOffset.y = old.convert(old.bounds, to: scroll).minY - scroll.adjustedContentInset.top + 10
        try await fixture.settle()
        let before = old.convert(old.bounds, to: fixture.window).minY
        let context = String(repeating: "The opening summary now has more information about the rollout.\n\n", count: 8)
        await fixture.client.updateRecord(try Fixture.record(title: "New evidence title", revision: 2, context: context))
        await fixture.poll()
        try await fixture.settle()
        let current = try #require(fixture.page.evidenceSection?.block)
        let replaced = old !== current
        #expect(replaced)
        let after = current.convert(current.bounds, to: fixture.window).minY
        #expect(abs(after - before) <= 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ALFONSO_ASK_READING_AXE"] == "1"))
    func physicalScrollThroughTwoPolls() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try await fixture.settle()
        print("Ask reading AXe: ready to swipe")
        try #require(await WatchTestSupport.eventually(seconds: 45) {
            let scroll = fixture.page.scroll
            let fraction = scroll.contentOffset.y / scroll.contentSize.height
            return (0.37...0.65).contains(fraction) && !scroll.isTracking && !scroll.isDecelerating
        })
        print("Ask reading AXe: ready for before snapshot")
        try await Task.sleep(for: .seconds(5))
        try await fixture.settle()
        let before = try #require(fixture.firstVisibleTurn())
        for (index, title) in ["Evidence title refreshed one", "Evidence title refreshed two with some extra words above the reader"].enumerated() {
            await fixture.client.updateRecord(try Fixture.record(title: title, revision: index + 2))
            await fixture.poll()
            try await fixture.settle()
            #expect(fixture.page.clarificationThreadView?.input.attachmentTitles[0] == title)
            fixture.expectPosition(before, phase: title)
            try await Task.sleep(for: .seconds(2))
        }
        print("Ask reading AXe: two polls complete")
        try await Task.sleep(for: .seconds(8))
    }

    private struct VisibleTurn: CustomStringConvertible {
        let label: String
        let y: CGFloat
        var description: String { "\(label) at y=\(y)" }
    }

    @MainActor private final class Fixture {
        static let id = "ask_reading_position"
        let client: Client
        let environment: AppEnvironment
        let model: AskListViewModel
        let directory = AgentCreatureDirectory()
        let page: AskDetailView
        let window: UIWindow
        let previous: UIWindow?
        var id: String { Self.id }

        init() throws {
            let record = try Self.record()
            let photo = try #require(UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { context in
                UIColor.blue.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
            }.pngData())
            let client = Client(record: record, photo: photo)
            let environment = AppEnvironment(managementClient: client, transportDescription: "Fixture",
                enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
            self.client = client
            self.environment = environment
            model = environment.projects.askEngine
            let ask = try JSONDecoder().decode(AskRequest.self, from: record)
            model.applyLiveRecord(ask)
            page = AskDetailView(model: model, ask: ask, sceneState: .foregroundInactive)
            page.referenceDirectory = directory
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previous = scene.keyWindow
            window = UIWindow(windowScene: scene)
            window.rootViewController = page
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            page.updatePageInsets(top: page.view.safeAreaInsets.top, bottom: page.view.safeAreaInsets.bottom)
            environment.liveHub.focus(ask.requestID)
        }

        static func record(title: String = "Release evidence", revision: Int = 1, appendReply: Bool = false,
                           context: String = "") throws -> Data {
            var thread: [[String: Any]] = (1...40).map { turn in
                let sentence = "The rollout checklist records what was reviewed and what can wait for the next release. "
                var entry: [String: Any] = ["who": turn.isMultiple(of: 2) ? "agent" : "user", "atMs": 2_000 + turn,
                    "text": "Reading turn \(turn). " + String(repeating: sentence, count: turn.isMultiple(of: 5) ? 1 : 7 + turn % 4)]
                if turn.isMultiple(of: 3) { entry["attachmentIndexes"] = [0] }
                return entry
            }
            if appendReply { thread.append(["who": "agent", "atMs": 3_000, "text": "The rollout can wait."]) }
            return try JSONSerialization.data(withJSONObject: [
                "requestID": id, "askerSessionID": "release_session", "askedAt": 1_000,
                "question": "Review the rollout?", "revision": revision, "thread": thread, "context": context,
                "attachments": [["index": 0, "title": title, "mime": "text/plain"],
                                ["index": 1, "title": "Rollout.png", "mime": "image/png"]],
            ])
        }

        func poll() async {
            await environment.liveHub.pollFocusedAsk(id)
            page.refreshContent()
        }

        func scrollToMiddle() async throws -> VisibleTurn {
            try await settle()
            let scroll = page.scroll
            scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentSize.height * 0.5), animated: false)
            try await settle()
            return try #require(firstVisibleTurn())
        }

        func settle() async throws {
            var preceding: CGSize?
            try #require(await WatchTestSupport.eventually {
                self.window.layoutIfNeeded()
                let size = self.page.scroll.contentSize
                defer { preceding = size }
                guard let thread = self.page.clarificationThreadView else { return false }
                return thread.preparedRowCount == thread.input.entries.count && preceding == size
            })
        }

        func firstVisibleTurn() -> VisibleTurn? {
            guard let thread = page.clarificationThreadView else { return nil }
            let viewport = page.scroll.convert(page.scroll.bounds.inset(by: page.scroll.adjustedContentInset), to: window)
            func turnLabel(in view: UIView) -> String? {
                if let prose = view as? SelectableMarkdownTextView, prose.text.hasPrefix("Reading turn ") {
                    return prose.text.split(separator: ".", maxSplits: 1).first.map(String.init)
                }
                return view.subviews.lazy.compactMap(turnLabel).first
            }
            return thread.subviews.compactMap { row -> VisibleTurn? in
                let frame = row.convert(row.bounds, to: window)
                guard frame.intersects(viewport), let label = turnLabel(in: row) else { return nil }
                return VisibleTurn(label: label, y: frame.minY)
            }.min { $0.y < $1.y }
        }

        func expectPosition(_ before: VisibleTurn, phase: String) {
            let after = firstVisibleTurn()
            print("Ask reading position \(phase): \(before) -> \(after.map(String.init(describing:)) ?? "no visible turn")")
            #expect(after.map { $0.label == before.label && abs($0.y - before.y) <= 1 } == true, Comment(rawValue: phase))
        }

        func close() {
            environment.liveHub.defocus(id)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
    }

    private actor Client: ManagementClient {
        private var record: Data
        private let photo: Data
        private var fileReleased = false
        private var fileWaiter: CheckedContinuation<Void, Never>?
        private(set) var reads = 0

        init(record: Data, photo: Data) {
            self.record = record
            self.photo = photo
        }

        func updateRecord(_ record: Data) { self.record = record }

        func isOperationAvailable(_ method: String) async -> Bool { method != FedOperation.artifactReadRange.rawValue }

        func releaseFile() {
            fileReleased = true
            fileWaiter?.resume()
            fileWaiter = nil
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            switch method {
            case "ask.get":
                reads += 1
                return record
            case "ask.attachment_content":
                let index = params["index"] as? Int
                if index == 0 {
                    if !fileReleased { await withCheckedContinuation { fileWaiter = $0 } }
                    throw ManagementCallError(message: "Release evidence could not be downloaded")
                }
                if index == 1 {
                    return try JSONSerialization.data(withJSONObject: [
                        "requestID": params["requestID"] as? String ?? "", "index": 1,
                        "title": "Rollout.png", "mime": "image/png", "byteCount": photo.count,
                        "nextOffset": photo.count, "contentB64": photo.base64EncodedString(),
                    ])
                }
                fallthrough
            default:
                throw ManagementCallError(message: "\(method) is not served by this fixture")
            }
        }
    }
}
