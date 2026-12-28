import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct FlowVersionPageTests {
    private static let now = Date(timeIntervalSince1970: 26)
    private let approval = "Version 4 is waiting for approval."
    private let vault = "Version 5 needs a key from the vault."
    private let filingFailure = "Version 5 couldn’t request approval."

    @Test(arguments: FlowKeyWaitSamples.Event.allCases)
    func projectedCardsSpeakTheStateButCannotOpenDetails(_ event: FlowKeyWaitSamples.Event) async throws {
        let client = try MadeOfComputer(overview: FlowKeyWaitSamples.served(event.firstFile))
        let flow = try FlowKeyWaitSamples.overviewRow(event.firstFile)
        let computer = FlowsModel.Computer(id: "studio", name: "Studio", client: client)
        let model = FlowsModel(computers: [computer])
        await model.refresh()
        let catalog = FlowCatalog()
        let page = FlowsPage(model: model, sceneState: .foregroundInactive, catalog: catalog)
        let host = try Window()
        defer { host.close() }
        try await host.mount(page)
        let card = try #require(WindowAccessibilityTree.elements(in: host.window).compactMap { $0 as? UIView }
            .first { $0.accessibilityLabel?.contains(event.firstLine) == true })
        let purpose = try #require(flow.purpose)
        let spoken = try #require(card.accessibilityLabel)
        #expect(flow.title == flow.flowId)
        #expect(spoken.hasPrefix(purpose + ", ") && !spoken.contains(flow.flowId))
        #expect(spoken.components(separatedBy: purpose).count == 2)
        #expect(AgentDetailsTestPage.labels(in: card).filter { $0.text == purpose }.count == 1)
        #expect(!card.accessibilityTraits.contains(.button))
        #expect(!card.accessibilityActivate())
        #expect(!model.offersUninstall(flow, computerID: computer.id))

        let browser = FlowBrowserData(model: model, catalog: catalog, zoneID: { nil }, agentName: { _ in nil },
                                      personaName: { $0 }, avatar: { _ in nil })
        browser.open(LocatedFlow(flow: flow, computerID: computer.id, computerName: computer.name), from: page)
        #expect(page.presentedViewController == nil)
        let version = try #require(flow.version)
        let installed = try await model.installedFlow(flowID: flow.flowId, version: Int64(version), computerID: computer.id)
        #expect(installed == nil)
        #expect(await client.count(.flowDetails) == 0)
    }

    @Test func onlyUntitledProjectedPendingCopiesUsePurposeAsTheHeading() throws {
        let pending = FlowState.pendingApproval
        let purpose = "Summarize new reports"
        let missingTitle = try JSONDecoder().decode(FlowSummary.self, from: Data(#"""
            {"flow_id":"reports","state":"pending_approval","projected":true,"purpose":"  Summarize new reports  "}
            """#.utf8))
        let cases: [(flow: FlowSummary, heading: String, body: String?)] = [
            (missingTitle, purpose, nil),
            (.init(flowId: "blank", title: " \n ", purpose: purpose, state: pending, projected: true), purpose, nil),
            (.init(flowId: "titled", title: "Daily reports", purpose: purpose, state: pending, projected: true), "Daily reports", purpose),
            (.init(flowId: "no-purpose", state: pending, projected: true), "no-purpose", nil),
            (.init(flowId: "blank-purpose", purpose: "  ", state: pending, projected: true), "blank-purpose", nil),
            (.init(flowId: "stored", purpose: purpose, state: pending, projected: false), "stored", purpose),
            (.init(flowId: "running", purpose: purpose), "running", purpose),
            (.init(flowId: "not-pending", purpose: purpose, projected: true), "not-pending", purpose),
        ]
        let lookup = FlowLookup(catalog: FlowCatalogIndex(), dates: FlowDateText(now: Self.now, zoneID: "UTC"), agentName: { _ in nil })
        let layout = FlowBrowserLayout(width: 350, category: .large)
        for (flow, heading, body) in cases {
            let row = LocatedFlow(flow: flow, computerID: "studio", computerName: "Studio")
            let card = layout.copy(row, lookup: lookup, personaName: { $0 }, style: .standalone, now: Self.now,
                                   showComputer: false, avatar: { _ in nil }, open: {}).make()
            let spoken = try #require(card.accessibilityLabel)
            let prefix = [heading, body].compactMap { $0 }.joined(separator: ", ") + ", "
            #expect(spoken.hasPrefix(prefix), "\(flow.flowId): \(spoken)")
            #expect(spoken.components(separatedBy: purpose).count == (heading == purpose || body == purpose ? 2 : 1))

            let facts = ConfigurationFlowsTestsHelpers.facts([flow])
            let copy = try #require((facts.active + facts.notActive).first)
            #expect(copy.name == heading && copy.purpose == body, "\(flow.flowId)")
        }
    }

    @Test func aManagedPendingCardWithoutTheProjectionMarkerStillOpensDetails() async throws {
        let filename = "overview-revoked-legacy-module.json"
        let client = try MadeOfComputer(overview: FlowKeyWaitSamples.served(filename))
        let flow = try FlowKeyWaitSamples.overviewRow(filename)
        let computer = FlowsModel.Computer(id: "studio", name: "Studio", client: client)
        let model = FlowsModel(computers: [computer])
        await model.refresh()
        let page = FlowsPage(model: model, sceneState: .foregroundInactive)
        let host = try Window()
        defer { host.close() }
        try await host.mount(page)
        let card = try host.action(flow.title + ",", in: page.view)
        #expect(card.accessibilityLabel?.contains("Waiting for approval") == true)
        #expect(!model.offersUninstall(flow, computerID: computer.id))
        card.sendActions(for: .touchUpInside)
        try await host.wait { host.hasAppeared(page.presentedViewController as? FlowSheet) }
        try await ConfigurationFlowsTestsHelpers.until { await client.count(.flowDetails) == 1 }
        await host.dismiss(try #require(page.presentedViewController))
    }

    @Test func aWrappedDeclineAddsHeightBeforeTheCardIsMade() throws {
        let layout = FlowBrowserLayout(width: 230, category: .accessibilityExtraLarge)
        let lookup = FlowLookup(catalog: FlowCatalogIndex(), dates: FlowDateText(now: Self.now, zoneID: "UTC"), agentName: { _ in nil })
        func height(_ event: FlowKeyWaitSamples.Event) throws -> CGFloat {
            let flow = try FlowKeyWaitSamples.overviewRow(event.firstFile)
            let copy = LocatedFlow(flow: flow, computerID: "studio", computerName: "Studio")
            return layout.copy(copy, lookup: lookup, personaName: { $0 }, style: .standalone, now: Self.now,
                               showComputer: false, avatar: { _ in nil }, open: {}).size.height
        }
        #expect(try height(.deadline) > height(.waiting))
    }

    @Test func theFlowSheetDoesNotReadAKeyTimeoutAsDeclined() async throws {
        let event = FlowKeyWaitSamples.Event.deadline
        let flow = try FlowKeyWaitSamples.overviewRow("overview-update-deadline.json")
        let details = try FlowDetails(reply: FlowKeyWaitSamples.served("details-update-deadline.json", method: .flowDetails))
        let sheet = FlowSheet(flow: flow, audience: "Cedar", loadDetails: { details }, uninstall: nil)
        let host = try Window()
        defer { host.close() }
        try await host.mount(sheet)
        #expect(host.labels.contains("Current version, 1, \(event.updateLine)"))
        try await host.wait {
            let scroll = sheet.scroll
            scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height)), animated: false)
            return host.labels.contains { $0.hasPrefix("Version 2, ·, Not installed") }
        }
        #expect(host.labels.contains { $0.hasPrefix("Version 1, ·, Approved") })
        #expect(!host.labels.contains { $0.contains("Declined") })
    }

    @Test func browserAndDetailExposeTheServingVersionAndTheSeparateUpdate() async throws {
        let client = try FlowVersionClient()
        for (name, style, category) in [
            ("light", UIUserInterfaceStyle.light, UIContentSizeCategory.large),
            ("dark", .dark, .large),
            ("large-text", .light, .accessibilityExtraLarge),
        ] {
            let browser = try await browser(client: client)
            let host = try Window()
            defer { host.close() }
            try await host.mount(browser, style: style, category: category)
            let page = try #require(browser.topViewController as? FlowsPage)
            if category.isAccessibilityCategory {
                try host.reveal(approval, on: page)
            } else {
                let unchanged = try host.action("Check the weekly report,", in: page.view)
                #expect(unchanged.accessibilityLabel?.hasSuffix("Running · Version 3 · Reaches Cedar") == true)
            }
            let row = try host.action("Review new issues,", in: page.view)
            #expect(row.accessibilityLabel?.hasSuffix("Running · Version 3 · Reaches Cedar, \(approval)") == true)
            try host.checkText(approval, in: row, color: PaperPalette.warning, large: category.isAccessibilityCategory)
            try host.capture("browser-\(name)")
            row.sendActions(for: .touchUpInside)
            try await host.wait { host.hasAppeared(page.presentedViewController as? FlowSheet) }
            let detail = try #require(page.presentedViewController as? FlowSheet)
            try await host.waitForDetails(detail)
            if category.isAccessibilityCategory { try host.reveal(approval, on: detail) }
            try await host.wait { host.labels.contains("Current version, 3, \(approval)") }
            try host.checkText(approval, in: detail.view, color: PaperPalette.warning, large: category.isAccessibilityCategory)
            #expect(host.labels.contains("Current version, 3, \(approval)"))
            #expect(!host.labels.contains(where: { $0.contains("card:example") || $0 == approval }))
            try host.capture("approval-detail-\(name)")
            await host.dismiss(detail)

            if category.isAccessibilityCategory {
                try host.reveal(vault, on: page)
                try host.capture("browser-large-text-vault")
            }
            let vaultRow = try host.action("Summarize support requests,", in: page.view)
            #expect(vaultRow.accessibilityLabel?.hasSuffix("Running · Version 3 · Reaches Cedar, \(vault)") == true)
            try host.checkText(vault, in: vaultRow, color: PaperPalette.brick, large: category.isAccessibilityCategory)
            if category != .large { continue }
            vaultRow.sendActions(for: .touchUpInside)
            try await host.wait { host.hasAppeared(page.presentedViewController) && host.labels.contains("Current version, 3, \(vault)") }
            try await host.waitForDetails(try #require(page.presentedViewController))
            try host.capture("vault-detail-\(name)")
            await host.dismiss(try #require(page.presentedViewController))

            if style == .light {
                try host.action("Check the weekly report,", in: page.view).sendActions(for: .touchUpInside)
                try await host.wait { host.hasAppeared(page.presentedViewController) && host.labels.contains("Current version, 3") }
                try await host.waitForDetails(try #require(page.presentedViewController))
                #expect(!host.labels.contains { $0.contains(approval) || $0.contains(vault) })
                try host.capture("no-update-detail-light")
                await host.dismiss(try #require(page.presentedViewController))
            }
        }
    }

    @Test func groupsSearchAndTemplatePreviewsKeepTheirOwnLabels() async throws {
        let browser = try await browser(client: FlowVersionClient(grouped: true))
        let host = try Window()
        defer { host.close() }
        try await host.mount(browser)
        let page = try #require(browser.topViewController as? FlowsPage)
        try host.action("Release reports,", in: page.view).sendActions(for: .touchUpInside)
        try await host.wait {
            browser.topViewController is FlowGroupPage && host.hasAppeared(browser.topViewController)
                && host.labels.contains(where: { $0.contains(filingFailure) })
        }
        #expect(host.labels.contains { $0.contains("Paused · Version 3 · Reaches Cedar, \(filingFailure), last run succeeded just now, Waiting for Studio") })
        try host.capture("group-filing-failure-light")
        browser.popViewController(animated: false)
        try await host.wait { browser.topViewController === page && host.hasAppeared(page) }
        let search = try #require(AgentDetailsTestPage.first(UITextField.self, in: page.view))
        search.text = "release"
        search.sendActions(for: .editingChanged)
        try await host.wait { host.labels.contains(where: { $0.contains(filingFailure) }) }
        #expect(host.labels.contains { $0.contains("Paused · Version 3 · Reaches Cedar, \(filingFailure)") })

        try host.action("Templates", in: page.view).sendActions(for: .touchUpInside)
        try host.action("Release reports,", in: page.view).sendActions(for: .touchUpInside)
        try await host.wait {
            browser.topViewController is FlowTemplatePage && host.hasAppeared(browser.topViewController)
                && host.labels.contains(where: { $0.contains(filingFailure) })
        }
        #expect(host.labels.contains("Version, 9"))
        #expect(host.labels.contains { $0.contains("Paused · Version 3, \(filingFailure)") })
        #expect(!host.labels.contains { $0.contains("private_filing_code") || $0.contains("Internal details") })
    }

    @Test func anUninstalledCopyLosesItsPendingNoticeWithoutClosingTheDetail() async throws {
        let host = try Window()
        defer { host.close() }
        let details = try FlowDetails(reply: FlowSamples.served("details-catalog-update-open.json", method: .flowDetails))
        let sheet = FlowSheet(flow: details.flow, audience: "Cedar", loadDetails: { details }, uninstall: { .uninstalled })
        try await host.mount(sheet)
        try await host.waitForDetails(sheet)
        #expect(host.labels.contains("Current version, 3, \(approval)"))
        sheet.scroll.setContentOffset(CGPoint(x: 0, y: max(0, sheet.scroll.contentSize.height - sheet.scroll.bounds.height)), animated: false)
        try host.action("Uninstall", in: sheet.view).sendActions(for: .touchUpInside)
        try await host.wait { host.hasAppeared(sheet.presentedViewController as? PaperConfirmationController) }
        let confirmation = try #require(sheet.presentedViewController)
        let confirm = try #require(WindowAccessibilityTree.elements(in: host.window).compactMap { $0 as? PaperButton }
            .first { $0.accessibilityLabel == "Uninstall" })
        try #require(confirm.accessibilityActivate())
        try await host.wait {
            confirmation.presentingViewController == nil && confirmation.transitionCoordinator == nil
                && sheet.presentedViewController == nil && host.labels.contains { $0.hasPrefix("Uninstalled.") }
        }
        sheet.scroll.setContentOffset(.zero, animated: false)
        try await host.wait { host.labels.contains("Version, 3") }
        #expect(!host.labels.contains { $0.contains(approval) || $0.hasPrefix("Current version") })
    }

    /// The Flows tab of an Alfonso's "made of" page keeps a copy with a pending update under Active, and an
    /// opened copy reads the update right under the version that serves now, before its last run.
    @Test func madeOfFlowsSpeaksTheUpdateUnderTheServingVersionBeforeTheRunAndScalesIt() async throws {
        let client = try FlowVersionClient()
        let model = ConfigurationModel(client: .init(management: client),
                                       agent: .init(id: client.cedarID, name: "Cedar", persona: nil, computer: "Studio", elsewhere: false))
        let flows = AgentFlowsModel(agentID: client.cedarID, client: client)
        await flows.refresh()
        for (name, category) in [("dark", UIContentSizeCategory.large), ("large-text", .accessibilityExtraLarge)] {
            let page = ConfigurationPage(model: model, startRead: false, initialTab: .flows, flows: flows)
            let navigation = UINavigationController(rootViewController: page)
            navigation.setNavigationBarHidden(true, animated: false)
            let host = try Window()
            defer { host.close() }
            try await host.mount(navigation, style: .dark, category: category)
            try await host.wait { host.labels.contains { $0.hasPrefix("Active for Cedar, 3") } }
            try host.control("Review new issues", in: page.view).sendActions(for: .touchUpInside)
            let version = "Current version, 3, \(approval)"
            try await host.wait { host.labels.contains(version) }
            let fact = try #require(AgentDetailsTestPage.labels(in: page.view).first { $0.text == approval })
            if let scroll = host.scroll("configuration-flows", in: page.view) {
                scroll.scrollRectToVisible(fact.convert(fact.bounds, to: scroll).insetBy(dx: 0, dy: -60), animated: false)
            }
            let labels = host.labels
            let versionIndex = try #require(labels.firstIndex(of: version))
            let runIndex = try #require(labels.firstIndex(of: "Last run, No runs yet"))
            #expect(versionIndex < runIndex, "the update was read after the last run")
            #expect(!labels.contains { $0.hasPrefix("Not active") }, "a pending update moved a serving copy out of Active")
            try host.checkText(approval, in: page.view, color: PaperPalette.warning, large: category.isAccessibilityCategory)
            try host.capture("made-of-flows-\(name)")
        }
    }

    private func browser(client: FlowVersionClient) async throws -> UINavigationController {
        let computer = FlowsModel.Computer(id: "studio", name: "Studio", client: client)
        let model = FlowsModel(computers: [computer])
        let catalog = FlowCatalog()
        await model.refresh()
        await catalog.refresh([computer])
        let page = FlowsPage(model: model, agents: [.init(id: client.cedarID, name: "Cedar", computerID: "studio")],
                             sceneState: .foregroundInactive, catalog: catalog,
                             clock: .init(now: { Self.now }, sleep: { _ in try await Task.sleep(for: .seconds(600)) }))
        page.setBar("Automations")
        let navigation = UINavigationController(rootViewController: page)
        navigation.setNavigationBarHidden(true, animated: false)
        return navigation
    }
}

@MainActor
private final class Window {
    let window: UIWindow
    private weak var previous: UIWindow?

    init() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previous = scene.keyWindow
        window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
    }

    func mount(_ root: UIViewController, style: UIUserInterfaceStyle = .light, category: UIContentSizeCategory = .large) async throws {
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        try await AppearanceProbe().show(root, in: window)
    }

    func close() {
        window.isHidden = true
        previous?.makeKey()
    }

    func hasAppeared(_ controller: UIViewController?) -> Bool {
        guard let controller else { return false }
        return controller.viewIfLoaded?.window === window && !controller.isBeingPresented && controller.transitionCoordinator == nil
    }

    func dismiss(_ sheet: UIViewController) async {
        await withCheckedContinuation { continuation in sheet.dismiss(animated: false) { continuation.resume() } }
    }

    var labels: [String] { UIKitComparison.accessibility(in: window).compactMap(\.label) }

    func wait(_ condition: () -> Bool) async throws {
        try #require(await WatchTestSupport.eventually {
            self.window.layoutIfNeeded()
            return condition()
        }, "Expected a page state; VoiceOver reads: \(labels)")
    }

    func waitForDetails(_ detail: UIViewController) async throws {
        try await wait { AgentDetailsTestPage.labels(in: detail.view).contains { $0.text == "No runs yet." } }
    }

    func action(_ prefix: String, in view: UIView) throws -> UIButton {
        func button(_ view: UIView) -> UIButton? {
            guard !view.isHidden else { return nil }
            if let control = view as? UIButton, control.accessibilityLabel?.hasPrefix(prefix) == true { return control }
            return view.subviews.lazy.compactMap(button).first
        }
        return try #require(button(view), "Missing \(prefix); VoiceOver reads: \(labels)")
    }

    /// A shown control whose spoken label starts with `prefix`, such as a folding row.
    func control(_ prefix: String, in view: UIView) throws -> UIControl {
        func find(_ view: UIView) -> UIControl? {
            guard !view.isHidden else { return nil }
            if let control = view as? UIControl, control.accessibilityLabel?.hasPrefix(prefix) == true { return control }
            return view.subviews.lazy.compactMap(find).first
        }
        return try #require(find(view), "Missing \(prefix); VoiceOver reads: \(labels)")
    }

    func scroll(_ identifier: String, in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.accessibilityIdentifier == identifier, !scroll.isHidden { return scroll }
        return view.subviews.lazy.compactMap { self.scroll(identifier, in: $0) }.first
    }

    func reveal(_ text: String, on page: MenuScrollPage) throws {
        let scroll = page.scroll
        let label = try #require(AgentDetailsTestPage.labels(in: scroll).first { $0.text == text })
        let frame = label.convert(label.bounds, to: scroll)
        let limit = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        if !scroll.bounds.contains(frame) {
            scroll.setContentOffset(CGPoint(x: 0, y: min(limit, max(0, frame.midY - scroll.bounds.height / 2))), animated: false)
            window.layoutIfNeeded()
        }
        try #require(scroll.bounds.contains(frame), "Could not scroll to \(text)")
    }

    func checkText(_ text: String, in view: UIView, color: UIColor, large: Bool) throws {
        let label = try #require(AgentDetailsTestPage.labels(in: view).first { $0.text == text })
        let actual = (label.attributedText?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor) ?? label.textColor
        #expect(actual?.resolvedColor(with: label.traitCollection) == color.resolvedColor(with: label.traitCollection))
        let font = (label.attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont) ?? label.font
        #expect(((font?.pointSize ?? 0) > 18) == large)
        #expect(!UIKitComparison.truncations(in: window).contains { $0.text == text })
        #expect(!labels.contains(text), "VoiceOver should read the update only as part of the row or fact.")
    }

    func capture(_ name: String) throws {
        guard let folder = try TestRenders.folder("phone") else { return }
        let capture = try UIKitComparison.capture(window)
        try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(capture.png, named: name)
        try capture.writeAccessibility(to: folder, named: name)
    }
}

private struct FlowVersionClient: ManagementClient {
    let cedarID: String
    private let overview: Data
    private let details: [String: Data]
    private let templates: Data

    init(grouped: Bool = false) throws {
        let cases = grouped ? [("filing", "Send the release summary", "Share the latest release notes.", "update-vault-failed")]
            : [("steady", "Check the weekly report", "Check last week’s totals.", "no-growth"),
               ("approval", "Review new issues", "Flag new issues.", "update-open"),
               ("vault", "Summarize support requests", "Group by topic.", "update-vault-failed")]
        var rows: [[String: Any]] = []
        var detailByID: [String: Data] = [:]
        for (id, title, purpose, sample) in cases {
            let data = try FlowSamples.served("details-catalog-\(sample).json", method: .flowDetails)
            var detail = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            detail["flow_id"] = id
            detail["title"] = title
            detail["purpose"] = purpose
            detail["icon"] = ["steady": "chart-column", "approval": "clipboard-list", "vault": "message-square-text",
                              "filing": "file-text"][id]
            if grouped {
                detail["template"] = "release"
                detail["name"] = ["text": title]
                detail["state"] = "disabled"
                detail["last_run"] = ["at_ms": 25_000, "outcome": "succeeded"]
                detail["install_hold"] = ["reason": "catalog_status_stale"]
                detail["update_pending"] = ["version": 5, "code": "private_filing_code", "message": "Internal details"]
            }
            detailByID[id] = try JSONSerialization.data(withJSONObject: detail)
            for key in ["approval", "manifest", "installs", "runs"] { detail.removeValue(forKey: key) }
            rows.append(detail)
        }
        // Name the recorded Fonso in the directory rather than changing just
        // the owner and leaving the audience pointing at a different Fonso.
        let owner = try #require(rows.first?["owner"] as? String)
        for row in rows {
            let audience = try #require(row["audience"] as? [String: String])
            try #require(row["owner"] as? String == owner && audience == ["kind": "agent", "id": owner])
        }
        cedarID = owner
        overview = try JSONSerialization.data(withJSONObject: ["as_of_ms": 26_000, "flows": rows])
        details = detailByID
        templates = grouped ? Data(#"{"templates":[{"name":"release","title":"Release reports","version":9,"copies":1,"params":[],"made_by":{"agents":true}}]}"#.utf8)
            : Data(#"{"templates":[]}"#.utf8)
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        [FedOperation.flowOverview, .flowDetails, .flowTemplates, .agentDetails].contains { $0.rawValue == method }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.flowOverview.rawValue: return overview
        case FedOperation.flowTemplates.rawValue: return templates
        case FedOperation.flowDetails.rawValue:
            if let id = params["flow_id"] as? String, let data = details[id] { return data }
        case FedOperation.agentDetails.rawValue: return Data(#"{"work":[],"timeline":{"events":[]}}"#.utf8)
        default: break
        }
        throw ManagementCallError(message: "Unexpected flow version test read: \(method)")
    }
}
