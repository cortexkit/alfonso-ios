#if DEBUG
import UIKit

/// Runs one share per app process so a preceding share cannot warm the next.
@MainActor
final class ShareProfileLaunchFixture: UIViewController {
    static let argument = "-share-profile-fixture"
    private static let clock = Date(timeIntervalSince1970: 1_767_225_600)

    struct Input: Equatable {
        let text: String
        // The script seeds this private target file once, before opening.
        let root: URL
    }

    struct Counters: Equatable {
        var inputApplications = 0
        var screenInstallations = 0
    }

    private enum Failure: Error {
        case pickerNotReady
        case selectionsRefused
        case confirmationDidNotClose
    }

    private var started = false
    private var appliedInput: Input?
    private var screen: UIViewController?
    private var sendOrDone: (() -> Void)?
    private(set) var model: ShareSheetModel?
    private(set) var counters = Counters()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let window = view.window else { return }
        started = true
        window.overrideUserInterfaceStyle = .light
        Task { await run(in: window) }
    }

    static var targets: ShareTargets {
        ShareTargets(agents: (1...12).map {
            .init(agentId: "profile-agent-\($0)", name: String(format: "Agent %02d", $0),
                  computer: "fixture", computerName: "Fixture", session: "session-\($0)", harness: nil)
        }, rooms: (1...8).map {
            .init(roomId: "profile-room-\($0)", title: String(format: "Room %02d", $0),
                  computer: "fixture", computerName: "Fixture")
        }, namesComputers: false)
    }

    func apply(_ input: Input) {
        guard input != appliedInput else { return }
        close()
        ShareSheetModel.openFixture(text: input.text, root: input.root, now: { Self.clock }) { model in
            appliedInput = input
            self.model = model
            counters.inputApplications += 1
            let controller = SharePickerController(model: model, picture: { _ in nil },
                onCancel: { [weak self] in self?.close() },
                onSend: { [weak model] in if let model { Self.send(model) } },
                onDone: { [weak self] in self?.close() },
                actionForTesting: { [weak self] in self?.sendOrDone = $0 }).inNavigationController()
            addChild(controller)
            controller.view.frame = view.bounds
            controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(controller.view)
            controller.didMove(toParent: self)
            screen = controller
            counters.screenInstallations += 1
        }
    }

    private func close() {
        screen?.willMove(toParent: nil)
        screen?.view.removeFromSuperview()
        screen?.removeFromParent()
        screen = nil
        model = nil
        appliedInput = nil
        sendOrDone = nil
    }

    private static func send(_ model: ShareSheetModel) {
        guard model.canSend else { return }
        model.sendingStarted()
        Task {
            let shares = await model.plannedSharesOffMain()
            guard !shares.isEmpty else { model.sendingFailed(); return }
            // Give the progress state a turn to draw without dialing anyone.
            try? await Task.sleep(for: .milliseconds(150))
            model.rememberPicked()
            model.finish(shares, results: Dictionary(uniqueKeysWithValues: shares.map { ($0.item.id, .sent) }))
        }
    }

    private func run(in window: UIWindow) async {
        let output = URL.documentsDirectory.appendingPathComponent("share-profile.txt")
        let root = URL.temporaryDirectory.appendingPathComponent("share-profile-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let targets = Self.targets
        let input = Input(text: "A little inspiration for the next chapter.", root: root)
        var lines = ["pid=\(ProcessInfo.processInfo.processIdentifier)"]
        do {
            try targets.save(to: root)
            let footprint = try ShareFootprintProbe()
            defer { footprint.stop() }
            let picker = try await ScreenOpenProbe.measure(in: window, contentLabel: "Agent 01") { apply(input) }
            guard let model, let sendOrDone else { throw Failure.pickerNotReady }

            // A real share can pick only eight of the twenty offered targets.
            let picks = targets.agents.prefix(6).map(\.id) + targets.rooms.prefix(2).map(\.id)
            model.note = "For the next update."
            for id in picks { model.toggle(id) }
            guard model.isAtTargetLimit, model.picked == picks, model.canSend else { throw Failure.selectionsRefused }
            try await Task.sleep(for: .milliseconds(150))

            let confirmation = try await ScreenOpenProbe.measure(in: window, contentLabel: "Sent to 8 destinations") {
                sendOrDone()
            }
            sendOrDone()
            guard screen == nil else { throw Failure.confirmationDidNotClose }
            let memory = try footprint.finish()

            lines += [
                "listed=\(targets.agents.count + targets.rooms.count)", "picked=\(picks.count)",
                "pickerMs=\(picker.contentShows * 1_000)", "pickerLongestMs=\(picker.longestIteration * 1_000)",
                "confirmationMs=\(confirmation.contentShows * 1_000)",
                "confirmationLongestMs=\(confirmation.longestIteration * 1_000)",
                "footprintStartBytes=\(memory.start)", "footprintMaxBytes=\(memory.maximum)",
                "footprintRiseBytes=\(memory.rise)", "mainLoopSamples=\(memory.iterations)",
            ]
        } catch {
            lines.append("error=\(error)")
            lines.append("visibleLabels=\(WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel).prefix(20))")
        }
        try? lines.joined(separator: "\n").appending("\n").write(to: output, atomically: true, encoding: .utf8)
    }
}
#endif
