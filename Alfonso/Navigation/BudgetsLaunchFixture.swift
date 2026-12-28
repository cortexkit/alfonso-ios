#if DEBUG
import AvatarKit
import UIKit

/// Launch with `-budgets-fixture <picture>` to review the production page
/// without sending a read to a paired computer.
@MainActor
final class BudgetsLaunchFixture: UIViewController {
    static let argument = "-budgets-fixture"
    private let picture: String
    private var screen: UIViewController?

    init(arguments: [String]) {
        picture = arguments.firstIndex(of: Self.argument).flatMap { arguments.dropFirst($0 + 1).first } ?? "top"
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        switch picture {
        case "menu": showMenu(current: .alfonsos)
        case "quotas": showQuotas()
        default: showBudgets()
        }
    }

    private func showMenu(current: HomeSection) {
        let menu = MenuDrawerViewController(current: current)
        menu.onSelect = { [weak self] destination in
            if destination == .budgets { self?.showBudgets() }
            if destination == .quotas { self?.showQuotas() }
        }
        show(menu)
    }

    private func showQuotas() {
        Task { [weak self] in
            let resetAt = ISO8601DateFormatter().string(from: Date().addingTimeInterval(2 * 3600 + 14 * 60))
            let model = await MenuFurnitureLaunchFixture.quotas(.populated, count: 1, resetAt: resetAt)
            guard let self else { return }
            let quotas = MenuFurnitureLaunchFixture.quotaPage(model)
            quotas.openBudgets = { [weak self] in self?.showBudgets() }
            let home = HomeViewController(pageProvider: HomeFixturePages())
            home.loadViewIfNeeded()
            home.makeSectionPage = { $0 == .quotas ? quotas : nil }
            home.onMenu = { [weak self] in self?.showMenu(current: .quotas) }
            show(home)
            home.show(.quotas)
        }
    }

    private func showBudgets() {
        Task { [weak self] in
            guard let self else { return }
            do {
                let sample = try BudgetPicture(picture)
                let names = await sample.names()
                let anchor: BudgetsPage.Anchor? = switch picture {
                case "computers", "earlier-report", "differs": .computers
                case "alfonsos", "ask-mark": .alfonsos
                case "folded", "unfolded": .fold
                case "projects": .projects
                case "refuse", "ask", "stop-paid-work", "card": .atLimit
                case "media", "media-none", "media-check": .media
                default: nil
                }
                let page = BudgetsPage(model: sample.model, names: names, sceneState: .foregroundInactive,
                    clock: .init(now: { sample.now }, sleep: { _ in try await Task.sleep(for: .seconds(3600)) }),
                    anchor: anchor, expanded: picture == "unfolded",
                    machineIDs: { sample.machineIDs }, cardIsOpen: { id, _ in id == "el_1" })
                page.close = { [weak self] in self?.showMenu(current: .alfonsos) }
                page.openQuotas = { [weak self] in self?.showQuotas() }
                page.openCard = { [weak self] _, _ in self?.showCard(names: names) }
                page.openMediaCheck = { [weak self, weak page] in
                    guard let page else { return }
                    self?.showMediaCheck(over: page, agentID: nil, projectID: nil)
                }
                show(page)
                if picture == "media-check" {
                    showMediaCheck(over: page, agentID: "cmo", projectID: "spring-launch")
                }
            } catch {
                let label = UILabel(frame: view.bounds.insetBy(dx: 20, dy: 20))
                label.numberOfLines = 0
                label.text = String(describing: error)
                view.addSubview(label)
            }
        }
    }

    /// Fixture-only stand-in for the app's typed route: the check replaces the
    /// Budgets page on screen, and its back button puts that page back.
    private func showMediaCheck(over page: BudgetsPage, agentID: String?, projectID: String?) {
        let check = BudgetMediaCheckPage(model: BudgetMediaCheckModel(budgets: page.model, agentID: agentID, projectID: projectID),
            names: page.names)
        check.close = { [weak self] in self?.show(page) }
        show(check)
    }

    private func showCard(names: BudgetNames) {
        Task { [weak self] in
            guard let self, presentedViewController == nil,
                  let data = try? BudgetPicture.consentReply() else { return }
            let store = ElicitationStore(clients: [BudgetFixtureClient(card: data)])
            store.budgetNames = names
            guard let record = await store.loadRecord(id: "el_1") else { return }
            let card = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["home-mac", "Test VM"],
                clock: { Date(timeIntervalSince1970: 15) }, factsExpanded: true,
                sceneState: .foregroundInactive, underSheetHandle: true)
            card.modalPresentationStyle = .formSheet
            card.sheetPresentationController?.prefersGrabberVisible = true
            present(card, animated: true)
        }
    }

    private func show(_ next: UIViewController) {
        screen?.willMove(toParent: nil)
        screen?.view.removeFromSuperview()
        screen?.removeFromParent()
        addChild(next)
        next.view.frame = view.bounds
        next.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(next.view)
        next.didMove(toParent: self)
        screen = next
    }
}

private struct BudgetFixtureClient: ManagementClient {
    var card: Data? = nil
    var mediaCheck: Data? = nil

    func isOperationAvailable(_ method: String) async -> Bool {
        (card != nil && method == FedOperation.consentGet.rawValue)
            || (mediaCheck != nil && method == FedOperation.spendLimitsMediaCheck.rawValue)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.spendLimitsMediaCheck.rawValue, let mediaCheck { return mediaCheck }
        guard await isOperationAvailable(method), let card else { throw ManagementCallError(message: "Not scripted") }
        return card
    }
}

/// Layers the design's illustrative amounts and names onto the pinned wire
/// shapes. The modified samples go through the same decoders as a live read.
@MainActor
private struct BudgetPicture {
    private typealias JSON = [String: Any]
    let model: BudgetsModel
    let now: Date
    /// The media pictures add the sample names CMO and spring-launch.
    let media: Bool
    let machineIDs = ["home": "00000000000000000000000000000001", "test": "00000000000000000000000000000002",
                      "studio": "00000000000000000000000000000003"]

    static func sample(_ name: String) throws -> Data {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "BudgetLaunchSamples") else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "BudgetLaunchSamples/\(name).json"])
        }
        return try Data(contentsOf: url)
    }

    static func date(_ day: Int, _ hour: Int, _ minute: Int, month: Int = 12) -> Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))
            ?? Date(timeIntervalSince1970: 0)
    }

    private static func stamp(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }

    init(_ picture: String) throws {
        media = picture.hasPrefix("media")
        let check = picture == "media-check" ? try Self.mediaCheck() : nil
        let computers = [("home", "home-mac"), ("test", "Test VM"), ("studio", "studio-linux")].map {
            BudgetsModel.Computer(key: $0.0, name: $0.1, client: BudgetFixtureClient(mediaCheck: $0.0 == "home" ? check : nil))
        }
        now = Self.date(12, 14, picture == "stale" ? 2 : 32)
        let failure: BudgetUnavailable? = switch picture {
        case "stale": .notAnswering
        case "tracker-down": .trackerDown
        case "older": .older
        case "not-offered": .notOffered
        default: nil
        }
        if let failure, failure != .notAnswering {
            model = BudgetsModel(computers: [computers[0]], failure: .init(kind: failure, computerName: computers[0].name))
            return
        }

        let file = switch picture {
        case "limits-differ": "status-limits-differ.reply"
        case "earlier-report": "status-stale-rollover.reply"
        default: "status-in-period.reply"
        }
        var status = try Self.payload(file)
        let owner = try Self.payload("status-crossed.reply")
        let noLimits = picture == "none"
        let ask = ["ask", "ask-mark", "card"].contains(picture)
        let early = picture == "earlier-report"
        let stopped = picture == "stop-paid-work"
        let readAt = Self.date(12, 14, failure == nil ? 32 : 2)
        let home = machineIDs["home", default: ""]
        let test = machineIDs["test", default: ""]
        let studio = machineIDs["studio", default: ""]
        status["time_zone"] = "Europe/Berlin"
        status["at_limit"] = ask ? owner["at_limit"] : "refuse"
        status["when_unreachable"] = stopped ? "stop" : "keep_going"
        status["synced_at_ms"] = stopped ? NSNull() : Self.stamp(readAt) as Any
        status["unresolved_unmatched_metered_calls"] = 3
        status["alfonso_default"] = noLimits ? [:] : ["day_nanos": Self.nanos(500)]
        status["alfonso"] = [
            "cereb": Self.row(500, 7190, noLimits ? nil : 500, nil, reached: !noLimits, source: "default"),
            "mc": Self.row(320, 6000, noLimits ? nil : 1000, noLimits ? nil : 15000, source: noLimits ? "none" : "override"),
            "ckdesk": Self.row(410, 4830, noLimits ? nil : 500, nil, source: "default"),
            "alfa": Self.row(190, 3220, noLimits ? nil : 500, nil, source: "default"),
        ]
        status["project"] = [
            "alfonso-ios": Self.row(640, 9600, nil, noLimits ? nil : 20000),
            "subconscious": Self.row(480, 7010, nil, nil),
            "magic-context": Self.row(300, 4630, noLimits ? nil : 1000, nil),
        ]
        status["sign_in"] = [
            "openrouter": Self.row(910, 13000, noLimits ? nil : 1500, nil),
            "fireworks": Self.row(320, 5140, nil, nil),
            "elevenlabs": Self.row(190, 3100, noLimits ? nil : 500, nil),
        ]
        var reports = status["computers"] as? [JSON] ?? []
        // The preview supplies the studio report only for the earlier-period picture.
        reports.removeAll { $0["computer"] as? String == studio }
        for index in reports.indices {
            if reports[index]["this"] as? Bool == true {
                reports[index]["written_at_ms"] = Self.stamp(readAt)
            } else {
                reports[index]["stale"] = true
                reports[index]["written_at_ms"] = Self.stamp(early ? Self.date(11, 23, 57)
                    : failure == nil ? readAt : Self.date(12, 13, 54))
            }
        }
        if early {
            reports.append(["computer": studio, "this": false, "stale": false, "limits_match": true,
                            "written_at_ms": Self.stamp(readAt)])
            // Show the earlier-period report without a limits mismatch.
            for index in reports.indices { reports[index]["limits_match"] = true }
        }
        status["computers"] = reports
        var day = Self.period(1370, noLimits ? nil : 2500, held: 42, estimate: 8)
        var month = Self.period(21240, noLimits ? nil : 40000)
        var dailyShares = [home: Self.spend(110, held: 42, estimate: 8)]
        var monthlyShares = [home: Self.spend(8010), test: Self.spend(early ? 10800 : 13230)]
        if early {
            dailyShares[studio] = Self.spend(1260)
            monthlyShares[studio] = Self.spend(2430)
        } else {
            dailyShares[test] = Self.spend(1260)
        }
        day["by_computer"] = dailyShares
        month["by_computer"] = monthlyShares
        status["overall"] = ["day": day, "month": month]
        // The recorded fleet status already carries the empty list for the no-rules picture.
        if ["media", "media-check"].contains(picture) {
            status["media"] = try Self.mediaRules()
        }

        if picture.hasPrefix("uncounted") {
            let key: JSON = ["credential_id": "apikey:nano-gpt", "calls_this_month": 12]
            status["unknown_payer"] = picture == "uncounted" ? [key]
                : [key, ["credential_id": "apikey:deepinfra:work", "calls_this_month": 3]]
        }

        if picture == "differs", var others = status["computers"] as? [JSON],
           let other = others.firstIndex(where: { $0["this"] as? Bool != true }) {
            others[other]["limits_match"] = false
            others[other]["differs"] = [["what": "limits"], ["what": "at_limit", "here": "card", "there": "refuse"],
                                        ["what": "when_unreachable", "here": "keep_going", "there": "stop"],
                                        ["what": "time_zone", "here": "Europe/Madrid", "there": "Europe/London"]]
            status["computers"] = others
        }

        let decoded = try BudgetWire.decode(BudgetStatus.self, from: JSONSerialization.data(withJSONObject: ["result": status]))
        let events = try Self.events(ask: ask, noLimits: noLimits)
        let reading = BudgetsModel.Reading(computer: computers[0], status: decoded, events: events, readAt: readAt)
        model = BudgetsModel(computers: computers, reading: reading,
            failure: failure.map { .init(kind: $0, computerName: computers[0].name) })
    }

    private static func payload(_ file: String) throws -> JSON {
        let root = try JSONSerialization.jsonObject(with: sample(file)) as? JSON
        guard let payload = root?["result"] as? JSON else { throw CocoaError(.fileReadCorruptFile) }
        return payload
    }

    static func consentReply() throws -> Data {
        try JSONSerialization.data(withJSONObject: payload("alfonso-limit-paired-get-reply"))
    }

    private static func nanos(_ cents: Int) -> Int64 { Int64(cents) * 10_000_000 }

    /// Three sample rules, each built from the first media rule in the
    /// producer's status.reply sample so it decodes like a live reply.
    private static func mediaRules() throws -> [JSON] {
        let root = try JSONSerialization.jsonObject(with: sample("status.reply")) as? JSON
        guard let template = (root?["media"] as? [JSON])?.first else { throw CocoaError(.fileReadCorruptFile) }
        func rule(_ id: String, _ scope: String, _ owner: String?, _ covers: String, _ period: String,
                  _ limit: Int, spent: Int) -> JSON {
            var rule = template
            rule["rule_id"] = id
            rule["scope"] = scope
            rule["id"] = owner
            rule["covers"] = covers
            rule["period"] = period
            rule["limit_nanos"] = nanos(limit)
            rule["spent_nanos"] = nanos(spent)
            rule["held_nanos"] = 0
            rule["priced_nanos"] = nanos(spent)
            return rule
        }
        return [rule("cmo-video", "alfonso", "cmo", "video", "month", 2000, spent: 740),
                rule("launch-images", "project", "spring-launch", "image", "once", 2000, spent: 1260),
                rule("everyone-images", "overall", nil, "image", "day", 500, spent: 0)]
    }

    /// A sample check for CMO in spring-launch, built from the producer's
    /// media-check.reply sample. Speech, transcription and music use the default.
    private static func mediaCheck() throws -> Data {
        guard var reply = try JSONSerialization.jsonObject(with: sample("media-check.reply")) as? JSON,
              var media = reply["media"] as? [String: JSON],
              let image = media["image"], var template = (image["limits"] as? [JSON])?.first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        template["held_nanos"] = 0
        func limit(_ id: String, _ scope: String, _ owner: String?, _ covers: String, _ period: String,
                   _ cents: Int, left: Int) -> JSON {
            var limit = template
            limit["rule_id"] = id
            limit["scope"] = scope
            limit["id"] = owner
            limit["covers"] = covers
            limit["period"] = period
            limit["limit_nanos"] = nanos(cents)
            limit["remaining_nanos"] = nanos(left)
            limit["spent_nanos"] = nanos(cents - left)
            limit["priced_nanos"] = nanos(cents - left)
            return limit
        }
        media["image"] = ["mode": "limit", "rule_id": "launch-images", "limits": [
            limit("launch-images", "project", "spring-launch", "image", "once", 2000, left: 740),
            limit("everyone-images", "overall", nil, "image", "day", 500, left: 500)]]
        media["video"] = ["mode": "limit", "rule_id": "cmo-video", "limits": [
            limit("cmo-video", "alfonso", "cmo", "video", "month", 2000, left: 1260)]]
        for kind in ["speech", "transcription", "music"] {
            media[kind] = ["mode": "ask", "default": true, "limits": [JSON]()]
        }
        reply["media"] = media
        reply["ordinary_limits"] = [JSON]()
        return try JSONSerialization.data(withJSONObject: reply)
    }

    private static func spend(_ cents: Int, held: Int = 0, estimate: Int = 0) -> JSON {
        ["priced_nanos": nanos(cents), "held_nanos": nanos(held), "estimated_nanos": nanos(estimate)]
    }

    private static func period(_ cents: Int, _ limit: Int?, held: Int = 0, estimate: Int = 0,
                               reached: Bool = false, source: String? = nil) -> JSON {
        var fields = spend(cents, held: held, estimate: estimate)
        fields["limit_nanos"] = limit.map(nanos)
        fields["reached"] = reached
        fields["source"] = source
        fields["resets_at_ms"] = stamp(date(13, 0, 0))
        return fields
    }

    private static func row(_ day: Int, _ month: Int, _ dayLimit: Int?, _ monthLimit: Int?,
                            reached: Bool = false, source: String? = nil) -> JSON {
        ["day": period(day, dayLimit, reached: reached, source: source), "month": period(month, monthLimit, source: source)]
    }

    private static func events(ask: Bool, noLimits: Bool) throws -> [BudgetEvents.Event] {
        guard !noLimits else { return [] }
        let sample = try payload("events.reply")
        guard let rows = sample["rows"] as? [JSON], rows.count >= 2 else { throw CocoaError(.fileReadCorruptFile) }
        func event(_ source: JSON, _ scope: String, _ id: String?, _ cents: Int, _ when: Date, pending: Bool = false) -> JSON {
            var event = source
            var limit = event["limit"] as? JSON ?? [:]
            limit["scope"] = scope
            limit["id"] = id
            limit["limit_nanos"] = nanos(cents)
            limit["period"] = scope == "overall" ? "month" : "day"
            event["limit"] = limit
            event["at_ms"] = stamp(when)
            event["decision"] = pending ? "pending" : "refuse"
            event["card_id"] = pending ? "el_1" : nil
            return event
        }
        var example = [event(rows[ask ? 1 : 0], "alfonso", "cereb", 500, date(12, 14, 2), pending: ask),
                       event(rows[0], "sign_in", "openrouter", 1500, date(11, 22, 41))]
        if !ask { example.append(event(rows[0], "overall", nil, 40000, date(30, 19, 10, month: 11))) }
        return try BudgetWire.decode(BudgetEvents.self,
            from: JSONSerialization.data(withJSONObject: ["rows": example, "through": "c2"])).rows
    }

    func names() async -> BudgetNames {
        let names = BudgetNames()
        let seeds = ["9874ac90a64ce488cbf0ac1a21a3ce95", "abcdef01234567899876543210fedcba", "123456789abcdef00fedcba987654321"]
        let requests = seeds.enumerated().map { index, seed in
            let avatar = ResolvedAgentAvatar(agentId: "budgets-fixture-\(index)", fingerprint: "budgets-fixture-\(index)",
                genome: String(repeating: seed, count: 64), type: classicAvatarType, version: 2)
            return AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 48, height: 48), scale: 3)
        }
        let renderer = AvatarRenderer()
        await renderer.prepare(requests)
        for (id, name, index) in [("alfa", "ALE", 0), ("cereb", "CHIVE", 1), ("mc", "MO", 2), ("ckdesk", "CLOVER", 1)]
            + (media ? [("cmo", "CMO", 2)] : []) {
            names.agents[id] = .init(name: name, creature: renderer.image(requests[index]))
        }
        let inactive = ["ACE", "CEDAR", "CORAL", "FLAX", "Hazel", "OPAL", "Scout", "SUKI"]
            + (1...6).map { String(format: "Agent %02d", $0) }
        for (index, name) in inactive.enumerated() {
            names.agents["inactive-\(index)"] = .init(name: name, creature: nil)
        }
        for name in ["alfonso-ios", "subconscious", "magic-context"] + (media ? ["spring-launch"] : []) {
            names.staffedProjects[name] = .init(name: name, workspace: "CortexKit")
        }
        names.signIns = ["openrouter": .init(provider: "openrouter", name: "OpenRouter", label: "work"),
                         "fireworks": .init(provider: "fireworks-ai", name: "Fireworks", label: nil),
                         "elevenlabs": .init(provider: "elevenlabs", name: "ElevenLabs", label: "voice"),
                         "apikey:deepinfra:work": .init(provider: "deepinfra", name: "DeepInfra", label: "work")]
        return names
    }
}
#endif
