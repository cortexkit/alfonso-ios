import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso

/// What a person can tap on today's page of an ordinary card, beside what the shared rules offer for the same card.
///
/// The page still goes by the app's own rules. Before it takes the shared ones, each difference on a recorded card has to be looked at. A run
/// with `TEST_RUNNER_MOCK_RENDER_DIR` writes both sides of every card into `approval-comparison/cards.json`.
@MainActor @Suite(.serialized)
struct ApprovalRulesComparisonTests {
    private typealias Machine = ApprovalMachine
    private typealias Object = [String: Any]

    /// Every open card without a signature that stands anywhere in the fixtures, each once.
    private static func cards() throws -> [SignedSample] {
        let root = SignedSample.fixtures
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { ($0 as? URL)?.path } ?? []
        var seen = Set<Data>(), found: [SignedSample] = []
        func collect(_ value: Any, at name: String) throws {
            if let object = value as? Object {
                if object["elicitationId"] is String, object["options"] is [Any], (object["state"] as? String ?? "pending") == "pending",
                   !SignedSample.kinds.contains(object["kind"] as? String ?? "") {
                    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
                    if seen.insert(data).inserted { found.append(SignedSample(name: name, data: data)) }
                }
                for key in object.keys.sorted() { if let value = object[key] { try collect(value, at: "\(name)/\(key)") } }
            } else if let list = value as? [Any] {
                for (index, value) in list.enumerated() { try collect(value, at: "\(name)/\(index)") }
            }
        }
        for path in files.filter({ $0.hasSuffix(".json") }).sorted() {
            guard let value = try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) else { continue }
            try collect(value, at: String(path.dropFirst(root.path.count + 1)) + "#")
        }
        return found
    }

    private static func controls(_ view: UIView) -> [UIControl] {
        guard !view.isHidden, view.alpha > 0.01 else { return [] }
        return ((view as? UIControl).map { [$0] } ?? []) + view.subviews.flatMap(controls)
    }

    /// The page as it stands a second after the card was made: its buttons that react, and the choices that ask for Face ID.
    private static func today(_ sample: SignedSample) async throws -> Object {
        let wire = try sample.object()
        guard let record = try? ElicitationRecord(wire: wire) else { return ["unreadable": true] }
        let now = Date(timeIntervalSince1970: Double(record.createdAtMs ?? 0) / 1_000 + 1)
        let store = ElicitationStore(clients: [FlowCardStructureReplayClient(Data())], now: { now })
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let screen = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"], clock: { now }, sceneState: .foregroundInactive)
        screen.loadViewIfNeeded()
        screen.view.frame = CGRect(x: 0, y: 0, width: 402, height: 4_000)
        screen.view.layoutIfNeeded()
        return ["buttons": controls(screen.view).filter(\.isEnabled).compactMap(\.accessibilityLabel).filter { !$0.isEmpty },
                "can_answer": store.canAnswer(record), "checks": record.options.filter { record.requiresPresence(for: $0) }.map(\.id)]
    }

    private static func name(_ pale: Machine.Pale) -> String {
        switch pale {
        case .cannotBeSigned: "cannot be signed"
        case .computerTooOld: "computer too old"
        case .notReadYet: "not read yet"
        case .notHere: "not here"
        }
    }

    private static func name(_ state: Machine.State) -> String {
        switch state {
        case .looking: "looking"
        case .away: "away"
        case .open(let without): "open" + (without.map { " \($0.rawValue)" } ?? "")
        case .checking, .sending, .signing, .givesWay, .atTheVault, .unsure, .notKnown: "under way"
        case .over: "over"
        case .settled: "settled"
        case .unreadable: "unreadable"
        case .gone: "gone"
        case .hasItsOwnPage: "has its own page"
        }
    }

    /// The same moment in the shared rules, on a computer that has proven the app.
    private static func shared(_ sample: SignedSample) throws -> Object {
        let wire = try sample.object()
        let created = (wire["createdAtMs"] as? NSNumber)?.int64Value ?? 0
        let now = Machine.Now(steady: 5_000_000, real: created + 1_000)
        let age = Machine.Age(asked: now.steady, clockAhead: 0)
        let machine = try Machine(now: now)
        let names = Machine.Names(computer: "Studio", vaults: [], computers: .init(thisComputer: .notKnown, thisVault: nil, ownNames: [], ownFonsos: []))
        var page: Machine.Page?
        var asked: [String] = []
        func tell(_ event: Machine.Event) throws {
            let reply = try machine.handle(event, now: now)
            if !reply.isSamePage { page = reply.page }
            for action in reply.actions {
                switch action {
                case .read(let number, let call):
                    asked.append(call.operation)
                    try tell(.read(number: number, end: .answered(body: sample.data, age: age)))
                case .openText(let number, let call):
                    asked.append(call.operation)
                    try tell(.textCame(number: number, end: .failed))
                default: asked.append("another action")
                }
            }
        }
        try tell(.appProof(computer: "studio", proof: .proven))
        try tell(.open(.init(computer: "studio", id: wire["elicitationId"] as? String ?? "", card: .init(computer: "studio", card: sample.data, age: age),
                             names: names, ownDevice: nil)))
        guard let page else { return ["page": "none"] }
        return ["state": name(page.state), "only_decline": page.onlyDecline?.rawValue ?? "", "asked": asked,
                "text": page.text.map { $0.label.text } ?? "", "sections": page.sections.map(\.section.key),
                "options": page.options.map { option -> Object in
                    ["id": option.id, "label": option.label.text, "allows": option.allows, "ready": option.isReady, "checks": option.needsCheck,
                     "tap_is_enough": option.thenATapIsEnough, "two_taps": option.takesTwoTaps, "danger": option.isDangerous,
                     "waits_for_the_end": option.waitsForTheEnd, "pale": option.pale.map(name) ?? ""]
                }]
    }

    @Test func everyOrdinaryCardGoesThroughBoth() async throws {
        let cards = try Self.cards()
        #expect(cards.count >= 100)
        var rows: Object = [:]
        for card in cards {
            var row: Object = ["kind": try card.object()["kind"] ?? "", "today": try await Self.today(card)]
            do { row["shared"] = try Self.shared(card) } catch let failure as Machine.Failure {
                row["shared"] = ["failure": failure == .panicked ? "panicked" : "refused"]
                Issue.record("\(card.name): the shared rules gave no page")
            }
            rows[card.name] = row
        }
        if let folder = try TestRenders.folder("approval-comparison") {
            try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
                .write(to: folder.appendingPathComponent("cards.json"))
        }
    }
}
