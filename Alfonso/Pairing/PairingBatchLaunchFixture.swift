#if DEBUG
import UIKit

final class PairingBatchLaunchFixture: UIViewController {
    static let argument = "-batch-pairing-fixture"

    enum Stage: String, CaseIterable {
        case offer, leftOut, leftOutUnnamed, pairing, done, some, alarm, ended
        case noneAlreadyPaired, noneLeftOut

        var copy: PairingBatchCopy {
            typealias State = PairingBatchSnapshot.Target.State
            func row(_ number: UInt8, _ name: String, _ fingerprint: String, _ state: State,
                     claimed: String? = nil) -> PairingBatchSnapshot.Target {
                .init(key: Data(repeating: number, count: 32), fingerprint: fingerprint,
                      name: state == .keyDisagrees ? nil : name, offeredName: claimed, state: state)
            }
            func paired(_ number: UInt8, _ name: String) -> State {
                .paired(.init(peerPublicKeyHex: HexEncoding.encode(Data(repeating: number, count: 32)),
                              name: name, confirmedOn: "mac-studio"))
            }
            let first = paired(1, "Test VM")
            let second = paired(2, "office-linux")
            let third = paired(3, "studio-pc")
            let eligible: [PairingBatchSnapshot.Target] = [
                row(1, "Test VM", "1a2b3c4d", .eligible), row(2, "office-linux", "3c4d5e6f", .eligible),
            ]
            let already = row(4, "home-mac", "9a8b7c6d", .alreadyPaired)
            let phase: PairingBatchSnapshot.Phase
            let targets: [PairingBatchSnapshot.Target]
            switch self {
            case .offer:
                phase = .offered
                targets = eligible + [row(3, "studio-pc", "5e6f7a8b", .eligible), already]
            case .leftOut, .leftOutUnnamed:
                phase = .offered
                targets = eligible + [row(3, "studio-pc", "5e6f7a8b", .keyDisagrees,
                                           claimed: self == .leftOut ? "studio-pc" : nil), already]
            case .pairing:
                phase = .pairing
                targets = [row(1, "Test VM", "1a2b3c4d", first), row(2, "office-linux", "3c4d5e6f", .pairing),
                           row(3, "studio-pc", "5e6f7a8b", .waiting)]
            case .done:
                phase = .finished
                targets = [row(1, "Test VM", "1a2b3c4d", first), row(2, "office-linux", "3c4d5e6f", second),
                           row(3, "studio-pc", "5e6f7a8b", third)]
            case .some:
                phase = .finished
                targets = [row(1, "Test VM", "1a2b3c4d", first),
                           row(2, "office-linux", "3c4d5e6f", .refused("fed_not_allowed")),
                           row(3, "studio-pc", "5e6f7a8b", .resultUnknown)]
            case .alarm:
                phase = .finished
                targets = [row(1, "Test VM", "1a2b3c4d", first), row(2, "office-linux", "3c4d5e6f", .mismatch),
                           row(3, "studio-pc", "5e6f7a8b", .keyDisagrees, claimed: "studio-pc")]
            case .ended:
                phase = .ended
                targets = []
            case .noneAlreadyPaired:
                phase = .noEligible
                targets = [already]
            case .noneLeftOut:
                phase = .noEligible
                targets = [row(3, "studio-pc", "5e6f7a8b", .keyDisagrees, claimed: "studio-pc")]
            }
            return PairingBatchCopy(snapshot: .init(id: rawValue, phase: phase, targets: targets,
                                                    offerEndsBy: .distantFuture),
                                    confirmer: "mac-studio", attemptedCount: self == .alarm ? 3 : nil,
                                    pinnedKeys: [already.key])
        }
    }

    private let stage: Stage
    private let animate: Bool
    private(set) weak var sheet: PairingBatchSheet?
    private var opened = false

    convenience init(arguments: [String]) {
        let next = arguments.drop(while: { $0 != Self.argument }).dropFirst().first
        self.init(stage: next.flatMap(Stage.init(rawValue:)) ?? .offer)
    }

    init(stage: Stage, animate: Bool = true) {
        self.stage = stage
        self.animate = animate
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
        ])
        let bar = UIStackView(arrangedSubviews: [UIImageView(image: UIImage(systemName: "line.3.horizontal")),
            line("Alfonso 0"), UIImageView(image: UIImage(systemName: "line.3.horizontal.decrease"))])
        bar.alignment = .center
        bar.distribution = .equalSpacing
        bar.tintColor = PaperPalette.inkSoft
        bar.layoutMargins = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        bar.isLayoutMarginsRelativeArrangement = true
        bar.heightAnchor.constraint(equalToConstant: 46).isActive = true
        stack.addArrangedSubview(bar)
        stack.addArrangedSubview(bubble("Can you compare the two versions before we share them?", offset: 75))
        stack.addArrangedSubview(line("The shorter draft retains the examples and removes details that already live in the notes. It should be easier to read at a glance."))
        stack.addArrangedSubview(bubble("What still needs checking?", offset: 110))
        stack.addArrangedSubview(line("The layout in a narrow window. Once that’s checked, I’ll share the draft for review."))
    }

    private func line(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.font = .systemFont(ofSize: 17)
        label.textColor = PaperPalette.ink
        return label
    }

    private func bubble(_ text: String, offset: CGFloat) -> UIView {
        let label = line(text)
        let row = UIStackView(arrangedSubviews: [label])
        row.backgroundColor = PaperPalette.bubble
        row.layer.cornerRadius = 19
        row.layer.cornerCurve = .continuous
        row.layoutMargins = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        row.isLayoutMarginsRelativeArrangement = true
        let box = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(greaterThanOrEqualTo: box.leadingAnchor, constant: offset),
            row.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            row.topAnchor.constraint(equalTo: box.topAnchor), row.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        return box
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !opened else { return }
        opened = true
        let sheet = PairingBatchSheet(copy: stage.copy) { [weak self] action in
            guard let sheet = self?.sheet else { return }
            switch action {
            case .accept:
                sheet.update(copy: Stage.pairing.copy, checking: [])
                Task { [weak sheet] in
                    try? await Task.sleep(for: .seconds(2))
                    sheet?.update(copy: Stage.done.copy, checking: [])
                }
            case .decline, .done: sheet.dismiss(animated: true)
            case .check: sheet.update(copy: Stage.done.copy, checking: [])
            }
        }
        self.sheet = sheet
        sheet.present(from: self, animated: animate)
    }
}
#endif
