#if DEBUG
import UIKit

@MainActor
final class RoomsLaunchFixture: UIViewController {
    static let argument = "-rooms-profile-fixture"

    enum Screen: String, CaseIterable {
        case list, members, newRoom

        var contentLabel: String {
            switch self {
            case .list: "ROOM 01, Channel, 2 mentions, 103 unread"
            case .members: "Member 01, Chair"
            case .newRoom: "Room title"
            }
        }
    }

    private let screen: Screen
    private var started = false

    init(arguments: [String]) {
        let value = arguments.firstIndex(of: Self.argument).flatMap { arguments.dropFirst($0 + 1).first }
        screen = value.flatMap(Screen.init(rawValue:)) ?? .list
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let window = view.window else { return }
        started = true
        view.backgroundColor = AgentPagePalette.UIColors.paper
        Task { await run(in: window) }
    }

    private func run(in window: UIWindow) async {
        let url = URL.documentsDirectory.appendingPathComponent("rooms-\(screen.rawValue).txt")
        do {
            var lines: [String] = []
            for index in 1...5 {
                let model = await Self.model()
                let sample = try await ScreenOpenProbe.measure(in: window, contentLabel: screen.contentLabel) {
                    let page: UIViewController = switch screen {
                    case .list: RoomsListController(model: model, isTabVisible: false)
                    case .members: RoomMembersSheet(model: model)
                    case .newRoom: NewRoomSheet(model: model)
                    }
                    if screen == .list { page.modalPresentationStyle = .fullScreen }
                    present(page, animated: false)
                }
                lines.append("\(screen.rawValue) open \(index): content \(sample.contentShows * 1000) ms; longest iteration \(sample.longestIteration * 1000) ms")
                if index < 5 {
                    await withCheckedContinuation { continuation in
                        dismiss(animated: false) { continuation.resume() }
                    }
                }
            }
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        } catch {
            let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel).prefix(15)
            try? "\(error)\nVisible labels: \(labels)".write(to: url, atomically: true, encoding: .utf8)
        }
    }

    static let roomID = "room_fixture_1"

    static func model(roomCount: Int = 60, memberCount: Int = 40, listFailure: Bool = false,
                      readList: Bool = true, lifecycle: RoomLifecycleActions? = nil,
                      endedOnly: Bool = false) async -> RoomsViewModel {
        let creatures = AgentCreatureDirectory()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            UIColor.white.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 16, y: 16, width: 32, height: 32))
        }
        creatures.update((1...40).map { index in
            .init(agentID: "candidate-\(index)", name: "Agent \(String(format: "%02d", index))",
                  harness: "test", session: "candidate-\(index)", creature: image)
        })
        let client = Client(roomCount: roomCount, memberCount: memberCount, listFailure: listFailure, endedOnly: endedOnly)
        let model = RoomsViewModel(clients: [client], computerKeys: ["rooms-fixture"],
                                  creatures: creatures, lifecycleActions: lifecycle)
        if readList { await model.refreshRooms() }
        if memberCount > 0 { await model.openRoom(roomID) }
        return model
    }

    private struct Client: ManagementClient {
        let roomCount: Int
        let memberCount: Int
        let listFailure: Bool
        let endedOnly: Bool

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            func room(_ index: Int) -> [String: Any] {
                let titles = ["ROOM 01", "A longer room title to read when the room card takes more than one line"]
                return ["roomId": "room_fixture_\(index)",
                        "title": index <= titles.count ? titles[index - 1] : "Room \(index)",
                        "state": endedOnly || index.isMultiple(of: 10) ? "adjourned" : "active",
                        "mode": index.isMultiple(of: 4) ? "meeting" : "channel"]
            }
            switch method {
            case "rooms.list_for_user":
                if listFailure { throw ManagementCallError(message: "The connection dropped.") }
                let rows = (0..<roomCount).map { offset in
                    ["room": room(offset + 1), "headSeq": 0, "unreadCount": offset == 0 ? 103 : 0,
                     "mentionCount": offset == 0 ? 2 : 0] as [String: Any]
                }
                return try JSONSerialization.data(withJSONObject: ["rooms": rows])
            case "rooms.read_for_user":
                let members: [[String: Any]] = (0..<memberCount).map { offset in
                    ["identity": ["harness": "test", "sessionId": "member-\(offset + 1)"],
                     "displayName": "Member \(String(format: "%02d", offset + 1))",
                     "role": offset == 0 ? "chair" : "agent",
                     "rsvp": offset == 1 ? "declined" : offset == 2 ? "invited" : "accepted"]
                }
                return try JSONSerialization.data(withJSONObject: [
                    "snapshot": ["room": room(1), "members": members, "headSeq": 0], "events": [], "servedSeq": 0,
                ])
            default: throw ManagementCallError(message: "Not served by the rooms fixture")
            }
        }
    }
}
#endif
