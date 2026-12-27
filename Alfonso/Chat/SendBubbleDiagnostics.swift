import Observation
import UIKit

/// The latest local send's first visible bubble and store size, retained only
/// for this launch so a phone can explain a delay without a debugger or logs.
@MainActor
@Observable
final class SendBubbleDiagnostics {
    struct Sample: Equatable {
        let id: String
        var milliseconds: Double?
        var storeBytes: Int?
    }

    static let shared = SendBubbleDiagnostics()
    private(set) var latest: Sample?

    func begin(id: String) {
        latest = Sample(id: id)
    }

    func bubbleBecameVisible(id: String, milliseconds: Double) {
        guard latest?.id == id else { return }
        latest?.milliseconds = milliseconds
    }

    func recordStoreSize(id: String, bytes: Int?) {
        guard latest?.id == id else { return }
        latest?.storeBytes = bytes
    }

    var report: String {
        guard let latest else { return String(localized: .Chat.sendNone) }
        let latency = latest.milliseconds.map { String(localized: .Chat.countdownMilliseconds(count: String(format: "%.1f", $0))) }
            ?? String(localized: .Chat.sendWaiting)
        let size = latest.storeBytes.map { String(localized: .Chat.sendBytes(number: String($0), count: $0)) }
            ?? String(localized: .Chat.sendNoSize)
        return "\(String(localized: .Chat.sendLatency(time: latency)))\n\(String(localized: .Chat.sendStore(size: size)))"
    }
}

/// A measured, selectable Diagnostics row. Reading `report` during the page's
/// observed render keeps the readout current without a second view-model owner.
@MainActor
struct SendBubbleDiagnosticReadout {
    var diagnostic = SendBubbleDiagnostics.shared

    func box(width: CGFloat) -> MenuBox {
        let box = MenuBox.text(
            diagnostic.report, MenuFurnitureLayout.meta, PaperPalette.inkSoft,
            width: width, selectable: true)
        return MenuBox(size: box.size) {
            let view = box.make()
            view.accessibilityIdentifier = "latest-send-timing"
            return view
        }
    }
}
