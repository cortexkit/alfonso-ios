import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Somebody has put back an older copy of a computer's CortexKit folder, so permissions that were removed since may count again. The
/// lists and the answers are Approvals' own recordings.
@MainActor
struct PermissionsWentBackTests {
    /// Answers with the recordings, and keeps what it was asked.
    private actor Computer: ManagementClient {
        private var lists: [Data]
        private var ends: [Result<Data, ManagementCallError>]
        private let canEnd: Bool
        private(set) var asked: [(method: String, body: Data)] = []

        init(lists: [Data], ends: [Result<Data, ManagementCallError>] = [], canEnd: Bool = true) {
            (self.lists, self.ends, self.canEnd) = (lists, ends, canEnd)
        }

        func isOperationAvailable(_ method: String) async -> Bool {
            method == FedOperation.permissionsWentBackSeen.rawValue ? canEnd : method == FedOperation.permissionsListAll.rawValue
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            asked.append((method, try JSONSerialization.data(withJSONObject: params, options: [.sortedKeys])))
            if method == FedOperation.permissionsWentBackSeen.rawValue { return try ends.removeFirst().get() }
            return lists.count > 1 ? lists.removeFirst() : lists[0]
        }

        func bodies(_ operation: FedOperation) -> [Data] { asked.filter { $0.method == operation.rawValue }.map(\.body) }
    }

    private static let folder = ConfigConsentSamples.fixtures.appendingPathComponent("permissions-went-back-v1")
    private static let sunday = "The permissions on home-pc were restored from 20 December. Some that you revoked since then may be back."
    private static let now = Date(timeIntervalSince1970: 1_798_059_700)

    private static func recording(_ file: String, _ step: String? = nil, part: String = "reply") throws -> Data {
        var sample = try ConfigConsentSamples.json(folder, file + ".json")
        if let step { sample = try #require(sample[step] as? [String: Any]) }
        return try JSONSerialization.data(withJSONObject: #require(sample[part]), options: [.sortedKeys])
    }

    private func model(_ computers: [(name: String, client: Computer)], cache: PermissionsCache? = nil) -> PermissionsFleetViewModel {
        PermissionsFleetViewModel(
            computers: computers.map { .init(id: $0.name, name: $0.name, client: $0.client) },
            resolveAgentNames: { _ in ["agent-alf": "Harbour", "agent-dune": "Tally"] }, cache: cache, now: { Self.now }, machineIDs: { [:] })
    }

    private func lines(_ model: PermissionsFleetViewModel) -> [String] { model.wentBack(now: Self.now).map(\.line) }

    // MARK: The sentence

    @Test func theSentenceNamesTheDayOfTheOlderCopy() throws {
        let note = try #require(PermissionsWentBack(["to_ms": 1_797_796_800_000, "noticed_at_ms": 1_798_059_600_000]))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Madrid"))
        let locale = Locale(identifier: "en_GB")
        #expect(note.line(on: "home-pc", now: Self.now, calendar: calendar, locale: locale) == Self.sunday)
        let nextYear = Self.now.addingTimeInterval(30 * 86_400)
        #expect(note.line(on: "home-pc", now: nextYear, calendar: calendar, locale: locale).contains("from 20 December 2026. Some"))
    }

    @Test(arguments: [#"{"to_ms": -1, "noticed_at_ms": 5}"#, #"{"to_ms": 5}"#, #"{"to_ms": "5", "noticed_at_ms": 5}"#,
                      #"{"to_ms": true, "noticed_at_ms": 5}"#, #"[]"#, "null"])
    func aNoteThatCannotBeReadCostsNoPermission(_ note: String) throws {
        let body = Data(#"{"version":"v1","modules":[],"went_back":\#(note)}"#.utf8)
        #expect(try PermissionsReplyParser.listReply(from: body) == .inventory(version: "v1", modules: []))
    }

    // MARK: Reading and ending it

    @Test func thePageSaysItUntilThePersonDismissesIt() async throws {
        let computer = Computer(lists: [try Self.recording("list-phone"), try Self.recording("list-after-seen")],
                                ends: [.success(try Self.recording("seen"))])
        let model = model([("home-pc", computer)])
        await model.reload()
        #expect(lines(model).count == 1 && model.wentBack(now: Self.now).first?.end == .offered)
        let featuresBody = try #require(await computer.bodies(.permissionsListAll).first)
        let features = try #require(try JSONSerialization.jsonObject(with: featuresBody) as? [String: Any])
        #expect((features["clientFeatures"] as? [String])?.contains("permissions-went-back") == true)
        let rows = model.sections.flatMap(\.grants).map(\.grant.id).sorted()

        await model.dismissWentBack(on: "home-pc")
        #expect(await computer.bodies(.permissionsWentBackSeen) == [try Self.recording("seen", part: "request")])
        #expect(lines(model).isEmpty)
        #expect(model.sections.flatMap(\.grants).map(\.grant.id).sorted() == rows, "ending the note changes no permission")
    }

    /// The person ends it once, although a list from before that is still on its way.
    @Test func aListFromBeforeDoesNotBringItBack() async throws {
        let before = try Self.recording("two-restores", "first_notice")
        let computer = Computer(lists: [before, before, try Self.recording("two-restores", "after_second_restore")],
                                ends: [.success(Data("{}".utf8))])
        let model = model([("home-pc", computer)])
        await model.reload()
        await model.dismissWentBack(on: "home-pc")
        #expect(lines(model).isEmpty)
        await model.reload()
        #expect(lines(model).count == 1, "a later restore is another note")
    }

    @Test func aDismissalThatFailsLeavesItThere() async throws {
        let computer = Computer(lists: [try Self.recording("list-phone")],
                                ends: [.failure(ManagementCallError(message: "the connection closed")), .success(Data("{}".utf8))])
        let model = model([("home-pc", computer)])
        await model.reload()
        await model.dismissWentBack(on: "home-pc")
        #expect(lines(model).count == 1 && model.wentBack(now: Self.now).first?.end == .failed)
        await model.dismissWentBack(on: "home-pc")
        #expect(lines(model).isEmpty)
    }

    @Test func aConnectionThatCannotEndItStillSaysIt() async throws {
        let computer = Computer(lists: [try Self.recording("list-phone")], canEnd: false)
        let model = model([("home-pc", computer)])
        await model.reload()
        #expect(model.wentBack(now: Self.now).map(\.end) == [nil])
        await model.dismissWentBack(on: "home-pc")
        #expect(await computer.bodies(.permissionsWentBackSeen).isEmpty && lines(model).count == 1)
    }

    /// A computer that answers "unchanged" doesn't send the note again, so the saved list has to keep it.
    @Test func theNoteComesBackWithTheSavedList() async throws {
        try await withTemporaryFolder { folder in
            let cache = PermissionsCache(directory: folder)
            // Service Connections' rows are never saved, and without them the next read is a whole one.
            var list = try #require(try JSONSerialization.jsonObject(with: Self.recording("list-phone")) as? [String: Any])
            list["modules"] = (list["modules"] as? [[String: Any]])?.filter { $0["module"] as? String == "cerebellum" }
            let first = model([("home-pc", Computer(lists: [try JSONSerialization.data(withJSONObject: list)]))], cache: cache)
            await first.reload()
            let computer = Computer(lists: [try Self.recording("unchanged")])
            let second = model([("home-pc", computer)], cache: cache)
            await second.reload()
            let askedBody = try #require(await computer.bodies(.permissionsListAll).first)
            let asked = try #require(try JSONSerialization.jsonObject(with: askedBody) as? [String: Any])
            #expect(asked["since_version"] as? String == "f05525d08a0b7cbfbb96f6ed497a4aba7ac4796788674dd890c4f416e34ff62c")
            #expect(lines(second).count == 1 && lines(second) == lines(first))
        }
    }

    // MARK: On the page

    @Test func theCardStandsAboveTheSearchOnceForEachComputer() async throws {
        for (picture, names, category) in [("went-back", ["home-pc", "Studio"], UIContentSizeCategory.large),
                                           ("went-back-one", ["home-pc"], .large),
                                           ("went-back-largest", ["home-pc"], .accessibilityExtraExtraExtraLarge)] {
            let computers = try names.enumerated().map { index, name in
                (name, Computer(lists: [try Self.recording(index == 0 ? "list-phone" : "list-after-seen")], ends: [.success(Data("{}".utf8))]))
            }
            let model = model(computers)
            await model.reload()
            let page = PermissionsScreen(model: model, sceneState: .foregroundInactive,
                clock: MenuPageClock(now: { Self.now }, sleep: { _ in try await Task.sleep(for: .seconds(600)) }))
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            defer { window.isHidden = true }
            window.traitOverrides.preferredContentSizeCategory = category
            window.rootViewController = page
            window.makeKeyAndVisible()
            page.refresh()
            window.layoutIfNeeded()
            let line = try #require(lines(model).first)
            func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }
            #expect(views(window).count { ($0 as? UILabel)?.text == line } == 1)
            let label = try #require(views(window).compactMap { $0 as? UILabel }.first { $0.text == line })
            let search = try #require(views(window).compactMap { $0 as? UITextField }.first)
            let dismiss = try #require(views(window).compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == "Dismiss" })
            func frame(_ view: UIView) -> CGRect { view.convert(view.bounds, to: window) }
            #expect(frame(label).maxY <= frame(dismiss).minY && frame(dismiss).maxY < frame(search).minY)
            #expect(label.bounds.height >= label.sizeThatFits(CGSize(width: label.bounds.width, height: .infinity)).height - 1)
            if let folder = try TestRenders.folder("permissions") {
                try UIKitComparison.capture(window).png.write(to: folder.appendingPathComponent("\(picture).png"))
            }
            dismiss.sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually { !UIKitComparison.visibleTexts(in: window).contains(line) })
            #expect(await computers[0].1.bodies(.permissionsWentBackSeen).count == 1)
        }
    }
}
