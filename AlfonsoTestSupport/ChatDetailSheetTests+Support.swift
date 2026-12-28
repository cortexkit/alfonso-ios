import Observation
import Testing
import UIKit
@testable import Alfonso

@MainActor
final class ChatDetailSheetFixture {
    @Observable final class Profile {
        var savviness: Int?
    }

    let table: ChatLevelsTable
    let defaults: UserDefaults
    let levels: ChatLevelStore
    let tuning: ChatLevelTuningStore
    let tuningFile: URL
    let profile = Profile()
    let agentID = "chat-detail-fixture"
    let window: UIWindow
    let gear = UIButton(type: .system)
    let barGear = UIBarButtonItem(image: UIImage(systemName: "gearshape"), style: .plain, target: nil, action: nil)
    private let host = UIViewController()
    private let navigation: UINavigationController?
    private let previous: UIWindow?
    private let defaultsDomain = "ChatDetailSheetTests.\(UUID().uuidString)"

    init(sizeClass: UIUserInterfaceSizeClass? = nil, navigationGear: Bool = false,
         style: UIUserInterfaceStyle = .light, category: UIContentSizeCategory = .large) throws {
        table = try ChatLevelTestSupport.table()
        defaults = try #require(UserDefaults(suiteName: defaultsDomain))
        levels = ChatLevelStore(defaults: defaults, table: table)
        tuningFile = FileManager.default.temporaryDirectory.appendingPathComponent(defaultsDomain).appendingPathComponent("chat-levels.json")
        tuning = ChatLevelTuningStore(table: table, file: tuningFile)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previous = scene.keyWindow
        window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        if let sizeClass { window.traitOverrides.horizontalSizeClass = sizeClass }
        navigation = navigationGear ? UINavigationController(rootViewController: host) : nil
        window.rootViewController = navigation ?? host
        host.view.backgroundColor = PaperPalette.paper
        if navigationGear {
            host.navigationItem.rightBarButtonItem = barGear
        } else {
            gear.setImage(UIImage(systemName: "gearshape"), for: .normal)
            gear.tintColor = PaperPalette.ink
            gear.accessibilityLabel = "Show chat detail"
            gear.translatesAutoresizingMaskIntoConstraints = false
            host.view.addSubview(gear)
            NSLayoutConstraint.activate([
                gear.topAnchor.constraint(equalTo: host.view.safeAreaLayoutGuide.topAnchor, constant: 8),
                gear.trailingAnchor.constraint(equalTo: host.view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
                gear.widthAnchor.constraint(equalToConstant: 44), gear.heightAnchor.constraint(equalToConstant: 44),
            ])
        }
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
    }

    func open() async throws -> ChatDetailSheet {
        let sheet = ChatDetailSheet(levelKey: .agent(agentID), agentName: "CORAL", table: table, levelStore: levels,
                                    tuningStore: tuning, computerSavviness: { [profile] in profile.savviness })
        if navigation != nil {
            sheet.present(from: host, anchoredTo: barGear, animated: false)
        } else {
            sheet.present(from: host, anchoredTo: gear, animated: false)
        }
        window.layoutIfNeeded()
        sheet.view.layoutIfNeeded()
        try await Self.wait("the presentation") { sheet.view.window === self.window && !sheet.isBeingPresented }
        try await settle()
        return sheet
    }

    func tearDown() {
        host.dismiss(animated: false)
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
        defaults.removePersistentDomain(forName: defaultsDomain)
        try? FileManager.default.removeItem(at: tuningFile.deletingLastPathComponent())
    }

    func find(_ id: String, in sheet: ChatDetailSheet) -> UIControl? {
        descendants(of: UIControl.self, in: sheet.view).first { $0.accessibilityIdentifier == "chat-detail.\(id)" }
    }

    func visibleControl(_ id: String, in sheet: ChatDetailSheet) -> UIControl? {
        guard let view = find(id, in: sheet) else { return nil }
        var ancestor: UIView? = view
        while let candidate = ancestor {
            if candidate.isHidden { return nil }
            ancestor = candidate.superview
        }
        return view
    }

    func control(_ id: String, in sheet: ChatDetailSheet) throws -> UIControl {
        try #require(visibleControl(id, in: sheet), "\(id) should be visible")
    }

    func scroll(in sheet: ChatDetailSheet) throws -> UIScrollView {
        try #require(descendants(of: UIScrollView.self, in: sheet.view).first { $0.accessibilityIdentifier == "chat-detail.scroll" })
    }

    func labels(in sheet: ChatDetailSheet) -> [String] {
        descendants(of: UILabel.self, in: sheet.view).compactMap(\.text)
    }

    func tap(_ id: String, in sheet: ChatDetailSheet) async throws {
        let control = try control(id, in: sheet)
        let scroll = try scroll(in: sheet)
        try #require(control.isEnabled, "\(id) must be enabled to tap it")
        try await Self.wait("a hit on \(id)") {
            window.layoutIfNeeded()
            if control.isDescendant(of: scroll) {
                let rect = control.convert(control.bounds, to: scroll)
                if !scroll.bounds.insetBy(dx: 0, dy: 8).contains(CGPoint(x: rect.midX, y: rect.midY)) {
                    scroll.scrollRectToVisible(rect.insetBy(dx: 0, dy: -12), animated: false)
                    window.layoutIfNeeded()
                }
            }
            let point = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
            let hit = window.hitTest(point, with: nil)
            return hit === control || hit?.isDescendant(of: control) == true
        }
        if let toggle = control as? UISwitch {
            toggle.setOn(!toggle.isOn, animated: false)
            toggle.sendActions(for: .valueChanged)
        } else {
            control.sendActions(for: .touchUpInside)
        }
    }

    func expand(_ sheet: ChatDetailSheet) async throws {
        try await tap("advanced", in: sheet)
        try await Self.wait("Advanced expanded") { self.visibleControl("bubbles", in: sheet) != nil }
        try await settle()
    }

    func collapse(_ sheet: ChatDetailSheet) async throws {
        try await tap("advanced", in: sheet)
        try await Self.wait("Advanced collapsed") { self.visibleControl("bubbles", in: sheet) == nil }
        try await settle()
    }

    func escape(_ sheet: ChatDetailSheet) async throws {
        try #require(sheet.presentingViewController != nil)
        try #require(sheet.accessibilityPerformEscape())
        try await Self.wait("the accessibility escape to dismiss the sheet") { sheet.presentingViewController == nil }
    }

    func settle() async throws {
        try await Task.sleep(for: .milliseconds(500))
        window.layoutIfNeeded()
    }

    /// Waits up to ten seconds. In a full run other suites share the main
    /// thread, so a chat's first draw can take several seconds.
    static func wait(_ description: String, attempts: Int = 200, until ready: () -> Bool) async throws {
        for _ in 0..<attempts {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(ready(), "Timed out waiting for \(description)")
    }

    private func descendants<T: UIView>(of type: T.Type, in view: UIView) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants(of: type, in: $0) }
    }
}
