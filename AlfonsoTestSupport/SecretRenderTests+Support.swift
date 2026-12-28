import Testing
import UIKit
@testable import Alfonso

@MainActor
final class VaultHoldReferencePage: MenuScrollPage {
    private let hold: RemotePairingVaultHold
    private let fingerprint: String
    private let showsBar: Bool

    init(hold: RemotePairingVaultHold, fingerprint: String, showsBar: Bool = false) {
        self.hold = hold
        self.fingerprint = fingerprint
        self.showsBar = showsBar
        super.init()
    }

    required init?(coder: NSCoder) { nil }
    override var topPadding: CGFloat { showsBar ? 16 : 18 }
    override var sides: CGFloat { showsBar ? 16 : 18 }

    override func viewDidLoad() {
        super.viewDidLoad()
        if showsBar { setBar("Secrets") }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let note = RemotePairingVaultHoldNotice.box(hold, fingerprint: fingerprint, width: width - (showsBar ? 32 : 0), category: category)
        return [showsBar ? note.inset(x: 16, top: 16, bottom: 16, width: width).card(.paper) : note]
    }
}
