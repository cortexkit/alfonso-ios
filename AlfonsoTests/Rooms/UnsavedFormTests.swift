import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Every form in a sheet asks before it closes over something the person typed or chose, whichever way they close it.
@Suite(.serialized) @MainActor
struct UnsavedFormTests {
    enum Form: String, CaseIterable { case profile, room, secret, hiring, rule }
    enum Way: String, CaseIterable { case button, swipe, escape }

    @MainActor private final class Rig {
        let window: UIWindow
        let previous: UIWindow?
        let page = UIViewController()
        let sheet: UIViewController
        let type: () throws -> Void
        let closeLabels: Set<String> = ["Close", "Cancel"]

        init(_ form: Form) async throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previous = scene.keyWindow
            window = UIWindow(windowScene: scene)
            window.frame = scene.effectiveGeometry.coordinateSpace.bounds
            switch form {
            case .profile:
                sheet = ProfileEditSheet(edit: .init(field: .name), title: "Your name", initial: .text("Ada")) { _ in .finished }
            case .room:
                sheet = NewRoomSheet(model: RoomsViewModel(clients: [FixtureManagementClient()], computerKeys: ["studio"]), candidates: { _ in [] })
            case .secret:
                let session = SecretSessionFixture().session()
                _ = await session.prepare()
                sheet = SecretEntryScreen(model: SecretEntryModel(session: session, computerName: "Studio"), shield: .never)
            case .hiring:
                sheet = HiringForm(place: .init(kind: .project(id: "project", head: .init(id: "mo", name: "MO")), name: "magic-context", folders: []),
                                   computerName: "Studio", connection: .init(client: FixtureManagementClient()), knownNames: [], refreshFleet: {})
            case .rule:
                let client = ConnectionsFixtureClient()
                await client.respond(.policiesList, .body(ConnectionsFixture.policies([ConnectionsFixture.policy(targets: ["email"])])))
                let model = try await ConnectionsFixture.open(client)
                let presentation = try #require(model.presentation)
                let draft = try #require(model.openRuleDraft(presentation))
                sheet = ConnectionRuleSheet(model: model, draftID: draft)
            }
            type = { [weak sheet] in
                let views = sheet.map { ConfigurationModelTestsHelpers.descendants($0.view) } ?? []
                let typed = views.first { $0 is UITextField || $0 is UITextView }
                let field = try #require(typed)
                if let input = field as? UITextField {
                    input.text = (input.text ?? "") + "x"
                    input.sendActions(for: .editingChanged)
                } else if let input = field as? UITextView {
                    input.text += "x"
                    input.delegate?.textViewDidChange?(input)
                }
            }
            window.rootViewController = page
            window.makeKeyAndVisible()
            page.present(sheet, animated: false)
            let isUp = await appeared()
            try #require(isUp)
        }

        func appeared() async -> Bool {
            await WatchTestSupport.eventually { [self] in
                sheet.viewIfLoaded?.window != nil && !sheet.isBeingPresented && sheet.transitionCoordinator == nil
            }
        }

        func close(_ way: Way) throws {
            switch way {
            case .button:
                let views = ConfigurationModelTestsHelpers.descendants(sheet.view)
                let closing = views.compactMap { $0 as? UIControl }.first { closeLabels.contains($0.accessibilityLabel ?? "") }
                let button = try #require(closing)
                if !button.accessibilityActivate() { button.sendActions(for: .touchUpInside) }
            case .swipe:
                let presentation = try #require(sheet.presentationController)
                if sheet.isModalInPresentation { presentation.delegate?.presentationControllerDidAttemptToDismiss?(presentation) }
                else { sheet.dismiss(animated: false) }
            case .escape:
                HomeKeyboardEscape.close(in: window)
            }
        }

        var question: PaperConfirmationController? {
            guard let shown = sheet.presentedViewController as? PaperConfirmationController, !shown.isBeingDismissed,
                  shown.viewIfLoaded?.window != nil, !shown.isBeingPresented else { return nil }
            return shown
        }

        func answer(_ label: String) async throws {
            let asked = await WatchTestSupport.eventually { [self] in question != nil }
            #expect(asked, "it closed without a question")
            let shown = try #require(question)
            let views = ConfigurationModelTestsHelpers.descendants(shown.view)
            #expect(views.contains { ($0 as? UILabel)?.text == "Discard your changes?" })
            let choice = views.compactMap { $0 as? PaperButton }.first { $0.accessibilityLabel == label }
            let button = try #require(choice)
            button.sendActions(for: .touchUpInside)
            let answered = await WatchTestSupport.eventually { [self] in sheet.presentedViewController == nil }
            try #require(answered)
        }

        func gone() async -> Bool { await WatchTestSupport.eventually { [self] in page.presentedViewController == nil } }

        func end() {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
    }

    @Test(arguments: Form.allCases, Way.allCases)
    func aFormWithTypedWordsAsksBeforeItCloses(_ form: Form, _ way: Way) async throws {
        let rig = try await Rig(form)
        defer { rig.end() }
        try rig.type()
        #expect(rig.sheet.isModalInPresentation)
        try rig.close(way)
        try await rig.answer("Keep editing")
        #expect(rig.page.presentedViewController === rig.sheet && !rig.sheet.isBeingDismissed)
        try rig.close(way)
        try await rig.answer("Discard")
        #expect(await rig.gone())
    }

    @Test(arguments: Form.allCases, Way.allCases)
    func anUntouchedFormClosesAtOnce(_ form: Form, _ way: Way) async throws {
        let rig = try await Rig(form)
        defer { rig.end() }
        #expect(!rig.sheet.isModalInPresentation)
        try rig.close(way)
        #expect(await rig.gone())
    }
}
