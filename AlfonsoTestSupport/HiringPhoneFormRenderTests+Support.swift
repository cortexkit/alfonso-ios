import AvatarStage
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

@MainActor
struct HiringRenderStage {
    let window: UIWindow
    let previous: UIWindow
    let project = HiringPlace(kind: .project(id: "project", head: .init(id: "mo", name: "MO")), name: "magic-context",
                              folders: ["~/Work/Projects/CortexKit/magic-context"])

    init() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previous = try #require(scene.keyWindow)
        window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = .large
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
        previous.makeKey()
    }

    func show(_ page: UIViewController) {
        window.rootViewController = page
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
    }

    func menu() -> MenuDrawerViewController {
        let menu = MenuDrawerViewController()
        menu.offerHiring {}
        return menu
    }

    func projectBackdrop() -> UIViewController {
        let page = UIViewController()
        page.view.backgroundColor = PaperPalette.paper
        return page
    }

    func present(_ sheet: UIViewController, from page: UIViewController) async {
        await withCheckedContinuation { continuation in
            page.present(sheet, animated: false) { continuation.resume() }
        }
        window.layoutIfNeeded()
    }

    func dismiss(_ page: UIViewController) async {
        await withCheckedContinuation { continuation in
            page.dismiss(animated: false) { continuation.resume() }
        }
    }

    func waitForPresentation(from page: UIViewController) async throws {
        for _ in 0..<40 where page.presentedViewController?.viewIfLoaded?.window == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(page.presentedViewController?.viewIfLoaded?.window != nil)
        try await Task.sleep(for: .milliseconds(350))
    }

    func waitForChoices(_ form: HiringForm) async throws {
        for _ in 0..<40 where control("Model", in: form.view) == nil { try await Task.sleep(for: .milliseconds(50)) }
        try #require(control("Model", in: form.view) != nil)
        try await Task.sleep(for: .milliseconds(350))
    }

    func workspace() async throws -> HiringPlace {
        var people: [HiringPerson] = []
        for name in ["CEO", "CMO"] {
            let spec = AvatarStageCast.Seed(id: name, kind: .wildV4).creature()
            let avatar = ResolvedAgentAvatar(agentId: name, fingerprint: name,
                genome: Data(spec.genome).map { String(format: "%02x", $0) }.joined(), type: "creature.wild", version: 4)
            let request = AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 96, height: 96), scale: 3)
            await AvatarRenderer.shared.prepare([request])
            let image = try #require(AvatarRenderer.shared.cachedImage(request))
            people.append(.init(id: name, name: name, image: image))
        }
        return HiringPlace(kind: .workspace(id: "workspace", heads: people), name: "CortexKit", folders: ["~/Work/Projects/CortexKit"])
    }

    func form(place: HiringPlace, filled: Bool) -> HiringForm {
        let form = VoiceInputButton.$testInput.withValue({
            .init(available: true, makeSession: { VoiceMessageSession(transcribe: { _ in "" }) })
        }) {
            HiringForm(place: place, computerName: "Studio", connection: .init(client: HiringRenderComputer(workspace: place.isWorkspace)), knownNames: [],
                reportsTo: place.isWorkspace && filled ? "CEO" : nil,
                avatarSeed: place.isWorkspace ? "CTO" : "MO-ISSUES", focusesPurpose: false, refreshFleet: {})
        }
        if filled {
            form.nameEditor.text = place.isWorkspace ? "CTO" : "MO-ISSUES"
            form.purposeEditor.text = place.isWorkspace ? "Leads the engineering projects in the CortexKit workspace."
                : "GitHub issues: reads each new one, answers the reporter, and brings fixes to MO."
            form.redraw()
        }
        return form
    }

    func progress(returning state: HiringProgress.State) -> HiringProgress {
        let request = HiringWire.Request(requestKey: "render", name: "MO-ISSUES", tag: "MO-ISSUES",
            placement: .init(projectID: "project", hire: true), persona: .string("swe-head"), harness: "broca",
            model: .init(provider: "anthropic", model: "claude-opus-5-5"), purpose: "Read the new issues.")
        return HiringProgress(request: request, send: { _ in state }, refreshFleet: {})
    }

    func control(_ label: String, value: String? = nil, in view: UIView) -> UIControl? {
        if let control = view as? UIControl, control.accessibilityLabel == label,
           value == nil || control.accessibilityValue == value { return control }
        return view.subviews.lazy.compactMap { control(label, value: value, in: $0) }.first
    }

    func texts(in view: UIView) -> [String] {
        ((view as? UILabel)?.text.map { [$0] } ?? []) + view.subviews.flatMap { texts(in: $0) }
    }

    func press(_ label: String, in view: UIView) throws {
        let target = try #require(control(label, in: view))
        try #require(target.isEnabled)
        target.sendActions(for: .touchUpInside)
    }

    func capture(_ name: String, in folder: URL, scale: CGFloat? = nil) throws {
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = scale ?? window.traitCollection.displayScale
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try #require(image.pngData()).write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
    }
}

struct HiringRenderComputer: ManagementClient {
    let workspace: Bool

    func isOperationAvailable(_ method: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch FedOperation(rawValue: method) {
        case .agentPersonaChoices:
            if workspace {
                return Data(#"{"choices":[{"id":"swe-head","title":"Alfonso","default":true,"selectable":true,"source":{"kind":"builtin"}},{"id":"engineer","title":"Engineer","selectable":true}]}"#.utf8)
            }
            return Data(#"{"choices":[{"id":"swe-head","title":"Alfonso","description":"Your engineering partner: plans, delegates and reviews work in your projects.","default":true,"selectable":true,"source":{"kind":"builtin"}},{"id":"say","title":"Alfonso-say","description":"Alfonso for voice: the same partner, answering in short spoken replies.","selectable":true,"source":{"kind":"builtin"}},{"id":"triage","title":"Issue Triage","description":"Triage recurring reports","selectable":true,"source":{"kind":"saved"}}]}"#.utf8)
        case .routeHeadChoices:
            return Data(#"{"catalog_version":"render","runner_module":"broca","models":[{"provider":"anthropic","model":"claude-opus-5-5","billing":"subscription"}]}"#.utf8)
        case .displayModelNames:
            return Data(#"{"models":{"anthropic/claude-opus-5-5":{"name":"Claude Opus 5.5","provider":"Anthropic"}}}"#.utf8)
        default:
            throw ManagementCallError(message: "Unexpected render call")
        }
    }
}
