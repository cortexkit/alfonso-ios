import AvatarStage
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct HiringPhoneFormRenderTests {
    @Test(.enabled(if: TestRenders.isEnabled))
    func renderHiringPictures() async throws {
        let output = try #require(try TestRenders.folder("phone"))
        let stage = try HiringRenderStage()
        defer { stage.close() }

        let menu = stage.menu()
        stage.show(menu)
        try stage.capture("02-menu", in: output)
        let project = stage.project
        let workspace = try await stage.workspace()
        let places = HiringPlacesSheet(entries: [project,
            HiringPlace(kind: .project(id: "prefrontal", head: .init(id: "alf", name: "ALF")), name: "prefrontal", folders: []),
            workspace, HiringPlace(kind: .workspace(id: "side", heads: []), name: "Side projects", folders: [], enabled: false),
        ].map { place in .init(place: place, computerName: "Studio") { _, _ in } })
        await stage.present(places, from: menu)
        try stage.capture("03-places", in: output)
        await stage.dismiss(menu)

        let projectForm = stage.form(place: project, filled: true)
        let backing = stage.projectBackdrop()
        stage.show(backing)
        await stage.present(projectForm, from: backing)
        try await stage.waitForChoices(projectForm)
        try stage.capture("04-form", in: output)
        #expect(projectForm.scrollToEnd())
        try stage.capture("04-form-scrolled", in: output)
        await stage.dismiss(backing)

        let personaForm = stage.form(place: project, filled: true)
        await stage.present(personaForm, from: backing)
        try await stage.waitForChoices(personaForm)
        try stage.press("Alfonso", in: personaForm.view)
        try await stage.waitForPresentation(from: personaForm)
        try stage.capture("06-persona", in: output)
        await stage.dismiss(backing)

        stage.show(menu)
        let workspaceForm = stage.form(place: workspace, filled: true)
        await stage.present(workspaceForm, from: menu)
        try await stage.waitForChoices(workspaceForm)
        try stage.press("Alfonso", in: workspaceForm.view)
        try await stage.waitForPresentation(from: workspaceForm)
        let personas = try #require(workspaceForm.presentedViewController)
        try stage.press("Engineer", in: personas.view)
        for _ in 0..<40 where workspaceForm.presentedViewController != nil { try await Task.sleep(for: .milliseconds(50)) }
        try #require(workspaceForm.presentedViewController == nil)
        try stage.capture("07-form-workspace-head", in: output)
        #expect(workspaceForm.scrollToEnd())
        try stage.capture("07-form-workspace-head-scrolled", in: output)
        try stage.press("Reports to", in: workspaceForm.view)
        try await stage.waitForPresentation(from: workspaceForm)
        try stage.capture("15-reports-to-picker", in: output)
        await stage.dismiss(menu)

        let empty = stage.form(place: workspace, filled: false)
        await stage.present(empty, from: menu)
        try await stage.waitForChoices(empty)
        #expect(stage.control("Hire", in: empty.view)?.isEnabled == false)
        try stage.capture("07-form-workspace-head-empty", in: output)
        await stage.dismiss(menu)

        stage.show(backing)
        let samples = try hiringSamples()
        let failed = try #require(samples["hire-runner-unsupported"]?["reply"])
        let result = try JSONDecoder().decode(HiringWire.Reply.self, from: hiringResult(failed, method: .agentHire))
        let progress = stage.progress(returning: .failed(result))
        let words = HiringWords.Context(name: "MC-ISSUES", harness: "Model Runner", model: "Claude Opus 5.5", head: "MC")
        let progressSheet = HiringProgressSheet(progress: progress, words: words, close: {}, back: {})
        await stage.present(progressSheet, from: backing)
        try stage.capture("08-making", in: output)
        progress.attempt()
        for _ in 0..<40 where progress.state == .pending { try await Task.sleep(for: .milliseconds(50)) }
        #expect(HiringProgressSheet.marks(progress.state, words: words) == [.done, .done,
            .failed("Model Runner can't run Claude Opus 5.5 for this account right now."), .waiting])
        try await Task.sleep(for: .milliseconds(260))
        try stage.capture("09-failed", in: output)
        await stage.dismiss(backing)
    }

    @Test func aComposedPersonaNamedAlfonsoIsNotTheBuiltInPartner() async throws {
        let body = try HireDecisionFixture.pending("phone-pending-compose", folder: "hire-persona-v1")
        let original = try HireDecisionFixture.extract("hireDecision", from: body)
        let renamed = try HireDecisionFixture.rewrite(original) { object in
            guard var persona = object["persona"] as? [String: Any],
                  var composition = persona["compose"] as? [String: Any] else { return }
            composition["title"] = "Alfonso"
            persona["compose"] = composition
            object["persona"] = persona
        }
        let decision = try JSONDecoder().decode(HireDecision.self, from: renamed)
        try #require(decision.persona?.compose?.title == "Alfonso")
        let stage = try HiringRenderStage()
        defer { stage.close() }
        let form = HiringForm(place: stage.project, computerName: "Studio",
                              connection: .init(client: HiringRenderComputer(workspace: false)), knownNames: [],
                              proposal: .init(askID: "ask-persona-sample", decision: decision),
                              focusesPurpose: false, refreshFleet: {})
        stage.show(form)
        try #require(await WatchTestSupport.eventually { stage.control("Alfonso", in: form.view) != nil })
        let row = try #require(stage.control("Alfonso", in: form.view))
        #expect(row.accessibilityValue?.contains("Built in") != true)
        #expect(!stage.texts(in: form.view).contains("The standard partner. Built in."))
        try stage.press("Alfonso", in: form.view)
        try #require(await WatchTestSupport.eventually {
            form.presentedViewController?.viewIfLoaded?.window != nil && form.transitionCoordinator == nil
        })
        let picker = try #require(form.presentedViewController)
        let builtIn = try #require(stage.control("Alfonso", in: picker.view))
        #expect(builtIn.accessibilityValue?.contains("Built in.") == true)
        await stage.dismiss(form)
    }

    @Test(arguments: [true, false])
    func modelChoicesAndProposalUsePickerCaptionsWithoutChangingTheHire(_ hasMatchingChoice: Bool) async throws {
        let body = try HireDecisionFixture.pending("phone-pending-compose", folder: "hire-persona-v1")
        let original = try HireDecisionFixture.extract("hireDecision", from: body)
        let updated = try HireDecisionFixture.rewrite(original) { object in
            object["harness"] = "broca"
            object["model"] = hasMatchingChoice ? ["provider": "metered", "model": "r2"] : ["provider": "legacy", "model": "r4"]
        }
        let proposal = HiringProposalPrefill(askID: "ask-persona-sample", decision: try JSONDecoder().decode(HireDecision.self, from: updated))
        let stage = try HiringRenderStage()
        defer { stage.close() }
        let client = HiringModelLabelComputer()
        let form = HiringForm(place: stage.project, computerName: "Studio", connection: .init(client: client),
                              knownNames: [], proposal: proposal, focusesPurpose: false, refreshFleet: {})
        stage.show(form)
        let caption = "Metered Models International · Pay per token"
        let paidValue = "Shared Model · \(caption)"
        try #require(await WatchTestSupport.eventually(seconds: 5) {
            form.view.layoutIfNeeded()
            return stage.control("Model", in: form.view)?.accessibilityValue == (hasMatchingChoice ? paidValue : "Shared Model")
        })

        try stage.press("Model", in: form.view)
        try await stage.waitForPresentation(from: form)
        let picker = try #require(form.presentedViewController)
        let subscription = try #require(stage.control("Shared Model", value: "Bundle", in: picker.view))
        let paid = try #require(stage.control("Shared Model", value: caption, in: picker.view))
        #expect(stage.control("metered/r3", value: "Pay per token", in: picker.view) != nil)
        #expect(stage.texts(in: subscription).contains("Bundle"))
        #expect(stage.texts(in: paid).contains(caption))
        paid.sendActions(for: .touchUpInside)

        try #require(await WatchTestSupport.eventually {
            form.view.layoutIfNeeded()
            return form.presentedViewController == nil && form.transitionCoordinator == nil
                && stage.control("Model", in: form.view)?.accessibilityValue == paidValue
        })
        let normalHeight = try #require(stage.control("Model", in: form.view)).bounds.height
        form.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        form.redraw()
        form.view.layoutIfNeeded()
        let row = try #require(stage.control("Model", in: form.view))
        let captionLabel = try #require(AgentDetailsTestPage.labels(in: row).first { $0.text == caption })
        #expect(row.isAccessibilityElement && row.accessibilityTraits.contains(.button))
        #expect(row.accessibilityValue == paidValue)
        #expect(row.bounds.height > normalHeight)
        #expect(captionLabel.numberOfLines == 0 && row.bounds.contains(captionLabel.convert(captionLabel.bounds, to: row)))

        try #require(await WatchTestSupport.eventually(seconds: 5) {
            stage.control("Hire persona-hire", in: form.view)?.isEnabled == true
        })
        try stage.press("Hire persona-hire", in: form.view)
        try #require(await WatchTestSupport.eventually(seconds: 5) {
            guard let progress = form.presentedViewController?.viewIfLoaded else { return false }
            return stage.texts(in: progress).contains("Model Runner doesn't offer Shared Model right now.")
        })
        #expect(await client.hiredModel == ["provider": "metered", "model": "r2"])
        #expect(await client.choiceReads == 1)
        #expect(await client.nameReads == 1)

        // Hiring again with nothing changed is a new request, or the computer
        // would only repeat its first answer.
        try stage.press("Back", in: #require(form.presentedViewController?.view))
        try #require(await WatchTestSupport.eventually(seconds: 5) {
            form.presentedViewController == nil && stage.control("Hire persona-hire", in: form.view)?.isEnabled == true
        })
        try stage.press("Hire persona-hire", in: form.view)
        try #require(await WatchTestSupport.eventually(seconds: 5) { await client.hireKeys.count == 2 })
        let keys = await client.hireKeys.compactMap { $0 }
        #expect(keys.count == 2 && Set(keys).count == 2)
        #expect(await client.choiceReads == 2, "the list of models is read again after a model wasn't offered")
        await stage.dismiss(form)
    }

    @Test func placeLabelsStayInTheRowAtAccessibilitySizes() async throws {
        let stage = try HiringRenderStage()
        defer { stage.close() }
        let menu = stage.menu()
        stage.show(menu)
        let workspace = HiringPlace(kind: .workspace(id: "setup", heads: []), name: "Side projects", folders: [], enabled: false)
        let places = HiringPlacesSheet(entries: [
            .init(place: stage.project, computerName: "Studio", otherLocations: ["Also on Atlas (away)"]) { _, _ in },
            .init(place: workspace, computerName: "Atlas") { _, _ in Issue.record("An unapproved workspace cannot open.") },
        ])
        await stage.present(places, from: menu)
        let output = try TestRenders.folder("place-labels")
        if let output { try stage.capture("picker", in: output, scale: 1) }
        let normal = try #require(stage.control(stage.project.title, in: places.view))
        let normalHeight = normal.bounds.height
        places.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        places.redraw()
        places.view.layoutIfNeeded()
        let row = try #require(stage.control(stage.project.title, in: places.view))
        #expect(row.bounds.height > normalHeight)
        #expect(row.isAccessibilityElement && row.accessibilityTraits.contains(.button))
        #expect(row.accessibilityValue == "On Studio, Also on Atlas (away)")
        #expect(stage.control("Also on Atlas (away)", in: places.view) == nil)
        let disabled = try #require(stage.control(workspace.title, in: places.view))
        #expect(!disabled.isEnabled && disabled.accessibilityValue == "On Atlas, \(HiringWords.folderSetup)")
        await stage.dismiss(menu)

        let form = stage.form(place: stage.project, filled: true)
        await stage.present(form, from: menu)
        try await stage.waitForChoices(form)
        if let output {
            try stage.capture("form", in: output, scale: 1)
            #expect(form.scrollToEnd())
            try stage.capture("form-works-in", in: output, scale: 1)
        }
        form.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        form.redraw()
        form.view.layoutIfNeeded()
        #expect(form.scrollToEnd())
        let texts = stage.texts(in: form.view)
        #expect(texts.contains("\(stage.project.subtitle)\nOn Studio"))
        #expect(texts.filter { $0 == "On Studio" }.count == 1)
        #expect(texts.contains("~/Work/Projects/CortexKit/magic-context"))
        await stage.dismiss(menu)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ALFONSO_SOFTWARE_KEYBOARD_TESTS"] == "1"))
    func renderTyping() async throws {
        let stage = try HiringRenderStage()
        defer { stage.close() }
        let backing = stage.projectBackdrop()
        stage.show(backing)
        let form = stage.form(place: stage.project, filled: true)
        await stage.present(form, from: backing)
        try await stage.waitForChoices(form)
        form.purposeEditor.selectedRange = NSRange(location: (form.purposeEditor.text as NSString).length, length: 0)
        try #require(form.purposeEditor.becomeFirstResponder())
        for _ in 0..<40 where form.view.keyboardLayoutGuide.layoutFrame.height < 150 { try await Task.sleep(for: .milliseconds(100)) }
        try #require(form.view.keyboardLayoutGuide.layoutFrame.height >= 150)
        try #require(stage.control("Hire MC-ISSUES", in: form.view)?.isEnabled == true)
        guard let output = try TestRenders.folder("phone") else { return }
        try await Task.sleep(for: .milliseconds(420))
        // The system keyboard is in a separate window. A simulator screenshot
        // captures it together with the app; drawHierarchy captures only the app.
        let png = output.appendingPathComponent("05-form-typing.png")
        let ready = png.deletingPathExtension().appendingPathExtension("ready")
        if FileManager.default.fileExists(atPath: png.path) { try FileManager.default.removeItem(at: png) }
        try Data().write(to: ready, options: .atomic)
        defer { try? FileManager.default.removeItem(at: ready) }
        for _ in 0..<150 {
            if let picture = UIImage(contentsOfFile: png.path) {
                #expect(picture.cgImage?.width == Int(stage.window.bounds.width * stage.window.traitCollection.displayScale))
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        Issue.record("Capture the claimed simulator when 05-form-typing.ready appears.")
    }
}

@MainActor
struct HiringRenderStage {
    let window: UIWindow
    let previous: UIWindow
    let project = HiringPlace(kind: .project(id: "project", head: .init(id: "mc", name: "MC")), name: "magic-context",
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
                avatarSeed: place.isWorkspace ? "CTO" : "MC-ISSUES", focusesPurpose: false, refreshFleet: {})
        }
        if filled {
            form.nameEditor.text = place.isWorkspace ? "CTO" : "MC-ISSUES"
            form.purposeEditor.text = place.isWorkspace ? "Leads the engineering projects in the CortexKit workspace."
                : "GitHub issues: reads each new one, answers the reporter, and brings fixes to MC."
            form.redraw()
        }
        return form
    }

    func progress(returning state: HiringProgress.State) -> HiringProgress {
        let request = HiringWire.Request(requestKey: "render", name: "MC-ISSUES", tag: "MC-ISSUES",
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

private struct HiringRenderComputer: ManagementClient {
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

private actor HiringModelLabelComputer: ManagementClient {
    private(set) var hiredModel: [String: String]?
    private(set) var hireKeys: [String?] = []
    private(set) var choiceReads = 0
    private(set) var nameReads = 0

    func isOperationAvailable(_ method: String) async -> Bool { method == FedOperation.displayModelNames.rawValue }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch FedOperation(rawValue: method) {
        case .routeHeadChoices:
            choiceReads += 1
            return Data(#"""
                {"catalog_version":"test","runner_module":"broca","models":[
                    {"provider":"bundle","model":"r1","billing":"subscription"},
                    {"provider":"metered","model":"r2","billing":"per_token"},
                    {"provider":"metered","model":"r3","billing":"per_token"}
                ]}
                """#.utf8)
        case .displayModelNames:
            nameReads += 1
            return Data(#"""
                {"models":{
                    "bundle/r1":{"name":"Shared Model","provider":"Bundle"},
                    "metered/r2":{"name":"Shared Model","provider":"Metered Models International"},
                    "metered/r3":{},
                    "legacy/r4":{"name":"Shared Model","provider":"Legacy"}
                }}
                """#.utf8)
        case .agentHire:
            hiredModel = params["model"] as? [String: String]
            hireKeys.append(params["request_key"] as? String)
            return Data(#"{"state":"refused","code":"model_not_offered"}"#.utf8)
        default:
            throw ManagementCallError(message: "Unexpected call: \(method)")
        }
    }
}
