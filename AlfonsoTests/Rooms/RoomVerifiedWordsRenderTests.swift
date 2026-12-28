import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite(.serialized) @MainActor
struct RoomVerifiedWordsRenderTests {
    @Test func exportsClarificationPostsAndAnswerComparisonAt390PointsInLightAndDark() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let folder = try TestRenders.folder("clarification-card-renders")
        for variant in ["single-clarification", "two-clarifications", "answer-comparison"] {
            var result = try VerifiedWordsSamples.result(variant == "answer-comparison"
                ? "rooms-read-for-user.json" : "rooms-read-clarification.json")
            var events = try #require(result["events"] as? [[String: Any]])
            var post = try #require(events.first)
            if variant == "single-clarification" {
                var body = try #require(post["body"] as? [String: Any])
                let entries = try #require(body["verifiedWords"] as? [[String: Any]])
                body["verifiedWords"] = [try #require(entries.first)]
                post["body"] = body
            }
            events = [post]
            result["events"] = events
            var snapshot = try #require(result["snapshot"] as? [String: Any])
            var members = try #require(snapshot["members"] as? [[String: Any]])
            for index in members.indices where members[index]["role"] as? String == "human" {
                members[index]["displayName"] = "Robin"
            }
            snapshot["members"] = members
            result["snapshot"] = snapshot
            let client = VerifiedWordsClient(reply: try JSONSerialization.data(withJSONObject: result))
            for style in [UIUserInterfaceStyle.light, .dark] {
                let model = RoomsViewModel(clients: [client], computerKeys: ["words-computer"], creatures: AgentCreatureDirectory())
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
                window.overrideUserInterfaceStyle = style
                window.traitOverrides.preferredContentSizeCategory = .large
                let host = UINavigationController(rootViewController: RoomScreenController(
                    model: model, roomId: "rm_verified_words", openAsk: OpenAskAction(perform: { _ in })))
                window.rootViewController = host
                window.makeKeyAndVisible()
                defer { window.isHidden = true }
                host.view.frame = window.bounds
                host.view.layoutIfNeeded()
                for _ in 0..<100 {
                    if model.events.count == 1 { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                #expect(model.events.count == 1)
                #expect(model.events.first?.body?.verifiedWords?.count == (variant == "two-clarifications" ? 2 : 1))
                #expect(model.verifiedWordsAuthor.name == "Robin")
                try await Task.sleep(for: .milliseconds(700))
                host.view.layoutIfNeeded()
                let transcript = try #require(Self.scrollViews(in: host.view).max { $0.bounds.height < $1.bounds.height })
                let height = transcript.contentSize.height
                let offset = transcript.contentOffset.y
                #expect(height > 0)
                try await Task.sleep(for: .milliseconds(120))
                host.view.layoutIfNeeded()
                #expect(abs(transcript.contentSize.height - height) < 0.5)
                #expect(abs(transcript.contentOffset.y - offset) < 0.5)
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                format.preferredRange = .standard
                let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let data = try #require(image.pngData())
                #expect(image.size == CGSize(width: 390, height: 844))
                #expect(data.count > 12_000)
                let appearance = style == .light ? "light" : "dark"
                if let folder {
                    let path = folder.appendingPathComponent("\(variant)-\(appearance).png")
                    try data.write(to: path)
                    print("clarification render: \(path.path); transcript height \(height), offset \(offset), stable after layout")
                }
            }
        }
    }

    @Test func clarificationCardsMeasureTheirFullIntrinsicHeightAtTranscriptWidth() async throws {
        let read = try await VerifiedWordsClient(reply: VerifiedWordsSamples.reply("rooms-read-clarification.json"))
            .roomsRead(roomId: "rm_verified_words", sinceSeq: 6)
        let entries = try #require(read.events.first?.body?.verifiedWords)
        try #require(entries.count == 2)
        let person = RoomAuthor(name: "Robin", creature: nil, tint: .neutral, isSelf: true)
        // Room posts inset the 390-point screen by 14 points, then their content by 13 points on each side.
        let width: CGFloat = 336
        let first = RoomRowDrawing.verified(.init(words: entries[0], person: person, opensAsks: true), width: width)
        let second = RoomRowDrawing.verified(.init(words: entries[1], person: person, opensAsks: true), width: width)
        let firstHeight = first.height
        let secondHeight = second.height
        let pair = RoomRowDrawing.group(CGSize(width: width, height: firstHeight + 8 + secondHeight),
            [first, second.at(0, firstHeight + 8)])
        let traits = UITraitCollection(preferredContentSizeCategory: .large)
        let view = RoomRowView.make(pair, traits: traits, perform: { _ in })
        #expect(firstHeight > secondHeight)
        #expect(secondHeight > 40)
        view.layoutIfNeeded()
        let secondCard = try #require(view.subviews.last)
        #expect(abs(secondCard.frame.minY - firstHeight - 8) < 0.5)
        #expect(abs(secondCard.frame.maxY - view.bounds.height) < 0.5)
        #expect(abs(RoomRowDrawing.verified(.init(words: entries[1], person: person, opensAsks: true), width: width).height - secondHeight) < 0.5)
        print("clarification card intrinsic heights at \(width)pt: single \(firstHeight), second \(secondHeight), pair \(pair.height)")
    }

    private static func scrollViews(in view: UIView) -> [UIScrollView] {
        let own = (view as? UIScrollView).map { [$0] } ?? []
        return own + view.subviews.flatMap { scrollViews(in: $0) }
    }

    @Test func exportsTheThreeSamplePostsAt393PointsInLightAndDark() async throws {
        var result = try VerifiedWordsSamples.result("rooms-read-for-user.json")
        var snapshot = try #require(result["snapshot"] as? [String: Any])
        var members = try #require(snapshot["members"] as? [[String: Any]])
        // The published sample has no stored profile name. Keep its three
        // event rows intact while showing the name a named room member uses.
        for index in members.indices where members[index]["role"] as? String == "human" {
            members[index]["displayName"] = "Robin"
        }
        snapshot["members"] = members
        result["snapshot"] = snapshot
        let client = VerifiedWordsClient(reply: try JSONSerialization.data(withJSONObject: result))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let folder = URL(fileURLWithPath: "/private/tmp/verified-words-renders", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let model = RoomsViewModel(clients: [client], computerKeys: ["words-computer"], creatures: AgentCreatureDirectory())
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = .large
            let host = UINavigationController(rootViewController: RoomScreenController(
                model: model, roomId: "rm_verified_words", openAsk: OpenAskAction(perform: { _ in })))
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.frame = window.bounds
            host.view.layoutIfNeeded()
            for _ in 0..<100 {
                if model.events.count == 3 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(model.events.count == 3)
            #expect(model.verifiedWordsAuthor.name == "Robin")
            try await Task.sleep(for: .milliseconds(700))
            host.view.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let data = try #require(image.pngData())
            #expect(image.size == CGSize(width: 393, height: 852))
            #expect(data.count > 12_000)
            let appearance = style == .light ? "light" : "dark"
            let path = folder.appendingPathComponent("room-\(appearance).png")
            try data.write(to: path)
            print("verified words render: \(path.path)")
            window.isHidden = true
        }
    }

    @Test func aCitedAskReadsOnlyTheRoomsComputer() async throws {
        let source = VerifiedAskProbe()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        let environment = AppEnvironment(managementClient: source, transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
        let host = RoomVerifiedAskScreen(requestID: "same-id", client: source, computerName: "Studio",
            environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        for _ in 0..<100 {
            if await source.reads > 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await source.reads == 1)
        #expect(await source.ids == ["same-id"])
        #expect(AskRoute(requestID: "same-id", computerID: "source") !=
            AskRoute(requestID: "same-id", computerID: "other"))
    }
}

private actor VerifiedAskProbe: ManagementClient {
    private(set) var reads = 0
    private(set) var ids: [String] = []
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.askGet.rawValue {
            reads += 1
            if let id = params["requestID"] as? String { ids.append(id) }
        }
        return Data("null".utf8)
    }
}
