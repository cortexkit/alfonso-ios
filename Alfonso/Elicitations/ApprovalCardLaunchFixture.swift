#if DEBUG
import UIKit

/// Replays pinned consent replies supplied by the simulator launch command.
/// The replay comes through the normal decoder but cannot send answers.
@MainActor
final class ApprovalCardLaunchFixture: UIViewController {
    static let argument = "-approval-card-profile-fixture"

    private struct Input: Decodable {
        let name: String
        let label: String
        let wire: Data
        let memberID: String?
    }

    private let input: Data?
    private let holdsLastOpen: Bool
    private let makeScreen: (ElicitationRecord, ElicitationStore, Date) -> UIViewController
    private var started = false

    init(arguments: [String], makeScreen: @escaping (ElicitationRecord, ElicitationStore, Date) -> UIViewController) {
        input = arguments.firstIndex(of: Self.argument).flatMap { index in
            arguments.indices.contains(index + 1) ? Data(base64Encoded: arguments[index + 1]) : nil
        }
        holdsLastOpen = arguments.contains("-approval-card-profile-hold")
        self.makeScreen = makeScreen
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let window = view.window else { return }
        started = true
        view.backgroundColor = AgentPagePalette.UIColors.paper
        Task { await run(in: window) }
    }

    private func run(in window: UIWindow) async {
        let result = URL.documentsDirectory.appendingPathComponent("approval-card-profile.txt")
        var lines: [String] = []
        do {
            let samples = try JSONDecoder().decode([Input].self, from: input ?? Data())
            for (sampleIndex, sample) in samples.enumerated() {
                let record = try ElicitationRecord(wire: JSONSerialization.jsonObject(with: sample.wire), vault: sample.memberID)
                let clock = Date(timeIntervalSince1970: Double(record.createdAtMs ?? 1_800_000_000_000) / 1_000)
                let client = Client(wire: sample.wire, vaultMemberID: sample.memberID)
                let store = ElicitationStore(clients: [client], now: { clock })
                _ = await store.loadRecord(id: record.id)
                do {
                    for index in 1...5 {
                        let measurement = try await ScreenOpenProbe.measure(in: window, contentLabel: sample.label) {
                            let screen = makeScreen(record, store, clock)
                            screen.modalPresentationStyle = .fullScreen
                            present(screen, animated: false)
                        }
                        lines.append("\(sample.name) open \(index): content \(measurement.contentShows * 1_000) ms; longest iteration \(measurement.longestIteration * 1_000) ms")
                        if !holdsLastOpen || sampleIndex < samples.count - 1 || index < 5 { await closeSample() }
                    }
                } catch {
                    lines.append("\(sample.name) profile failed: \(error)")
                    await closeSample()
                }
            }
        } catch {
            lines.append("Approval card profile could not load: \(error)")
        }
        for line in lines { print(line) }
        try? lines.joined(separator: "\n").write(to: result, atomically: true, encoding: .utf8)
    }

    private func closeSample() async {
        guard presentedViewController != nil else { return }
        await withCheckedContinuation { continuation in
            dismiss(animated: false) { continuation.resume() }
        }
    }

    private struct Client: ManagementClient {
        let wire: Data
        let vaultMemberID: String?

        func isOperationAvailable(_ method: String) async -> Bool { method == FedOperation.consentGet.rawValue }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            guard method == FedOperation.consentGet.rawValue else { throw ManagementCallError(message: "Not scripted") }
            return wire
        }
    }
}
#endif
