import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso

/// The page and the sheet of "Confirm…" and "Allow again…" as the person sees them.
@MainActor @Suite(.serialized)
struct PermissionSigningPageTests: AsyncPredicateTestWaits {
    private typealias S = SigningSamples

    private static let cedar = PermissionSection.Holder.agent("agent-cedar")

    /// A controller in a window of its own.
    @MainActor final class Host {
        let window: UIWindow

        init(_ controller: UIViewController, style: UIUserInterfaceStyle = .light, size: UIContentSizeCategory = .large,
             height: CGFloat = 874) throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: height)
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = size
            window.rootViewController = controller
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
        }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
        }

        private func views<T: UIView>(_ type: T.Type, in root: UIView) -> [T] {
            ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { views(type, in: $0) }
        }

        var texts: [String] {
            window.layoutIfNeeded()
            return views(UILabel.self, in: window).compactMap(\.text)
        }

        /// The sheet says "Reading…" until it has drawn what was prepared, which can be a moment after the model has it.
        var isDrawn: Bool { !texts.contains("Reading…") }

        func control(_ label: String) -> UIControl? {
            window.layoutIfNeeded()
            return views(UIControl.self, in: window).first { $0.accessibilityLabel == label }
        }

        func tap(_ label: String) throws {
            let control = try #require(control(label), "\(label) in \(texts)")
            try #require(control.isEnabled, "\(label)")
            control.sendActions(for: .touchUpInside)
        }
    }

    private func screen(_ phone: SigningPhone, _ route: PermissionsRoute = .holder(cedar), open: @escaping @MainActor (ScreenRoute) -> Void = { _ in })
        -> PermissionsScreen {
        PermissionsScreen(model: phone.page, route: route, sceneState: .foregroundInactive, navigator: ScreenNavigator(open: open, close: {}),
                          clock: MenuPageClock(now: { Date(timeIntervalSince1970: 12) }, sleep: { _ in try await Task.sleep(for: .seconds(60)) }))
    }

    private func sheet(_ phone: SigningPhone, _ signing: PermissionSigning) -> PermissionSigningSheet {
        PermissionSigningSheet(signing, names: { phone.page.computerDisplayNames }, directory: ChoicePhone.directory(), ownerCheck: .faceID)
    }

    @Test func thePageHasTheButtonsAndLeadsToTheStop() async throws {
        let phone = SigningPhone()
        try await phone.open(S.listed("with_the_feature"))
        var opened: [ScreenRoute] = []
        let host = try Host(screen(phone) { opened.append($0) })
        defer { host.close() }
        let texts = host.texts
        let stop = "Stopped by “No Fonso may send email with Gmail to press@example.com.”"
        #expect(texts.contains("Needs your confirmation for Studio") && texts.contains(stop))
        #expect(texts.filter { $0 == "Confirm…" }.count == 1 && !texts.contains { $0.hasPrefix("Confirm all") })
        try host.tap(stop)
        #expect(opened == [.permissions(.row(.anyAlfonso, try phone.row("no-2").id))])

        // The page that it leads to has the refusal itself.
        let other = try Host(screen(phone, .row(.anyAlfonso, phone.row("no-2").id)))
        defer { other.close() }
        #expect(other.texts.filter { $0 == "Allow again…" }.count == 2)
        #expect(other.texts.contains("No Fonso may send email with Gmail to press@example.com."))
        #expect(!other.texts.contains("Remove"))
    }

    @Test func severalAreConfirmedAtOnce() async throws {
        let phone = SigningPhone()
        let marble = try S.object(S.file("confirm"), "two_records")
        var list = try S.page(for: marble), rows = try S.objects(S.objects(list, "modules")[0], "grants")
        // Two rows of one Fonso.
        rows[1]["holder"] = rows[0]["holder"]
        rows[1]["agent_id"] = rows[0]["agent_id"]
        list = S.page(rows)
        try await phone.open(list)
        let host = try Host(screen(phone))
        defer { host.close() }
        #expect(host.texts.contains("2 need your confirmation for Studio"))
        #expect(host.control("Confirm all 2") != nil)
        #expect(host.texts.filter { $0 == "Confirm…" }.count == 2)
    }

    /// The sheet's own button, from the sentence that is read to the call that goes out.
    @Test func theSheetSignsWhatItShows() async throws {
        let recording = try S.object(S.file("confirm"), "one_permission"), list = try S.page(for: recording)
        let phone = SigningPhone()
        try await phone.open(list)
        await phone.client.script(.permissionsPrepare, try ChoiceSamples.framed(S.object(recording, "prepare", "reply")))
        let signing = try #require(phone.page.signing(.confirm, phone.rows))
        let host = try Host(sheet(phone, signing))
        defer { host.close() }
        try #require(await eventually { signing.stage == .ready && host.isDrawn })
        let texts = host.texts
        #expect(texts.contains("Confirm this permission?"))
        #expect(texts.contains("Studio asks for Face ID before it counts there."))
        #expect(texts.contains("Cedar may send email with Gmail to anna@example.com."))
        #expect(texts.contains { $0.hasPrefix("On Studio") && $0.contains(" and Laptop") } && texts.contains("Until you revoke it"))
        try await phone.list(list, list)
        await phone.client.script(.fleetRecordPublish, try S.answer(recording))
        try host.tap("Confirm with Face ID")
        #expect(await eventually { signing.stage == .done })
        #expect(phone.phone.approvalMaker.signingReason == "Confirm this permission?")
        #expect(await phone.published().count == 1)
    }

    /// The words of a lift, which never promise that the Fonso will ask.
    @Test func theSheetOfALift() async throws {
        let phone = SigningPhone()
        let signing = try await phone.press(S.singleLift(), prepares: false)
        let host = try Host(sheet(phone, signing))
        defer { host.close() }
        try #require(await eventually { signing.stage == .ready && host.isDrawn })
        let texts = host.texts
        #expect(texts.contains("Let your Fonsos ask again?"))
        #expect(texts.contains("No Fonso may send email with Gmail to anna@example.com."))
        #expect(texts.contains { $0.hasPrefix("This “no” goes away on ") && $0.contains("Your Fonsos can then do again what you allowed before") })
        #expect(host.control("Allow again with Face ID")?.isEnabled == true)
    }

    @Test func aLiftPromisesNoQuestion() {
        typealias W = PermissionSigningWords
        #expect(W.liftTitle(.fonso("Juniper")) == "Let Juniper ask again?")
        #expect(W.liftEffect(.fonso("Juniper"), computers: ["Studio", "Laptop"]) == "This “no” goes away on Studio and Laptop. "
            + "Juniper can then do again what you allowed before, unless another refusal covers it.")
        #expect(W.liftTitle(.fonsos(2)) == "Let 2 Fonsos ask again?")
        #expect(W.liftEffect(.fonsos(2), computers: ["Studio"]) == "This “no” goes away on Studio. "
            + "They can then do again what you allowed before, unless another refusal covers it.")
        #expect(W.liftEffect(.everybody, computers: nil) == "This “no” goes away on all your computers. "
            + "Your Fonsos can then do again what you allowed before, unless another refusal covers it.")
    }

    /// The list says that the refusal is for Cedar, and the bytes say for everybody. The title and the system's question go by the bytes.
    @Test func theListsRowNamesNobodyOnTheSheet() async throws {
        let recording = try S.singleLift(), phone = SigningPhone()
        let lie = try S.changing(S.page(for: recording)) { row in
            row["holder"] = ["kind": "agent", "agent_id": "agent-cedar"]
            row["agent_id"] = "agent-cedar"
        }
        let signing = try await phone.press(recording, on: lie, prepares: false)
        let host = try Host(sheet(phone, signing))
        defer { host.close() }
        #expect(host.texts.contains("Allow this again?"), "until the bytes are there")
        try #require(await eventually { signing.stage == .ready && host.isDrawn })
        #expect(host.texts.contains("Let your Fonsos ask again?") && !host.texts.contains { $0.contains("Cedar") })
        try await phone.list(lie, lie)
        await phone.client.script(.fleetRecordPublish, try S.answer(recording))
        try host.tap("Allow again with Face ID")
        #expect(await eventually { signing.stage == .done })
        #expect(phone.phone.approvalMaker.signingReason == "Let your Fonsos ask again?")
    }

    /// The exact id of what a sentence is about stands once below those that follow each other.
    @Test func theExactIDStandsBelowTheSentences() async throws {
        let phone = SigningPhone()
        let signing = try await phone.press(S.object(S.file("confirm"), "several_rows_of_one_record"), prepares: false)
        let host = try Host(sheet(phone, signing))
        defer { host.close() }
        try #require(await eventually { signing.stage == .ready && host.isDrawn })
        let texts = host.texts
        let last = try #require(texts.firstIndex(of: "Marble may send email with Gmail to anna@example.com."))
        #expect(texts.filter { $0 == "connection:gmail-1" }.count == 1 && texts[last + 1] == "connection:gmail-1")
    }

    @Test func aWaitingRowHasBothButtons() async throws {
        let phone = SigningPhone()
        try await phone.open(S.page(for: S.object(S.file("confirm"), "one_permission")))
        let host = try Host(screen(phone))
        defer { host.close() }
        let confirm = try #require(host.control("Confirm…")), revoke = try #require(host.control("Revoke"))
        let frames = [confirm, revoke].map { $0.convert($0.bounds, to: nil) }
        #expect(!frames[0].intersects(frames[1]) && confirm.isEnabled && revoke.isEnabled)
    }

    // MARK: Pictures

    @Test(.enabled(if: TestRenders.isEnabled)) func pictures() async throws {
        let confirm = try S.file("confirm")
        for (look, style, size) in [("light", UIUserInterfaceStyle.light, UIContentSizeCategory.large), ("dark", .dark, .large),
                                    ("largest", .light, .accessibilityExtraExtraExtraLarge)] {
            let folder = try #require(try TestRenders.folder(look))
            func save(_ controller: UIViewController, _ name: String) async throws {
                let host = try Host(controller, style: style, size: size, height: look == "largest" ? 2_400 : 874)
                defer { host.close() }
                try await Task.sleep(for: .milliseconds(300))
                try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(host.window).png, named: name)
            }
            let phone = SigningPhone()
            try await phone.open(S.listed("with_the_feature"))
            try await save(screen(phone), "page-cedar")
            try await save(screen(phone, .holder(.anyAlfonso)), "page-any-fonso")
            for name in ["one_permission", "several_rows_of_one_record", "two_records"] {
                let phone = SigningPhone()
                let signing = try await phone.press(S.object(confirm, name), prepares: false)
                try await save(sheet(phone, signing), "sheet-\(name)")
            }
            let lifting = SigningPhone()
            let lift = try await lifting.press(S.singleLift(), prepares: false)
            try await save(sheet(lifting, lift), "sheet-lift")
        }
    }
}
