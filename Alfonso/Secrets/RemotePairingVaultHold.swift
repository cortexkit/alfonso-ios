import SignedKit
import UIKit

/// A computer that keeps its vault from this phone until somebody allows it there.
struct RemotePairingVaultHold: Equatable, Sendable {
    private let computer: String

    init?(refusal: SecretRefusal, computer: PairedComputer?) {
        guard refusal.code == "fed_not_exposed", let computer, computer.confirmedOn != nil else { return nil }
        self.init(computer: computer.name)
    }

    init(computer name: String) { computer = name }

    @MainActor var text: String { words(fingerprint: "").map { CauseText().string($0.text) } ?? "" }

    /// To be typed on that computer. `fingerprint` is the phone's own.
    @MainActor func command(fingerprint: String) -> String? { words(fingerprint: fingerprint)?.command }

    @MainActor private func words(fingerprint: String) -> ApprovalStanding.VaultWords? {
        try? ApprovalStanding.vault(fingerprint: fingerprint, words: .onThisDevice(computer: computer))
    }

    /// Asks each computer whether it keeps its vault from this phone until somebody there allows it. Such a computer doesn't offer
    /// `secret.home`, so without this question it would look like one that has no vault.
    static func computers(among computers: [SecretHomeComputer]) async -> [SecretHomeComputer] {
        await withTaskGroup(of: Int?.self) { group in
            for (index, computer) in computers.enumerated() {
                group.addTask { await OwnProofReader.read(client: computer.client)?.vaultHeld == true ? index : nil }
            }
            return await group.reduce(into: []) { found, index in if let index { found.append(index) } }.sorted().map { computers[$0] }
        }
    }
}

@MainActor
enum RemotePairingVaultHoldNotice {
    static func box(_ hold: RemotePairingVaultHold, fingerprint: String?, width: CGFloat,
                    category: UIContentSizeCategory) -> MenuBox {
        let palette = AgentPagePalette.UIColors.self
        let style = SecretLayout(category: category)
        let explanation = style.text(hold.text, .body, palette.inkSoft, width: width, selectable: true)
        guard let fingerprint, let command = hold.command(fingerprint: fingerprint) else { return explanation }
        let pointSize = SecretTypography.detail.font(category).pointSize
        let font = UIFont.monospacedSystemFont(ofSize: pointSize, weight: .regular)
        let commandText = style.text(command, .detail, palette.ink, width: max(1, width - 60), selectable: true, font: font)
        let height = max(44, commandText.size.height) + 8
        let icon = MenuBox(size: CGSize(width: 44, height: 44)) {
            let config = UIImage.SymbolConfiguration(pointSize: SecretTypography.field.font(category).pointSize, weight: .semibold)
            return SecretCommandCopyButton(command: command, configuration: config)
        }
        let commandRow = MenuBox.positioned([(commandText, CGPoint(x: 12, y: (height - commandText.size.height) / 2)),
            (icon, CGPoint(x: width - 44, y: (height - 44) / 2))], width: width, height: height)
            .card(.init(radius: 12, fill: palette.bubble, border: .init(width: 0, color: .clear), shadow: nil))
        return .column([explanation, commandRow], gap: 8, width: width)
    }
}

private final class SecretCommandCopyButton: SecretActionButton {
    private let configurationForIcon: UIImage.SymbolConfiguration
    private var reset: Task<Void, Never>?

    init(command: String, configuration: UIImage.SymbolConfiguration) {
        configurationForIcon = configuration
        super.init(frame: .zero)
        tintColor = AgentPagePalette.UIColors.ink
        show(copied: false)
        addAction(UIAction { [weak self] _ in
            TextCopyDestination().copy(command)
            Haptics.play(.light)
            self?.markCopied()
        }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    private func markCopied() {
        show(copied: true)
        reset?.cancel()
        reset = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
            self?.show(copied: false)
        }
    }

    private func show(copied: Bool) {
        setImage(UIImage(systemName: copied ? "checkmark" : "doc.on.doc", withConfiguration: configurationForIcon), for: .normal)
        accessibilityLabel = copied ? String(localized: .Secrets.commandCopied) : String(localized: .Secrets.copyCommand)
    }
}
