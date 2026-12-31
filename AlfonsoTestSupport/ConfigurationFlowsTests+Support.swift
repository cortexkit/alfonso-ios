import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// One computer serving an Alfonso's settings, its flows and the flow templates, recording every call.
actor MadeOfComputer: ManagementClient {
    static let templates = Data(#"{"templates":[{"name":"phone-template","title":"Fixture template","purpose":"A test flow.","version":2,"copies":1,"params":[],"made_by":{"agents":true}}]}"#.utf8)
    static let changes = Set(FedOperation.allCases.filter(\.isMutation).map(\.rawValue))
    private(set) var methods: [String] = []
    private(set) var overviewAgents: [String] = []
    private(set) var configurationAgents: [String] = []
    private let configuration: Data
    private var overview: Data
    private var overviewFails = false
    private var offersOverview = true

    init(configuration: Data? = nil, overview: Data) throws {
        self.configuration = try configuration ?? ConfigurationSamples.configurationBody("fresh")
        self.overview = overview
    }

    func count(_ operation: FedOperation) -> Int { methods.filter { $0 == operation.rawValue }.count }
    var writes: [String] { methods.filter(Self.changes.contains) }
    func serveOverview(_ data: Data) { overview = data; overviewFails = false }
    func failOverview() { overviewFails = true }
    func stopOffering() { offersOverview = false }

    func isOperationAvailable(_ method: String) async -> Bool {
        method == FedOperation.flowOverview.rawValue ? offersOverview : true
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        methods.append(method)
        switch FedOperation(rawValue: method) {
        case .agentConfiguration?:
            configurationAgents.append(params["agentId"] as? String ?? "")
            return configuration
        case .flowOverview?:
            overviewAgents.append(params["agent_id"] as? String ?? "")
            if overviewFails { throw ManagementCallError(message: "busy") }
            return overview
        case .flowTemplates?: return Self.templates
        case .flowDetails?: return try FlowSamples.data("details.json")
        default: throw ManagementCallError(message: "not served: \(method)")
        }
    }
}

@MainActor
extension Hosted {
    private func controls(_ identifier: String) -> [UIControl] {
        visible.compactMap { $0 as? UIControl }.filter { $0.accessibilityIdentifier == identifier && inTabScroll($0) }
    }

    /// The Flows tab's headings, as VoiceOver reads them.
    var flowSections: [String] { controls("flow-section").compactMap(\.accessibilityLabel) }
    /// The kinds of flow setting under Available.
    var flowGroups: [String] { controls("flow-group").compactMap(\.accessibilityLabel) }
    /// The automation copies shown.
    var flowCopies: [String] { controls("flow-copy").compactMap(\.accessibilityLabel) }

    /// A shown folding control whose spoken label starts with `prefix`.
    func foldControl(_ prefix: String) -> UIControl? {
        visible.compactMap { $0 as? UIControl }.first {
            ["Expanded", "Collapsed"].contains($0.accessibilityValue ?? "") && $0.accessibilityLabel?.hasPrefix(prefix) == true
        }
    }

    func openFlowGroup(_ title: String) throws {
        let group = try #require(controls("flow-group").first { $0.accessibilityLabel?.hasPrefix(title + ",") == true }, "No \(title)")
        if group.accessibilityValue == "Collapsed" { group.sendActions(for: .touchUpInside) }
        window.layoutIfNeeded()
    }

    func button(_ title: String) -> UIButton? {
        visible.compactMap { $0 as? UIButton }.first { $0.configuration?.title == title || $0.accessibilityLabel == title }
    }

    /// Opens the shown copy's flow sheet from its link and says whether the sheet offers Uninstall.
    func sheetOffersUninstall(_ page: ConfigurationPage, from link: String) async throws -> Bool {
        try #require(button(link), "No \(link)").sendActions(for: .primaryActionTriggered)
        try await ConfigurationFlowsTestsHelpers.until {
            guard let sheet = page.presentedViewController as? FlowSheet else { return false }
            return sheet.viewIfLoaded?.window === window && !sheet.isBeingPresented && sheet.transitionCoordinator == nil
        }
        let sheet = try #require(page.presentedViewController as? FlowSheet)
        try await ConfigurationFlowsTestsHelpers.until {
            sheet.view.layoutIfNeeded()
            return ConfigurationModelTestsHelpers.descendants(sheet.view).contains { ["All runs", "It hasn't run yet."].contains($0.accessibilityLabel ?? "") }
        }
        sheet.view.layoutIfNeeded()
        sheet.scroll.setContentOffset(CGPoint(x: 0, y: max(0, sheet.scroll.contentSize.height - sheet.scroll.bounds.height)), animated: false)
        sheet.view.layoutIfNeeded()
        let views = ConfigurationModelTestsHelpers.descendants(sheet.view)
        let offers = views.contains { $0.accessibilityLabel == "Remove…" && !$0.isHidden }
        #expect(!views.contains { $0.accessibilityLabel?.contains("flow settings") == true }, "the sheet linked back to the settings")
        await withCheckedContinuation { continuation in sheet.dismiss(animated: false) { continuation.resume() } }
        return offers
    }
}
