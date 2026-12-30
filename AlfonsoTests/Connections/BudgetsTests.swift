import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite struct BudgetsTests {
@Test func budgetOperationsUseTheTrackersExactWireShapes() throws {
        for operation in [FedOperation.spendLimitsStatus, .spendLimitsEvents, .spendLimitsSubscribe] {
            let method = operation.rawValue
            #expect(FedManagementClient.moduleOverrides[method] == "astrocyte")
            #expect(FedManagementClient.verbatimReplyOperations.contains(method))
            #expect(FedManagementClient.identityFreeOperations.contains(method))
            #expect(!operation.isMutation)
        }
    }

@Test func pinnedSamplesUseTheLiveDecoders() async throws {
        let fleet = BudgetsTestsHelpers.fixtures("budget-fleet-v1.3")
        let owner = BudgetsTestsHelpers.fixtures("budget-owner-v1.4")
        for directory in [fleet, owner] {
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }
            #expect(files.count == (directory == fleet ? 10 : 34))
            for file in files {
                let data = try Data(contentsOf: file)
                let name = file.lastPathComponent
                if name.hasPrefix("status-"), name.hasSuffix(".reply.json") {
                    let status = try await Self.Client(status: data).budgetStatus()
                    #expect(!status.timeZone.isEmpty)
                    let media = try #require(status.media)
                    #expect(media.unreadable == 0 && !media.listUnreadable, "\(name)")
                    if name == "status-shared-zone.reply.json" || name == "status-zone-mismatch.reply.json" {
                        #expect(status.timeZone == "Europe/Madrid")
                        #expect(media.rules.map(\.ruleId) == ["video-day"])
                        #expect(media.rules.first?.spentNanos == 5_000_000_000)
                        let computers = try #require(status.computers)
                        #expect(computers.filter(\.limitsMatch).compactMap(\.name) == ["Studio Desk", "Workshop Desk"])
                        let others = computers.filter { !$0.limitsMatch }.compactMap(\.name)
                        #expect(others == (name == "status-zone-mismatch.reply.json" ? ["New York Desk"] : []))
                    } else {
                        #expect(media.rules.isEmpty, "\(name)")
                    }
                } else if name == "events.reply.json" {
                    let events = try await Self.Client(events: data).budgetEvents(after: "c0")
                    #expect(events.rows.map(\.decision) == ["refuse", "pending"])
                    #expect(events.rows.last?.cardId == "example-card")
                } else if name == "subscribe.notice.json" {
                    let notice = try BudgetWire.decode(BudgetNotice.self, from: data)
                    #expect(notice.eventsCursor == "c2")
                } else {
                    // The other files are producer requests and replies for
                    // operations the phone never sends. Keep their wire JSON
                    // checked without adding call paths for those operations.
                    let object = try JSONDecoder().decode(FedJSONValue.self, from: data)
                    guard case let .object(fields) = object else { Issue.record("Not an object: \(name)"); continue }
                    let key = name.hasSuffix(".reply.json") ? "result" : ["totals-record.json", "totals-media-record.json"].contains(name) ? "scopes" : "params"
                    #expect(fields[key] != nil, "Missing \(key) in \(name)")
                }
            }
        }
    }

@Test func freshestStatusWinsWithoutMergingOrReadingTheOtherEventFeed() async throws {
        let older = Self.Client(status: try Self.statusData("status-stale-rollover", edits: ["synced_at_ms": 100]))
        let newer = Self.Client(status: try Self.statusData("status-in-period", edits: ["synced_at_ms": 200]),
                                events: try BudgetsTestsHelpers.sample("budget-owner-v1.4", "events.reply"))
        let offline = Self.Client(errorCode: "fed_target_unavailable")
        let first = computer("test", "Test VM", older)
        let second = computer("home", "home-mac", newer)
        let model = BudgetsModel(computers: [first, second, computer("studio", "studio-linux", offline)])
        await model.refresh()
        #expect(model.reading?.computer.key == "home")
        #expect(model.reading?.status.overall.day.spend.total == Decimal(11_000_000_000 as Int64))
        #expect(model.reading?.events.count == 2)
        #expect(model.failure == nil)
        #expect(await older.calls == [FedOperation.spendLimitsStatus.rawValue])
        #expect(await newer.calls == [FedOperation.spendLimitsStatus.rawValue, FedOperation.spendLimitsEvents.rawValue])
    }

    /// The page lists reached limits only when there are any limits, so without one their list isn't read.
    @Test func withoutALimitTheReachedOnesAreNotRead() async throws {
        let unlimited: [String: Any] = ["priced_nanos": 5, "held_nanos": 0, "estimated_nanos": 0, "reached": false, "resets_at_ms": 9]
        let client = Self.Client(status: try Self.statusData("status-in-period", edits: [
            "alfonso_default": [String: Any](), "overall": ["day": unlimited, "month": unlimited],
            "alfonso": [String: Any](), "project": [String: Any](), "sign_in": [String: Any](),
        ]), events: try BudgetsTestsHelpers.sample("budget-owner-v1.4", "events.reply"))
        let model = BudgetsModel(computers: [computer("home", "Studio", client)])
        await model.refresh()
        #expect(model.reading?.status.hasNoLimits == true)
        #expect(await client.calls == [FedOperation.spendLimitsStatus.rawValue])
    }

    /// A tracker that says so is asked only for what the page shows: the newest decisions first, and later what came after them.
    @Test func aTrackerWithSmallerAnswersIsAskedForThem() async throws {
        let client = Self.Client(status: try Self.statusData("status-in-period"), events: try BudgetsTestsHelpers.sample("budget-owner-v1.4", "events.reply"),
                                 provides: [BudgetWire.screenReads])
        let model = BudgetsModel(computers: [computer("home", "Studio", client)])
        await model.refresh()
        #expect(model.reading?.events.count == 2)
        await model.refresh()
        #expect(model.reading?.events.count == 2, "what stood there already counts once")
        let asked = await client.asked
        try #require(asked.count == 4)
        #expect(asked[0]["view"] as? String == "budgets" && asked[0].count == 1)
        #expect(asked[1]["newest"] as? Bool == true && asked[1]["limit"] as? Int == 50 && asked[1].count == 2)
        #expect(asked[3]["after"] as? String == "c2" && asked[3].count == 1)
    }

    /// The tracker's own recording: from the smaller answer the page writes every line as it does from the whole one.
    @Test func theSmallerAnswerDrawsTheSamePage() throws {
        struct Exchange: Decodable { let request: Request; let reply: FedJSONValue }
        struct Request: Decodable { let method: String; let params: [String: FedJSONValue] }
        let recorded = try JSONDecoder().decode([Exchange].self, from: Data(contentsOf: BudgetsTestsHelpers.fixtures("budget-screen-v1-pretag").appendingPathComponent("exchanges.json")))
        func status(_ params: [String: FedJSONValue]) throws -> BudgetStatus {
            let exchange = try #require(recorded.first { $0.request.method == FedOperation.spendLimitsStatus.rawValue && $0.request.params == params })
            return try BudgetWire.decode(BudgetStatus.self, from: JSONEncoder().encode(exchange.reply))
        }
        let whole = try status([:]), small = try status(["view": .string("budgets")])
        #expect(whole.alfonso.values.contains { $0.day.byComputer != nil } && small.alfonso.values.allSatisfy { $0.day.byComputer == nil })
        let now = BudgetsPresentation.date(1_773_144_000_000)
        func lines(_ status: BudgetStatus) -> String {
            let page = presentation(status, at: now)
            return [String(reflecting: page.overall), String(reflecting: page.fonsoLimit), String(reflecting: page.alfonsos),
                    String(reflecting: page.projects), String(reflecting: page.signIns), String(reflecting: page.uncountedKeys),
                    String(reflecting: page.computerRows), String(reflecting: page.explanations), String(reflecting: status.media)].joined(separator: "\n")
        }
        #expect(lines(small) == lines(whole))
        let newest = try #require(recorded.first { $0.request.method == FedOperation.spendLimitsEvents.rawValue })
        let events = try BudgetWire.decode(BudgetEvents.self, from: JSONEncoder().encode(newest.reply))
        #expect(events.rows.map(\.cursor) == ["c2", "c4"] && events.through == "c4")
    }

@Test func sharesFollowEachPeriodAndMissingIsNotZero() throws {
        let status = try Self.status("status-stale-rollover")
        let date = BudgetsPresentation.date(1767398400000)
        let rows = presentation(status, at: date, extraPaired: [computer("offline", "Offline desk")]).computerRows
        try #require(rows.map(\.name) == ["home-mac", "Test VM", "studio-linux", "Offline desk"])
        #expect(rows[0].today.amount == 0)
        #expect(rows[1].today.amount == nil)
        #expect(rows[1].month.amount == 4_000_000_000)
        #expect(rows[1].warnings.first?.hasPrefix("Last report ") == true && rows[1].detail == nil)
        #expect(rows[2].today.amount == nil && rows[2].month.amount == 0)
        #expect(rows[3].detail == "No report yet" && rows[3].warnings.isEmpty)
        #expect(rows[3].today.amount == nil && rows[3].month.amount == nil)
    }

    /// The tracker knows only that this computer exists, because one of the two has an older version.
    @Test func aComputerWhoseReportCannotBeReadSaysWhatHelps() throws {
        let status = try BudgetWire.decode(
            BudgetStatus.self, from: BudgetsTestsHelpers.sample("budget-fleet-v1.6-pretag", "status-unreadable-computer.reply"))
        let rows = presentation(status, at: BudgetsPresentation.date(1767340800000), single: true).computerRows
        try #require(rows.count == 2)
        #expect(rows[1].warnings == ["Its spending can't be read"] && rows[1].today.amount == nil && rows[1].month.amount == nil)
        #expect(rows[1].detail == "Update CortexKit on this computer and on home-mac.")
        // One that could be read before still counts with its last amounts.
        let known = try BudgetWire.decode(
            BudgetStatus.self, from: BudgetsTestsHelpers.sample("budget-fleet-v1.6-pretag", "status-unreadable-after-a-readable-record.reply"))
        #expect(known.computers?.allSatisfy { $0.timeZone != nil } == true)
    }

    /// What was bought on top of a plan is in the day's amount already, so only the sentence about what counts changes.
    @Test(arguments: ["budget-status", "fleet-budget-status"])
    func whatIsBoughtOnTopOfAPlanCountsOnce(_ name: String) throws {
        let exchange = try #require(JSONSerialization.jsonObject(with: BudgetsTestsHelpers.sample("paid-extras-v1-pretag", name)) as? [String: Any])
        var reply = try #require(exchange["reply"] as? [String: Any])
        func read() throws -> BudgetStatus {
            try BudgetWire.decode(BudgetStatus.self, from: JSONSerialization.data(withJSONObject: reply))
        }
        let status = try read()
        #expect(status.countsPaidExtras)
        #expect(status.overall.day.spend.total == Decimal(status.overall.day.spend.pricedNanos + status.overall.day.spend.estimatedNanos))

        var result = try #require(reply["result"] as? [String: Any])
        var overall = try #require(result["overall"] as? [String: [String: Any]])
        for period in overall.keys { overall[period]?["paid_extras"] = nil }
        result["overall"] = overall
        reply["result"] = result
        let without = try read()
        #expect(!without.countsPaidExtras && without.overall.day.spend.total == status.overall.day.spend.total)
        #expect(try !Self.status("status-limits-differ").countsPaidExtras)
    }

@Test func aMissingShareDrawsADashButACountedZeroDrawsMoney() throws {
        let status = try Self.status("status-stale-rollover")
        let rows = presentation(status, at: BudgetsPresentation.date(1767398400000)).computerRows
        let peer = try #require(rows.first { $0.name == "studio-linux" })
        let layout = BudgetsLayout(width: 354, category: .large)
        let row = layout.row(peer, columns: layout.columns(for: rows)).make()
        #expect(labels(row).compactMap(\.text).filter { $0 == "—" || $0 == "$0.00" } == ["—", "$0.00"])
    }

@Test func aReportedNameIdentifiesAnUnpairedComputer() throws {
        let status = try Self.status("status-limits-differ")
        let date = BudgetsPresentation.date(1767340800000)
        let unpaired = presentation(status, at: date, single: true)
        let rows = unpaired.computerRows
        #expect(rows.map(\.name) == ["home-mac", "Workshop Desk", "Another computer"])
        #expect(rows.map { $0.warnings.contains("Its limits are different") } == [false, true, false])
        #expect(unpaired.differences.first == "Limits differ on Workshop Desk.")

        let paired = presentation(status, at: date)
        #expect(paired.computerRows.map(\.name) == ["home-mac", "Test VM", "studio-linux"])
        #expect(paired.differences.first == "Limits differ on Test VM.")
    }

@Test func reportAgeAndPolicyAreIndependent() throws {
        let status = try Self.status("status-in-period", edits: ["when_unreachable": "stop"])
        let written = BudgetsPresentation.date(1767340800000)
        let boundary = presentation(status, at: written.addingTimeInterval(300)).computerRows
        #expect(boundary[0].warnings == ["Not synced yet"])
        #expect(boundary[1].warnings.isEmpty && boundary[1].detail == nil, "A current report needs no words")
        let expired = presentation(status, at: written.addingTimeInterval(301)).computerRows
        #expect(expired[1].warnings.first?.hasPrefix("Last report ") == true)
        let local = try Self.status("status-local")
        #expect(presentation(local, at: written, single: true).computerRows.isEmpty)
    }

@Test func timesFollowTheIPhonesClock() throws {
        let status = try Self.status("status-in-period")
        let written = BudgetsPresentation.date(1767340800000)
        var page = presentation(status, at: written.addingTimeInterval(301))
        page.calendar.timeZone = .gmt
        page.locale = Locale(identifier: "en_US")
        #expect(page.clock(written) == "8:00\u{202F}AM")
        #expect(page.computerRows[1].warnings == ["Last report 8:00\u{202F}AM"])
        page.locale = Locale(identifier: "de_DE")
        #expect(page.computerRows[1].warnings == ["Last report 08:00"])
        var tomorrow = presentation(status, at: written.addingTimeInterval(86_400))
        tomorrow.calendar.timeZone = .gmt
        tomorrow.locale = Locale(identifier: "en_US")
        #expect(tomorrow.computerRows[1].warnings == ["Last report Jan 2 at 8:00\u{202F}AM"])
    }

@Test func foldFollowsMonthlySpendAndKeepsOwnLimitsVisible() throws {
        typealias P = BudgetsPresentation
        func row(_ name: String, _ month: Decimal, own: Bool = false) -> P.Row {
            P.Row(name: name, artwork: .none, today: .init(amount: 900), month: .init(amount: month), ownLimits: own)
        }
        let fold = P.Fold([row("Zephyr", 0), row("First", 700), row("Own", 0, own: true), row("Second", 50), row("Aster", 0)])
        #expect(fold.visible.map(\.name) == ["First", "Second", "Own"])
        #expect(fold.folded.map(\.name) == ["Aster", "Zephyr"])
        #expect(fold.title == "2 more haven't spent this month")
    }

@Test func barToneDoesNotComputeReachedFromTheAmount() throws {
        typealias Cell = BudgetsPresentation.Period
        #expect(Cell(amount: 79, limit: 100).tone == .green)
        #expect(Cell(amount: 80, limit: 100).tone == .amber)
        #expect(Cell(amount: 120, limit: 100).tone == .amber)
        #expect(Cell(amount: 1, limit: 100, reached: true).tone == .red)
        #expect(Cell(amount: nil, limit: 100).tone == nil)
        #expect(Cell(amount: 1000).tone == nil)
        let status = try BudgetWire.decode(BudgetStatus.self, from: BudgetsTestsHelpers.sample("budget-owner-v1.4", "status-crossed.reply"))
        #expect(Cell(status.overall.day).tone == .red)
    }

@Test(arguments: ["fed_target_unavailable", "fed_unknown_operation", "fed_not_exposed", "catalog_unavailable"])
    func unavailableUsesCodesNotHumanMessages(_ code: String) async {
        let client = Self.Client(errorCode: code)
        let model = BudgetsModel(computers: [computer("home", "home-mac", client)])
        await model.refresh()
        let expected: BudgetUnavailable = switch code {
        case "fed_target_unavailable": .trackerDown
        case "fed_unknown_operation": .older
        case "fed_not_exposed": .notOffered
        default: .notAnswering
        }
        #expect(model.failure?.kind == expected)
        #expect(model.reading == nil)
    }

@Test func aFailedRefreshKeepsTheLastAmountsAndTime() async throws {
        let computer = computer("home", "home-mac", Self.Client(errorCode: "catalog_unavailable"))
        let status = try Self.status("status-local")
        let date = Date(timeIntervalSince1970: 1234)
        let model = BudgetsModel(computers: [computer],
            reading: .init(computer: computer, status: status, events: [], readAt: date))
        await model.refresh()
        let failure = try #require(model.failure)
        #expect(model.reading?.readAt == date)
        #expect(model.reading?.status.overall.day.spend.total == 7_000_000_000)
        #expect(BudgetsPresentation.unavailable(failure, computerCount: 1, lastTime: "14:02")
            == "home-mac isn't answering, so these are the amounts as of 14:02.")
    }

@Test func largestTextStacksTheCellsAndFitsTheirLabels() async throws {
        let status = try Self.status("status-in-period")
        let rows = presentation(status, at: BudgetsPresentation.date(1767340800000)).computerRows
        let first = try #require(rows.first)
        let layout = BudgetsLayout(width: 354, category: .accessibilityExtraExtraExtraLarge)
        #expect(layout.columns(for: rows) == nil)
        let box = layout.row(first, columns: nil)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        defer { window.isHidden = true; previous?.makeKey() }
        let host = UIViewController()
        try await AppearanceProbe().show(host, in: window)
        let row = box.make()
        row.frame = CGRect(origin: CGPoint(x: 18, y: 0), size: box.size)
        host.view.addSubview(row)
        row.layoutIfNeeded()
        let all = labels(row)
        let today = try #require(all.first { $0.text == "Today" })
        let month = try #require(all.first { $0.text == "This month" })
        let dayFrame = today.convert(today.bounds, to: row)
        let monthFrame = month.convert(month.bounds, to: row)
        #expect(dayFrame.minX == monthFrame.minX)
        #expect(dayFrame.maxY < monthFrame.minY)
        for label in all {
            let frame = label.convert(label.bounds, to: row)
            let ideal = label.sizeThatFits(CGSize(width: frame.width, height: .greatestFiniteMagnitude))
            #expect(frame.width > 0 && frame.height > 0)
            #expect(row.bounds.insetBy(dx: -1, dy: -1).contains(frame))
            #expect(ideal.height <= frame.height + 1, "Clipped: \(label.text ?? "")")
        }
    }

    /// Every amount on its own line of the page, with the limit it belongs to, and nothing else in words.
    @Test func aRowHasItsAmountsUnderTheirHeadingsAndItsLimitBelow() throws {
        typealias P = BudgetsPresentation
        let rows = [P.Row(name: "Maple", artwork: .none, today: .init(amount: 1_200_000_000), month: .init(amount: 96_310_000_000, limit: 150_000_000_000)),
                    P.Row(name: "Cedar", artwork: .none, today: .init(amount: 2_000_000, limit: 2_500_000_000), month: .init(amount: 1_214_080_000_000))]
        let layout = BudgetsLayout(width: 366, category: .large), columns = layout.columns(for: rows)
        try #require(columns != nil)
        let drawn = rows.map { layout.row($0, columns: columns).make() }
        #expect(labels(drawn[0]).compactMap(\.text) == ["Maple", "$1.20", "$96.31", "of $150"])
        #expect(labels(drawn[1]).compactMap(\.text) == ["Cedar", "$0.00", "of $2.50", "$1,214.08"])
        #expect(drawn[0].accessibilityLabel == "Maple, Today, $1.20, This month, $96.31, of $150")
        func end(_ text: String, in row: UIView) throws -> CGFloat {
            let label = try #require(labels(row).first { $0.text == text })
            return label.convert(label.bounds, to: row).maxX
        }
        #expect(try abs(end("$96.31", in: drawn[0]) - end("$1,214.08", in: drawn[1])) < 1)
        let heading = layout.section("Fonsos", columns: columns).make()
        #expect(try abs(end("This month", in: heading) - end("$96.31", in: drawn[0])) < 1)
        #expect(try abs(end("Today", in: heading) - end("$1.20", in: drawn[0])) < 1)
    }

    /// The person's own page said "$0.00 of today's amount is held" and had more sentences than numbers.
    @Test func theExplanationsAreOnTheSheetAndNotOnThePage() throws {
        let status = try Self.status("status-limits-differ", edits: ["when_unreachable": "stop", "at_limit": "card"])
        let computers = [computer("home", "home-mac"), computer("test", "Test VM")]
        let page = BudgetsPage(model: BudgetsModel(computers: computers, reading: .init(computer: computers[0], status: status, events: [], readAt: Date())),
                               names: BudgetNames(), sceneState: .foregroundInactive, machineIDs: { [:] })
        let words = page.render(width: 366, category: .large).flatMap { labels($0.make()) }.compactMap(\.text)
        #expect(words.contains("Asks you first") && words.contains("Paid work stops") && words.contains("Its limits are different"))
        #expect(words.allSatisfy { $0.count < 45 }, "\(words.filter { $0.count >= 45 })")
        let sheet = BudgetsHelpSheet(presentation(status, at: Date()).explanations)
        #expect(sheet.sections.map(\.title).starts(with: ["What counts", "Whose limits these are", "At a limit", "Computers out of contact"]))
        let explained = sheet.render(width: 358, category: .large).flatMap { labels($0.make()) }.compactMap(\.text)
        #expect(explained.contains("Limits differ on Test VM.") && explained.contains("You change limits and media rules in Alfonso on home-mac."))
    }

@Test(arguments: [("none", 0), ("one-key", 1), ("two-keys", 2)])
    func keysNobodySaidThePaymentOfAreNamedWithTheWayToSayIt(_ sample: String, _ count: Int) throws {
        let exchange = try #require(JSONSerialization.jsonObject(
            with: BudgetsTestsHelpers.sample("budget-unknown-payer-v1", sample)) as? [String: [String: Any]])
        let status = try BudgetWire.decode(BudgetStatus.self,
            from: JSONSerialization.data(withJSONObject: #require(exchange["reply"])))
        #expect(status.unknownPayer?.keys.map(\.credentialId) ?? []
            == Array(["apikey:nano-gpt", "apikey:my-provider:work"].prefix(count)))
        let keys = presentation(status, at: Date()).uncountedKeys
        #expect(keys.map(\.name) == Array(["NanoGPT", "Another API key"].prefix(count)))
        #expect(keys.map(\.calls) == Array(["12 calls this month", "3 calls this month"].prefix(count)))

        let page = BudgetsPage(model: BudgetsModel(computers: [computer("home", "home-mac")],
            reading: .init(computer: computer("home", "home-mac"), status: status, events: [], readAt: Date())),
            names: BudgetNames(), sceneState: .foregroundInactive)
        var opened: [[String]] = []
        page.sayHowPaid = { opened.append([$0, $1]) }
        let views = page.render(width: 354, category: .large).flatMap { tree($0.make()) }
        let texts = views.compactMap { ($0 as? UILabel)?.text }
        #expect(texts.contains("No limit counts NanoGPT: 12 calls this month, and nobody said how it is paid.") == (count == 1))
        #expect(texts.contains("No limit counts these keys, because nobody said how they are paid:") == (count == 2))
        #expect(!texts.contains { $0.contains("my-provider") || $0.contains("apikey") })
        let buttons = views.compactMap { $0 as? UIControl }.filter { $0.accessibilityLabel?.hasPrefix("Say how it is paid…") == true }
        #expect(buttons.map(\.accessibilityLabel) == (count == 2
            ? ["Say how it is paid…, NanoGPT", "Say how it is paid…, Another API key"] : Array(repeating: "Say how it is paid…", count: count)))
        buttons.forEach { $0.sendActions(for: .touchUpInside) }
        #expect(opened == Array([["apikey:nano-gpt", "home"], ["apikey:my-provider:work", "home"]].prefix(count)))
    }

    /// A computer restored from another one's backup has the same id. The phone can't tell which of the two is meant, so its own
    /// names for them stay out, and the row has the name that the computer gave itself.
    @Test func twoComputersWithOneIDNameNoRow() throws {
        let status = try Self.status("status-zone-mismatch")
        let report = try #require(status.computers?.first), reported = try #require(report.name)
        func rows(_ machineIDs: [String: String]) -> [String] {
            BudgetsPresentation(reading: .init(computer: computer("home", "Studio"), status: status, events: [], readAt: Date()), names: BudgetNames(),
                                paired: [computer("home", "Studio"), computer("twin", "Copy of Studio")], machineIDs: machineIDs, now: Date())
                .computerRows.map(\.name)
        }
        #expect(rows(["home": report.computer]).contains("Studio"))
        let shared = rows(["home": report.computer, "twin": report.computer])
        #expect(shared.contains(reported) && !shared.contains("Studio") && !shared.contains("Copy of Studio"))
    }

    /// One entry this phone can't read costs only itself, and a list it can't read costs no limit.
    @Test func anUnreadableKeyWithoutAPayerHidesNothingElse() throws {
        let rows: [Any] = [["credential_id": "apikey:nano-gpt", "calls_this_month": 1], ["credential_id": 7]]
        let status = try Self.status("status-in-period", edits: ["unknown_payer": rows])
        #expect(presentation(status, at: Date()).uncountedKeys.map(\.calls) == ["1 call this month"])
        #expect(try Self.status("status-in-period", edits: ["unknown_payer": "later"]).unknownPayer?.keys.isEmpty == true)
    }

private func tree(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(tree) }

private func labels(_ view: UIView) -> [UILabel] {
        if let label = view as? UILabel { return [label] }
        return view.subviews.flatMap { labels($0) }
    }

private func presentation(_ status: BudgetStatus, at now: Date,
                              single: Bool = false, extraPaired: [BudgetsModel.Computer] = []) -> BudgetsPresentation {
        let home = computer("home", "home-mac")
        let computers = single ? [home] : [home, computer("test", "Test VM"), computer("studio", "studio-linux")]
        return BudgetsPresentation(reading: .init(computer: home, status: status, events: [], readAt: now),
            names: BudgetNames(), paired: computers + extraPaired, machineIDs: ["home": "00000000000000000000000000000001",
                "test": "00000000000000000000000000000002", "studio": "00000000000000000000000000000003"], now: now)
    }

private func computer(_ key: String, _ name: String, _ client: Client = Client()) -> BudgetsModel.Computer {
        BudgetsModel.Computer(key: key, name: name, client: client)
    }

    private static func statusData(_ name: String, edits: [String: Any] = [:]) throws -> Data {
        let data = try BudgetsTestsHelpers.sample("budget-fleet-v1.3", "\(name).reply")
        guard !edits.isEmpty else { return data }
        let envelope = try #require(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
        let status = try #require(envelope["result"])
        return try JSONSerialization.data(withJSONObject: ["result": status.merging(edits) { _, value in value }])
    }

    private static func status(_ name: String, edits: [String: Any] = [:]) throws -> BudgetStatus {
        try BudgetWire.decode(BudgetStatus.self, from: statusData(name, edits: edits))
    }

private actor Client: ManagementClient {
        var calls: [String] = []
        let status: Data?
        let events: Data?
        let errorCode: String?
        let provides: Set<String>
        private(set) var asked: [[String: any Sendable]] = []

        init(status: Data? = nil, events: Data? = nil, errorCode: String? = nil, provides: Set<String> = []) {
            self.provides = provides
            self.status = status
            self.events = events
            self.errorCode = errorCode
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            calls.append(method)
            asked.append(params)
            switch method {
            case FedOperation.spendLimitsStatus.rawValue: if let status { return status }
            case FedOperation.spendLimitsEvents.rawValue: if let events { return events }
            default: break
            }
            throw ManagementCallError(message: "A different explanation", code: errorCode)
        }

        func moduleProvides(_ capability: String, module: String) async -> Bool { module == "astrocyte" && provides.contains(capability) }
    }
}
