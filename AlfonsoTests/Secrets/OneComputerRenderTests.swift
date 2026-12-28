import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Both pages and the sheet in a window: the way from the card's button over
/// the sheet to the request, and that everything fits in light, dark and at
/// the largest text size. With `MOCK_RENDER_DIR` set, each state is also saved
/// as a picture under `one-computer/`.
@MainActor @Suite(.serialized)
struct OneComputerRenderTests {
    private typealias Rows = OneComputerRows
    private static let looks: [(name: String, style: UIUserInterfaceStyle, category: UIContentSizeCategory)] = [
        ("light", .light, .large), ("dark", .dark, .large), ("largest", .light, .accessibilityExtraExtraExtraLarge),
    ]

    private func inWindow(_ body: (UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try await body(window)
    }

    private func save(_ window: UIWindow, _ name: String) throws {
        guard let folder = try TestRenders.folder("one-computer") else { return }
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try #require(image.pngData()).write(to: folder.appendingPathComponent("\(name).png"))
    }

    private func controls(in view: UIView) -> [UIControl] {
        ((view as? UIControl).map { [$0] } ?? []) + view.subviews.flatMap(controls)
    }

    private func control(_ title: String, in view: UIView) -> UIControl? { controls(in: view).first { $0.accessibilityLabel == title } }

    /// No button is wider than the page or has words that don't fit in it.
    private func expectEverythingFits(in view: UIView, _ label: String) {
        for control in controls(in: view) where control.accessibilityLabel != nil && control.bounds.width > 0 {
            let frame = control.convert(control.bounds, to: view)
            #expect(frame.minX >= -0.5 && frame.maxX <= view.bounds.width + 0.5, "\(label): \(control.accessibilityLabel ?? "")")
        }
    }

    private func rig() async throws -> OneComputerRig {
        func grant(_ id: String) -> [String: Any] {
            ["grant_id": id, "duration": "permanent", "state": "live",
             "holder": ["kind": "agent", "agent_id": "agent_cedar", "workers": false] as [String: Any]]
        }
        let rig = OneComputerRig(withWorkshop: true)
        try await rig.studio.setRows([
            Rows.secret("atlas-api", incarnation: "studio-1", items: [("item", 1)], ["fleet_grants": [grant(String(repeating: "0a", count: 16))]]),
        ])
        try await rig.laptop.setRows([
            Rows.secret("atlas-api", incarnation: "laptop-1", items: [("item", 1)]),
            Rows.secret("harbour-api", incarnation: "laptop-2", only: true, ["host": "api.harbour.example",
                "fleet_grants": [grant(String(repeating: "0b", count: 16))]]),
        ])
        await rig.workshop.setSilent(true)
        await rig.open()
        return rig
    }

    @Test func theSecretsPageAndItsSheetInEveryLook() async throws {
        try await inWindow { window in
            for look in Self.looks {
                let rig = try await rig()
                window.overrideUserInterfaceStyle = look.style
                window.traitOverrides.preferredContentSizeCategory = look.category
                let screen = rig.screen()
                window.rootViewController = SecretsScreen.navigation(screen)
                window.makeKeyAndVisible()
                try await readTestProgress { control("Keep on one computer…", in: window) != nil }
                expectEverythingFits(in: window, look.name)
                try save(window, "secrets-\(look.name)")
                if look.category != .large {
                    // The second card lies below the first screen at this size.
                    screen.scroll.contentOffset.y = max(0, screen.scroll.contentSize.height - screen.scroll.bounds.height)
                    try save(window, "secrets-\(look.name)-end")
                    screen.scroll.contentOffset.y = 0
                }

                try #require(control("Keep on one computer…", in: window)).sendActions(for: .touchUpInside)
                try await readTestProgress { (screen.presentedViewController as? SecretKeeperSheet)?.choice.rows.contains { $0.canBePicked } == true }
                let sheet = try #require(screen.presentedViewController as? SecretKeeperSheet)
                try #require(await ChatScreenSupport.eventually(seconds: 10) {
                    !sheet.isBeingPresented && sheet.transitionCoordinator == nil && !sheet.choice.rows.contains { $0.state == .reading }
                })
                #expect(!sheet.canConfirm, "the sheet picked a computer by itself")
                try save(window, "sheet-\(look.name)-open")
                sheet.choice.pick(rig.studio.computerID ?? "")
                try await readTestProgress { control("Keep only on Studio", in: sheet.view) != nil }
                expectEverythingFits(in: sheet.view, look.name)
                try save(window, "sheet-\(look.name)-picked")
                await rig.studio.answer(Rows.kept, then: try Rows.data([Rows.secret("atlas-api", incarnation: "studio-1", only: true)]))
                try #require(control("Keep only on Studio", in: sheet.view)).sendActions(for: .touchUpInside)
                try #require(await ChatScreenSupport.eventually(seconds: 10) { screen.presentedViewController == nil })
                try await readTestProgress { await rig.studio.changes.count == 1 && rig.model.sending == nil }
                #expect(await rig.studio.calls(.manageSecretSetThisComputerOnly)
                    == [Rows.request("atlas-api", "studio-1", only: true, items: [("item", 1)])])
                #expect(await rig.laptop.changes.isEmpty)
            }
        }
    }

    @Test func aKeysPageInEveryLook() async throws {
        let place = SignInsComputer(key: String(repeating: "aa", count: 32), name: "Studio")
        try await inWindow { window in
            for look in Self.looks {
                window.overrideUserInterfaceStyle = look.style
                window.traitOverrides.preferredContentSizeCategory = look.category
                for only in [false, true] {
                    let vault = OneComputerVault(key: place.key, member: "1")
                    try await vault.setRows([Rows.key("apikey:tides:work", incarnation: "one", items: only ? nil : [("item", 1)], only: only,
                        ["charge_basis": "metered_api", "charge_basis_source": "override", "added_at_ms": 1_756_800_000_000])])
                    let model = SignInsModel(computer: place, paired: [place], client: vault, kept: KeptOnOneComputer())
                    let page = SignInPage(model: model, rowID: "apikey:tides:work", openAccess: { _ in }, openComputer: { _ in }, close: {})
                    window.rootViewController = page
                    window.makeKeyAndVisible()
                    let title = only ? "Share with all your computers" : "Keep only on Studio"
                    try await readTestProgress { control(title, in: window) != nil }
                    expectEverythingFits(in: window, "\(look.name) \(title)")
                    try save(window, "key-\(look.name)-\(only ? "kept" : "shared")")
                }
            }
        }
    }
}
