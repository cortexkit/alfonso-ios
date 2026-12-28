import Testing
import UIKit
import SubcFed
@testable import Alfonso

@MainActor final class Host {
    let client: HarnessMoveScreenComputer
    let source: AgentPageSource
    let page: DetailsScreen
    let window: UIWindow
    private let previous: UIWindow?
    private let appearance: String
    private let restoreAnimations: Bool

    init(appearance: String = "light", client: HarnessMoveScreenComputer = HarnessMoveScreenComputer()) async throws {
        self.client = client
        self.appearance = appearance
        source = try Self.source(client: client)
        let route = DetailsRoute(computerKey: client.computerID, harness: HarnessMoveWords.Harness.openCode.rawValue, session: "sample",
                                 agentName: "Lark", tint: source.tint, agentID: source.agentID, requestedTab: .setup)
        page = DetailsScreen(route: route, steps: nil, context: nil, sceneState: .foregroundActive,
                             now: { Date(timeIntervalSince1970: 1_700_000_000) },
                             agents: DetailsAgents(source: source, fleet: [source.row], face: { _ in nil },
                                                  read: { try await client.agentDetails(agentId: $0, limit: 1) }))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previous = scene.keyWindow
        window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = appearance == "dark" ? .dark : .light
        window.traitOverrides.preferredContentSizeCategory = appearance == "largest" ? .accessibilityExtraExtraExtraLarge : .large
        restoreAnimations = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        let navigation = RootNavigationController(rootViewController: page)
        navigation.setNavigationBarHidden(true, animated: false)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        do {
            try #require(await WatchTestSupport.eventually {
                let ready = await client.watchOpens > 0 && client.granted == self.source.harnessMove.startOffered
                self.window.layoutIfNeeded()
                return ready && (client.granted ? self.control(label: HarnessMoveWords.open) != nil : self.words.contains("Model"))
            })
        } catch {
            close()
            throw error
        }
    }

    static func source(client: HarnessMoveScreenComputer) throws -> AgentPageSource {
        let fleet = try HarnessMoveSamples.sample("fleet-status")
        let body = try #require(JSONSerialization.jsonObject(with: fleet.replies[0]) as? [String: Any])
        let agents = try #require(body["agents"] as? [[String: Any]])
        var row = try #require(agents.first)
        row.removeValue(forKey: "switch")
        row["displayName"] = "Lark"
        row["activity"] = "idle"
        let record = try JSONDecoder().decode(AgentFleetRow.self, from: HarnessMoveSamples.data(row))
        let source = AgentPageSource(row: record, client: client)
        source.setHolderName("Studio")
        let tintSample = UIGraphicsImageRenderer(size: CGSize(width: 72, height: 72)).image { painter in
            UIColor.systemPink.setFill()
            painter.fill(CGRect(x: 0, y: 0, width: 72, height: 72))
            let image = UIImage(systemName: "hare.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 44))?
                .withTintColor(.white, renderingMode: .alwaysOriginal)
            image?.draw(in: CGRect(x: 12, y: 14, width: 48, height: 44))
        }
        source.update(row: record, needsYou: [], creature: tintSample)
        return source
    }

    private var sheet: UIView? { page.presentedViewController?.viewIfLoaded }
    var modelPicker: HeadModelPickerView? { sheet.flatMap { AgentDetailsTestPage.first(HeadModelPickerView.self, in: $0) } }
    var words: [String] { descendants(of: sheet ?? page.view).compactMap { ($0 as? UILabel)?.text } }
    var refusal: UILabel? { sheet.flatMap { root in descendants(of: root).first { $0.accessibilityIdentifier == "harness-move-refusal" } as? UILabel } }
    /// The move sheet's harness rows, top to bottom.
    var targetIDs: [String] {
        window.layoutIfNeeded()
        guard let sheet else { return [] }
        return descendants(of: sheet).compactMap(\.accessibilityIdentifier).filter { $0.hasPrefix("harness-move-target-") }
    }

    func close() {
        page.setSceneState(.background)
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
        UIView.setAnimationsEnabled(restoreAnimations)
    }

    func open() async throws {
        page.list.setContentOffset(CGPoint(x: 0, y: -page.list.adjustedContentInset.top), animated: false)
        try await tap(label: "Move to another harness…")
        try #require(await WatchTestSupport.eventually { self.sheet?.window === self.window })
    }

    func openConfirm(harness: String = "claude-code") async throws {
        try await open()
        try capture("harnesses")
        try await tap(id: "harness-move-target-\(harness)")
        let modelControl = await availableControl(id: "head-model-row-anthropic/claude-opus-5-5", label: nil)
        let picker = sheet.flatMap { AgentDetailsTestPage.first(HeadModelPickerView.self, in: $0) }
        try #require(modelControl != nil, "Picker \(String(describing: picker?.bounds)), list \(String(describing: picker?.scrollView.frame)), choices \(picker?.shownChoices.map(\.modelID) ?? [])")
        let close = try #require(control(id: "harness-move-models-close"))
        let back = try #require(picker?.backButton)
        #expect(back.frame.maxX < close.frame.minX)
        #expect(close.bounds.width == 44 && close.accessibilityLabel == "Close")
        try capture("models-\(harness)")
        try await tap(id: "head-model-row-anthropic/claude-opus-5-5")
        try #require(await WatchTestSupport.eventually { self.control(id: "harness-move-confirm-move") != nil })
        scrollSheetToTop()
    }

    func waitUntilClosed() async throws {
        try #require(await WatchTestSupport.eventually { self.page.presentedViewController == nil })
        #expect(page.view.window === window)
    }

    func updateMove(_ data: Data, expected: HarnessMoveRecord) async throws {
        var raw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(source.row)) as? [String: Any])
        raw["switch"] = expected.isOpen ? ["switchId": expected.switchId, "state": expected.state,
                                          "to": ["harness": expected.to.harness]] : nil
        let row = try JSONDecoder().decode(AgentFleetRow.self, from: HarnessMoveSamples.data(raw))
        source.update(row: row, needsYou: [], creature: nil)
        await client.update(data)
        try #require(await WatchTestSupport.eventually {
            self.window.layoutIfNeeded()
            return self.source.harnessMove.detailsMove == expected && self.page.preparedHarnessMove == expected
        })
        await WatchTestSupport.settle()
        page.list.setContentOffset(CGPoint(x: 0, y: -page.list.adjustedContentInset.top), animated: false)
        window.layoutIfNeeded()
        page.list.layoutIfNeeded()
    }

    func scrollSheetToTop() {
        if let sheet, let scroller = descendants(of: sheet).compactMap({ $0 as? UIScrollView }).first {
            scroller.setContentOffset(.zero, animated: false)
        }
        window.layoutIfNeeded()
    }

    func capture(_ state: String) throws {
        guard let folder = try TestRenders.folder("harness-move/\(appearance)") else { return }
        func write(_ name: String) throws {
            window.layoutIfNeeded()
            let image = try UIKitComparison.capture(window)
            try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(image.png, named: name)
            try image.writeAccessibility(to: folder, named: name)
        }
        try write(state)
        // At the largest size later steps, refusals, and actions can be below the first viewport.
        guard appearance == "largest" else { return }
        let scroller: UIScrollView?
        if let sheet { scroller = descendants(of: sheet).compactMap { $0 as? UIScrollView }.first }
        else { scroller = state.hasPrefix("status-") ? page.list : nil }
        guard let scroller else { return }
        let end = scroller.contentSize.height + scroller.adjustedContentInset.bottom - scroller.bounds.height
        guard end > 0 else { return }
        let start = scroller.contentOffset
        defer { scroller.setContentOffset(start, animated: false) }
        scroller.setContentOffset(CGPoint(x: start.x, y: end), animated: false)
        try write("\(state)-scrolled")
    }

    func control(id: String? = nil, label: String? = nil) -> UIControl? {
        descendants(of: sheet ?? page.view).compactMap { $0 as? UIControl }.first {
            (id != nil && $0.accessibilityIdentifier == id) || (label != nil && $0.accessibilityLabel == label)
        }
    }

    func tap(id: String? = nil, label: String? = nil, progress: Bool = false) async throws {
        if progress { _ = page.list.center("harnessMove") }
        let control = try #require(await availableControl(id: id, label: label), "Missing \(id ?? label ?? "control")")
        var ancestor = control.superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView {
                scroll.scrollRectToVisible(control.convert(control.bounds.insetBy(dx: 0, dy: -6), to: scroll), animated: false)
            }
            ancestor = view.superview
        }
        window.layoutIfNeeded()
        let center = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
        let hit = window.hitTest(center, with: nil)
        try #require(hit === control || hit?.isDescendant(of: control) == true,
                     "\(id ?? label ?? "Control") at \(center) is covered by \(String(describing: hit))")
        control.sendActions(for: .touchUpInside)
    }

    private func availableControl(id: String?, label: String?) async -> UIControl? {
        _ = await WatchTestSupport.eventually(seconds: 5) {
            self.window.layoutIfNeeded()
            self.sheet?.layoutIfNeeded()
            if let sheet = self.sheet, let picker = AgentDetailsTestPage.first(HeadModelPickerView.self, in: sheet) {
                picker.scrollView.layoutIfNeeded()
            }
            return self.control(id: id, label: label)?.isEnabled == true
        }
        return control(id: id, label: label)
    }

private func descendants(of view: UIView) -> [UIView] {
        guard !view.isHidden else { return [] }
        return [view] + view.subviews.flatMap { descendants(of: $0) }
    }
}

extension HarnessMoveSamples {
    /// A page source for the Alfonso in the recorded fleet sample, reading
    /// its move through `client`.
    @MainActor static func pageSource(client: HarnessMoveScreenComputer) throws -> AgentPageSource {
        try Host.source(client: client)
    }
}

actor HarnessMoveScreenComputer: ManagementClient {
    /// How the computer answers `agent.switch_targets`.
    enum TargetsRead: Sendable {
        /// The computer doesn't offer the read.
        case missing
        /// It offers the read, and the read fails.
        case fails
        /// It answers with this recorded reply.
        case reply(Data)

        var served: Bool {
            if case .missing = self { return false }
            return true
        }
    }

    nonisolated let granted: Bool
    nonisolated let targets: TargetsRead
    nonisolated let updates = ScriptedWatch()
    private(set) var watchOpens = 0
    private(set) var statusReads = 0
    private(set) var targetReads = 0
    private(set) var starts: [Data] = []
    private(set) var cancelled: [String] = []
    private(set) var choiceRequests: [String] = []
    private let modelCatalog: (choices: Data, names: Data)?
    private var startReply: Data?
    private var startFailure: (any Error)?
    private var cancelReply: Data?
    private var readReply = Data(#"{"switch":null}"#.utf8)
    private var holdStatusRead = false
    private var failStatusRead = false

    init(granted: Bool = true, modelCatalog: (choices: Data, names: Data)? = nil, targets: TargetsRead = .missing) {
        self.granted = granted
        self.modelCatalog = modelCatalog
        self.targets = targets
    }

    func setStartReply(_ data: Data) { startReply = data }
    func setCancelReply(_ data: Data) { cancelReply = data }
    func setReadReply(_ data: Data) { readReply = data }

    func loseStartReply(_ error: any Error, status: Data?, failRead: Bool) {
        startFailure = error
        if let status { readReply = status }
        failStatusRead = failRead
        holdStatusRead = true
    }

    func releaseStatusRead() { holdStatusRead = false }

    func update(_ data: Data) {
        readReply = data
        updates.send(.notice(data))
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        switch method {
        case FedOperation.agentSwitchHarness.rawValue, FedOperation.agentSwitchHarnessCancel.rawValue: granted
        case FedOperation.agentSwitchStatus.rawValue, FedOperation.agentDetails.rawValue, FedOperation.displayModelNames.rawValue: true
        case FedOperation.agentSwitchTargets.rawValue: targets.served
        default: false
        }
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard method == FedOperation.agentSwitchStatusWatch.rawValue else { throw URLError(.unsupportedURL) }
        #expect(params["agentId"] as? String == HarnessMoveSamples.agentID)
        watchOpens += 1
        updates.send(.notice(readReply))
        return updates
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.agentSwitchHarness.rawValue:
            starts.append(try HarnessMoveSamples.data(params))
            if let startFailure { throw startFailure }
            return try HarnessMoveSamples.reply(try #require(startReply), method: method)
        case FedOperation.agentSwitchHarnessCancel.rawValue:
            cancelled.append(try #require(params["switchId"] as? String))
            return try HarnessMoveSamples.reply(try #require(cancelReply), method: method)
        case FedOperation.agentSwitchStatus.rawValue:
            statusReads += 1
            while holdStatusRead { try await Task.sleep(for: .milliseconds(5)) }
            if failStatusRead { throw URLError(.timedOut) }
            return try HarnessMoveSamples.reply(readReply, method: method)
        case FedOperation.agentSwitchTargets.rawValue:
            targetReads += 1
            #expect(try HarnessMoveSamples.data(params) == HarnessMoveSamples.data(["agentId": HarnessMoveSamples.agentID]))
            switch targets {
            case .missing: throw URLError(.unsupportedURL)
            case .fails: throw URLError(.timedOut)
            case .reply(let data): return try HarnessMoveSamples.reply(data, method: method)
            }
        case FedOperation.agentDetails.rawValue:
            let folder = HarnessMoveSamples.directory.deletingLastPathComponent()
            let sample = try Data(contentsOf: folder.appendingPathComponent("runner-head-set-model-v1/details-runner-head.json"))
            let object = try #require(JSONSerialization.jsonObject(with: sample) as? [String: Any])
            var reply = try #require(object["reply"] as? [String: Any])
            reply["runnerHeadModel"] = ["provider": "anthropic", "model": "claude-opus-4-5"]
            return try HarnessMoveSamples.data(reply)
        case FedOperation.routeHeadChoices.rawValue:
            let runner = try #require(params["runner_module"] as? String)
            let harness = try #require(params["harness"] as? String)
            choiceRequests.append("\(runner):\(harness)")
            if let modelCatalog { return modelCatalog.choices }
            let folder = HarnessMoveSamples.directory.deletingLastPathComponent()
            let sample = try Data(contentsOf: folder.appendingPathComponent("route-head-choices-v1/broca-live-catalog.json"))
            let object = try #require(JSONSerialization.jsonObject(with: sample) as? [String: Any])
            let envelope = try #require(object["reply"] as? [String: Any])
            var reply = try #require(envelope["result"] as? [String: Any])
            let models = try #require(reply["models"] as? [[String: Any]])
            reply["models"] = models.filter { $0["provider"] as? String == "anthropic" }
            reply["runner_module"] = runner
            return try FedManagementClient.decodeReply(body: HarnessMoveSamples.data(["result": reply]), method: method)
        case FedOperation.displayModelNames.rawValue:
            if let modelCatalog { return modelCatalog.names }
            return try HarnessMoveSamples.data(["models": [
                "anthropic/claude-opus-5-5": ["name": "Claude Opus 5.5"],
                "anthropic/claude-opus-4-5": ["name": "Claude Opus 4.5"],
            ]])
        default: throw URLError(.unsupportedURL)
        }
    }
}
