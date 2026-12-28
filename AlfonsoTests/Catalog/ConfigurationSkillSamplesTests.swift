import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Replays every case of prefrontal's tagged `agent-configuration-skills-v1` samples: the pages a person sees, the
/// saves the app sends, the refusals and the watch hints. Each table below names its cases one by one, and the first
/// tests compare those names with the files, so a case added later fails here until someone says what it means.
@Suite(.serialized)
struct ConfigurationSkillSamplesTests {
    typealias S = ConfigurationSamples
    typealias Wire = ConfigurationWire
    typealias Host = ConfigurationTestHost

    static let folder = "agent-configuration-skills-v1"
    static let flow = Wire.ItemKey(kind: .flow, id: "phone-template")

    struct Case: Sendable, CustomTestStringConvertible {
        let file: String
        let name: String
        var testDescription: String { "\(file) \(name)" }
        init(_ file: String, _ name: String) { self.file = file; self.name = name }
    }

    /// One recorded save that this app can send.
    struct Save: Sendable {
        /// The recorded page on which the person makes the choice.
        let page: String
        /// The page the computer shows after the save, where one was recorded.
        var next: String?
        /// The revision in an accepted reply.
        var revision: Int?
        /// The sentence shown for a refused save.
        var refused: String?
        /// Whether the skill choices of a refused save still wait for Save. The other choices always do.
        var keepsSkills = true
    }

    // MARK: What each page shows

    private static let missing = "Fixture notes: none | locked | Shared folder | Unavailable. This skill isn't installed on this computer."
    private static let required = "Fixture Skill: Pinned | locked | Shared folder | Required by SWE head"
        + " | This Fonso's persona requires this skill, so it stays pinned."
    private static let adding = " | Waiting to add the shortcut to the prompt."
    private static let removing = " | Waiting to remove the shortcut from the prompt."
    private static let pluginSkillsMissing =
        "Some plugin skills couldn't be loaded from Service Connections, so they may be missing."

    /// A skill nobody chose for: it follows its default.
    private static func untouched(_ title: String, _ source: String) -> String {
        "\(title): Search | offers Off, Search, Pinned | \(source)"
    }

    private static func chosen(_ title: String, _ choice: String, _ source: String) -> String {
        "\(title): \(choice) | offers Off, Search, Pinned | resets to Search | \(source)"
    }

    private static let shared = "Shared folder", project = "This project"
    private static let cortexKit = "CortexKit · Shared folder", teamDocs = "Team Docs · Plugin package"
    private static let releaseNotes = [untouched("Release Notes", shared), untouched("Release Notes", project)]
    private static let tripPlanner = untouched("Trip Planner", shared)
    private static let writePages = untouched("Write Pages", teamDocs)
    private static let chosenFolders = [missing, required + adding, chosen("Meeting Notes", "Pinned", cortexKit) + adding,
                                        chosen("Release Notes", "Off", shared), chosen("Release Notes", "Search", project)]
    private static let chosenPage = chosenFolders + [chosen("Team Docs", "Pinned", teamDocs) + adding, writePages]

    private static func disagreeing(_ title: String, _ source: String) -> String {
        "\(title): Off | offers Off, Search, Pinned | asks Keep Off | \(source)"
            + " | Older saved choices for this skill disagree. Choose again to settle it."
    }
    /// The rows between the first and the last of the two long pages in `skill-saves.json`.
    private static let savesMiddle = [
        missing, required + adding, "Gone skill: none | locked | Package | Unavailable. This skill isn't installed on this computer.",
        disagreeing("Local Notes", shared), disagreeing("Project Notes", project),
        untouched("Review Notes", "example · Shared folder"), untouched("Sample Agenda", "Package"),
    ]
    private static let unread = "Unread skill: none | locked | Package | Unavailable. "
        + "This skill isn't available on this computer right now, so its choice can't be changed."

    static let pages: [String: [String: [String]]] = [
        "samples.json": readPages, "skill-saves.json": savePages, "skill-changes.json": changePages,
    ]

    private static let readPages: [String: [String]] = [
        "skills": [missing, required + adding, untouched("Meeting Notes", cortexKit)] + releaseNotes
            + [untouched("Team Docs", teamDocs), writePages],
        "skills_chosen": chosenPage,
        "skills_chosen_paired": chosenPage,
        "skills_plugin_unread": chosenFolders,
        "skills_connections_down": chosenFolders,
    ]

    private static let savePages: [String: [String]] = [
        "inventory_before_saves": [untouched("Edit Notes", project)] + savesMiddle
            + [untouched("Sample Pages", "Sample Pages · Plugin package"), unread],
        "inventory_partial": [chosen("Edit Notes", "Off", project)] + savesMiddle + [unread],
        "inventory_pin_limit": pinLimitPage,
    ]

    /// Two hundred pinned skills, and one more whose saved pin no longer fits.
    private static let pinLimitPage: [String] = {
        var rows = [missing, required + adding, untouched("Local Notes", shared)]
        for number in 0..<200 { rows.append(chosen(String(format: "Pinned Example %03d", number), "Pinned", "Package") + adding) }
        rows.append("Pinned Example 200: Search | offers Off, Search | resets to Search | asks Use Search | Package"
            + " | Saved as Pinned. This Fonso already has 200 pinned skills, so this one stays in search.")
        rows.append(untouched("Review Notes", "example · Shared folder"))
        return rows
    }()

    private static let changePages: [String: [String]] = [
        "before_changes": [missing, required, untouched("Meeting Notes", cortexKit)] + releaseNotes
            + [untouched("Team Docs", teamDocs), writePages],
        "after_new_skill": followed(meeting: untouched("Meeting Notes", cortexKit), docs: untouched("Team Docs", teamDocs)),
        "waiting_for_prompt": followed(meeting: chosen("Meeting Notes", "Pinned", cortexKit) + adding,
                                       docs: chosen("Team Docs", "Pinned", teamDocs) + adding),
        "prompt_applied": followed(meeting: chosen("Meeting Notes", "Pinned", cortexKit), docs: pinnedDocs),
        "waiting_for_removal": followed(meeting: chosen("Meeting Notes", "Off", cortexKit) + removing, docs: pinnedDocs),
        "plugin_changed": followed(meeting: chosen("Meeting Notes", "Off", cortexKit), docs: pinnedDocs),
        "after_reset": followed(meeting: untouched("Meeting Notes", cortexKit), docs: pinnedDocs),
        "source_unavailable": [missing, required, untouched("Meeting Notes", cortexKit)] + releaseNotes + [tripPlanner],
    ]
    private static let pinnedDocs = chosen("Team Docs", "Pinned", teamDocs)

    /// The full page of the Fonso in `skill-changes.json`. Only the two skills it saves choices for ever look different.
    private static func followed(meeting: String, docs: String) -> [String] {
        [missing, required, meeting] + releaseNotes + [docs, tripPlanner, writePages]
    }

    /// The pages that say a source couldn't be read; every other page says nothing of the kind.
    static let partialPages: Set<String> = ["skills_plugin_unread", "skills_connections_down", "inventory_partial",
                                            "inventory_pin_limit", "source_unavailable"]

    // MARK: Which saves the app sends

    static let saves: [String: [String: Save]] = [
        "samples.json": [:],
        "skill-saves.json": [
            "save_off": .init(page: "inventory_before_saves", next: "inventory_partial", revision: 3),
            "save_replayed": .init(page: "inventory_before_saves", next: "inventory_partial", revision: 3),
            "stale_save": .init(page: "inventory_partial", next: "inventory_partial",
                                refused: "Skills changed. Review your choices again.", keepsSkills: false),
            "save_search": .init(page: "inventory_partial", revision: 4),
            "save_pinned": .init(page: "inventory_partial", revision: 5),
            "save_default": .init(page: "inventory_partial", revision: 6),
            "overflow_save_search": .init(page: "inventory_pin_limit", revision: 4),
        ],
        "skill-changes.json": [
            "save_mixed": .init(page: "after_new_skill", next: "waiting_for_prompt", revision: 1),
            "save_with_used_key": .init(page: "after_new_skill", refused: "home-mac refused the change. Nothing was saved."),
            "save_turned_off": .init(page: "prompt_applied", next: "waiting_for_removal", revision: 2),
            "save_mixed_replayed_later": .init(page: "after_new_skill", next: "waiting_for_removal", revision: 1),
            "save_after_source_changed": .init(page: "waiting_for_removal", next: "plugin_changed",
                                               refused: "Skills changed. Review your choices again.", keepsSkills: false),
            "save_read_again": .init(page: "plugin_changed", next: "after_reset", revision: 4),
            "save_unavailable_skill": .init(page: "after_reset", next: "source_unavailable",
                                            refused: "The skill source is unavailable. Nothing was saved.", keepsSkills: false),
            "save_while_partial": .init(page: "source_unavailable", revision: 5),
        ],
    ]

    /// Saves this app has no way to make. Each has a test of its own that shows why.
    static let notSentByThisApp: [String: Set<String>] = [
        "samples.json": [],
        "skill-saves.json": ["ambiguous_file_tick"],
        "skill-changes.json": ["save_option_only", "save_required_skill"],
    ]

    /// Saves recorded with a change of the option "Replies" (`reply_style`). This app neither reads nor changes options,
    /// so the comparison with its own request leaves that one change out.
    static let savesWithAnOption: Set<String> = [
        "save_mixed", "save_with_used_key", "save_mixed_replayed_later", "save_option_only", "save_required_skill",
        "save_after_source_changed", "save_read_again", "save_unavailable_skill",
    ]

    /// Saves for which no page with the same two revisions was recorded. The rows of the page named in `saves` allow
    /// the same choice, so the test puts the request's revisions into that page.
    static let savesWithoutTheirPage: Set<String> = [
        "stale_save", "save_pinned", "save_default", "overflow_save_search", "save_after_source_changed",
    ]

    static let everyPage = pages.sorted { $0.key < $1.key }.flatMap { file, pages in pages.keys.sorted().map { Case(file, $0) } }
    static let everySave = saves.sorted { $0.key < $1.key }.flatMap { file, saves in saves.keys.sorted().map { Case(file, $0) } }
}

// MARK: - Reading the files

@MainActor
extension ConfigurationSkillSamplesTests {
    /// The cases of one file in the order in which they were recorded.
    static func cases(_ file: String) throws -> [String] {
        let files = try #require(S.dictionary("\(folder)/manifest.json")["files"] as? [[String: Any]])
        return try #require(files.first { $0["name"] as? String == file }?["cases"] as? [String], "\(file)")
    }

    static func entry(_ file: String, _ name: String) throws -> [String: Any] {
        try #require(S.dictionary("\(folder)/\(file)")[name] as? [String: Any], "\(name)")
    }

    static func request(_ file: String, _ name: String) throws -> (operation: FedOperation?, params: [String: Any]) {
        let request = try #require(entry(file, name)["request"] as? [String: Any], "\(name)")
        guard let method = request["method"] as? String else { return (nil, [:]) }
        return (try #require(FedOperation(rawValue: method), "\(method)"), try #require(request["params"] as? [String: Any]))
    }

    /// The recorded reply as the computer sends it, envelope included.
    static func reply(_ file: String, _ name: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: try #require(entry(file, name)["reply"]))
    }

    /// The computer's own text for a refusal, which the app never shows.
    static func message(_ file: String, _ name: String) throws -> String {
        try #require((entry(file, name)["reply"] as? [String: Any])?["message"] as? String, "\(name)")
    }

    /// A recorded page with both revisions of `params`, and whether that changed the page.
    static func page(_ file: String, _ name: String, for params: [String: Any]) throws -> (reply: Data, changed: Bool) {
        var reply = try #require(entry(file, name)["reply"] as? [String: Any])
        var result = try #require(reply["result"] as? [String: Any])
        var inventory = try #require(result["skillInventory"] as? [String: Any])
        let before = (result["revision"] as? Int, inventory["revision"] as? String)
        let revision = try #require(params["expectedRevision"] as? Int)
        let skills = params["skillInventoryRevision"] as? String ?? before.1
        inventory["revision"] = skills
        result["revision"] = revision
        result["skillInventory"] = inventory
        reply["result"] = result
        return (try JSONSerialization.data(withJSONObject: reply), before.0 != revision || before.1 != skills)
    }

    static func snapshot(_ file: String, _ name: String) throws -> Wire.Snapshot {
        let reply = try FedManagementClient.decodeReply(body: reply(file, name), method: FedOperation.agentConfiguration.rawValue)
        return try ConfigurationClient.decode(reply)
    }

    static func changes(_ params: [String: Any]) throws -> [[String: Any]] {
        try #require(params["changes"] as? [[String: Any]])
    }

    static func json(_ object: Any) throws -> FedJSONValue {
        try JSONDecoder().decode(FedJSONValue.self, from: JSONSerialization.data(withJSONObject: object))
    }

    /// A save as a JSON value without what may differ between two apps that make the same choices: the random request
    /// key, the order of the changes, and the option this app can't change.
    static func comparable(_ params: [String: Any]) throws -> FedJSONValue {
        var params = params
        #expect((params.removeValue(forKey: "requestKey") as? String)?.isEmpty == false)
        func place(_ change: [String: Any]) -> String { "\(change["kind"] ?? "") \(change["id"] ?? "")" }
        params["changes"] = try changes(params).filter { $0["kind"] as? String != "option" }.sorted { place($0) < place($1) }
        return try json(params)
    }

    static func sent(_ request: FedJSONObject) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: request.jsonData()) as? [String: Any])
    }

    /// One line per skill, in page order: the title, the choice shown as picked, what is offered, and the lines below.
    static func rows(_ inventory: Wire.SkillInventory?) -> [String] {
        (inventory?.items ?? []).map { item in
            let row = ConfigurationSkillRow(item, pending: nil, persona: "SWE head")
            var parts = ["\(item.title): \(row.selected?.title ?? "none")",
                         row.locked ? "locked" : "offers " + row.offered.map(\.title).joined(separator: ", ")]
            if let resetTo = row.resetTo { parts.append("resets to \(resetTo.title)") }
            if let confirm = row.confirm { parts.append("asks \(confirm.title)") }
            return (parts + row.lines).joined(separator: " | ")
        }
    }

    static func labels(_ view: UIView) -> [String] {
        ConfigurationModelTestsHelpers.descendants(view).compactMap { ($0 as? UILabel)?.text }
    }

    /// Makes the recorded choices the way the Skills and Flows tabs do.
    static func choose(_ changes: [[String: Any]], in model: ConfigurationModel) throws {
        let inventory = try #require(model.skillInventory?.revision)
        for change in changes {
            let id = try #require(change["id"] as? String)
            switch change["kind"] as? String {
            case "skill":
                model.changeSkill(.init(kind: .skill, id: id), to: try #require(change["delivery"] as? String), reviewedRevision: inventory)
            case "flow":
                let checked = try #require(change["checked"] as? Bool)
                model.change(.init(kind: .flow, id: id)) { $0.checked = checked }
            case "option":
                #expect(Wire.ItemKey.Kind(rawValue: "option") == nil, "the app can change options now, so compare them too")
            default: Issue.record("No way to choose \(change)")
            }
        }
    }

    static func keys(_ changes: [[String: Any]]) -> Set<Wire.ItemKey> {
        Set(changes.compactMap { change in
            guard let id = change["id"] as? String, let kind = (change["kind"] as? String).flatMap(Wire.ItemKey.Kind.init(rawValue:))
            else { return nil }
            return .init(kind: kind, id: id)
        })
    }

    /// The person reads `sentence` at the foot of the page and nothing of the computer's own text.
    static func expect(_ model: ConfigurationModel, says sentence: String, notTheMessageOf name: String, in file: String) throws {
        #expect(model.status == sentence, "\(name)")
        let page = ConfigurationPage(model: model, startRead: false, initialTab: .skills)
        page.loadViewIfNeeded()
        let shown = labels(page.view)
        #expect(shown.contains(sentence), "\(name)")
        let message = try message(file, name)
        #expect(!message.isEmpty && !shown.contains { $0.contains(message) }, "\(name)")
    }
}

// MARK: - The files

@MainActor
extension ConfigurationSkillSamplesTests {
    private static let sums = ["samples.json": "SHA256SUMS", "skill-saves.json": "SKILL-SAVES.SHA256SUMS",
                               "skill-changes.json": "SKILL-CHANGES.SHA256SUMS"]

    @Test func theFilesMatchTheirSums() throws {
        let held = try FileManager.default.contentsOfDirectory(atPath: S.folder.appendingPathComponent(Self.folder).path)
        #expect(Set(held) == Set(Self.sums.keys).union(Self.sums.values).union(["README.md", "SKILL-SAVES.md", "manifest.json"]))
        for (file, sums) in Self.sums {
            let digest = SHA256.hash(data: try S.data("\(Self.folder)/\(file)")).map { String(format: "%02x", $0) }.joined()
            #expect(String(decoding: try S.data("\(Self.folder)/\(sums)"), as: UTF8.self) == "\(digest)  \(file)\n")
        }
        let files = try #require(S.dictionary("\(Self.folder)/manifest.json")["files"] as? [[String: Any]])
        let named = files.compactMap { file in (file["name"] as? String).map { ($0, file["sums"] as? String) } }
        #expect(named.count == files.count && named.count == Self.sums.count)
        for (name, sums) in named { #expect(Self.sums[name] == sums, "\(name)") }
    }

    @Test func everyRecordedCaseHasItsPlace() throws {
        // Seven cases are calls of the Fonso's own `knowhow` tool. The phone never makes them, so they are only counted.
        let expected: [String: (pages: Int, refusedPages: Set<String>, saves: Int, hints: Int, tools: Int)] = [
            "samples.json": (5, [], 0, 0, 0),
            "skill-saves.json": (3, ["held_elsewhere"], 8, 2, 0),
            "skill-changes.json": (8, [], 10, 7, 7),
        ]
        var withOption = Set<String>()
        for (file, count) in expected {
            let names = try Self.cases(file)
            let held = try S.dictionary("\(Self.folder)/\(file)")
            #expect(Set(names).count == names.count && Set(names) == Set(held.keys), "\(file)")
            var found: [FedOperation: Set<String>] = [:]
            var tools = 0
            for name in names {
                let (operation, params) = try Self.request(file, name)
                guard let operation else {
                    let request = try #require(Self.entry(file, name)["request"] as? [String: Any])
                    #expect(request["tool"] as? String == "knowhow", "\(name)")
                    tools += 1
                    continue
                }
                found[operation, default: []].insert(name)
                #expect(params["agentId"] as? String == "agent_00000002", "\(name)")
                if operation == .agentConfigure {
                    if try Self.changes(params).contains(where: { $0["kind"] as? String == "option" }) { withOption.insert(name) }
                } else {
                    let ours = ConfigurationClient.Subject.alfonso("agent_00000002").params
                    #expect(try Self.json(ours) == Self.json(params), "\(name)")
                }
            }
            #expect(Set(found.keys).isSubset(of: [.agentConfiguration, .agentConfigure, .agentConfigurationWatch]), "\(file)")
            let pages = Set(try #require(Self.pages[file]).keys)
            let saves = Set(try #require(Self.saves[file]).keys), others = try #require(Self.notSentByThisApp[file])
            #expect(found[.agentConfiguration, default: []] == pages.union(count.refusedPages), "\(file)")
            #expect(found[.agentConfigure, default: []] == saves.union(others) && saves.isDisjoint(with: others), "\(file)")
            #expect(pages.count == count.pages && saves.count + others.count == count.saves, "\(file)")
            #expect(found[.agentConfigurationWatch, default: []].count == count.hints && tools == count.tools, "\(file)")
        }
        #expect(withOption == Self.savesWithAnOption)
    }
}

// MARK: - Pages

@MainActor
extension ConfigurationSkillSamplesTests {
    @Test(arguments: everyPage)
    func aPageShowsItsSkills(_ sample: Case) throws {
        let snapshot = try Self.snapshot(sample.file, sample.name)
        let inventory = try #require(snapshot.skillInventory)
        #expect(Self.rows(inventory) == Self.pages[sample.file]?[sample.name])

        // The same on the tab itself: its labels, and which choice each control shows and offers.
        let model = ConfigurationModelTestsHelpers.makeModel(Host(), snapshot: snapshot)
        let tab = ConfigurationPage(model: model, startRead: false, initialTab: .skills).skills()
        let labels = Self.labels(tab)
        #expect(labels.filter { $0 == Self.pluginSkillsMissing }.count == (Self.partialPages.contains(sample.name) ? 1 : 0))
        let controls = ConfigurationModelTestsHelpers.descendants(tab).compactMap { $0 as? UISegmentedControl }
        #expect(controls.count == inventory.items.filter { $0.effective != nil }.count)
        for item in inventory.items {
            let row = ConfigurationSkillRow(item, pending: nil, persona: "SWE head")
            #expect(Set([item.title] + row.lines).isSubset(of: labels), "\(item.title)")
            let control = controls.first { $0.accessibilityLabel == "\(item.title), \(item.source.label)" }
            guard let selected = row.selected else {
                #expect(control == nil, "\(item.title) has nothing to choose")
                continue
            }
            let shown = try #require(control, "\(item.title)")
            #expect(shown.isEnabled == !row.locked, "\(item.title)")
            #expect(shown.selectedSegmentIndex == Wire.SkillDelivery.allCases.firstIndex(of: selected), "\(item.title)")
            for (index, choice) in Wire.SkillDelivery.allCases.enumerated() {
                #expect(shown.titleForSegment(at: index) == choice.title)
                #expect(shown.isEnabledForSegment(at: index) == (choice == selected || row.offered.contains(choice)), "\(item.title) \(choice)")
            }
        }
    }

    /// The computer that answers no longer holds this Fonso, so nothing may be changed here any more.
    @Test func aPageReadFromTheWrongComputerDropsTheSkillChoices() async throws {
        let file = "skill-saves.json"
        let host = Host()
        await host.serveConfigurationEnvelope(try Self.reply(file, "inventory_before_saves"))
        let model = ConfigurationModelTestsHelpers.makeModel(host)
        await model.refresh()
        try Self.choose(try Self.changes(Self.request(file, "save_off").params), in: model)
        #expect(model.draft.count == 1)
        await host.serveConfigurationEnvelope(try Self.reply(file, "held_elsewhere"))
        await model.refresh()
        #expect(model.skillInventory == nil && model.draft.count == 0 && !model.canSave)
        try Self.expect(model, says: "It runs on another computer now. Go back and open this page again to make the change.",
                        notTheMessageOf: "held_elsewhere", in: file)
    }
}

// MARK: - Saves

@MainActor
extension ConfigurationSkillSamplesTests {
    /// Makes the recorded choices on the recorded page, compares the request with the recorded one, answers it with
    /// the recorded reply and checks what the person has afterwards.
    @Test(arguments: everySave)
    func aSaveIsSentAsRecordedAndItsReplyIsRead(_ sample: Case) async throws {
        let (file, name) = (sample.file, sample.name)
        let save = try #require(Self.saves[file]?[name])
        let recorded = try Self.request(file, name).params
        if file == "skill-changes.json" {
            // This file is one story, so the page a save was made on comes before the save.
            let order = try Self.cases(file)
            let pageIndex = try #require(order.firstIndex(of: save.page)), saveIndex = try #require(order.firstIndex(of: name))
            #expect(pageIndex < saveIndex)
        }
        let page = try Self.page(file, save.page, for: recorded)
        #expect(page.changed == Self.savesWithoutTheirPage.contains(name))

        let host = Host()
        await host.serveConfigurationEnvelope(page.reply)
        let model = ConfigurationModelTestsHelpers.makeModel(host)
        await model.refresh()
        let changes = try Self.changes(recorded)
        try Self.choose(changes, in: model)
        #expect(Set(model.draft.items.keys) == Self.keys(changes))
        #expect(model.canSave)
        await host.scriptConfigureReplies([.envelope(try Self.reply(file, name), nextPage: try save.next.map { try Self.reply(file, $0) })])
        await model.save()

        let requests = await host.configureRequests
        try #require(requests.count == 1)
        #expect(try Self.comparable(Self.sent(requests[0])) == Self.comparable(recorded))
        #expect(await host.writes == [.agentConfigure])
        if let next = save.next {
            #expect(model.snapshot == (try Self.snapshot(file, next)), "the page shown is the one read after the save")
            #expect(Self.rows(model.skillInventory) == Self.pages[file]?[next])
        }

        guard let refused = save.refused else {
            let reply = try FedManagementClient.decodeReply(body: Self.reply(file, name), method: FedOperation.agentConfigure.rawValue)
            let saved: Wire.Revision = try ConfigurationClient.decode(reply)
            #expect(saved.revision == save.revision)
            #expect(model.status == "Saved" && model.draft.count == 0)
            return
        }
        // Nothing of a refused save happened, the changes that are not skills included.
        #expect(model.snapshot?.revision == recorded["expectedRevision"] as? Int)
        for change in changes where change["kind"] as? String == "flow" {
            let now = try #require(model.snapshot?.flows.first { $0.package == change["id"] as? String })
            #expect(now.checked != change["checked"] as? Bool)
        }
        #expect(Set(model.draft.items.keys) == Self.keys(changes).filter { save.keepsSkills || $0.kind != .skill })
        try Self.expect(model, says: refused, notTheMessageOf: name, in: file)
    }

    /// The reply to a save was lost and the page read next doesn't show it. Save then sends the same bytes again, key
    /// included, which is what lets the computer answer with the recorded reply instead of saving twice.
    @Test(arguments: [("skill-saves.json", "save_off", "save_replayed"), ("skill-changes.json", "save_mixed", "save_mixed_replayed_later")])
    func aSaveWhoseReplyWasLostIsRepeatedUnchanged(_ file: String, _ first: String, _ again: String) async throws {
        let recorded = try Self.request(file, first).params
        #expect(try Self.json(recorded) == Self.json(Self.request(file, again).params))
        let save = try #require(Self.saves[file]?[again]), next = try #require(save.next)
        let host = Host()
        await host.serveConfigurationEnvelope(try Self.reply(file, save.page))
        let model = ConfigurationModelTestsHelpers.makeModel(host)
        await model.refresh()
        try Self.choose(try Self.changes(recorded), in: model)
        await host.scriptConfigureReplies([.lost, .envelope(try Self.reply(file, again), nextPage: try Self.reply(file, next))])
        await model.save()
        #expect(model.status == ConfigurationWords.notSaved)
        await model.save()
        let requests = await host.configureRequests
        try #require(requests.count == 2)
        #expect(try Self.json(Self.sent(requests[0])) == Self.json(Self.sent(requests[1])))
        #expect(model.status == "Saved" && model.draft.count == 0)
        // The reply can name an older revision than the page has reached. Only the page counts.
        #expect(Self.rows(model.skillInventory) == Self.pages[file]?[next])
    }

    /// The recorded save changes only an option, which this app can't. A flow is what it can save without a skill, and
    /// like the recorded save its request names no revision of the skills, although the page has one.
    @Test func aSaveWithoutASkillNamesNoSkillRevision() async throws {
        let file = "skill-changes.json", name = "save_option_only"
        var recorded = try Self.request(file, name).params
        #expect(try Self.changes(recorded).map { $0["kind"] as? String } == ["option"])
        let host = Host()
        await host.serveConfigurationEnvelope(try Self.reply(file, "waiting_for_removal"))
        let model = ConfigurationModelTestsHelpers.makeModel(host)
        await model.refresh()
        let change: [String: Any] = ["kind": "flow", "id": Self.flow.id, "checked": false]
        try Self.choose([change], in: model)
        await host.scriptConfigureReplies([.envelope(try Self.reply(file, name), nextPage: nil)])
        await model.save()
        let requests = await host.configureRequests
        try #require(requests.count == 1)
        recorded["changes"] = [change]
        #expect(try Self.comparable(Self.sent(requests[0])) == Self.comparable(recorded))
        #expect(requests[0]["skillInventoryRevision"] == nil)
        #expect(model.status == "Saved" && model.draft.count == 0)
    }

    /// The persona requires the skill, so this app offers no choice to send. If the computer refuses another save this
    /// way, one bad change has refused all of it, so every change stays in the draft.
    @Test func aRequiredSkillCannotBeChosenAndItsRefusalKeepsTheDraft() async throws {
        let file = "skill-changes.json", name = "save_required_skill"
        let recorded = try Self.request(file, name).params
        let host = Host()
        await host.serveConfigurationEnvelope(try Self.page(file, "waiting_for_removal", for: recorded).reply)
        let model = ConfigurationModelTestsHelpers.makeModel(host)
        await model.refresh()
        let changes = try Self.changes(recorded)
        try Self.choose(changes.filter { $0["kind"] as? String == "skill" }, in: model)
        #expect(model.draft.count == 0)

        let possible = try Self.changes(Self.request(file, "save_after_source_changed").params)
        try Self.choose(possible, in: model)
        #expect(model.draft.count == 2)
        await host.scriptConfigureReplies([.envelope(try Self.reply(file, name), nextPage: nil)])
        await model.save()
        #expect(await host.writes == [.agentConfigure])
        #expect(Set(model.draft.items.keys) == Self.keys(possible) && model.canSave)
        #expect(model.snapshot?.flows.first { $0.key == Self.flow }?.checked == true)
        try Self.expect(model, says: "One of the ways you picked isn’t allowed for its item. Nothing was saved.",
                        notTheMessageOf: name, in: file)
    }

    /// Older apps ticked a skill by its folder name. This one can only pick Off, Search or Pinned for an id from the page.
    @Test func anOlderAppsTickIsNeverSentAndItsRefusalKeepsTheDraft() async throws {
        let file = "skill-saves.json", name = "ambiguous_file_tick"
        let ticked = try #require(Self.changes(Self.request(file, name).params).first)
        #expect(ticked["checked"] as? Bool == true && ticked["delivery"] == nil)
        let host = Host()
        await host.serveConfigurationEnvelope(try Self.reply(file, "inventory_partial"))
        let model = ConfigurationModelTestsHelpers.makeModel(host)
        await model.refresh()
        let row = try #require(model.skillInventory?.items.first { $0.title == "Local Notes" })
        model.change(row.key) { $0.checked = true }
        model.change(.init(kind: .skill, id: try #require(ticked["id"] as? String))) { $0.checked = true }
        #expect(model.draft.count == 0)

        model.changeSkill(row.key, to: "search", reviewedRevision: try #require(model.skillInventory?.revision))
        await host.scriptConfigureReplies([.envelope(try Self.reply(file, name), nextPage: nil)])
        await model.save()
        #expect(await host.writes == [.agentConfigure])
        #expect(model.draft.items == [row.key: .init(delivery: "search")])
        try Self.expect(model, says: "home-mac refused the change. Nothing was saved.", notTheMessageOf: name, in: file)
    }
}

// MARK: - Hints

@MainActor
extension ConfigurationSkillSamplesTests {
    /// The notices one recorded watch delivers, in order, spelled the way the app's watch hands them on. `changed: null`
    /// records that the computer sent nothing. It is delivered here all the same, because even then it must do nothing.
    static func hints(_ file: String, _ name: String) throws -> [(notice: Data, isChange: Bool)] {
        let reply = try #require(entry(file, name)["reply"] as? [String: Any])
        #expect(Set(reply.keys).isSubset(of: ["initial", "changed"]) && reply["changed"] != nil, "\(name)")
        return try ["initial", "changed"].compactMap { part in
            guard let hint = reply[part] else { return nil }
            let body = try JSONSerialization.data(withJSONObject: hint, options: .fragmentsAllowed)
            let method = FedOperation.agentConfigurationWatch.rawValue
            return (FedManagementWatch.normalised(body, verbatim: FedManagementClient.verbatimReplyOperations.contains(method)),
                    !(hint is NSNull))
        }
    }

    /// Follows the Fonso of `skill-changes.json` through its pages and hints in the recorded order, with one page left
    /// open all the time. The total of the reads shows that each change was read once and `changed: null` not at all.
    @Test func eachHintIsReadOnceAndNoChangeIsNotRead() async throws {
        let file = "skill-changes.json"
        let expected = try #require(Self.pages[file])
        let cases = try Self.cases(file)
        let host = Host()
        await host.serveConfigurationEnvelope(try Self.reply(file, try #require(cases.first)))
        let model = ConfigurationModelTestsHelpers.makeModel(host)
        model.start()
        defer { model.stop() }
        try #require(await WatchTestSupport.eventually { await host.hasConfigurationWatch })
        var reads = 1
        var changes = 0, silent = 0
        for (index, name) in cases.enumerated() {
            switch try Self.request(file, name).operation {
            case .agentConfiguration:
                await host.serveConfigurationEnvelope(try Self.reply(file, name))
                await model.refresh()
                reads += 1
                #expect(Self.rows(model.skillInventory) == expected[name], "\(name)")
            case .agentConfigurationWatch:
                let hints = try Self.hints(file, name)
                let next = cases.indices.contains(index + 1) ? cases[index + 1] : ""
                // The page recorded right after a change is the one the hint makes the app read.
                let shows = hints.contains(where: \.isChange) ? expected[next] : nil
                if shows != nil { await host.serveConfigurationEnvelope(try Self.reply(file, next)) }
                for hint in hints {
                    await host.sendConfigurationNotice(hint.notice)
                    if hint.isChange {
                        reads += 1
                        changes += 1
                        let total = reads
                        try #require(await WatchTestSupport.eventually { await host.configurationReads == total }, "\(name)")
                    } else {
                        silent += 1
                        await WatchTestSupport.settle()
                    }
                }
                if let shows {
                    #expect(await WatchTestSupport.eventually { Self.rows(model.skillInventory) == shows }, "\(name)")
                }
                #expect(await host.configurationReads == reads, "\(name)")
            default: break
            }
        }
        await WatchTestSupport.settle()
        #expect(await host.configurationReads == reads)
        #expect(changes == 6 && silent == 1)
        #expect(await host.writes.isEmpty)
    }

    /// The first hint of a new watch asks for a read as well, because something may have changed before it opened.
    @Test func theHintsAfterASaveAndAPluginChangeAreRead() async throws {
        let file = "skill-saves.json"
        let host = Host()
        await host.serveConfigurationEnvelope(try Self.reply(file, "inventory_before_saves"))
        let model = ConfigurationModelTestsHelpers.makeModel(host)
        model.start()
        defer { model.stop() }
        try #require(await WatchTestSupport.eventually { await host.hasConfigurationWatch })
        await host.serveConfigurationEnvelope(try Self.reply(file, "inventory_partial"))
        var reads = 1
        for name in try Self.cases(file) {
            guard try Self.request(file, name).operation == .agentConfigurationWatch else { continue }
            for hint in try Self.hints(file, name) {
                #expect(hint.isChange, "\(name)")
                await host.sendConfigurationNotice(hint.notice)
                reads += 1
            }
        }
        #expect(reads == 4)
        let total = reads
        try #require(await WatchTestSupport.eventually { await host.configurationReads == total })
        #expect(await WatchTestSupport.eventually { Self.rows(model.skillInventory) == Self.pages[file]?["inventory_partial"] })
        await WatchTestSupport.settle()
        #expect(await host.configurationReads == total)
    }
}
