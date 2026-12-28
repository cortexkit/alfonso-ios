import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct HireDecisionRenderTests {
    @Test(.enabled(if: TestRenders.isEnabled))
    func rendersTheApprovedAskPages() async throws {
        let output = try #require(try TestRenders.folder(""))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = try #require(scene.keyWindow)
        let bounds = scene.effectiveGeometry.coordinateSpace.bounds
        try #require(bounds.size == CGSize(width: 402, height: 874), "Use the 402 × 874 point pool phone.")
        let window = UIWindow(windowScene: scene)
        window.frame = bounds
        defer { window.isHidden = true; window.rootViewController = nil; previous.makeKey() }

        let cast = try await cast()
        try await VoiceInputButton.$testInput.withValue({
            .init(available: true, makeSession: { VoiceMessageSession(transcribe: { _ in "" }) })
        }) {
            for plate in Plate.allCases {
                for variant in plate.variants {
                    window.overrideUserInterfaceStyle = variant == .dark ? .dark : .light
                    window.traitOverrides.preferredContentSizeCategory = variant == .largest ? .accessibilityExtraExtraExtraLarge : .large
                    let (detail, head) = try await page(plate, cast: cast)
                    window.rootViewController = HireDecisionRenderHost(page: detail, head: head, creature: cast[head])
                    window.makeKeyAndVisible()
                    window.layoutIfNeeded()
                    try await Task.sleep(for: .milliseconds(260))
                    if plate == .decline { try scrollToEnd(detail) }
                    if plate == .holding {
                        try #require(detail.view.firstSubview(of: HireDecisionHold.self)).setProgressForTesting(0.5)
                    }
                    let name = plate.rawValue + variant.rawValue
                    try capture(window, in: output, name: name)
                    if plate == .proposal || (plate == .retire && variant == .largest) {
                        try scrollToEnd(detail)
                        try capture(window, in: output, name: name + "-scrolled")
                    }
                }
            }
        }
    }

    private enum Variant: String { case light = "", dark = "-dark", largest = "-largest" }

    private enum Plate: String, CaseIterable {
        case proposal = "10-proposal", decline = "11-decline", retire = "14-retire"
        case holding = "14-retire-holding", refused = "16-retire-refused"

        var variants: [Variant] { self == .proposal || self == .retire ? [.light, .dark, .largest] : [.light] }
    }

    private let purpose = "GitHub issues: reads each new one, answers the reporter, and brings fixes to MO."

    private func page(_ plate: Plate, cast: [String: UIImage]) async throws -> (AskDetailView, String) {
        let hiring = plate == .proposal || plate == .decline
        let refused = plate == .refused
        let name = refused ? "CTO" : "MO-ISSUES"
        let head = refused ? "CEO" : "MO"
        let body = try hiring ? HireDecisionFixture.pending("phone-pending-compose", folder: "hire-persona-v1")
            : HireDecisionFixture.pending("ask-list-open-proposals", index: 1)
        let illustrated = try HireDecisionFixture.rewrite(body) { record in
            record["askerAgentID"] = head
            if hiring {
                record["whyItMatters"] = "Issues on magic-context wait two days for a first answer. One Alfonso in charge of them would answer the same day and bring me only the fixes."
            } else if refused {
                record["whyItMatters"] = "The engineering heads can report to me directly now."
                record["answer"] = "Approve"
                record["answeredAt"] = 1_700_000_000_001
                record["resolution"] = "has_reports"
                record["detail"] = ["reports": [["name": "MO"], ["name": "ALE"]]]
            } else {
                record["whyItMatters"] = "MO-ISSUES has had no open issues for three weeks. Its triage work now fits in MO's own runs."
            }
            var decision = record["hireDecision"] as? [String: Any]
            decision?["name"] = name
            if hiring {
                decision?["purpose"] = purpose
                decision?["harness"] = "broca"
                decision?["model"] = ["provider": "anthropic", "model": "claude-opus-5-5"]
                // Keep the Decline plate's placement without an explicit folder.
                if plate == .decline { decision?["start_folder"] = nil }
            } else {
                decision?["agentId"] = name
            }
            record["hireDecision"] = decision
        }

        let id = hiring ? "ask-persona-sample" : "ask-retire"
        let model = AskListViewModel(client: HireDecisionTestClient(illustrated))
        let record = try #require(await model.loadDetail(requestID: id))
        let detail = AskDetailView(model: model, ask: record, sceneState: .foregroundInactive,
            answerDraft: plate == .decline ? "Not yet. Answer the open issues yourself this week first." : "")
        let directory = AgentCreatureDirectory()
        directory.update([head, name].map { .init(agentID: $0, name: $0, harness: "broca", session: $0, creature: cast[$0]) })
        detail.referenceDirectory = directory
        detail.hireDeclining = plate == .decline
        if hiring {
            detail.hireProposalPlace = .init(project: "magic-context", workspace: "CortexKit", supervisor: head)
            detail.changeHireProposal = { _, _ in }
        } else {
            detail.retireProposalFacts = .init(purpose: refused ? "Leads the engineering projects in the CortexKit workspace." : purpose,
                place: refused ? "CortexKit workspace" : "magic-context", supervisor: head)
        }
        return (detail, head)
    }

    private func scrollToEnd(_ detail: AskDetailView) throws {
        detail.view.layoutIfNeeded()
        let end = detail.scroll.contentSize.height - detail.scroll.bounds.height
        try #require(end > 0)
        detail.scroll.setContentOffset(CGPoint(x: 0, y: end), animated: false)
    }

    private func cast() async throws -> [String: UIImage] {
        var pictures: [String: UIImage] = [:]
        for name in ["MO", "MO-ISSUES", "CEO", "CTO"] {
            let spec = AvatarStageCast.Seed(id: name, kind: .wildV4).creature()
            let avatar = ResolvedAgentAvatar(agentId: name, fingerprint: name,
                genome: Data(spec.genome).map { String(format: "%02x", $0) }.joined(), type: "creature.wild", version: 4)
            let request = AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 96, height: 96), scale: 3)
            await AvatarRenderer.shared.prepare([request])
            pictures[name] = try #require(AvatarRenderer.shared.cachedImage(request))
        }
        return pictures
    }

    private func capture(_ window: UIWindow, in folder: URL, name: String) throws {
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try #require(image.pngData()).write(to: folder.appendingPathComponent(name + ".phone.png"), options: .atomic)
    }
}

/// Mounts the detail controller with the app's paper and ask header. The
/// fixture provides the record instead of reading it from a paired computer.
private final class HireDecisionRenderHost: UIViewController {
    let page: AskDetailView
    let header = AskPageHeader(underSheetHandle: false, close: {})

    init(page: AskDetailView, head: String, creature: UIImage?) {
        self.page = page
        super.init(nibName: nil, bundle: nil)
        header.show(.init(title: head, creature: creature, tint: .neutral))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ApprovalUI.Palette.paper
        addChild(page)
        view.addSubview(page.view)
        page.didMove(toParent: self)
        view.addSubview(header)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets
        let top = safe.top + header.contentHeight
        header.safeTop = safe.top
        header.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: top)
        page.view.frame = view.bounds
        page.updatePageInsets(top: top, bottom: safe.bottom)
    }
}

private extension UIView {
    func firstSubview<T: UIView>(of type: T.Type) -> T? {
        (self as? T) ?? subviews.lazy.compactMap { $0.firstSubview(of: type) }.first
    }
}
